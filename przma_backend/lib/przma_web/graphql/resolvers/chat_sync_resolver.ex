defmodule PRZMAWeb.Graphql.Resolvers.ChatSyncResolver do
  @moduledoc "Devices, pending / ack, keep-history switch."
  import PRZMAWeb.Graphql.Resolvers.Helpers, only: [run: 2]

  alias Przma.Chat.{Devices, History, Sync}

  def my_devices(_args, res), do: run(res, fn me -> Devices.list(me.did) end)

  def pending_messages(%{device_id: device_id} = args, res),
    do: run(res, fn me -> Sync.pending(me.did, device_id, args[:limit]) end)

  def register_device(%{device_id: device_id} = args, res),
    do: run(res, fn me -> Devices.register(me.did, device_id, Map.take(args, [:platform, :name, :push_token])) end)

  def remove_device(%{device_id: device_id}, res), do: run(res, fn me -> Devices.remove(me.did, device_id) end)

  def ack_messages(%{device_id: device_id, up_to_id: up_to_id}, res),
    do: run(res, fn me -> Sync.ack(me.did, device_id, up_to_id) end)

  def set_chat_history(%{thread_key: key, keep: keep}, res), do: run(res, fn me -> History.set(me.did, key, keep) end)
end
