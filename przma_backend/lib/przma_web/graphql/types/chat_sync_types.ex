defmodule PRZMAWeb.Graphql.Types.ChatSyncTypes do
  @moduledoc """
  Devices, per-device delivery (pending / ack) and the "keep history"
  switch of the chat service.
  """
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.ChatSyncResolver

  @desc "One of my devices (phone, desktop app, ...)."
  object :chat_device do
    field :device_id, :string
    @desc "android | ios | desktop | web | other"
    field :platform, :string
    field :name, :string
    @desc "Last message id this device confirmed"
    field :last_ack_msg_id, :string
    field :last_seen_at, :string
    field :created_at, :string
  end

  object :chat_history_setting do
    field :thread_key, :string
    field :keep_history, :boolean
  end

  object :chat_sync_queries do
    @desc "My registered devices."
    field :my_devices, list_of(:chat_device) do
      resolve &ChatSyncResolver.my_devices/2
    end

    @desc """
    Messages still waiting for this device, oldest first (call after
    connecting, then ackMessages). deviceId "default" = clients that did
    not register a device.
    """
    field :pending_messages, list_of(:activity) do
      arg :device_id, non_null(:string)
      arg :limit, :integer
      resolve &ChatSyncResolver.pending_messages/2
    end
  end

  object :chat_sync_mutations do
    @desc "Registers (or updates) a device. Messages then wait for it until it acks."
    field :register_device, :chat_device do
      arg :device_id, non_null(:string)
      arg :platform, non_null(:string)
      arg :name, :string
      @desc "FCM / APNs token for notifications when the app is closed (stored for later use)"
      arg :push_token, :string
      resolve &ChatSyncResolver.register_device/2
    end

    @desc "Removes a device: it gets no more messages."
    field :remove_device, :boolean do
      arg :device_id, non_null(:string)
      resolve &ChatSyncResolver.remove_device/2
    end

    @desc "This device has received every message up to upToId. Returns how many were confirmed."
    field :ack_messages, :integer do
      arg :device_id, non_null(:string)
      arg :up_to_id, non_null(:string)
      resolve &ChatSyncResolver.ack_messages/2
    end

    @desc """
    Keep (true) or do not keep (false) this chat's messages in my vault.
    false: new messages are only delivered to my devices and then removed
    from the server. Messages already saved stay until I delete them.
    """
    field :set_chat_history, :chat_history_setting do
      arg :thread_key, non_null(:string)
      arg :keep, non_null(:boolean)
      resolve &ChatSyncResolver.set_chat_history/2
    end
  end
end
