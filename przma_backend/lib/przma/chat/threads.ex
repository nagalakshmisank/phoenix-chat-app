defmodule Przma.Chat.Threads do
  @moduledoc """
  The chat list. One document per conversation in the user's own database:

      chat:private:threads:{thread_key}

  thread_key is the other person (direct message), "c_<circle_id>"
  (circle) or "sys" (notifications). The document carries what a chat
  list row needs — last message preview, unread count, mute state — so
  the list and the unread badges never scan the inbox.

  Read state is WhatsApp-style: opening a chat stores `last_read_id`;
  an item is unread when its id is greater than that. No per-message
  write is needed.
  """

  alias Przma.Chat.{History, Privacy}
  alias Przma.Social.Store

  @ns "chat"
  @table "threads"

  def get(did, thread_key), do: Store.get(did, @ns, @table, thread_key)

  @doc "All conversations, most recent first."
  def list(did) do
    with {:ok, rows} <- Store.list(did, @ns, @table, limit: 1000) do
      settings = History.all(did)
      default = History.default()
      receipts = Privacy.read_receipts?(did)

      # pinned chats first (newest pin on top), then the most recent chat
      {:ok,
       rows
       |> Enum.map(fn row ->
         row
         |> view(receipts)
         |> Map.put("keep_history", Map.get(settings, row["thread_key"], default))
       end)
       |> Enum.sort_by(&{if(&1["pinned"] == true, do: 1, else: 0), &1["pinned_at"] || 0, &1["last_at"] || 0}, :desc)}
    end
  end

  @doc """
  Records a new item on a conversation. `info` identifies the thread
  (kind, peer_did, circle_id, title); `unread: true` also adds 1 to the
  unread counter atomically; `keep: false` (history off) stores no
  preview text.
  """
  def touch(did, thread_key, info, item, opts \\ []) do
    fields =
      info
      |> Map.merge(%{
        "thread_key" => thread_key,
        "last_msg_id" => item["msg_id"],
        # History OFF: the chat list keeps no copy of the text.
        "last_preview" => if(Keyword.get(opts, :keep, true), do: preview(item), else: ""),
        "last_actor_did" => item["actor_did"],
        "last_category" => item["category"],
        "last_at" => item["sent_at"]
      })
      |> maybe_inc(Keyword.get(opts, :unread, false))

    Store.put(did, @ns, @table, thread_key, fields)
  end

  @doc "Marks everything in the conversation as read."
  def mark_read(did, thread_key) do
    with {:ok, thread} <- get(did, thread_key),
         :ok <-
           Store.put(did, @ns, @table, thread_key, %{
             "unread_count" => 0,
             "last_read_id" => thread["last_msg_id"]
           }) do
      get_view(did, thread_key)
    end
  end

  def mark_all_read(did) do
    with {:ok, threads} <- list(did) do
      threads
      |> Enum.filter(&((&1["unread_count"] || 0) > 0))
      |> Enum.each(&mark_read(did, &1["thread_key"]))

      :ok
    end
  end

  @doc "Mutes a conversation. `until` is microseconds since epoch, or nil for 'until I unmute'."
  def mute(did, thread_key, until \\ nil) do
    with {:ok, _} <- get(did, thread_key),
         :ok <- Store.put(did, @ns, @table, thread_key, %{"muted" => true, "muted_until" => until}) do
      get_view(did, thread_key)
    end
  end

  def unmute(did, thread_key) do
    with {:ok, _} <- get(did, thread_key),
         :ok <- Store.put(did, @ns, @table, thread_key, %{"muted" => false, "muted_until" => nil}) do
      get_view(did, thread_key)
    end
  end

  @doc "Total unread across all conversations (the app badge)."
  def unread_total(did) do
    with {:ok, threads} <- list(did) do
      {:ok, Enum.reduce(threads, 0, fn t, acc -> acc + (t["unread_count"] || 0) end)}
    end
  end

  @doc "True while a mute is in force."
  def muted?(%{"muted" => true, "muted_until" => until}) when is_integer(until),
    do: until > System.os_time(:microsecond)

  def muted?(%{"muted" => true}), do: true
  def muted?(_), do: false

  # ── private ──────────────────────────────────────────────────────────

  @doc "One chat-list row as the API shows it."
  def get_view(did, thread_key) do
    with {:ok, thread} <- get(did, thread_key) do
      {:ok, thread |> view(Privacy.read_receipts?(did)) |> Map.put("keep_history", History.keep?(did, thread_key))}
    end
  end

  # With my read receipts off I do not see other people's blue ticks either (WhatsApp rule).
  defp view(thread, receipts) do
    thread
    |> Map.put("unread_count", thread["unread_count"] || 0)
    |> Map.put("muted", muted?(thread))
    |> Map.put("pinned", thread["pinned"] == true)
    |> Map.put("pinned_msg_ids", List.wrap(thread["pinned_msg_ids"]))
    |> then(fn t -> if receipts, do: t, else: Map.put(t, "peer_read_id", nil) end)
  end

  defp maybe_inc(fields, true), do: Map.put(fields, "$inc", %{"unread_count" => 1})
  defp maybe_inc(fields, _), do: fields

  defp preview(%{"content" => content}) when is_binary(content) and content != "", do: String.slice(content, 0, 80)
  defp preview(%{"voice" => true}), do: "🎤 Voice message"
  defp preview(%{"media_type" => "image"}), do: "📷 Photo"
  defp preview(%{"media_type" => "video"}), do: "🎥 Video"
  defp preview(%{"media_type" => "audio"}), do: "🎵 Audio"
  defp preview(%{"object_name" => name}) when is_binary(name), do: "📄 " <> name
  defp preview(%{"text" => text}) when is_binary(text), do: String.slice(text, 0, 80)
  defp preview(_), do: ""
end
