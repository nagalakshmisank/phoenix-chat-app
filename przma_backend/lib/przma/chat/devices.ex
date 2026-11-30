defmodule Przma.Chat.Devices do
  @moduledoc """
  The user's devices (phone, desktop app, ...), in przma_chat.devices.

  A message is queued for every active device of the recipient and stays
  in przma_chat.pending_deliveries until that device acks it. A user who
  has registered no device yet gets one implicit device, "default", so
  old clients keep working.
  """

  alias Przma.Authz.Db

  @default "default"
  @platforms ~w(android ios desktop web other)

  def default_id, do: @default

  @doc "Adds or updates one of the caller's devices."
  def register(did, device_id, attrs) do
    platform = attrs[:platform] || "other"

    cond do
      not valid_id?(device_id) ->
        {:error, :invalid_device_id}

      platform not in @platforms ->
        {:error, :invalid_platform}

      true ->
        Db.one(
          """
          INSERT INTO przma_chat.devices (did, device_id, platform, name, push_token, last_seen_at)
          VALUES ($1, $2, $3, $4, $5, now())
          ON CONFLICT (did, device_id) DO UPDATE
             SET platform = EXCLUDED.platform,
                 name = COALESCE(EXCLUDED.name, przma_chat.devices.name),
                 push_token = COALESCE(EXCLUDED.push_token, przma_chat.devices.push_token),
                 last_seen_at = now(),
                 revoked_at = NULL
          RETURNING #{columns()}
          """,
          [did, device_id, platform, attrs[:name], attrs[:push_token]]
        )
        |> view_one()
    end
  end

  @doc "The caller's active devices."
  def list(did) do
    with {:ok, rows} <-
           Db.all(
             "SELECT #{columns()} FROM przma_chat.devices WHERE did = $1 AND revoked_at IS NULL ORDER BY created_at",
             [did]
           ) do
      {:ok, Enum.map(rows, &view/1)}
    end
  end

  @doc "Removes a device: it gets no more messages and its waiting deliveries are dropped."
  def remove(did, device_id) do
    with {:ok, [_ | _]} <-
           Db.all(
             "UPDATE przma_chat.devices SET revoked_at = now() WHERE did = $1 AND device_id = $2 AND revoked_at IS NULL RETURNING device_id",
             [did, device_id]
           ),
         :ok <-
           Db.exec("DELETE FROM przma_chat.pending_deliveries WHERE did = $1 AND device_id = $2", [did, device_id]) do
      {:ok, true}
    else
      {:ok, []} -> {:error, :not_found}
      err -> err
    end
  end

  @doc "Device ids a new message must reach (\"default\" when none is registered)."
  def active_ids(did) do
    case Db.all("SELECT device_id FROM przma_chat.devices WHERE did = $1 AND revoked_at IS NULL", [did]) do
      {:ok, [_ | _] = rows} -> Enum.map(rows, & &1.device_id)
      _ -> [@default]
    end
  end

  @doc "Registered (real) device ids, without the implicit \"default\"."
  def registered_ids(did) do
    case Db.all("SELECT device_id FROM przma_chat.devices WHERE did = $1 AND revoked_at IS NULL", [did]) do
      {:ok, rows} -> Enum.map(rows, & &1.device_id)
      _ -> []
    end
  end

  @doc "Devices that can get a push notification: [%{device_id, platform, push_token}]."
  def push_targets(did) do
    case Db.all(
           """
           SELECT device_id, platform, push_token FROM przma_chat.devices
            WHERE did = $1 AND revoked_at IS NULL AND push_token IS NOT NULL AND push_token <> ''
           """,
           [did]
         ) do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  @doc "FCM said the token is no longer valid (app removed / token rotated)."
  def clear_push_token(did, device_id) do
    Db.exec("UPDATE przma_chat.devices SET push_token = NULL WHERE did = $1 AND device_id = $2", [did, device_id])
  end

  @doc "Called on ack: remembers how far the device has read."
  def touch(did, device_id, last_ack_msg_id) do
    Db.exec(
      """
      UPDATE przma_chat.devices
         SET last_seen_at = now(),
             last_ack_msg_id = GREATEST(COALESCE(last_ack_msg_id, ''), $3)
       WHERE did = $1 AND device_id = $2
      """,
      [did, device_id, last_ack_msg_id]
    )
  end

  def valid_id?(id), do: is_binary(id) and Regex.match?(~r/^[A-Za-z0-9._:-]{1,100}$/, id)

  defp columns, do: "device_id, platform, name, last_ack_msg_id, last_seen_at, created_at"

  defp view_one({:ok, row}) when is_map(row), do: {:ok, view(row)}
  defp view_one({:ok, nil}), do: {:error, :not_saved}
  defp view_one(err), do: err

  defp view(row) do
    %{
      device_id: row.device_id,
      platform: row.platform,
      name: row.name,
      last_ack_msg_id: row.last_ack_msg_id,
      last_seen_at: iso(row.last_seen_at),
      created_at: iso(row.created_at)
    }
  end

  defp iso(%DateTime{} = t), do: DateTime.to_iso8601(t)
  defp iso(%NaiveDateTime{} = t), do: NaiveDateTime.to_iso8601(t) <> "Z"
  defp iso(_), do: nil
end
