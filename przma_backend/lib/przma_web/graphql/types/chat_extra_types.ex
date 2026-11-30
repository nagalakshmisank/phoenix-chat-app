defmodule PRZMAWeb.Graphql.Types.ChatExtraTypes do
  @moduledoc "Reactions, pin / unpin chats and messages, privacy, plan limits."
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.ChatExtraResolver

  @desc "Who may see my last seen / online, and whether I send read receipts."
  object :chat_privacy do
    @desc "contacts | nobody"
    field :last_seen, :string
    @desc "contacts | nobody"
    field :online, :string
    field :read_receipts, :boolean
  end

  @desc "My plan's chat limits."
  object :chat_limits do
    field :plan, :string
    field :group_members, :integer
    field :group_audience, :integer
    field :image_mb, :integer
    field :audio_mb, :integer
    field :video_mb, :integer
    field :document_mb, :integer
  end

  object :reaction_result do
    field :id, :string
    field :thread_key, :string
    field :emoji, :string
  end

  object :chat_extra_queries do
    field :my_chat_privacy, :chat_privacy do
      resolve &ChatExtraResolver.my_privacy/2
    end

    field :chat_limits, :chat_limits do
      resolve &ChatExtraResolver.limits/2
    end
  end

  object :chat_extra_mutations do
    @desc "Emoji reaction on a message (direct or circle). One per person; a new emoji replaces the old."
    field :react_to_message, :reaction_result do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      arg :emoji, non_null(:string)
      resolve &ChatExtraResolver.react/2
    end

    field :remove_reaction, :reaction_result do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      resolve &ChatExtraResolver.remove_reaction/2
    end

    @desc "Keep this chat at the top of my chat list (max 3)."
    field :pin_chat, :thread do
      arg :thread_key, non_null(:string)
      resolve &ChatExtraResolver.pin_chat/2
    end

    field :unpin_chat, :thread do
      arg :thread_key, non_null(:string)
      resolve &ChatExtraResolver.unpin_chat/2
    end

    @desc "Pin a message in a direct chat, for both people (max 3). Circles: pinMessage."
    field :pin_chat_message, :thread do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      resolve &ChatExtraResolver.pin_message/2
    end

    field :unpin_chat_message, :thread do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      resolve &ChatExtraResolver.unpin_message/2
    end

    @desc "Privacy: last seen / online (contacts | nobody), read receipts on / off."
    field :set_chat_privacy, :chat_privacy do
      arg :last_seen, :string
      arg :online, :string
      arg :read_receipts, :boolean
      resolve &ChatExtraResolver.set_privacy/2
    end
  end
end
