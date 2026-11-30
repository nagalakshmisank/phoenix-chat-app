defmodule Przma.Chat.SocketExpiry do
  @moduledoc """
  Closes websockets whose Keycloak token has expired, even when the app
  makes no API calls (like a real chat app: no valid token, no live
  connection).

    * UserSocket.connect/3 registers the socket with the token's `exp`.
    * 60 s before `exp` the chat channel gets "token_expiring"; the app
      sends "refresh_token" with a fresh access token
      (PRZMAWeb.ChatChannel) and the socket stays open.
    * After `exp` + CHAT_SOCKET_GRACE_S (default 30 s) the socket is
      disconnected; the user goes offline. A GraphQL-only client simply
      reconnects with its new token.

  Kept in an ETS table (in memory). CHAT_SOCKET_EXPIRY=off switches it off.
  """
  use GenServer

  require Logger

  @table :przma_socket_expiry
  @sweep_ms 15_000
  @warn_before_s 60

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Remembers when the socket `socket_id` must close (token `exp`, unix seconds)."
  def register(socket_id, did, exp) when is_binary(socket_id) and is_integer(exp) do
    if enabled?(), do: :ets.insert(@table, {socket_id, did, exp, false})
    :ok
  rescue
    _ -> :ok
  end

  def register(_socket_id, _did, _exp), do: :ok

  @doc "Current expiry of a socket (nil when unknown)."
  def expires_at(socket_id) do
    case :ets.lookup(@table, socket_id) do
      [{_, _, exp, _}] -> exp
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def enabled?, do: System.get_env("CHAT_SOCKET_EXPIRY", "on") != "off"

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{}}
  end

  @impl true
  def handle_info(:sweep, state) do
    now = System.system_time(:second)
    grace = grace_s()

    for {socket_id, did, exp, warned} <- :ets.tab2list(@table) do
      cond do
        exp + grace <= now ->
          :ets.delete(@table, socket_id)
          PRZMAWeb.Endpoint.broadcast(socket_id, "disconnect", %{})

        not warned and exp - @warn_before_s <= now ->
          :ets.insert(@table, {socket_id, did, exp, true})
          PRZMAWeb.ChatChannel.push_to(did, "token_expiring", %{"expires_at" => exp})

        true ->
          :ok
      end
    end

    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, state}
  rescue
    e ->
      Logger.error("[SocketExpiry] sweep failed: #{Exception.message(e)}")
      Process.send_after(self(), :sweep, @sweep_ms)
      {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp grace_s do
    case Integer.parse(System.get_env("CHAT_SOCKET_GRACE_S", "")) do
      {n, ""} when n >= 0 -> n
      _ -> 30
    end
  end
end
