defmodule Przma.Chat.History do
  @moduledoc """
  "Keep history" switch per user and chat (przma_chat.chat_settings).

    keep_history = true   messages of this chat are saved in the user's
                          own Lance vault (batched by Przma.Chat.Flusher)
    keep_history = false  messages are only delivered to the devices and
                          then deleted from the server; the chat list
                          shows no preview text

  Each user decides for their OWN copy: user7 may keep a chat that user9
  does not. A chat without a row uses CHAT_KEEP_HISTORY_DEFAULT
  (default "true").
  """

  alias Przma.Authz.Db

  def default, do: System.get_env("CHAT_KEEP_HISTORY_DEFAULT", "true") != "false"

  @doc "Whether `did` keeps the history of `thread_key`."
  def keep?(did, thread_key) do
    case Db.one("SELECT keep_history FROM przma_chat.chat_settings WHERE did = $1 AND thread_key = $2", [
           did,
           thread_key
         ]) do
      {:ok, %{keep_history: keep}} -> keep
      _ -> default()
    end
  end

  @doc "All of the user's settings: %{thread_key => boolean}."
  def all(did) do
    case Db.all("SELECT thread_key, keep_history FROM przma_chat.chat_settings WHERE did = $1", [did]) do
      {:ok, rows} -> Map.new(rows, &{&1.thread_key, &1.keep_history})
      _ -> %{}
    end
  end

  @doc "Sets the switch for one chat. New messages follow it; saved ones stay."
  def set(did, thread_key, keep) when is_boolean(keep) do
    if is_binary(thread_key) and thread_key != "" do
      with :ok <-
             Db.exec(
               """
               INSERT INTO przma_chat.chat_settings (did, thread_key, keep_history) VALUES ($1, $2, $3)
               ON CONFLICT (did, thread_key) DO UPDATE SET keep_history = EXCLUDED.keep_history, updated_at = now()
               """,
               [did, thread_key, keep]
             ) do
        {:ok, %{thread_key: thread_key, keep_history: keep}}
      end
    else
      {:error, :invalid_thread_key}
    end
  end
end
