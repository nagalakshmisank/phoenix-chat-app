defmodule Przma.Chat.Presence do
  @moduledoc """
  Online / last seen / typing rules, like a real chat app.

    * online    = at least one device has the websocket open (chat
                  channel or GraphQL subscription). Phoenix Presence, in
                  memory, live.
    * last seen = when the last device went offline (przma_chat.last_seen;
                  before the first disconnect: the last API call).
    * who sees  = only people the user knows: the viewer is the user's
                  contact, or the user has a direct chat with the viewer
                  (checked in the USER's own vault, so the user decides).
    * privacy   = Przma.Chat.Privacy: online / last seen "contacts" or
                  "nobody"; hiding last seen is mutual.
  """

  alias Przma.Chat.{Privacy, Threads}
  alias Przma.Social.{Contacts, Key}

  @max_dids 50

  def can_see?(viewer, viewer) when is_binary(viewer), do: true

  def can_see?(viewer, target) when is_binary(viewer) and is_binary(target) do
    match?({:ok, _}, Contacts.get(target, viewer)) or
      match?({:ok, _}, Threads.get(target, Key.dm_thread(viewer)))
  end

  def can_see?(_viewer, _target), do: false

  @doc "Status of each DID the viewer asked for (at most 50)."
  def statuses(viewer, dids) when is_list(dids) do
    dids = Enum.uniq(dids)

    if length(dids) > @max_dids,
      do: {:error, :too_many_dids},
      else: {:ok, Enum.map(dids, &status(viewer, &1))}
  end

  @doc "One user's status as `viewer` may see it."
  def status(viewer, did) do
    if can_see?(viewer, did) do
      self? = viewer == did
      devices = if self? or Privacy.shows_online?(did), do: PRZMAWeb.Presence.device_count(did), else: 0
      show_last_seen = self? or (Privacy.shows_last_seen?(did) and Privacy.shows_last_seen?(viewer))

      %{
        did: did,
        online: devices > 0,
        devices: devices,
        visible: true,
        last_seen_at: if(devices == 0 and show_last_seen, do: Privacy.last_seen(did))
      }
    else
      %{did: did, online: false, devices: 0, visible: false, last_seen_at: nil}
    end
  end

  @doc "Sends a typing on/off event to `to_did` (nothing is stored)."
  def set_typing(me, to_did, typing) do
    cond do
      me == to_did ->
        {:error, :cannot_message_yourself}

      not can_see?(me, to_did) ->
        {:error, :not_allowed}

      true ->
        PRZMAWeb.Presence.publish_typing(to_did, %{
          from_did: me,
          thread_key: Key.dm_thread(me),
          typing: typing,
          at: DateTime.to_iso8601(DateTime.utc_now())
        })
    end
  end
end
