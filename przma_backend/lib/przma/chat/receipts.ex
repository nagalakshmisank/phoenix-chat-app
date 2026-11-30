defmodule Przma.Chat.Receipts do
  @moduledoc """
  Delivered / read ticks, WhatsApp style.

      1 tick   sent       the server saved the message (reply to "send")
      2 ticks  delivered  a device of the receiver got it ("delivered" event)
      blue     read       the receiver opened the chat ("read" event)

  Ticks are not stored per message. The SENDER's chat-list row for that
  chat keeps two ids:

      peer_delivered_id   every message up to this id reached the receiver
      peer_read_id        every message up to this id was read

  so a message's tick is: id <= peer_read_id -> read, id <=
  peer_delivered_id -> delivered, otherwise sent. One small write per
  receipt, not one per message. Each change is also pushed live to the
  sender's chat channel as a "receipt" event.
  """

  alias Przma.Chat.{Privacy, Sync, Threads}
  alias Przma.Social.{Key, Store}

  @max_senders 50

  @doc """
  The receiver's device `device_id` has every message up to `up_to_id`
  (from the senders in `from_dids`). Acks the device's waiting rows and
  tells each sender.
  """
  def delivered(me, device_id, up_to_id, from_dids) when is_list(from_dids) do
    with {:ok, count} <- Sync.ack(me, device_id, up_to_id) do
      from_dids
      |> Enum.uniq()
      |> Enum.reject(&(&1 == me))
      |> Enum.take(@max_senders)
      |> Enum.each(&advance(&1, me, "peer_delivered_id", "delivered", up_to_id))

      {:ok, count}
    end
  end

  @doc "The receiver opened the direct chat with `peer_did`: mark it read and tell the sender."
  def read(me, peer_did) do
    with {:ok, thread} <- Threads.mark_read(me, Key.dm_thread(peer_did)) do
      case thread["last_read_id"] do
        id when is_binary(id) ->
          advance(peer_did, me, "peer_delivered_id", "delivered", id)
          # read receipts switched off (Przma.Chat.Privacy): no blue ticks
          if Privacy.read_receipts?(me), do: advance(peer_did, me, "peer_read_id", "read", id)

        _ ->
          :ok
      end

      {:ok, thread}
    end
  end

  # Moves the id forward in the sender's chat-list row (never backwards)
  # and pushes a live "receipt" to the sender.
  defp advance(sender, me, field, status, up_to_id) do
    thread_key = Key.dm_thread(me)

    case Threads.get(sender, thread_key) do
      {:ok, thread} ->
        current = thread[field]

        if not is_binary(current) or up_to_id > current do
          Store.put(sender, "chat", "threads", thread_key, %{field => up_to_id})

          PRZMAWeb.ChatChannel.push_to(sender, "receipt", %{
            "thread_key" => thread_key,
            "status" => status,
            "up_to_id" => up_to_id,
            "by_did" => me,
            "at" => System.os_time(:microsecond)
          })
        end

        :ok

      # no such chat on the sender's side: nothing to tell
      _ ->
        :ok
    end
  end
end
