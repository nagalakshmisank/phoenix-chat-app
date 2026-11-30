defmodule PRZMAWeb.UserSocket do
  @moduledoc """
  Websocket for GraphQL subscriptions (Absinthe over Phoenix channels).

  Connect to  ws://<host>:<port>/socket/websocket?token=<Keycloak access token>&device=<device id>
  The token is verified exactly like an HTTP request (KeycloakAuth.verify/1)
  and the same identity is placed in the GraphQL context. `device` is
  optional (the device id used with registerDevice / ackMessages); it is
  shown in presence.

  Each socket is named after its Keycloak session (sid), so revoking a
  session (logout of a device, admin revoke, device limit) closes exactly
  that socket and the user goes offline at once — see disconnect_session/1.
  The socket also closes when its token expires (Przma.Chat.SocketExpiry);
  chat-channel clients keep it open with "refresh_token".
  """

  use Phoenix.Socket
  use Absinthe.Phoenix.Socket, schema: PRZMAWeb.Graphql.Schema

  # Live chat (WhatsApp style): join "chat:<my did>". See PRZMAWeb.ChatChannel.
  channel "chat:*", PRZMAWeb.ChatChannel

  alias PRZMAWeb.Plugs.KeycloakAuth

  @impl true
  def connect(%{"token" => token} = params, socket, _connect_info) when is_binary(token) do
    case KeycloakAuth.verify(token) do
      {:ok, %{"preferred_username" => username} = claims} when is_binary(username) ->
        did = "did:przma:" <> username

        context = %{
          did: did,
          tenant_uuid: claims["sub"],
          storage_tier: 1,
          token_claims: claims,
          roles: [],
          auth_method: :jwt,
          sid: claims["sid"],
          device: device_param(params["device"])
        }

        socket =
          socket
          |> assign(:did, did)
          |> assign(:sid, claims["sid"])
          |> assign(:claims, claims)
          |> assign(:device, context.device)
          |> Absinthe.Phoenix.Socket.put_options(context: context)

        # close this socket when the token expires (Przma.Chat.SocketExpiry)
        Przma.Chat.SocketExpiry.register(socket_id(claims["sid"], did), did, claims["exp"])

        {:ok, socket}

      _ ->
        :error
    end
  end

  def connect(_params, _socket, _connect_info), do: :error

  @impl true
  def id(socket), do: socket_id(socket.assigns[:sid], socket.assigns.did)

  @doc "Socket id: one per Keycloak session, or per user when the token has no sid."
  def socket_id(sid, _did) when is_binary(sid) and sid != "", do: "user_socket:sid:" <> sid
  def socket_id(_sid, did), do: "user_socket:did:" <> did

  @doc "Closes the websocket of one Keycloak session (no-op when none is open)."
  def disconnect_session(sid) when is_binary(sid) do
    PRZMAWeb.Endpoint.broadcast("user_socket:sid:" <> sid, "disconnect", %{})
  rescue
    _ -> :ok
  end

  def disconnect_session(_sid), do: :ok

  @doc "Closes every websocket of a user that has no session id."
  def disconnect_user(did) when is_binary(did) do
    PRZMAWeb.Endpoint.broadcast("user_socket:did:" <> did, "disconnect", %{})
  rescue
    _ -> :ok
  end

  defp device_param(device) when is_binary(device) and byte_size(device) in 1..100, do: device
  defp device_param(_), do: nil
end
