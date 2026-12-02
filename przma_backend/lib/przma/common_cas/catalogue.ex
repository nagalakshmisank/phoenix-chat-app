defmodule Przma.CommonsCas.Catalogue do
  @moduledoc """
  przma_commons_cas.cas_catalogue — the INDEX of every user's catalogue.

  One row per user (did): how many files are in each space and where the
  catalogue of each space lives in the user's own Lance vault. No file
  metadata (names, sizes, hashes) is stored here; that stays in Lance:

      files/private/index.lance     private_url   (personal space counted here too)
      files/public/index.lance      public_url
      files/business/index.lance    business_url
      files/shares/family.lance     family_share_url  (when family sharing is built)
      files/shares/public.lance     public_share_url  (when Commons publishing is built)

  `context` is a short summary for analytics / AI: file types of PUBLIC and
  BUSINESS files with counts, and the last upload time. Nothing about
  private files except the count.

  Every update is best-effort: a failure is logged and returned as
  "failed: …" in the upload response; it never fails the upload.
  Replaces Przma.CommonsCas.Replicator (the old per-file copy in cas_table).
  """

  require Logger

  alias Przma.CommonsCas.Repo
  alias Przma.Storage.LanceDocPath
  alias Przma.Vault.PzdbUri

  @columns ~w(uuid did name private_count public_count business_count private_url public_url business_url context
              family_share_count public_share_count family_share_url public_share_url created_at updated_at)

  @doc """
  A file was added to `space` of `did` (an index row was written).
  Returns "catalogued", "skipped" or "failed: <reason>".
  """
  @spec file_added(String.t(), String.t(), String.t() | nil) :: String.t()
  def file_added(did, space, mime_type) do
    case column_for(space) do
      nil -> "skipped"
      kind -> change_count(did, kind, 1, mime_type)
    end
  end

  @doc "A file was removed from `space` (for the file delete API, when it is added)."
  @spec file_removed(String.t(), String.t(), String.t() | nil) :: String.t()
  def file_removed(did, space, mime_type) do
    case column_for(space) do
      nil -> "skipped"
      kind -> change_count(did, kind, -1, mime_type)
    end
  end

  @doc """
  A share was added (+1) or revoked (-1). kind: "family" | "public".
  For the family / PRZMA Commons sharing work; the pointer is set on the
  first share.
  """
  @spec share_changed(String.t(), String.t(), integer()) :: String.t()
  def share_changed(did, kind, delta) when kind in ["family", "public"] and delta in [1, -1] do
    count = kind <> "_share_count"
    url = kind <> "_share_url"
    pointer = location(did, "shares", kind)

    sql = """
    INSERT INTO cas_catalogue (uuid, did, name, #{count}, #{url}, created_at, updated_at)
    VALUES ($1, $2, $3, GREATEST($4, 0), $5, now(), now())
    ON CONFLICT (did) DO UPDATE SET
      #{count} = GREATEST(cas_catalogue.#{count} + $4, 0),
      #{url} = COALESCE(cas_catalogue.#{url}, EXCLUDED.#{url}),
      updated_at = now()
    """

    run(sql, [Ecto.UUID.dump!(Ecto.UUID.generate()), did, name(did), delta, pointer])
  end

  @doc "The caller's own catalogue row (nil when they have no files yet)."
  def get(did) do
    case Repo.query("SELECT #{Enum.join(@columns, ", ")} FROM cas_catalogue WHERE did = $1", [did]) do
      {:ok, %{rows: [row]}} -> {:ok, view(row)}
      {:ok, %{rows: []}} -> {:ok, nil}
      {:error, e} -> {:error, error_text(e)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc """
  Users who have public files (public_count > 0), most recently updated
  first — used by the Commons feed to know whose files/public catalogue
  to read. [%{did, name, public_count}]
  """
  def public_owners(limit \\ 100) do
    sql = "SELECT did, name, public_count FROM cas_catalogue WHERE public_count > 0 ORDER BY updated_at DESC LIMIT $1"

    case Repo.query(sql, [min(max(limit, 1), 500)]) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [did, name, n] -> %{did: did, name: name, public_count: n} end)}
      {:error, e} -> {:error, error_text(e)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc "Quick connectivity/table check: {:ok, row_count} or {:error, reason}."
  def health do
    case Repo.query("SELECT count(*) FROM cas_catalogue", []) do
      {:ok, %{rows: [[n]]}} -> {:ok, n}
      {:error, e} -> {:error, error_text(e)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  # ── private ──────────────────────────────────────────────────────────

  # Which count a space belongs to. "personal" is counted with private.
  defp column_for(space) when space in ["private", "personal"], do: "private"
  defp column_for("public"), do: "public"
  defp column_for("business"), do: "business"
  defp column_for(_), do: nil

  defp change_count(did, kind, delta, mime_type) do
    count = kind <> "_count"
    url = kind <> "_url"
    pointer = location(did, "files", if(kind == "private", do: "private", else: kind))
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    # context: types of public / business files only, plus last upload time
    type_key = if kind in ["public", "business"], do: kind <> "_types"

    context_sql =
      if type_key do
        """
        jsonb_set(
          COALESCE(cas_catalogue.context, '{}'::jsonb) || jsonb_build_object('last_upload', $6::text),
          ARRAY[$8::text],
          COALESCE(cas_catalogue.context -> $8, '{}'::jsonb)
            || jsonb_build_object($9::text, GREATEST(COALESCE((cas_catalogue.context -> $8 ->> $9)::int, 0) + $4, 0))
        )
        """
      else
        "COALESCE(cas_catalogue.context, '{}'::jsonb) || jsonb_build_object('last_upload', $6::text)"
      end

    first_context =
      if type_key,
        do: %{"last_upload" => now, type_key => %{file_type(mime_type) => max(delta, 0)}},
        else: %{"last_upload" => now}

    sql = """
    INSERT INTO cas_catalogue (uuid, did, name, #{count}, #{url}, context, created_at, updated_at)
    VALUES ($1, $2, $3, GREATEST($4, 0), $5, $7::jsonb, now(), now())
    ON CONFLICT (did) DO UPDATE SET
      #{count} = GREATEST(cas_catalogue.#{count} + $4, 0),
      #{url} = COALESCE(cas_catalogue.#{url}, EXCLUDED.#{url}),
      context = #{context_sql},
      updated_at = now()
    """

    params = [Ecto.UUID.dump!(Ecto.UUID.generate()), did, name(did), delta, pointer, now, first_context]
    params = if type_key, do: params ++ [type_key, file_type(mime_type)], else: params

    run(sql, params)
  end

  defp run(sql, params) do
    case Repo.query(sql, params) do
      {:ok, _} ->
        "catalogued"

      {:error, e} ->
        Logger.error("[Catalogue] update failed: #{error_text(e)}")
        "failed: " <> error_text(e)
    end
  rescue
    e ->
      Logger.error("[Catalogue] update failed: #{Exception.message(e)}")
      "failed: " <> Exception.message(e)
  end

  # s3://<user bucket>/did_przma_x/files/public/index.lance
  defp location(did, "files", space),
    do: LanceDocPath.location(%PzdbUri{transport: :s3, tenant_id: nil, did: did, namespace: "files", space: space, table: "index"})

  # s3://<user bucket>/did_przma_x/files/shares/family.lance
  defp location(did, "shares", kind),
    do: LanceDocPath.location(%PzdbUri{transport: :s3, tenant_id: nil, did: did, namespace: "files", space: "shares", table: kind})

  defp name(did), do: String.replace_prefix(did, "did:przma:", "")

  # "application/pdf" -> "pdf", "image/jpeg" -> "jpeg"
  defp file_type(mime) when is_binary(mime) do
    case String.split(mime, "/") do
      [_, sub] when sub != "" ->
        sub
        |> String.split(";")
        |> hd()
        |> String.trim()
        |> String.split(["+", "."])
        |> List.last()
        |> String.slice(0, 30)

      _ ->
        "other"
    end
  end

  defp file_type(_), do: "other"

  defp view(row) do
    map = Enum.zip(@columns, row) |> Map.new()

    map
    |> Map.update("uuid", nil, &uuid_text/1)
    |> Map.update("created_at", nil, &iso/1)
    |> Map.update("updated_at", nil, &iso/1)
    |> Map.update("context", "{}", &Jason.encode!/1)
    |> Map.new(fn {k, v} -> {String.to_atom(k), v} end)
  end

  defp uuid_text(<<_::128>> = bin), do: Ecto.UUID.load!(bin)
  defp uuid_text(other), do: other

  defp iso(%DateTime{} = t), do: DateTime.to_iso8601(t)
  defp iso(%NaiveDateTime{} = t), do: NaiveDateTime.to_iso8601(t) <> "Z"
  defp iso(other), do: other

  defp error_text(%{postgres: %{message: m}}), do: m
  defp error_text(e) when is_exception(e), do: Exception.message(e)
  defp error_text(e), do: inspect(e)
end