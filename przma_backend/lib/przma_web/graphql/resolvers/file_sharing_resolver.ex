defmodule PRZMAWeb.Graphql.Resolvers.FileSharingResolver do
  @moduledoc "Share a file: to the Commons, to a circle, or by link. Logic lives in Przma.Vault.FileSharing."

  import PRZMAWeb.Graphql.Resolvers.Helpers

  alias Przma.Vault.FileSharing

  def to_commons(%{file_id: id}, res), do: run(res, fn me -> FileSharing.to_commons(me, id) end)

  def to_circle(%{file_id: id, circle_id: circle} = args, res),
    do: run(res, fn me -> FileSharing.to_circle(me, id, circle, args[:caption], args[:space] || "private") end)

  def create_link(%{file_id: id} = args, res), do: run(res, fn me -> FileSharing.create_link(me, id, args) end)
  def revoke_link(%{id: id}, res), do: run(res, fn me -> FileSharing.revoke_link(me, id) end)
  def my_links(_args, res), do: run(res, fn me -> FileSharing.my_links(me.did) end)
  def info(%{token: token}, res), do: run(res, fn me -> FileSharing.info(me, token) end)
  def download_url(%{token: token}, res), do: run(res, fn me -> FileSharing.download_url(me, token) end)
end
