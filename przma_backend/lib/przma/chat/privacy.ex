defmodule Przma.Chat.Privacy do
  @moduledoc """
  Chat privacy settings, WhatsApp style (przma_chat.privacy).

      last_seen      "contacts" (default) | "nobody"
      online         "contacts" (default) | "nobody"
      read_receipts  true (default) | false

  "contacts" = people who know me: my contacts and people I have a direct
  chat with (Przma.Chat.Presence.can_see?/2). Like WhatsApp, hiding is
  mutual: with last_seen "nobody" I cannot see anyone's last seen, and
  with read_receipts false I send no blue ticks and see none.

  Last seen itself is stored when my last device goes offline
  (przma_chat.last_seen, written by PRZMAWeb.Presence).
  """

  alias Przma.Authz.{Cache, Db}

  @levels ~w(contacts nobody)
  @default %{last_seen: "contacts", online: "contacts", read_receipts: true}

  def get(did) do
    case Cache.get({:chat_privacy, did}) do
      {:ok, settings} ->
        settings

      :miss ->
        settings =
          case Db.one("SELECT last_seen, online, read_receipts FROM przma_chat.privacy WHERE did = $1", [did]) do
            {:ok, %{} = row} -> row
            _ -> @default
          end

        Cache.put({:chat_privacy, did}, settings)
        settings
    end
  end

  def set(did, attrs) do
    current = get(did)

    new = %{
      last_seen: level(attrs[:last_seen], current.last_seen),
      online: level(attrs[:online], current.online),
      read_receipts: if(is_boolean(attrs[:read_receipts]), do: attrs[:read_receipts], else: current.read_receipts)
    }

    with :ok <-
           Db.exec(
             """
             INSERT INTO przma_chat.privacy (did, last_seen, online, read_receipts) VALUES ($1, $2, $3, $4)
             ON CONFLICT (did) DO UPDATE SET last_seen = EXCLUDED.last_seen, online = EXCLUDED.online,
               read_receipts = EXCLUDED.read_receipts, updated_at = now()
             """,
             [did, new.last_seen, new.online, new.read_receipts]
           ) do
      Cache.delete({:chat_privacy, did})
      {:ok, new}
    end
  end

  def read_receipts?(did), do: get(did).read_receipts != false
  def shows_online?(did), do: get(did).online != "nobody"
  def shows_last_seen?(did), do: get(did).last_seen != "nobody"

  @doc "Stores the time `did`'s last device went offline."
  def record_last_seen(did) do
    Db.exec(
      """
      INSERT INTO przma_chat.last_seen (did, at) VALUES ($1, now())
      ON CONFLICT (did) DO UPDATE SET at = now()
      """,
      [did]
    )
  end

  @doc "ISO time of the last time `did` was online (nil when unknown)."
  def last_seen(did) do
    sql = """
    SELECT COALESCE(
      (SELECT at FROM przma_chat.last_seen WHERE did = $1),
      (SELECT max(last_seen_at) FROM przma_authz.sessions WHERE did = $1)
    ) AS at
    """

    case Db.one(sql, [did]) do
      {:ok, %{at: %DateTime{} = t}} -> DateTime.to_iso8601(t)
      {:ok, %{at: %NaiveDateTime{} = t}} -> NaiveDateTime.to_iso8601(t) <> "Z"
      _ -> nil
    end
  end

  defp level(value, _current) when value in @levels, do: value
  defp level(_value, current), do: current
end
