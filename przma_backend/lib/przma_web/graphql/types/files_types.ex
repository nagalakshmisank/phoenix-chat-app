defmodule PRZMAWeb.Graphql.Types.FilesTypes do
  use Absinthe.Schema.Notation

  object :file_metadata do
    field :id, :string
    field :name, :string
    field :mime_type, :string
    field :size_bytes, :integer
    field :content_cas, :string
    field :space, :string
    field :created_at, :integer
    @desc "DID of the user whose vault holds this file"
    field :owner_did, :string
  end

  @desc "One file in the Commons feed (public files of all users). Download with blobDownloadUrl(ownerDid, hash: contentCas, space: \"public\")."
  object :commons_file do
    field :id, :string
    field :name, :string
    field :mime_type, :string
    field :size_bytes, :integer
    field :content_cas, :string
    field :created_at, :integer
    field :owner_did, :string
    field :owner_name, :string
  end

  @desc "commons: Postgres copy of the CAS metadata — \"replicated\" (public), \"skipped\" (private/personal) or \"failed: …\"."
  object :file_upload_result do
    field :file_id, :string
    field :content_cas, :string
    field :ref_count, :integer
    field :space, :string
    @desc "catalogued | skipped | duplicate (same content already in this space: the existing file is returned)"
    field :commons, :string
    @desc "true = this content was already in the space; fileId is the existing file and nothing new was stored"
    field :duplicate, :boolean
  end

  @desc "Content-only upload result — old REST POST /sync/blob equivalent. No file_id yet: no index row was written, just bytes + the CAS ledger bump."
  object :blob_upload_result do
    field :content_cas, :string
    field :size_bytes, :integer
    field :ref_count, :integer
    field :commons, :string
  end

  @desc "Old REST POST /sync/record equivalent — writes only the index row for a content_cas hash uploaded separately via uploadBlob."
  input_object :file_record_input do
    field :content_cas, non_null(:string)
    field :filename, non_null(:string)
    field :content_type, :string
    field :size_bytes, :integer
    field :space, :string
    field :owner_did, :string
    field :file_id, :string
  end

  object :file_sync_result do
    field :file_id, :string
    field :status, :string
    field :commons, :string
  end

  @desc "One row of the CAS dedup ledger — old REST GET /sync/cas-meta equivalent. s3_uri is deliberately NOT exposed here (internal/analytics only, see CasMeta moduledoc)."
  object :cas_meta_row do
    field :id, :string
    field :hash, :string
    field :cas_uri, :string
    field :uri, :string
    field :uri_type, :string
    @desc "Space of the most recent upload of this blob"
    field :space, :string
    @desc "Every space that has referenced this blob"
    field :spaces, list_of(:string)
    field :did, :string
    field :ref_count, :integer
    field :size_bytes, :integer
    field :created_at, :integer
    field :updated_at, :integer
  end

  @desc "Old REST GET /sync/blob/:hash equivalent, GraphQL-shaped: a short-lived presigned S3 URL instead of inline bytes (see Cas.presigned_get_url/4)."
  object :blob_download_result do
    field :url, :string
    field :expires_in, :integer
  end
end 