defmodule Przma.Chat.Share do
  @moduledoc """
  Sharing inside chat:

      share_contact(me, to, contact_did)    "Share my contact": a contact card message
      forward(me, thread, msg_id, to)       "Share my chat": forward one message
                                            to a person (to_did) or a group (circle_id)
      filter_threads(threads, contacts, label)
                                            "Chat with Family / Friends": chat list
                                            filtered by the other person's contact label
      share_circle_invite(me, circle_id, targets)
                                            "Share group link": an invite card sent to
                                            one or MANY people and/or groups at once

  A circle invite card is a message with category "circle_invite" and
  invite_code / invite_circle_id / invite_circle_name / invite_member_count /
  invite_url. The app shows it with a Join button -> joinCircle(inviteCode).

  A contact card is a normal message with category "contact_card" and
  card_did / card_nickname / card_name. The app shows it as a card with
  an "Add contact" button (addContact(did: card_did)).

  A forwarded message is a new message with forwarded = true and
  forwarded_from = the original sender. Files can be forwarded when the
  file is in the forwarder's own vault (the plan's size limit applies
  again); text always works.
  """

  alias Przma.Chat.Messages
  alias Przma.Circle.InviteLinks
  alias Przma.Circle.Messages, as: CircleMessages
  alias Przma.Social.{Contacts, Directory}

  @doc "Sends a contact card of `contact_did` to `to_did` (a direct message)."
  def share_contact(%{did: _} = me, to_did, contact_did) do
    with {:ok, account} <- Directory.account(contact_did) do
      card = card_fields(contact_did, account)
      Messages.send_dm(me, to_did, %{content: card_text(card), extra: card})
    end
  end

  @max_targets 50
  @invite_keys ~w(invite_code invite_circle_id invite_circle_name invite_member_count invite_url)

  @doc """
  Shares a circle's invite link inside the app with one or many people
  (`to_dids`) and/or groups (`group_ids`) in one call.

  One invite link is made for the whole share (owner / admin only, the
  same rule as createCircleInviteLink; `expires_in_hours` / `max_uses`
  optional). Each target gets its own message; one failing target does
  not stop the others. Returns the link and what was sent:

      %{code, url, sent: 3, failed: [%{target: "did:przma:x", reason: "unknown_user"}]}
  """
  def share_circle_invite(%{did: me_did} = me, circle_id, args) do
    {dids, groups} = targets(me_did, args[:to_dids], args[:group_ids])

    with :ok <- if(dids == [] and groups == [], do: {:error, :no_targets}, else: :ok),
         :ok <- if(length(dids) + length(groups) > @max_targets, do: {:error, :too_many_targets}, else: :ok),
         {:ok, link} <-
           InviteLinks.create(me, circle_id, %{expires_in_hours: args[:expires_in_hours], max_uses: args[:max_uses]}),
         {:ok, preview} <- InviteLinks.preview(link.code) do
      card = invite_card_fields(preview, link.url)
      attrs = %{content: invite_text(card), extra: card}

      results =
        Enum.map(dids, fn did -> {did, Messages.send_dm(me, did, attrs)} end) ++
          Enum.map(groups, fn gid -> {gid, CircleMessages.send(me, gid, attrs)} end)

      {:ok, summarize(link, results)}
    end
  end

  @doc """
  Pure: cleans the target lists – no blanks, no duplicates, never myself.
  """
  def targets(me_did, to_dids, group_ids) do
    clean = fn list -> list |> List.wrap() |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() end
    {clean.(to_dids) -- [me_did], clean.(group_ids)}
  end

  @doc "Pure: the card fields of a circle invite message."
  def invite_card_fields(preview, url) do
    %{
      "category" => "circle_invite",
      "invite_code" => preview[:code],
      "invite_circle_id" => preview[:circle_id],
      "invite_circle_name" => preview[:name],
      "invite_member_count" => preview[:member_count] || 0,
      "invite_url" => url
    }
  end

  @doc "Pure: text shown by apps that do not know invite cards yet."
  def invite_text(card), do: "Join my group #{card["invite_circle_name"]}: #{card["invite_url"]}"

  @doc "Pure: link + per-target results -> %{code, url, sent, failed}."
  def summarize(link, results) do
    failed =
      for {target, {:error, reason}} <- results,
          do: %{target: target, reason: if(is_atom(reason), do: Atom.to_string(reason), else: to_string(reason))}

    %{code: link.code, url: link.url, sent: length(results) - length(failed), failed: failed}
  end

  @doc "Forwards one of my messages (sent or received) to a person or a group."
  def forward(%{did: did} = me, thread_key, msg_id, target) do
    with {:ok, msg} <- Messages.get(did, thread_key, msg_id),
         :ok <- if(msg["status"] == "deleted", do: {:error, :message_deleted}, else: :ok) do
      attrs = forward_attrs(msg)

      case target do
        %{to_did: to} when is_binary(to) -> Messages.send_dm(me, to, attrs)
        %{circle_id: c} when is_binary(c) -> CircleMessages.send(me, c, attrs)
        _ -> {:error, :to_did_or_circle_id_required}
      end
    end
  end

  @doc "Pure: the attrs of a forwarded copy of `msg`."
  def forward_attrs(msg) do
    %{
      content: msg["content"],
      object_cas: msg["object_cas"],
      object_name: msg["object_name"],
      object_mime: msg["object_mime"],
      extra:
        %{"forwarded" => true, "forwarded_from" => msg["forwarded_from"] || msg["actor_did"]}
        |> Map.merge(Map.take(msg, ["card_did", "card_nickname", "card_name" | @invite_keys]))
        |> then(fn m -> if msg["category"] in ["contact_card", "circle_invite"], do: Map.put(m, "category", msg["category"]), else: m end)
    }
  end

  @doc "Pure: the fields of a contact card for `did`."
  def card_fields(did, account) do
    nickname = account["nickname"] || PRZMAWeb.Graphql.Names.fallback_nickname(did)

    %{
      "category" => "contact_card",
      "card_did" => did,
      "card_nickname" => nickname,
      "card_name" => blank_to(account["display_name"], nickname)
    }
  end

  @doc "Pure: the text shown by apps that do not know contact cards yet."
  def card_text(card), do: "Contact: #{card["card_name"]} (@#{card["card_nickname"]})"

  @doc """
  Pure: keeps direct chats whose other person has `label` in my contacts
  (e.g. "family"). label nil = no filter. Group and system chats are
  kept only when label is nil.
  """
  def filter_threads(threads, _contacts_by_did, nil), do: threads

  def filter_threads(threads, contacts_by_did, label) do
    Enum.filter(threads, fn t ->
      t["kind"] == "dm" and
        case Map.get(contacts_by_did, t["peer_did"]) do
          nil -> false
          contact -> Contacts.has_label?(contact, label)
        end
    end)
  end

  @doc "My chat list, optionally only chats with people labelled `label`."
  def threads(did, label) do
    with {:ok, threads} <- Przma.Chat.Threads.list(did) do
      if is_nil(label) do
        {:ok, threads}
      else
        with {:ok, contacts} <- Contacts.list(did) do
          by_did = Map.new(contacts, &{&1["contact_did"], &1})
          {:ok, filter_threads(threads, by_did, label)}
        end
      end
    end
  end

  defp blank_to(v, fallback) when v in [nil, ""], do: fallback
  defp blank_to(v, _), do: v
end
