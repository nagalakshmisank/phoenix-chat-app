defmodule Przma.Chat.Sync do
  @moduledoc """
  Per-device delivery, in przma_chat.pending_deliveries.

    box "inbox"   a message I received, waiting for each of my devices
    box "outbox"  a message I sent from one device, waiting for my OTHER
                  devices (so the phone also shows what I typed on desktop)

    deliver   Przma.Chat.Delivery adds one row per recipient device.
    sync      a device that was offline asks "what is waiting for me?"
              (pendingMessages) and gets the messages, oldest first.
    ack       the device says "I have everything up to message X"
              (ackMessages); its rows up to X are deleted.

  A message of a chat with history OFF lives only in the write queue
  (never in Lance) and is deleted here once no device is waiting for it.
  """

  require Logger

  alias Przma.Authz.Db
  alias Przma.Chat.{Devices, Messages}
  alias Przma.Social.Store

  @default_limit 100

  @doc "Queues one received message for every active device of `did`."
  def add(did, record_id, thread_key, msg_id),
    do: insert(did, Devices.active_ids(did), "inbox", record_id, thread_key, msg_id)

  @doc """
  Queues a message I SENT for my other registered devices (not the one
  that sent it), so all my devices show the same chat.
  """
  def add_own(did, record_id, thread_key, msg_id, origin_device) do
    devices = Devices.registered_ids(did) -- [origin_device]
    insert(did, devices, "outbox", record_id, thread_key, msg_id)
  end

  defp insert(did, device_ids, box, record_id, thread_key, msg_id) do
    Enum.each(device_ids, fn device_id ->
      case Db.exec(
             """
             INSERT INTO przma_chat.pending_deliveries (did, device_id, box, record_id, thread_key, msg_id)
             VALUES ($1, $2, $3, $4, $5, $6) ON CONFLICT DO NOTHING
             """,
             [did, device_id, box, record_id, thread_key, msg_id]
           ) do
        :ok -> :ok
        {:error, reason} -> Logger.warning("[ChatSync] pending row not saved did=#{did}: #{inspect(reason)}")
      end
    end)
  end

  @doc "Messages waiting for one device, oldest first."
  def pending(did, device_id, limit \\ @default_limit) do
    limit = limit |> Kernel.||(@default_limit) |> min(500) |> max(1)

    with true <- Devices.valid_id?(device_id) || {:error, :invalid_device_id},
         {:ok, rows} <-
           Db.all(
             """
             SELECT box, record_id, thread_key, msg_id FROM przma_chat.pending_deliveries
              WHERE did = $1 AND device_id = $2 ORDER BY msg_id LIMIT $3
             """,
             [did, device_id, limit]
           ) do
      items =
        Enum.flat_map(rows, fn row ->
          case Store.get(did, "chat", row.box, row.record_id) do
            {:ok, %{"status" => "deleted"}} -> []
            {:ok, doc} -> [Messages.view(doc, if(row.box == "outbox", do: "out", else: "in"), nil)]
            _ -> []
          end
        end)

      {:ok, items}
    end
  end

  @doc "The device has everything up to `up_to_id`: drop its waiting rows."
  def ack(did, device_id, up_to_id) do
    with true <- Devices.valid_id?(device_id) || {:error, :invalid_device_id},
         true <- (is_binary(up_to_id) and up_to_id != "") || {:error, :invalid_up_to_id},
         {:ok, rows} <-
           Db.all(
             """
             DELETE FROM przma_chat.pending_deliveries
              WHERE did = $1 AND device_id = $2 AND msg_id <= $3
             RETURNING record_id
             """,
             [did, device_id, up_to_id]
           ) do
      Devices.touch(did, device_id, up_to_id)
      drop_unsaved(did)
      {:ok, length(rows)}
    end
  end

  @doc "Hourly clean-up (Przma.Chat.Flusher)."
  def cleanup do
    pending_days = env_int("CHAT_PENDING_DAYS", 30)
    outbox_hours = env_int("CHAT_UNSAVED_OUTBOX_HOURS", 24)

    [
      {"old deliveries",
       "DELETE FROM przma_chat.pending_deliveries WHERE created_at < now() - make_interval(days => $1)",
       [pending_days]},
      {"unsaved received messages",
       """
       DELETE FROM przma_chat.write_queue q
        WHERE NOT q.persist AND q.tbl = 'inbox'
          AND NOT EXISTS (SELECT 1 FROM przma_chat.pending_deliveries p
                           WHERE p.did = q.owner_did AND p.record_id = q.record_id)
       """, []},
      {"unsaved sent messages",
       "DELETE FROM przma_chat.write_queue WHERE NOT persist AND tbl = 'outbox' AND created_at < now() - make_interval(hours => $1)",
       [outbox_hours]},
      {"old client ids", "DELETE FROM przma_chat.client_ids WHERE created_at < now() - interval '7 days'", []}
    ]
    |> Enum.each(fn {label, sql, params} ->
      case Db.exec(sql, params) do
        :ok -> :ok
        {:error, reason} -> Logger.warning("[ChatSync] cleanup #{label} failed: #{inspect(reason)}")
      end
    end)

    case Db.one("SELECT count(*) AS n FROM przma_chat.write_queue WHERE persist AND attempts >= 5", []) do
      {:ok, %{n: n}} when n > 0 -> Logger.error("[ChatSync] #{n} queued chat writes keep failing (see last_error)")
      _ -> :ok
    end
  end

  # A history-OFF message nobody is waiting for any more is gone from the server.
  defp drop_unsaved(did) do
    Db.exec(
      """
      DELETE FROM przma_chat.write_queue q
       WHERE q.owner_did = $1 AND NOT q.persist AND q.tbl = 'inbox'
         AND NOT EXISTS (SELECT 1 FROM przma_chat.pending_deliveries p
                          WHERE p.did = q.owner_did AND p.record_id = q.record_id)
      """,
      [did]
    )
  end

  defp env_int(name, default) do
    case Integer.parse(System.get_env(name, "")) do
      {n, ""} when n > 0 -> n
      _ -> default
    end
  end
end
