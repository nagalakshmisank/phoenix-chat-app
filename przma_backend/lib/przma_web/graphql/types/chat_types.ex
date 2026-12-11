defmodule PRZMAWeb.Graphql.Types.ChatTypes do
  @moduledoc "Chat service: messages (inbox/outbox items) and the chat list."
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.ChatResolver

  @desc """
  One inbox or outbox item: a direct message, a circle message, a file,
  or a notification. `id` sorts by time (newest = greatest).
  """
  object :activity do
    field :id, :string
    @desc "Conversation it belongs to: the other person's key, c_<circleId>, or sys"
    field :thread_key, :string
    @desc "in = received, out = sent by me"
    field :direction, :string
    @desc "Message, Follow, JoinRequest, JoinApproved, CircleAdded, CircleRemoved, RoleChanged, ..."
    field :activity_type, :string
    @desc "message | circle_message | file | circle | follow"
    field :category, :string
    field :actor_did, :string
    @desc "Name to show for actor_did (display name, else nickname)"
    field :actor_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :actor_did) end
    end
    field :actor_nickname, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.nickname(parent, :actor_did) end
    end
    field :content, :string
    @desc "Ready-to-show sentence (notifications only)"
    field :text, :string
    @desc "Hash of the attached file (from uploadFile / uploadBlob)"
    field :object_cas, :string
    field :object_name, :string
    field :object_mime, :string
    field :circle_id, :string
    @desc "The user a notification is about (new follower, member who joined, ...)"
    field :subject_did, :string
    field :client_id, :string
    @desc "sent | delivered | undelivered | deleted"
    field :status, :string
    field :saved_file_id, :string
    @desc "Microseconds since epoch"
    field :sent_at, :integer
    field :read, :boolean
    @desc "Live pushes only: true when the chat is muted or the category is switched off"
    field :silent, :boolean
    @desc "image | audio | video | document (attachments)"
    field :media_type, :string
    field :object_size_bytes, :integer
    field :duration_ms, :integer
    @desc "true = voice note"
    field :voice, :boolean
    @desc "Emoji reactions, one per person"
    field :reactions, list_of(:reaction)
    @desc "My own message sent from another device: the device that sent it"
    field :origin_device, :string
    @desc "true = forwarded from another chat"
    field :forwarded, :boolean
    @desc "Original sender of a forwarded message"
    field :forwarded_from, :string
    @desc "Contact cards (category contact_card): the shared person"
    field :card_did, :string
    field :card_nickname, :string
    field :card_name, :string
    @desc "Group invite cards (category circle_invite): tap Join -> joinCircle(inviteCode)"
    field :invite_code, :string
    field :invite_circle_id, :string
    field :invite_circle_name, :string
    field :invite_member_count, :integer
    field :invite_url, :string
  end

  @desc "Result of shareCircleInvite."
  object :circle_invite_share_result do
    field :code, :string
    field :url, :string
    @desc "How many people / groups got the card"
    field :sent, :integer
    field :failed, list_of(:share_failure)
  end

  object :share_failure do
    @desc "The DID or group id that did not get it"
    field :target, :string
    field :reason, :string
  end

  object :reaction do
    field :did, :string
    @desc "Name to show for did (display name, else nickname)"
    field :reactor_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :did) end
    end
    field :emoji, :string
    field :at, :integer
  end

  @desc "One row of the chat list."
  object :thread do
    field :thread_key, :string
    @desc "dm | circle | system"
    field :kind, :string
    field :peer_did, :string
    @desc "Name to show for peer_did (display name, else nickname)"
    field :peer_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :peer_did) end
    end
    field :peer_nickname, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.nickname(parent, :peer_did) end
    end
    field :circle_id, :string
    field :title, :string
    field :unread_count, :integer
    field :last_msg_id, :string
    field :last_preview, :string
    field :last_actor_did, :string
    field :last_category, :string
    field :last_at, :integer
    field :last_read_id, :string
    field :muted, :boolean
    field :muted_until, :integer
    @desc "true: this chat's messages are saved in my vault (setChatHistory)"
    field :keep_history, :boolean
    @desc "Ticks: my sent messages up to this id reached the other person (2 ticks)"
    field :peer_delivered_id, :string
    @desc "Ticks: my sent messages up to this id were read (blue ticks)"
    field :peer_read_id, :string
    @desc "Pinned to the top of my chat list"
    field :pinned, :boolean
    field :pinned_at, :integer
    @desc "Messages pinned in this chat (both people see them)"
    field :pinned_msg_ids, list_of(:string)
  end

  object :message_status do
    field :id, :string
    field :thread_key, :string
    field :status, :string
  end

  object :saved_file do
    field :file_id, :string
    field :content_cas, :string
  end

  object :chat_queries do
    @desc "Chat list: every conversation with its last message and unread count, most recent first."
    @desc "My chat list. label = only direct chats with people I labelled so (family, friend, business, ...)."
    field :threads, list_of(:thread) do
      arg :label, :string
      resolve &ChatResolver.threads/2
    end

    @desc "Total unread across all conversations and notifications (the app badge)."
    field :unread_count, :integer do
      resolve &ChatResolver.unread_count/2
    end

    @desc "A direct conversation with one person: sent and received merged, newest first."
    field :conversation, list_of(:activity) do
      arg :with_did, non_null(:string)
      arg :before, :string
      arg :limit, :integer
      resolve &ChatResolver.conversation/2
    end

    @desc "Received items of one conversation, newest first."
    field :inbox, list_of(:activity) do
      arg :thread_key, non_null(:string)
      arg :before, :string
      arg :limit, :integer
      resolve &ChatResolver.inbox/2
    end

    @desc "Sent items of one conversation, newest first."
    field :outbox, list_of(:activity) do
      arg :thread_key, non_null(:string)
      arg :before, :string
      arg :limit, :integer
      resolve &ChatResolver.outbox/2
    end

    field :message, :activity do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      resolve &ChatResolver.message/2
    end

    @desc "Short-lived download URL for the file attached to a message."
    field :message_blob_url, :blob_download_result do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      arg :expires_in, :integer
      resolve &ChatResolver.blob_url/2
    end
  end

  object :chat_mutations do
    @desc "Send a direct message. Give content, or objectCas (+ objectName) to send a file, or both."
    @desc "Share a contact card (a person's PRZMA contact) in a direct chat."
    field :share_contact, :activity do
      arg :to_did, non_null(:string)
      arg :contact_did, non_null(:string)
      resolve &ChatResolver.share_contact/2
    end

    @desc "Share a group's invite link inside the app with one or many people (toDids) and/or groups (groupIds) at once. Owner / admin only."
    field :share_circle_invite, :circle_invite_share_result do
      arg :circle_id, non_null(:string)
      arg :to_dids, list_of(non_null(:string))
      arg :group_ids, list_of(non_null(:string))
      arg :expires_in_hours, :integer
      arg :max_uses, :integer
      resolve &ChatResolver.share_circle_invite/2
    end

    @desc "Forward one of my messages to a person (toDid) or a group (circleId)."
    field :forward_message, :activity do
      arg :thread_key, non_null(:string)
      arg :msg_id, non_null(:string)
      arg :to_did, :string
      arg :circle_id, :string
      resolve &ChatResolver.forward_message/2
    end

    field :send_message, :activity do
      arg :to_did, non_null(:string)
      arg :content, :string
      arg :object_cas, :string
      arg :object_name, :string
      arg :object_mime, :string
      arg :client_id, :string
      @desc "Audio / video length (client)"
      arg :duration_ms, :integer
      @desc "true = voice note"
      arg :voice, :boolean
      resolve &ChatResolver.send_message/2
    end

    @desc "Delete my copy of a direct message; forEveryone (sender only) also hides the recipient's copy."
    field :delete_message, :message_status do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      arg :for_everyone, :boolean
      resolve &ChatResolver.delete_message/2
    end

    @desc "Copy the file attached to a received message into my own files."
    field :save_message_to_vault, :saved_file do
      arg :thread_key, non_null(:string)
      arg :id, non_null(:string)
      resolve &ChatResolver.save_to_vault/2
    end

    @desc "Open a conversation: unread count goes to 0."
    field :mark_thread_read, :thread do
      arg :thread_key, non_null(:string)
      resolve &ChatResolver.mark_thread_read/2
    end

    field :mark_all_read, :boolean do
      resolve &ChatResolver.mark_all_read/2
    end

    @desc "Mute a conversation for `minutes`, or until unmuted when minutes is omitted."
    field :mute_thread, :thread do
      arg :thread_key, non_null(:string)
      arg :minutes, :integer
      resolve &ChatResolver.mute_thread/2
    end

    field :unmute_thread, :thread do
      arg :thread_key, non_null(:string)
      resolve &ChatResolver.unmute_thread/2
    end
  end
end
