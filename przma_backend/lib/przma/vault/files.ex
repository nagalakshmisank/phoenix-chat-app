defmodule Przma.Vault.Files do
  @moduledoc """
  File service — namespace "files", three user spaces plus the internal
  CAS folder:

      files/private/   file metadata, owner-only by default (grantable later)
      files/personal/  file metadata, never grantable
      files/public/    file metadata, the Commons: readable by every signed-in user
      files/cas/       the CAS ledger (one doc per unique hash) + the bytes in S3

  Where everything lands (user kc_user1):

      S3       perkeep/did_przma_kc_user1/files/cas/ab/ab12…ef     original bytes, once per hash
      Lance    perkeep/did_przma_kc_user1/files/{space}/index.lance  one row per uploaded file
               perkeep/did_przma_kc_user1/files/cas/cas_meta.lance   one row per unique hash
      Postgres przma_commons_cas.cas_catalogue                      INDEX only: 1 row per user (counts + pointers)

  Upload order (upload/5), every step authorized via the pzdb URI:
    1. Cas.put/3          authorize (files, space) -> bytes to S3 (dedup by hash)
    2. CasMeta.record/6   CAS ledger doc: ref_count +1 (atomic), referenced_spaces
    3. index row          file metadata in files/{space}/index.lance (id = file_id)
    4. index table        Przma.CommonsCas.Catalogue -> +1 count in Postgres cas_catalogue

  The index-table update is best-effort (never fails the upload) but NOT
  silent: its outcome is returned as `commons` ("catalogued", "skipped"
  or "failed: …") and logged at error level on failure. upload/5 and
  sync_record/5 count the file; upload_blob/4 writes no index row, so it
  is counted when its record is synced.
  """

  require Logger

  alias Przma.CommonsCas.Catalogue
  alias Przma.Vault.{Cas, CasMeta, PzdbAuthorization, PzdbConnector, PzdbUri}

  @namespace "files"
  @table "index"
  @default_space "private"

  @type file_metadata :: %{
          filename: String.t(),
          content_type: String.t() | nil,
          size_bytes: integer()
        }

  @type upload_result :: %{
          file_id: String.t(),
          content_cas: String.t(),
          ref_count: non_neg_integer() | nil,
          commons: String.t()
        }

  @doc """
  Uploads bytes + indexes them into `owner_did`'s files/`space`.
  `owner_did` and `space` default to the actor's own did and "private".
  """
  @spec upload(PzdbConnector.actor(), String.t(), binary(), file_metadata(), keyword()) ::
          {:ok, upload_result()} | {:error, term()}
  def upload(%{did: actor_did} = actor, tenant_uuid, bytes, metadata, opts \\ []) when is_binary(bytes) do
    owner_did = Keyword.get(opts, :owner_did, actor_did)
    space = Keyword.get(opts, :space, @default_space)
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)
    size_bytes = byte_size(bytes)
    mime_type = metadata[:content_type] || "application/octet-stream"

    # Same content already in this space -> return that file, add nothing
    # (CAS stores the bytes once; this keeps the FILE LIST free of copies).
    with :ok <- PzdbAuthorization.authorize(actor, uri, :write),
         :none <- existing_file(actor, uri, Cas.hash(bytes)),
         {:ok, content_cas} <- Cas.put(actor, uri, bytes) do
      ref_count = record_cas_meta(actor, tenant_uuid, owner_did, content_cas, size_bytes, space)
      count_new_storage(owner_did, ref_count, size_bytes)
      file_id = generate_file_id()

      row = %{
        id: file_id,
        did: owner_did,
        gid: tenant_uuid,
        name: metadata.filename,
        mime_type: mime_type,
        size_bytes: metadata[:size_bytes] || size_bytes,
        content_cas: content_cas,
        created_at: System.os_time(:microsecond)
      }

      with :ok <- PzdbConnector.write(actor, PzdbUri.to_string(uri), [row]) do
        # Index table (Postgres cas_catalogue): +1 in this space, pointer set.
        commons = Catalogue.file_added(owner_did, space, mime_type)

        # Vector search: index text/PDF files in the background (off unless SEARCH_AUTO_INDEX=true).
        Przma.Search.Indexer.index_file_async(owner_did, file_id, metadata.filename, mime_type, bytes, space)

        {:ok, %{file_id: file_id, content_cas: content_cas, ref_count: ref_count, commons: commons, duplicate: false}}
      end
    else
      {:duplicate, row} -> {:ok, duplicate_result(row)}
      err -> err
    end
  end

  @doc """
  Content-only upload — Cas.put/3 + the CAS ledger bump, WITHOUT an
  index document (offline clients sync the record later via
  sync_record/5).
  Opts: :space, :owner_did, :content_type.
  """
  @spec upload_blob(PzdbConnector.actor(), String.t(), binary(), keyword()) ::
          {:ok, %{content_cas: String.t(), size_bytes: integer(), ref_count: integer(), commons: String.t()}}
          | {:error, term()}
  def upload_blob(%{did: actor_did} = actor, tenant_uuid, bytes, opts \\ []) when is_binary(bytes) do
    owner_did = Keyword.get(opts, :owner_did, actor_did)
    space = Keyword.get(opts, :space, @default_space)
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)
    size_bytes = byte_size(bytes)

    with :ok <- PzdbAuthorization.authorize(actor, uri, :write),
         :none <- existing_file(actor, uri, Cas.hash(bytes)),
         {:ok, content_cas} <- Cas.put(actor, uri, bytes),
         {:ok, ref_count} <- CasMeta.record(actor, tenant_uuid, owner_did, content_cas, size_bytes, space) do
      count_new_storage(owner_did, ref_count, size_bytes)
      # No index row yet (syncFileRecord writes it), so nothing to catalogue.
      {:ok, %{content_cas: content_cas, size_bytes: size_bytes, ref_count: ref_count, commons: "skipped"}}
    else
      # Already in this space: nothing new stored or counted.
      {:duplicate, row} ->
        {:ok, %{content_cas: row["content_cas"], size_bytes: row["size_bytes"] || size_bytes, ref_count: nil, commons: "duplicate"}}

      err ->
        err
    end
  end

  @doc """
  Record-only sync — writes just the index document for a `content_cas`
  whose bytes were already uploaded via upload_blob/4. Does NOT bump the
  ledger again (the blob upload already counted it). The file is counted
  in the index table (cas_catalogue) once.
  """
  @spec sync_record(PzdbConnector.actor(), String.t(), String.t(), file_metadata(), keyword()) ::
          {:ok, %{file_id: String.t(), commons: String.t()}} | {:error, term()}
  def sync_record(%{did: actor_did} = actor, tenant_uuid, content_cas, metadata, opts \\ []) do
    owner_did = Keyword.get(opts, :owner_did, actor_did)
    space = Keyword.get(opts, :space, @default_space)
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)
    file_id = Keyword.get(opts, :file_id) || generate_file_id()
    mime_type = metadata[:content_type] || "application/octet-stream"

    row = %{
      id: file_id,
      did: owner_did,
      gid: tenant_uuid,
      name: metadata.filename,
      mime_type: mime_type,
      size_bytes: metadata[:size_bytes] || 0,
      content_cas: content_cas,
      created_at: System.os_time(:microsecond)
    }

    # A client re-syncing a record it already sent must not be counted twice.
    already_indexed = Keyword.get(opts, :file_id) != nil and indexed?(actor, uri, file_id)

    # A new record for content that is already listed in this space is a
    # duplicate: return the existing file instead of a second row.
    duplicate =
      if Keyword.get(opts, :file_id) == nil,
        do: existing_file(actor, uri, content_cas),
        else: :none

    case duplicate do
      {:duplicate, existing} ->
        {:ok, %{file_id: existing["id"], commons: "duplicate"}}

      _ ->
        with :ok <- PzdbConnector.write(actor, PzdbUri.to_string(uri), [row]) do
          commons = if already_indexed, do: "skipped", else: Catalogue.file_added(owner_did, space, mime_type)
          {:ok, %{file_id: file_id, commons: commons}}
        end
    end
  end

  @doc """
  Keeps one row per content hash (the newest). Rows written before the
  duplicate check existed are hidden from lists this way; nothing is
  deleted.
  """
  @spec unique_by_content([map()]) :: [map()]
  def unique_by_content(rows) when is_list(rows) do
    rows
    |> Enum.sort_by(&(&1["created_at"] || 0), :desc)
    |> Enum.uniq_by(fn r -> {r["owner_did"] || r["did"], r["content_cas"] || r["id"]} end)
  end

  @doc "One file row by id from `owner_did`'s `space` (decoded map), or {:error, :not_found}."
  @spec get_file(PzdbConnector.actor(), String.t(), String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def get_file(actor, tenant_uuid, owner_did, file_id, space) do
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)

    with {:ok, raw} <- PzdbConnector.read_by_id(actor, PzdbUri.to_string(uri), file_id),
         [row | _] <- decode_rows(raw) do
      {:ok, row}
    else
      [] -> {:error, :not_found}
      {:error, _} -> {:error, :not_found}
    end
  end

  @doc """
  Puts an existing file of the owner into another of the owner's spaces
  WITHOUT uploading the bytes again (used by "share to Commons"): a new
  file row in `to_space`, the CAS ledger counts one more reference, the
  index table counts the file. If that content is already in `to_space`,
  the existing file is returned (duplicate: true).
  """
  @spec copy_to_space(PzdbConnector.actor(), String.t(), map(), String.t()) :: {:ok, map()} | {:error, term()}
  def copy_to_space(%{did: owner_did} = actor, tenant_uuid, %{"content_cas" => cas} = file, to_space) do
    uri = build_pzdb_uri(tenant_uuid, owner_did, to_space)
    mime_type = file["mime_type"] || "application/octet-stream"

    with :ok <- PzdbAuthorization.authorize(actor, uri, :write),
         :none <- existing_file(actor, uri, cas) do
      row = %{
        id: generate_file_id(),
        did: owner_did,
        gid: tenant_uuid,
        name: file["name"],
        mime_type: mime_type,
        size_bytes: file["size_bytes"] || 0,
        content_cas: cas,
        created_at: System.os_time(:microsecond)
      }

      with :ok <- PzdbConnector.write(actor, PzdbUri.to_string(uri), [row]) do
        _ = record_cas_meta(actor, tenant_uuid, owner_did, cas, row.size_bytes, to_space)
        commons = Catalogue.file_added(owner_did, to_space, mime_type)
        {:ok, Map.merge(stringify(row), %{"space" => to_space, "commons" => commons, "duplicate" => false})}
      end
    else
      {:duplicate, existing} -> {:ok, Map.merge(existing, %{"space" => to_space, "commons" => "duplicate", "duplicate" => true})}
      err -> err
    end
  end

  @doc "Lists file metadata documents for `owner_did`'s `space` (defaults: actor's own, \"private\")."
  @spec list_recent(PzdbConnector.actor(), String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def list_recent(%{did: actor_did} = actor, tenant_uuid, opts \\ []) do
    owner_did = Keyword.get(opts, :owner_did, actor_did)
    space = Keyword.get(opts, :space, @default_space)
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)
    PzdbConnector.read_many(actor, PzdbUri.to_string(uri))
  end

  @doc "Downloads content bytes for a known content_cas (Cas.get/3 authorizes against the space)."
  @spec download(PzdbConnector.actor(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, binary()} | {:error, term()}
  def download(actor, tenant_uuid, owner_did, content_cas, opts \\ []) do
    space = Keyword.get(opts, :space, @default_space)
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)

    with :ok <- ensure_listed_for_others(actor, uri, content_cas) do
      Cas.get(actor, uri, content_cas)
    end
  end

  @doc "Presigned, short-lived S3 GET URL for a known content_cas (authorized against the space)."
  @spec download_url(PzdbConnector.actor(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def download_url(actor, tenant_uuid, owner_did, content_cas, opts \\ []) do
    space = Keyword.get(opts, :space, @default_space)
    expires_in = Keyword.get(opts, :expires_in, 300)
    uri = build_pzdb_uri(tenant_uuid, owner_did, space)

    with :ok <- ensure_listed_for_others(actor, uri, content_cas) do
      Cas.presigned_get_url(actor, uri, content_cas, expires_in: expires_in)
    end
  end

  @doc """
  The Commons feed: public files of every user, newest first.

  The index table (cas_catalogue) says which users have public files
  (public_count > 0); only those users' files/public/index.lance are
  read, in parallel. Each row gets "owner_did" and "owner_name".
  Opts: :limit (default 50, max 200), :before (created_at in µs, for
  the next page), :owners (how many users to look at, default 100).
  """
  @spec commons_feed(PzdbConnector.actor(), String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def commons_feed(actor, tenant_uuid, opts \\ []) do
    limit = opts |> Keyword.get(:limit, 50) |> max(1) |> min(200)
    before = Keyword.get(opts, :before)

    with {:ok, owners} <- Catalogue.public_owners(Keyword.get(opts, :owners, 100)) do
      rows =
        owners
        |> Task.async_stream(
          fn %{did: did, name: name} ->
            uri = build_pzdb_uri(tenant_uuid, did, "public")

            case PzdbConnector.read_many(actor, PzdbUri.to_string(uri)) do
              {:ok, raw} -> raw |> decode_rows() |> Enum.map(&Map.merge(&1, %{"owner_did" => did, "owner_name" => name}))
              {:error, reason} ->
                Logger.warning("[Files] commons feed skipped #{did}: #{inspect(reason)}")
                []
            end
          end,
          max_concurrency: 8,
          timeout: 15_000,
          on_timeout: :kill_task
        )
        |> Enum.flat_map(fn
          {:ok, list} -> list
          _ -> []
        end)
        |> unique_by_content()
        |> Enum.filter(fn r -> is_nil(before) or (r["created_at"] || 0) < before end)
        |> Enum.sort_by(&(&1["created_at"] || 0), :desc)
        |> Enum.take(limit)

      {:ok, rows}
    end
  end

  # ── private ───────────────────────────────────────────────────────────

  defp build_pzdb_uri(tenant_uuid, did, space) do
    %PzdbUri{transport: :s3, tenant_id: tenant_uuid, did: did, namespace: @namespace, space: space, table: @table}
  end

  defp generate_file_id, do: :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

  # Best-effort — a ledger hiccup never fails an upload whose bytes are
  # already in S3. Returns the ref_count (1 if the ledger write failed).
  defp record_cas_meta(actor, tenant_uuid, owner_did, content_cas, size_bytes, space) do
    case CasMeta.record(actor, tenant_uuid, owner_did, content_cas, size_bytes, space) do
      {:ok, ref_count} ->
        ref_count

      {:error, reason} ->
        Logger.error("[Files] CAS ledger write failed did=#{owner_did} hash=#{content_cas} reason=#{inspect(reason)}")
        1
    end
  end

  # The S3 key of a blob ignores the space, so "space: public" alone must
  # not let anyone fetch a PRIVATE file of the owner by its hash. When
  # the reader is not the owner, the hash must be listed in the owner's
  # index of that space (files/public/index.lance). The owner is never
  # checked here, so the owner's own downloads and chat attachments
  # (which act as the owner) work as before.
  defp ensure_listed_for_others(%{did: actor_did}, %PzdbUri{did: owner_did}, _hash) when actor_did == owner_did, do: :ok

  defp ensure_listed_for_others(actor, %PzdbUri{} = uri, hash) do
    case PzdbConnector.read_many(actor, PzdbUri.to_string(uri)) do
      {:ok, raw} ->
        if Enum.any?(decode_rows(raw), &(&1["content_cas"] == hash)), do: :ok, else: {:error, :not_found}

      {:error, _} = err ->
        err
    end
  end

  defp decode_rows(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, list} when is_list(list) -> list
      {:ok, row} when is_map(row) -> [row]
      _ -> []
    end
  end

  defp decode_rows(_), do: []

  # {:duplicate, row} when a row with this content hash is already listed
  # in the space, :none otherwise (also :none when the list cannot be read,
  # so a read hiccup never blocks an upload).
  defp existing_file(actor, %PzdbUri{} = uri, hash) do
    case PzdbConnector.read_many(actor, PzdbUri.to_string(uri)) do
      {:ok, raw} ->
        case raw |> decode_rows() |> Enum.filter(&(&1["content_cas"] == hash)) |> Enum.sort_by(&(&1["created_at"] || 0), :desc) do
          [row | _] -> {:duplicate, row}
          [] -> :none
        end

      _ ->
        :none
    end
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp duplicate_result(row) do
    %{file_id: row["id"], content_cas: row["content_cas"], ref_count: nil, commons: "duplicate", duplicate: true}
  end

  defp indexed?(actor, uri, file_id) do
    match?({:ok, _}, PzdbConnector.read_by_id(actor, PzdbUri.to_string(uri), file_id))
  end

  # Storage used (przma_authz.storage_usage): count only NEW content
  # (ref_count 1), since a duplicate upload is stored once (CAS).
  defp count_new_storage(owner_did, 1, size_bytes), do: Przma.Authz.add_storage(owner_did, size_bytes)
  defp count_new_storage(_owner_did, _ref_count, _size_bytes), do: :ok
end
