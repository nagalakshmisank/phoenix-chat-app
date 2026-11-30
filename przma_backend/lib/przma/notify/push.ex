defmodule Przma.Notify.Push do
  @moduledoc """
  Push notifications to CLOSED apps through Firebase Cloud Messaging
  (FCM HTTP v1). FCM delivers to Android directly and to iOS through
  APNs, so one sender covers both.

  When a message is delivered (Przma.Chat.Delivery), every registered
  device of the receiver that has a push token (registerDevice
  pushToken:) and is NOT connected right now gets one push. Muted chats,
  switched-off categories and devices that are online get none.

  Setup (env, typed with the other exports; the JSON is a secret: keep it
  outside git):

      export FCM_CREDENTIALS_FILE=/home/<user>/fcm-service-account.json
      export FCM_PROJECT_ID=<firebase project id>      # optional, read from the JSON
      export CHAT_PUSH_PREVIEW=on                      # off = "New message" only

  Without FCM_CREDENTIALS_FILE pushes are skipped (logged once).
  An invalid / expired token is removed from the device row.
  """

  require Logger

  alias Przma.Chat.Devices
  alias Przma.Social.Directory

  @token_url ~c"https://oauth2.googleapis.com/token"
  @scope "https://www.googleapis.com/auth/firebase.messaging"
  @cache_key {__MODULE__, :access_token}

  def enabled?, do: credentials_file() != nil

  @doc "Sends `item` to `did`'s offline devices in the background. Never fails the caller."
  def notify(did, item) do
    if enabled?() do
      Task.Supervisor.start_child(Przma.Notify.PushSupervisor, fn -> send_offline(did, item) end)
    else
      log_disabled_once()
    end

    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  defp send_offline(did, item) do
    online = MapSet.new(PRZMAWeb.Presence.online_devices(did))

    for %{device_id: device_id, push_token: token} <- Devices.push_targets(did),
        not MapSet.member?(online, device_id) do
      case send_one(token, item) do
        :ok ->
          :ok

        {:error, :unregistered} ->
          Devices.clear_push_token(did, device_id)

        {:error, reason} ->
          Logger.warning("[Push] not sent did=#{did} device=#{device_id}: #{inspect(reason)}")
      end
    end
  end

  defp send_one(token, item) do
    with {:ok, access_token} <- access_token(),
         {:ok, project} <- project_id() do
      body = Jason.encode!(%{"message" => message(token, item)})
      url = ~c"https://fcm.googleapis.com/v1/projects/" ++ to_charlist(project) ++ ~c"/messages:send"
      headers = [{~c"authorization", to_charlist("Bearer " <> access_token)}]

      case :httpc.request(:post, {url, headers, ~c"application/json", body}, http_opts(), body_format: :binary) do
        {:ok, {{_, 200, _}, _, _}} -> :ok
        {:ok, {{_, status, _}, _, resp}} when status in [400, 404] -> classify(resp)
        {:ok, {{_, status, _}, _, resp}} -> {:error, {status, String.slice(to_string(resp), 0, 300)}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp classify(resp) do
    text = to_string(resp)

    if text =~ "UNREGISTERED" or text =~ "registration-token-not-registered",
      do: {:error, :unregistered},
      else: {:error, {:bad_request, String.slice(text, 0, 300)}}
  end

  # Title = sender's name; body = short preview (or "New message").
  defp message(token, item) do
    actor = item["actor_did"]

    %{
      "token" => token,
      "notification" => %{"title" => title(item, actor), "body" => body(item)},
      "data" =>
        %{
          "type" => "chat_message",
          "thread_key" => item["thread_key"],
          "msg_id" => item["msg_id"] || item["id"],
          "from_did" => actor,
          "circle_id" => item["circle_id"]
        }
        |> Map.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new(fn {k, v} -> {k, to_string(v)} end),
      "android" => %{"priority" => "high"},
      "apns" => %{"headers" => %{"apns-priority" => "10"}}
    }
  end

  defp title(%{"circle_id" => c} = item, actor) when is_binary(c),
    do: "#{name(actor)} @ #{item["circle_name"] || "group"}"

  defp title(_item, actor), do: name(actor)

  defp name(nil), do: "PRZMA"
  defp name(did), do: Directory.display_name(did)

  defp body(item) do
    cond do
      System.get_env("CHAT_PUSH_PREVIEW", "on") == "off" -> "New message"
      item["voice"] == true -> "🎤 Voice message"
      item["media_type"] == "image" -> "📷 Photo"
      item["media_type"] == "video" -> "🎥 Video"
      item["media_type"] == "audio" -> "🎵 Audio"
      is_binary(item["content"]) and item["content"] != "" -> String.slice(item["content"], 0, 100)
      is_binary(item["text"]) -> String.slice(item["text"], 0, 100)
      is_binary(item["object_name"]) -> "📄 " <> item["object_name"]
      true -> "New message"
    end
  end

  # ── Google OAuth token (service account, RS256 JWT), cached ~55 min ──

  defp access_token do
    now = System.system_time(:second)

    case :persistent_term.get(@cache_key, nil) do
      {token, exp} when exp - 60 > now -> {:ok, token}
      _ -> fetch_access_token(now)
    end
  end

  defp fetch_access_token(now) do
    with {:ok, creds} <- credentials() do
      claims = %{
        "iss" => creds["client_email"],
        "scope" => @scope,
        "aud" => to_string(@token_url),
        "iat" => now,
        "exp" => now + 3600
      }

      jwk = JOSE.JWK.from_pem(creds["private_key"])
      {_, assertion} = JOSE.JWT.sign(jwk, %{"alg" => "RS256"}, claims) |> JOSE.JWS.compact()

      form =
        URI.encode_query(%{"grant_type" => "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion" => assertion})

      case :httpc.request(:post, {@token_url, [], ~c"application/x-www-form-urlencoded", form}, http_opts(),
             body_format: :binary
           ) do
        {:ok, {{_, 200, _}, _, resp}} ->
          %{"access_token" => token, "expires_in" => ttl} = Jason.decode!(resp)
          :persistent_term.put(@cache_key, {token, now + ttl})
          {:ok, token}

        other ->
          {:error, {:oauth_failed, inspect(other) |> String.slice(0, 300)}}
      end
    end
  rescue
    e -> {:error, {:oauth_failed, Exception.message(e)}}
  end

  defp credentials do
    with path when is_binary(path) <- credentials_file(),
         {:ok, json} <- File.read(path),
         {:ok, %{"private_key" => _, "client_email" => _} = creds} <- Jason.decode(json) do
      {:ok, creds}
    else
      _ -> {:error, :fcm_credentials_unreadable}
    end
  end

  defp project_id do
    case System.get_env("FCM_PROJECT_ID") do
      id when is_binary(id) and id != "" ->
        {:ok, id}

      _ ->
        with {:ok, %{"project_id" => id}} <- credentials(), do: {:ok, id}
    end
  end

  defp credentials_file do
    case System.get_env("FCM_CREDENTIALS_FILE") do
      path when is_binary(path) and path != "" -> path
      _ -> nil
    end
  end

  defp http_opts do
    [
      timeout: 10_000,
      connect_timeout: 5_000,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 3,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end

  defp log_disabled_once do
    unless :persistent_term.get({__MODULE__, :warned}, false) do
      :persistent_term.put({__MODULE__, :warned}, true)
      Logger.info("[Push] FCM_CREDENTIALS_FILE not set: push notifications are off")
    end
  end
end
