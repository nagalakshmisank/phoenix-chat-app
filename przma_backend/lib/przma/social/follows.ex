defmodule Przma.Social.Follows do
  @moduledoc """
  Following a person, with approval: EVERY follow starts as a request and
  becomes active only when the person being followed accepts it (the
  owner of the account decides who follows them).

      follower's database   social:private:following:{target_key}   "I follow X"   (my view)
      target's database     chat:private:inbox:follow-{follower_key} "X follows me" (their view)

  follow_status on both documents:

      requested   follow request sent, waiting for the target
      active      accepted: the follower appears in followers / following
      denied      the target refused the request
      cancelled   the follower withdrew the request
      removed     unfollowed, or the target removed the follower

  The follower writes their own `following` document; the target's side
  is an inbox item delivered by Przma.Chat.Delivery with a FIXED record id
  (one per follower), so the target's inbox doubles as the follower list
  and every change simply updates the same item.

  Accept / deny / remove are done by the TARGET. They update the target's
  own inbox item and the follower's `following` document. That second
  write goes into the follower's database; it is done only after the
  target's own inbox shows a request from that follower, so a user can
  only ever change the follow state of someone who asked to follow them.

  Contact suggestions = active followers that are not contacts yet and
  were not dismissed.
  """

  alias Przma.Chat.Delivery
  alias Przma.Notify.Notifications
  alias Przma.Social.{Contacts, Directory, Key, Store}

  @thread "follow"

  # ── follower side ────────────────────────────────────────────────────

  @doc "Sends a follow request. Repeating it while it is pending changes nothing."
  def follow(%{did: me}, target_did) do
    with :ok <- check(target_did != me, :cannot_follow_yourself),
         {:ok, target} <- Directory.account(target_did) do
      case my_status(me, target_did) do
        "active" ->
          {:error, :already_following}

        "requested" ->
          {:ok, following_view(target_did, target, "requested", nil)}

        _ ->
          request(me, target_did, target)
      end
    end
  end

  @doc "Withdraws a pending follow request."
  def cancel_request(%{did: me}, target_did) do
    case my_status(me, target_did) do
      "requested" ->
        with :ok <- Store.put(me, "social", "following", Key.did_key(target_did), %{"follow_status" => "cancelled"}) do
          deliver_record(me, target_did, "cancelled")
          {:ok, %{"target_did" => target_did, "follow_status" => "cancelled"}}
        end

      _ ->
        {:error, :no_pending_request}
    end
  end

  def unfollow(%{did: me}, target_did) do
    with {:ok, %{"follow_status" => "active"}} <- Store.get(me, "social", "following", Key.did_key(target_did)),
         :ok <- Store.put(me, "social", "following", Key.did_key(target_did), %{"follow_status" => "removed"}) do
      deliver_record(me, target_did, "removed")
      {:ok, %{"target_did" => target_did, "follow_status" => "removed"}}
    else
      {:ok, _} -> {:error, :not_following}
      {:error, :not_found} -> {:error, :not_following}
      err -> err
    end
  end

  # ── target side (the account owner decides) ──────────────────────────

  @doc "Follow requests waiting for MY answer, newest first."
  def requests(me) do
    with {:ok, rows} <- Store.list(me, "chat", "inbox", prefix: Key.thread_prefix(@thread), limit: 1000) do
      {:ok,
       rows
       |> Enum.filter(&(&1["follow_status"] == "requested"))
       |> Enum.sort_by(&(&1["sent_at"] || 0), :desc)
       |> Enum.map(&follower_view/1)}
    end
  end

  @doc "Accepts a follow request: the requester becomes my follower."
  def approve(%{did: me}, requester_did) do
    with {:ok, %{"follow_status" => "requested"}} <- Store.get(me, "chat", "inbox", record(requester_did)),
         now = System.os_time(:microsecond),
         :ok <- Store.put(me, "chat", "inbox", record(requester_did), %{"follow_status" => "active", "approved_at" => now}),
         :ok <-
           Store.put(requester_did, "social", "following", Key.did_key(me), %{
             "follow_status" => "active",
             "followed_at" => now
           }) do
      Notifications.send([requester_did], me, "FollowAccepted", "follow", "#{name(me)} accepted your follow request", %{
        "subject_did" => me
      })

      follower(me, requester_did)
    else
      {:ok, _} -> {:error, :no_pending_request}
      {:error, :not_found} -> {:error, :no_pending_request}
      err -> err
    end
  end

  @doc "Refuses a follow request. The requester is not told; they may ask again later."
  def deny(%{did: me}, requester_did) do
    with {:ok, %{"follow_status" => "requested"}} <- Store.get(me, "chat", "inbox", record(requester_did)),
         :ok <- Store.put(me, "chat", "inbox", record(requester_did), %{"follow_status" => "denied"}),
         :ok <- Store.put(requester_did, "social", "following", Key.did_key(me), %{"follow_status" => "denied"}) do
      {:ok, %{"follower_did" => requester_did, "follow_status" => "denied", "dismissed" => false, "followed_at" => nil}}
    else
      {:ok, _} -> {:error, :no_pending_request}
      {:error, :not_found} -> {:error, :no_pending_request}
      err -> err
    end
  end

  @doc "Removes one of my active followers."
  def remove_follower(%{did: me}, follower_did) do
    with {:ok, %{"follow_status" => "active"}} <- Store.get(me, "chat", "inbox", record(follower_did)),
         :ok <- Store.put(me, "chat", "inbox", record(follower_did), %{"follow_status" => "removed"}),
         :ok <- Store.put(follower_did, "social", "following", Key.did_key(me), %{"follow_status" => "removed"}) do
      {:ok, %{"follower_did" => follower_did, "follow_status" => "removed", "dismissed" => false, "followed_at" => nil}}
    else
      {:ok, _} -> {:error, :not_a_follower}
      {:error, :not_found} -> {:error, :not_a_follower}
      err -> err
    end
  end

  # ── lists ────────────────────────────────────────────────────────────

  @doc "People the caller follows (accepted only)."
  def following(me) do
    with {:ok, rows} <- following_all(me) do
      {:ok, Enum.filter(rows, &(&1["follow_status"] == "active"))}
    end
  end

  @doc "Follow requests the caller has sent that are still waiting."
  def sent_requests(me) do
    with {:ok, rows} <- following_all(me) do
      {:ok, Enum.filter(rows, &(&1["follow_status"] == "requested"))}
    end
  end

  @doc "Every `following` document of the caller, any status (used by user search)."
  def following_all(me), do: Store.list(me, "social", "following", limit: 1000)

  @doc "People who follow the caller (accepted only)."
  def followers(me) do
    with {:ok, rows} <- Store.list(me, "chat", "inbox", prefix: Key.thread_prefix(@thread), limit: 1000) do
      {:ok, rows |> Enum.filter(&(&1["follow_status"] == "active")) |> Enum.map(&follower_view/1)}
    end
  end

  def follower(me, follower_did) do
    with {:ok, row} <- Store.get(me, "chat", "inbox", record(follower_did)), do: {:ok, follower_view(row)}
  end

  @doc "Followers the caller could add as contacts."
  def suggestions(me) do
    with {:ok, followers} <- followers(me),
         {:ok, contacts} <- Contacts.list(me) do
      known = MapSet.new(contacts, & &1["contact_did"])

      {:ok, Enum.reject(followers, &(&1["dismissed"] == true or MapSet.member?(known, &1["follower_did"])))}
    end
  end

  def dismiss_suggestion(%{did: me}, follower_did) do
    with {:ok, _} <- Store.get(me, "chat", "inbox", record(follower_did)),
         :ok <- Store.put(me, "chat", "inbox", record(follower_did), %{"dismissed" => true}) do
      {:ok, %{"follower_did" => follower_did, "dismissed" => true}}
    end
  end

  # ── private ──────────────────────────────────────────────────────────

  defp request(me, target_did, target) do
    now = System.os_time(:microsecond)

    with :ok <-
           Store.put(me, "social", "following", Key.did_key(target_did), %{
             "target_did" => target_did,
             "nickname" => target["nickname"],
             "follow_status" => "requested",
             "requested_at" => now
           }),
         {:ok, %{failed: []}} <- deliver_record(me, target_did, "requested") do
      Notifications.send([target_did], me, "FollowRequest", "follow", "#{name(me)} wants to follow you", %{
        "subject_did" => me
      })

      {:ok, following_view(target_did, target, "requested", nil)}
    else
      {:ok, %{failed: _}} -> {:error, :unknown_user}
      err -> err
    end
  end

  defp my_status(me, target_did) do
    case Store.get(me, "social", "following", Key.did_key(target_did)) do
      {:ok, %{"follow_status" => status}} -> status
      _ -> nil
    end
  end

  defp deliver_record(follower, target, follow_status) do
    item = %{
      "msg_id" => Key.message_id(),
      "activity_type" => "Follow",
      "category" => "follow",
      "actor_did" => follower,
      "follow_status" => follow_status,
      "sent_at" => System.os_time(:microsecond)
    }

    Delivery.deliver([target], item, thread: @thread, record: record(follower), count: false)
  end

  defp record(follower_did), do: Key.record(@thread, Key.did_key(follower_did))

  defp following_view(target_did, target, status, at) do
    %{"target_did" => target_did, "nickname" => target["nickname"], "follow_status" => status, "followed_at" => at}
  end

  defp follower_view(row) do
    %{
      "follower_did" => row["actor_did"],
      "follow_status" => row["follow_status"],
      "dismissed" => row["dismissed"] == true,
      "followed_at" => row["approved_at"] || row["sent_at"]
    }
  end

  defp name(did), do: Directory.display_name(did)

  defp check(true, _reason), do: :ok
  defp check(false, reason), do: {:error, reason}
end
