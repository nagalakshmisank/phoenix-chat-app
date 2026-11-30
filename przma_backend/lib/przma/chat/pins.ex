defmodule Przma.Chat.Pins do
  @moduledoc """
  Pin / unpin for direct chats, WhatsApp style.

    * pin a CHAT: it stays at the top of my chat list (max
      CHAT_MAX_PINNED_CHATS, default 3). Only my list changes.
    * pin a MESSAGE in a direct chat: shown on top of the chat for BOTH
      people (max CHAT_MAX_PINNED_MESSAGES, default 3; a 4th pin pushes
      out the oldest). Stored as `pinned_msg_ids` on each person's
      chat-list row; a live "pin" event goes to the other person.

  Circle messages keep using Przma.Circle.Pins (pinMessage / unpinMessage).
  """

  alias Przma.Chat.{Messages, Threads}
  alias Przma.Social.{Key, Store}

  def pin_chat(%{did: me}, thread_key) do
    with {:ok, _thread} <- Threads.get(me, thread_key),
         {:ok, threads} <- Threads.list(me) do
      pinned = Enum.count(threads, &(&1["pinned"] == true and &1["thread_key"] != thread_key))

      if pinned >= max_chats() do
        {:error, "too_many_pinned_chats: at most #{max_chats()}"}
      else
        with :ok <-
               Store.put(me, "chat", "threads", thread_key, %{
                 "pinned" => true,
                 "pinned_at" => System.os_time(:microsecond)
               }),
             do: Threads.get_view(me, thread_key)
      end
    end
  end

  def unpin_chat(%{did: me}, thread_key) do
    with {:ok, _thread} <- Threads.get(me, thread_key),
         :ok <- Store.put(me, "chat", "threads", thread_key, %{"pinned" => false, "pinned_at" => nil}),
         do: Threads.get_view(me, thread_key)
  end

  def pin_message(%{did: me}, thread_key, msg_id) do
    with :ok <- direct(thread_key),
         {:ok, _box, doc} <- Messages.find(me, thread_key, msg_id) do
      update_both(me, thread_key, doc, fn ids ->
        (Enum.reject(ids, &(&1 == msg_id)) ++ [msg_id]) |> Enum.take(-max_messages())
      end)

      notify(me, doc, thread_key, msg_id, "pinned")
      Threads.get_view(me, thread_key)
    end
  end

  def unpin_message(%{did: me}, thread_key, msg_id) do
    with :ok <- direct(thread_key),
         {:ok, _box, doc} <- Messages.find(me, thread_key, msg_id) do
      update_both(me, thread_key, doc, fn ids -> Enum.reject(ids, &(&1 == msg_id)) end)
      notify(me, doc, thread_key, msg_id, "unpinned")
      Threads.get_view(me, thread_key)
    end
  end

  # my row and the other person's row of the same chat
  defp update_both(me, thread_key, doc, fun) do
    for {did, key} <- [{me, thread_key} | peer_rows(me, doc)] do
      case Threads.get(did, key) do
        {:ok, thread} ->
          Store.put(did, "chat", "threads", key, %{"pinned_msg_ids" => fun.(List.wrap(thread["pinned_msg_ids"]))})

        _ ->
          :ok
      end
    end
  end

  defp peer_rows(me, doc), do: for(peer <- peers(me, doc), do: {peer, Key.dm_thread(me)})

  defp peers(me, %{"to_dids" => to}) when is_list(to), do: Enum.reject(to, &(&1 == me))
  defp peers(me, %{"actor_did" => actor}) when is_binary(actor) and actor != me, do: [actor]
  defp peers(_me, _doc), do: []

  defp notify(me, doc, _thread_key, msg_id, status) do
    for peer <- peers(me, doc) do
      PRZMAWeb.ChatChannel.push_to(peer, "pin", %{
        "thread_key" => Key.dm_thread(me),
        "id" => msg_id,
        "status" => status,
        "by_did" => me
      })
    end
  end

  defp direct("c_" <> _), do: {:error, :use_pin_message_for_circles}
  defp direct(_thread_key), do: :ok

  defp max_chats, do: env_int("CHAT_MAX_PINNED_CHATS", 3)
  defp max_messages, do: env_int("CHAT_MAX_PINNED_MESSAGES", 3)

  defp env_int(name, default) do
    case Integer.parse(System.get_env(name, "")) do
      {n, ""} when n > 0 -> n
      _ -> default
    end
  end
end
