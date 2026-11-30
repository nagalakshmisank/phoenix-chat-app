defmodule PRZMAWeb.Graphql.Resolvers.PresenceResolver do
  @moduledoc "presence query and setTyping mutation."
  import PRZMAWeb.Graphql.Resolvers.Helpers, only: [run: 2]

  alias Przma.Chat.Presence

  def presence(%{dids: dids}, res), do: run(res, fn me -> Presence.statuses(me.did, dids) end)

  def set_typing(%{to_did: to_did, typing: typing}, res),
    do: run(res, fn me -> Presence.set_typing(me.did, to_did, typing) end)
end
