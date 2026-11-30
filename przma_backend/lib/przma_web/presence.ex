defmodule PRZMAWeb.Presence do
  @moduledoc """
  Who is online. One entry per user DID on topic "presence:users",
  one meta per open channel of a websocket.

  A user is tracked when their websocket joins the chat channel
  ("chat:<did>", PRZMAWeb.ChatChannel) or subscribes to
  notificationReceived, and untracked automatically when the websocket
  closes or is disconnected (logout, revoked session, expired token). One
  device (Keycloak session) counts once even when both are open.

  When the last device goes offline, the time is saved as "last seen"
  (Przma.Chat.Privacy.record_last_seen/1). Every change is pushed to the
  GraphQL subscription presenceChanged(did:) and to chat channels that
  "watch" the user, unless the user hides it (Przma.Chat.Privacy).
  Presence itself lives in memory only.
  """
  use Phoenix.Presence, otp_app: :przma, pubsub_server: Przma.PubSub

  require Logger

  alias Przma.Chat.Privacy

  @topic "presence:users"

  @doc "Tracks the calling channel process, then returns the notificationReceived topic."
  def track_and_topic(%{did: did} = context) do
    track_user(self(), did, %{sid: context[:sid], device: context[:device]})
    {:ok, topic: "user:" <> did}
  end

  @doc "Marks `did` online for as long as process `pid` (a channel) lives."
  def track_user(pid, did, meta) do
    meta = %{
      sid: meta[:sid],
      device: meta[:device] || "unknown",
      online_at: System.system_time(:second)
    }

    case track(pid, @topic, did, meta) do
      {:ok, _ref} -> :ok
      {:error, {:already_tracked, _, _, _}} -> :ok
      {:error, reason} -> Logger.warning("[Presence] track failed did=#{did} reason=#{inspect(reason)}")
    end
  end

  @doc "Number of devices connected for a DID (0 = offline)."
  def device_count(did) do
    case get_by_key(@topic, did) do
      %{metas: metas} -> count_devices(metas)
      _ -> 0
    end
  end

  @doc "Device ids that are connected right now (used to skip push notifications)."
  def online_devices(did) do
    case get_by_key(@topic, did) do
      %{metas: metas} -> metas |> Enum.map(& &1[:device]) |> Enum.uniq()
      _ -> []
    end
  end

  @doc "Pushes a typing event to the recipient (GraphQL typingReceived and chat channel)."
  def publish_typing(to_did, payload) do
    Absinthe.Subscription.publish(PRZMAWeb.Endpoint, payload, typing_received: "typing:" <> to_did)
    PRZMAWeb.ChatChannel.push_to(to_did, "typing", payload)
    :ok
  rescue
    e ->
      Logger.debug("[Presence] typing publish skipped: #{Exception.message(e)}")
      :ok
  end

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_metas(@topic, %{joins: joins, leaves: leaves}, presences, state) do
    for did <- Enum.uniq(Map.keys(joins) ++ Map.keys(leaves)) do
      devices = presences |> Map.get(did, []) |> count_devices()
      if devices == 0, do: Task.start(fn -> Privacy.record_last_seen(did) end)
      publish_change(did, devices)
    end

    {:ok, state}
  end

  def handle_metas(_topic, _diff, _presences, state), do: {:ok, state}

  # One Keycloak session = one device, even with a chat channel AND a
  # GraphQL subscription open on it.
  defp count_devices(metas), do: metas |> Enum.uniq_by(&(&1[:sid] || &1[:phx_ref])) |> length()

  defp publish_change(did, devices) do
    if Privacy.shows_online?(did) do
      payload = %{
        did: did,
        online: devices > 0,
        devices: devices,
        visible: true,
        last_seen_at: if(devices == 0 and Privacy.shows_last_seen?(did), do: DateTime.to_iso8601(DateTime.utc_now()))
      }

      Absinthe.Subscription.publish(PRZMAWeb.Endpoint, payload, presence_changed: "presence:" <> did)
      # chat channels that watch this user (PRZMAWeb.ChatChannel "watch")
      Phoenix.PubSub.broadcast(Przma.PubSub, "presence_of:" <> did, {:presence_change, payload})
    end
  rescue
    e -> Logger.debug("[Presence] publish skipped: #{Exception.message(e)}")
  end
end
    