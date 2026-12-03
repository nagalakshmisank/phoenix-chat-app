defmodule PRZMAWeb.Graphql.Types.FileSharingTypes do
  @moduledoc """
  Sharing a file from my vault (Przma.Vault.FileSharing):
  to the Commons, to a circle, or by share link (PRZMA users only).
  """
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.FileSharingResolver

  @desc "A file share link. token / url are returned ONCE, when the link is created."
  object :file_share_link do
    field :id, :integer
    field :token, :string
    field :url, :string
    @desc "first 8 characters of the token, to recognise a link in my list"
    field :token_prefix, :string
    field :file_id, :string
    field :file_name, :string
    field :file_space, :string
    @desc "przma_users | circle | user"
    field :audience, :string
    @desc "circle id (audience circle) or user DID (audience user)"
    field :audience_ref, :string
    field :expires_at, :string
    field :max_downloads, :integer
    field :downloads, :integer
    @desc "active | expired | used_up | revoked"
    field :status, :string
    field :created_at, :string
  end

  @desc "What a share link opens, before downloading."
  object :shared_file do
    field :file_name, :string
    field :mime_type, :string
    field :size_bytes, :integer
    field :owner_did, :string
    field :owner_name, :string
    field :expires_at, :string
    @desc "null = unlimited"
    field :downloads_left, :integer
  end

  @desc "Result of sharing a file to the Commons."
  object :shared_to_commons do
    @desc "the file's id in my public space"
    field :file_id, :string do
      resolve fn row, _, _ -> {:ok, row["id"]} end
    end

    field :name, :string
    field :content_cas, :string
    field :space, :string
    field :commons, :string
    @desc "true = it was already in the Commons; the existing file is returned"
    field :duplicate, :boolean
  end

  object :file_sharing_queries do
    @desc "My file share links (newest first)."
    field :my_file_share_links, list_of(:file_share_link) do
      resolve &FileSharingResolver.my_links/2
    end

    @desc "What a share link opens (any signed-in user in the link's audience)."
    field :shared_file, :shared_file do
      arg :token, non_null(:string)
      resolve &FileSharingResolver.info/2
    end

    @desc "5-minute download URL for a share link. Each call counts one download."
    field :shared_file_download_url, :blob_download_result do
      arg :token, non_null(:string)
      resolve &FileSharingResolver.download_url/2
    end
  end

  object :file_sharing_mutations do
    @desc "Put one of my private files into the Commons (my public space). No re-upload."
    field :share_file_to_commons, :shared_to_commons do
      arg :file_id, non_null(:string)
      resolve &FileSharingResolver.to_commons/2
    end

    @desc "Post one of my files into a circle (as a circle message with the file attached)."
    field :share_file_to_circle, :activity do
      arg :file_id, non_null(:string)
      arg :circle_id, non_null(:string)
      arg :caption, :string
      @desc "private (default) | public"
      arg :space, :string
      resolve &FileSharingResolver.to_circle/2
    end

    @desc "Create a share link for one of my files. audience: przma_users (default) | circle (audienceRef = circle id) | user (audienceRef = DID)."
    field :create_file_share_link, :file_share_link do
      arg :file_id, non_null(:string)
      @desc "private (default) | public"
      arg :space, :string
      arg :audience, :string
      arg :audience_ref, :string
      @desc "default 168 (7 days), max 720 (30 days)"
      arg :expires_in_hours, :integer
      @desc "empty = unlimited"
      arg :max_downloads, :integer
      resolve &FileSharingResolver.create_link/2
    end

    @desc "Stop one of my share links from working."
    field :revoke_file_share_link, :file_share_link do
      arg :id, non_null(:integer)
      resolve &FileSharingResolver.revoke_link/2
    end
  end
end
