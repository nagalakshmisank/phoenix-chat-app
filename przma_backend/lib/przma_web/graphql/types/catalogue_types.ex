defmodule PRZMAWeb.Graphql.Types.CatalogueTypes do
  @moduledoc "The index table (przma_commons_cas.cas_catalogue): one row per user."
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.FilesResolver

  @desc "My row of the index table: file counts and pointers to my catalogue in my Lance vault."
  object :file_catalogue do
    field :uuid, :string
    field :did, :string
    field :name, :string
    field :private_count, :integer
    field :public_count, :integer
    field :business_count, :integer
    field :private_url, :string
    field :public_url, :string
    field :business_url, :string
    @desc "JSON text: file types of public / business files and last upload time"
    field :context, :string
    field :family_share_count, :integer
    field :public_share_count, :integer
    field :family_share_url, :string
    field :public_share_url, :string
    field :created_at, :string
    field :updated_at, :string
  end

  @desc "Storage tab: plan, quota, used space and file counts."
  object :storage_summary do
    field :plan, :string
    field :quota_bytes, :float
    field :used_bytes, :float
    field :free_bytes, :float
    @desc "0.0 - 100.0"
    field :used_percent, :float
    field :private_files, :integer
    field :public_files, :integer
    field :business_files, :integer
    @desc "Bigger plans I can buy"
    field :upgrade_plans, list_of(:string)
  end

  object :catalogue_queries do
    @desc "Everything the Storage tab shows, in one call."
    field :my_storage, :storage_summary do
      resolve &FilesResolver.my_storage/2
    end

    @desc "My row of the index table (null before my first file)."
    field :my_catalogue, :file_catalogue do
      resolve &FilesResolver.my_catalogue/2
    end
  end
end
