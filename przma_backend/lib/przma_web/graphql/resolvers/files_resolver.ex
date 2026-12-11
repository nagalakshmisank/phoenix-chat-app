defmodule PRZMAWeb.Graphql.Resolvers.FilesResolver do
  @moduledoc """
  Upload/list/sync operations for the files service, plus the CAS
  ledger and blob-download queries.

  DOWNLOAD: exposed as `blob_download_url` (a query, not a
  mutation) that returns a short-lived presigned S3 URL rather than
  inline bytes. GraphQL responses are JSON, and returning raw file
  bytes would mean base64-encoding them inline, which is a poor fit
  for anything beyond small files — the client fetches straight from
  S3 with the returned URL instead. See Cas.presigned_get_url/4.

  STORAGE: file metadata and the CAS ledger are Lance rows
  (files/{space}/index.lance, files/cas/cas_meta.lance) reached
  through PzdbConnector -> BackendRouter -> LanceDocAdapter. Bytes are
  in S3 ({did}/files/cas/…). Each indexed file is also counted in the
  Postgres index table (cas_catalogue); the upload results report that
  as `commons`.
  """

  alias Przma.Vault.{CasMeta, Files}

  def upload(%{file: %Plug.Upload{} = upload} = args, %{context: context}) do
    actor = actor(context)
    space = Map.get(args, :space, "private")
    owner_did = Map.get(args, :owner_did)

    with {:ok, bytes} <- File.read(upload.path),
         metadata = %{filename: upload.filename, content_type: upload.content_type, size_bytes: byte_size(bytes)},
         opts = [space: space] ++ if(owner_did, do: [owner_did: owner_did], else: []),
         {:ok, result} <- Files.upload(actor, context.tenant_uuid, bytes, metadata, opts) do
      {:ok, Map.put(result, :space, space)}
    else
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  def list(args, %{context: context}) do
    actor = actor(context)
    space = Map.get(args, :space, "private")
    owner_did = Map.get(args, :owner_did)
    opts = [space: space] ++ if(owner_did, do: [owner_did: owner_did], else: [])

    case Files.list_recent(actor, context.tenant_uuid, opts) do
      {:ok, raw} -> {:ok, decode_files(raw)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  @doc "Content-only upload — old REST POST /sync/blob equivalent."
  def upload_blob(%{file: %Plug.Upload{} = upload} = args, %{context: context}) do
    actor = actor(context)
    space = Map.get(args, :space, "private")
    owner_did = Map.get(args, :owner_did)
    opts =
      [space: space, content_type: upload.content_type] ++
        if(owner_did, do: [owner_did: owner_did], else: [])

    with {:ok, bytes} <- File.read(upload.path),
         {:ok, result} <- Files.upload_blob(actor, context.tenant_uuid, bytes, opts) do
      {:ok, result}
    else
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  @doc "Record-only sync for a blob uploaded separately — old REST POST /sync/record equivalent."
  def sync_record(%{input: input}, %{context: context}) do
    actor = actor(context)
    space = Map.get(input, :space, "private")
    owner_did = Map.get(input, :owner_did)

    metadata = %{
      filename: input.filename,
      content_type: Map.get(input, :content_type),
      size_bytes: Map.get(input, :size_bytes)
    }

    opts =
      [space: space]
      |> Keyword.merge(if owner_did, do: [owner_did: owner_did], else: [])
      |> Keyword.merge(if input[:file_id], do: [file_id: input.file_id], else: [])

    case Files.sync_record(actor, context.tenant_uuid, input.content_cas, metadata, opts) do
      {:ok, %{file_id: file_id, commons: commons}} -> {:ok, %{file_id: file_id, status: "synced", commons: commons}}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  @doc "CAS dedup ledger listing — old REST GET /sync/cas-meta equivalent."
  def list_cas_meta(args, %{context: context}) do
    actor = actor(context)
    owner_did = Map.get(args, :owner_did, context.did)

    case CasMeta.list(actor, context.tenant_uuid, owner_did) do
      {:ok, rows} -> {:ok, Enum.map(rows, &normalize_cas_meta_row/1)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  @doc "Presigned blob download URL — old REST GET /sync/blob/:hash equivalent."
  def blob_download_url(args, %{context: context}) do
    actor = actor(context)
    space = Map.get(args, :space, "private")
    owner_did = Map.get(args, :owner_did, context.did)
    expires_in = Map.get(args, :expires_in, 300)

    case Files.download_url(actor, context.tenant_uuid, owner_did, args.hash, space: space, expires_in: expires_in) do
      {:ok, url} -> {:ok, %{url: url, expires_in: expires_in}}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  @doc "Commons feed — public files of every user, newest first."
  def commons_files(args, %{context: context}) do
    opts = [limit: Map.get(args, :limit, 50)] ++ if(args[:before], do: [before: args.before], else: [])

    case Files.commons_feed(actor(context), context.tenant_uuid, opts) do
      {:ok, rows} ->
        {:ok,
         Enum.map(rows, fn row ->
           row |> normalize_file() |> Map.merge(%{owner_did: row["owner_did"], owner_name: row["owner_name"]})
         end)}

      {:error, reason} ->
        {:error, inspect(reason)}
    end
  end

  @doc "Postgres index table check (cas_catalogue: one row per user)."
  def commons_cas_status(_args, %{context: %{did: did}}) when is_binary(did) do
    case Przma.CommonsCas.Catalogue.health() do
      {:ok, count} -> {:ok, "ok: #{count} rows in cas_catalogue"}
      {:error, reason} -> {:ok, "error: " <> reason}
    end
  end

  def commons_cas_status(_args, _resolution), do: {:error, "unauthorized"}

  @doc "The caller's own row of the index table (counts and pointers)."
  def my_catalogue(_args, %{context: %{did: did}}) when is_binary(did), do: Przma.CommonsCas.Catalogue.get(did)
  def my_catalogue(_args, _resolution), do: {:error, "unauthorized"}

  def my_storage(_args, %{context: %{did: did}}) when is_binary(did) do
    case Przma.Storage.Summary.for_did(did) do
      {:ok, summary} -> {:ok, summary}
      {:error, reason} when is_atom(reason) -> {:error, Atom.to_string(reason)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  def my_storage(_args, _resolution), do: {:error, "unauthorized"}

  defp actor(context), do: %{did: context.did, origin_instance_id: nil, portable_grant: nil, roles: context.roles}

  defp normalize_cas_meta_row(row) do
    %{
      id: row["id"],
      hash: row["hash"],
      cas_uri: row["cas_uri"],
      uri: row["uri"],
      uri_type: row["uri_type"],
      space: row["last_space"] || row["space"],
      spaces: row["referenced_spaces"] || [],
      did: row["did"],
      ref_count: row["ref_count"],
      size_bytes: row["size_bytes"],
      created_at: row["created_at"],
      updated_at: row["updated_at"]
    }
  end

  defp decode_files(raw) do
    case Jason.decode(raw) do
      {:ok, decoded} when is_list(decoded) -> decoded |> Files.unique_by_content() |> Enum.map(&normalize_file/1)
      {:ok, decoded} when is_map(decoded) -> [normalize_file(decoded)]
      _ -> []
    end
  end

  defp normalize_file(row) do
    %{
      id: row["id"],
      name: row["name"],
      mime_type: row["mime_type"],
      size_bytes: row["size_bytes"],
      content_cas: row["content_cas"],
      space: row["space"],
      created_at: row["created_at"],
      owner_did: row["did"]
    }
  end
end
