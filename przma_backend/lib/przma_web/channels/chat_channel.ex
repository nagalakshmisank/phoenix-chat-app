defmodule PRZMAWeb.ChatChannel do
  @moduledoc """
  Live chat over a Phoenix Channel — the WhatsApp-style path. One
  channel per user, on the same websocket as GraphQL subscriptions:

      ws://<host>/socket/websocket?token=<Keycloak token>&device=<device id>
      join  "chat:<my did>"   payload %{"device_id" => "phone-9"}   (only my own topic)

  The join reply carries the messages that waited for this device while
  it was offline (`pending`), so the app is up to date at once.

  CLIENT -> SERVER (every push gets a reply, which is the ack):

      "send"       %{"to_did", "content", "client_id", "object_cas", "object_name", "object_mime",
                     "duration_ms", "voice"}
                   reply ok %{message}            = 1 tick (saved on the server)
      "send_circle" %{"circle_id", ...same fields}  group message (members only, not audience)
      "delivered"  %{"up_to_id", "from_dids" => [..]}
                   reply ok %{"acked" => n}       sender gets "receipt" delivered (2 ticks)
      "read"       %{"peer_did"}                  sender gets "receipt" read (blue ticks)
      "typing"     %{"to_did", "typing" => true | false}
      "watch"      %{"dids" => [..]}              live "presence" of these users (only allowed ones)
      "react"      %{"thread_key", "id", "emoji"} emoji reaction (emoji nil = remove)
      "refresh_token" %{"token"}                  new access token: the socket stays open

  SERVER -> CLIENT:

      "message"    a new message / notification (same shape as notificationReceived)
      "receipt"    %{"thread_key", "status" => "delivered" | "read", "up_to_id", "by_did", "at"}
      "typing"     %{"from_did", "thread_key", "typing", "at"}
      "presence"   %{"did", "online", "devices", "last_seen_at"}
      "reaction"   %{"thread_key", "id", "did", "emoji", "at"}
      "pin"        %{"thread_key", "id", "status" => "pinned" | "unpinned", "by_did"}
      "token_expiring" %{"expires_at"}            send "refresh_token" within 60 s

  My own messages sent from another device also arrive as "message"
  (direction "out", origin_device = the device that sent it).

  Every event is checked with the same authorisation scope rules as the
  GraphQL API (endpoint rows sendMessage, ackMessages, markThreadRead,
  setTyping, presence): scope, plan feature, session and rate limit.
  """
  use Phoenix.Channel

  require Logger

  alias Przma.Chat.{Devices, Messages, Presence, Reactions, Receipts, Sync}

  @doc "Pushes an event to every connected device of `did` (no-op when offline)."
  def push_to(did, event, payload) when is_binary(did) do
    PRZMAWeb.Endpoint.broadcast("chat:" <> did, event, payload)
  rescue
    _ -> :ok
  end

  # ── join ─────────────────────────────────────────────────────────────

  @impl true
  def join("chat:" <> did, params, %{assigns: %{did: did}} = socket) do
    with :ok <- authorize(socket, "graphql_query", "threads") do
      device_id = device_id(params, socket)
      PRZMAWeb.Presence.track_user(self(), did, %{sid: socket.assigns[:sid], device: device_id})

      pending =
        case Sync.pending(did, device_id, 200) do
          {:ok, items} -> items
          _ -> []
        end

      {:ok, %{"device_id" => device_id, "pending" => pending}, assign(socket, :device_id, device_id)}
    else
      {:error, code} -> {:error, %{"reason" => code}}
    end
  end

  def join(_topic, _params, _socket), do: {:error, %{"reason" => "forbidden"}}

  # ── client events ────────────────────────────────────────────────────

  @impl true
  def handle_in("send", %{"to_did" => to_did} = p, socket) when is_binary(to_did) do
    run(socket, "graphql_mutation", "sendMessage", fn me ->
      Messages.send_dm(%{did: me}, to_did, message_attrs(p), origin_device: socket.assigns.device_id)
    end)
  end

  def handle_in("send_circle", %{"circle_id" => circle_id} = p, socket) when is_binary(circle_id) do
    run(socket, "graphql_mutation", "sendCircleMessage", fn me ->
      Przma.Circle.Messages.send(%{did: me}, circle_id, message_attrs(p), origin_device: socket.assigns.device_id)
    end)
  end

  def handle_in("react", %{"thread_key" => key, "id" => id} = p, socket) when is_binary(key) and is_binary(id) do
    run(socket, "graphql_mutation", "reactToMessage", fn me -> Reactions.react(%{did: me}, key, id, p["emoji"]) end)
  end

  def handle_in("refresh_token", %{"token" => token}, socket) when is_binary(token) do
    did = socket.assigns.did

    case PRZMAWeb.Plugs.KeycloakAuth.verify(token) do
      {:ok, %{"preferred_username" => username, "exp" => exp} = claims} ->
        if "did:przma:" <> username == did and same_session?(claims, socket) do
          Przma.Chat.SocketExpiry.register(socket.id, did, exp)
          {:reply, {:ok, %{"expires_at" => exp}}, assign(socket, :claims, claims)}
        else
          {:reply, {:error, %{"reason" => "token_not_for_this_session"}}, socket}
        end

      _ ->
        {:reply, {:error, %{"reason" => "invalid_token"}}, socket}
    end
  end

  def handle_in("delivered", %{"up_to_id" => up_to_id} = p, socket) when is_binary(up_to_id) do
    run(socket, "graphql_mutation", "ackMessages", fn me ->
      with {:ok, n} <- Receipts.delivered(me, socket.assigns.device_id, up_to_id, List.wrap(p["from_dids"])) do
        {:ok, %{"acked" => n}}
      end
    end)
  end

  def handle_in("read", %{"peer_did" => peer_did}, socket) when is_binary(peer_did) do
    run(socket, "graphql_mutation", "markThreadRead", fn me -> Receipts.read(me, peer_did) end)
  end

  def handle_in("typing", %{"to_did" => to_did} = p, socket) when is_binary(to_did) do
    run(socket, "graphql_mutation", "setTyping", fn me -> Presence.set_typing(me, to_did, p["typing"] == true) end)
  end

  def handle_in("watch", %{"dids" => dids}, socket) when is_list(dids) do
    run(socket, "graphql_query", "presence", fn me ->
      with {:ok, statuses} <- Presence.statuses(me, Enum.filter(dids, &is_binary/1)) do
        for %{visible: true, did: did} <- statuses, do: Phoenix.PubSub.subscribe(Przma.PubSub, "presence_of:" <> did)
        {:ok, %{"presence" => statuses}}
      end
    end)
  end

  def handle_in(_event, _payload, socket), do: {:reply, {:error, %{"reason" => "bad_request"}}, socket}

  # Presence changes of watched users (PRZMAWeb.Presence.handle_metas/4).
  @impl true
  def handle_info({:presence_change, payload}, socket) do
    push(socket, "presence", payload)
    {:noreply, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # ── helpers ──────────────────────────────────────────────────────────

  defp run(socket, kind, endpoint, fun) do
    with :ok <- authorize(socket, kind, endpoint) do
      case fun.(socket.assigns.did) do
        {:ok, value} -> {:reply, {:ok, reply_value(value)}, socket}
        :ok -> {:reply, {:ok, %{"ok" => true}}, socket}
        {:error, reason} -> {:reply, {:error, %{"reason" => reason_text(reason)}}, socket}
      end
    else
      {:error, code} -> {:reply, {:error, %{"reason" => code}}, socket}
    end
  end

  defp authorize(socket, kind, endpoint) do
    req = %{
      did: socket.assigns.did,
      kind: kind,
      endpoint: endpoint,
      method: :jwt,
      key: nil,
      sid: socket.assigns[:sid],
      claims: socket.assigns[:claims] || %{},
      ip: nil,
      user_agent: "websocket"
    }

    case Przma.Authz.authorize(req) do
      :ok -> :ok
      {:error, code, _details} -> {:error, Atom.to_string(code)}
    end
  end

  defp message_attrs(p) do
    %{
      content: p["content"],
      client_id: p["client_id"],
      object_cas: p["object_cas"],
      object_name: p["object_name"],
      object_mime: p["object_mime"],
      duration_ms: p["duration_ms"],
      voice: p["voice"] == true
    }
  end

  # A refreshed token must belong to the same Keycloak session (or the
  # socket had none), so one device cannot extend another's socket.
  defp same_session?(claims, socket) do
    case socket.assigns[:sid] do
      sid when is_binary(sid) and sid != "" -> claims["sid"] == sid
      _ -> true
    end
  end

  defp device_id(params, socket) do
    [params["device_id"], socket.assigns[:device], Devices.default_id()]
    |> Enum.find(&Devices.valid_id?/1)
  end

  defp reply_value(value) when is_map(value), do: value
  defp reply_value(value) when is_list(value), do: %{"items" => value}
  defp reply_value(value), do: %{"value" => value}

  defp reason_text(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_text(reason) when is_binary(reason), do: reason
  defp reason_text(reason), do: inspect(reason)
end
