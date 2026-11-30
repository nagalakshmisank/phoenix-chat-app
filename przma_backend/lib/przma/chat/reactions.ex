defmodule Przma.Chat.Reactions do
  @moduledoc """
  Emoji reactions, WhatsApp style: one reaction per person per message
  (a new emoji replaces the old one; nil removes it).

  Stored on the message documents themselves, as one field per person:

      "reaction_<did_key>" => %{"did" => did, "emoji" => "👍", "at" => µs}

  so adding a reaction never needs to read the document first (the
  buffer just merges the field). Every copy of the message gets it:
  direct chat = my copy + the other person's copy; circle = every
  member's copy. Messages.view/3 turns the fields into `reactions`.
  A live "reaction" event goes to the other people.
  """

  alias Przma.Chat.Messages
  alias Przma.Circle.Members
  alias Przma.Social.{Key, Store}

  @max_emoji_bytes 32

  def react(%{did: me}, thread_key, msg_id, emoji) do
    with :ok <- valid_emoji(emoji),
         {:ok, box, doc} <- Messages.find(me, thread_key, msg_id),
         {:ok, copies} <- copies(me, thread_key, msg_id, box, doc) do
      field = "reaction_" <> Key.did_key(me)
      value = if emoji, do: %{"did" => me, "emoji" => emoji, "at" => System.os_time(:microsecond)}

      Enum.each(copies, fn {did, copy_box, record} ->
        Store.put(did, "chat", copy_box, record, %{field => value}, persist: :auto)
      end)

      event = %{"id" => msg_id, "did" => me, "emoji" => emoji, "at" => System.os_time(:microsecond)}

      for {did, _box, record} <- copies, did != me do
        PRZMAWeb.ChatChannel.push_to(did, "reaction", Map.put(event, "thread_key", thread_of(record, msg_id)))
      end

      {:ok, %{"id" => msg_id, "thread_key" => thread_key, "emoji" => emoji}}
    end
  end

  # Where every copy of this message lives: {did, box, record_id}.
  defp copies(me, thread_key, msg_id, box, doc) do
    record = Key.record(thread_key, msg_id)

    case doc["circle_id"] do
      circle_id when is_binary(circle_id) ->
        with {:ok, %{owner: owner}} <- Members.context(me, circle_id),
             {:ok, members} <- Members.list(owner, circle_id) do
          sender = if box == "outbox", do: me, else: doc["actor_did"]

          {:ok,
           for m <- members do
             did = m["member_did"]
             {did, if(did == sender, do: "outbox", else: "inbox"), record}
           end}
        end

      _ ->
        other =
          if box == "outbox",
            do: for(peer <- doc["to_dids"] || [], do: {peer, "inbox", Key.record(Key.dm_thread(me), msg_id)}),
            else: [{doc["actor_did"], "outbox", Key.record(Key.dm_thread(me), msg_id)}]

        {:ok, [{me, box, record} | other]}
    end
  end

  defp thread_of(record, msg_id), do: String.replace_suffix(record, "-" <> msg_id, "")

  defp valid_emoji(nil), do: :ok

  defp valid_emoji(emoji) when is_binary(emoji) do
    cond do
      emoji == "" or byte_size(emoji) > @max_emoji_bytes -> {:error, :invalid_emoji}
      String.length(emoji) != 1 -> {:error, :invalid_emoji}
      String.match?(emoji, ~r/^[[:alnum:][:space:][:punct:]]$/u) -> {:error, :invalid_emoji}
      true -> :ok
    end
  end

  defp valid_emoji(_), do: {:error, :invalid_emoji}
end
