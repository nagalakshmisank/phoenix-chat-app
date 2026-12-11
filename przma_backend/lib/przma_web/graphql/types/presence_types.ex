defmodule PRZMAWeb.Graphql.Types.PresenceTypes do
  @moduledoc "Presence (online / last seen) and typing for direct chats."
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.PresenceResolver

  @desc "Online status of one user. visible = false: you are not allowed to see it."
  object :user_presence do
    field :did, non_null(:string)
    @desc "Name to show for did (display name, else nickname)"
    field :user_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :did) end
    end
    field :online, non_null(:boolean)
    @desc "Number of connected devices"
    field :devices, :integer
    field :visible, :boolean
    @desc "ISO time of the last activity (only when offline)"
    field :last_seen_at, :string
  end

  object :typing_event do
    field :from_did, :string
    @desc "Name to show for from_did (display name, else nickname)"
    field :from_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :from_did) end
    end
    @desc "The chat in MY chat list (the sender's key)"
    field :thread_key, :string
    field :typing, :boolean
    field :at, :string
  end

  object :presence_queries do
    @desc "Online status of up to 50 users. Only users who have you as a contact or have a chat with you are visible."
    field :presence, list_of(:user_presence) do
      arg :dids, non_null(list_of(non_null(:string)))
      resolve &PresenceResolver.presence/2
    end
  end

  object :presence_mutations do
    @desc "Shows (typing: true) or hides 'typing…' to the other user. Nothing is stored."
    field :set_typing, :boolean do
      arg :to_did, non_null(:string)
      arg :typing, non_null(:boolean)
      resolve &PresenceResolver.set_typing/2
    end
  end

  object :presence_subscriptions do
    @desc "Live online / offline changes of one user (only if they allow you to see them)."
    field :presence_changed, :user_presence do
      arg :did, non_null(:string)

      config fn %{did: target}, %{context: context} ->
        case context do
          %{did: me} when is_binary(me) ->
            if Przma.Chat.Presence.can_see?(me, target),
              do: {:ok, topic: "presence:" <> target},
              else: {:error, "not_allowed"}

          _ ->
            {:error, "unauthorized"}
        end
      end

      resolve fn item, _args, _res -> {:ok, item} end
    end

    @desc "Live 'typing…' events sent to me."
    field :typing_received, :typing_event do
      config fn _args, %{context: context} ->
        case context do
          %{did: me} when is_binary(me) -> {:ok, topic: "typing:" <> me}
          _ -> {:error, "unauthorized"}
        end
      end

      resolve fn item, _args, _res -> {:ok, item} end
    end
  end
end
