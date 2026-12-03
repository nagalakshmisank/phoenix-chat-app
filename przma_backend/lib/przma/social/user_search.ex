defmodule Przma.Social.UserSearch do
  @moduledoc """
  "Find people" for the PRZMA app (GraphQL `searchUsers`): all ACTIVE
  PRZMA users, searchable by username, with the caller's follow state for
  each, so the app can show Follow / Requested / Following (like Instagram).

  Source:
    * przma_authz.accounts  — who exists and is active (registered and not
      suspended). Users who never finished registration, suspended and
      deleted accounts never appear.
    * shared directory      — nickname, display name, avatar
                              (Przma.Social.Directory, cached).
    * caller's own database — follow state (Przma.Social.Follows).

  Paging by username: pass the last `nickname` of a page as `after`.
  At most 50 users per call; the API is rate limited (30 calls a minute),
  so the user list cannot be copied in bulk.
  """

  alias Przma.Authz.Db
  alias Przma.Social.{Directory, Follows}

  @max_limit 50

  @spec search(String.t(), String.t() | nil, keyword()) :: {:ok, [map()]} | {:error, term()}
  def search(me, query, opts \\ []) do
    q = query |> to_string() |> String.trim() |> String.downcase()
    limit = (opts[:limit] || 20) |> max(1) |> min(@max_limit)
    after_name = opts[:after]

    sql = """
    SELECT did, username
      FROM przma_authz.accounts
     WHERE status = 'active'
       AND ($1 = '' OR lower(username) LIKE $2 ESCAPE '\\')
       AND ($3::text IS NULL OR username > $3)
     ORDER BY username
     LIMIT $4
    """

    with {:ok, rows} <- Db.all(sql, [q, "%" <> escape_like(q) <> "%", after_name, limit]) do
      following = follow_states(me)
      followers = follower_set(me)
      {:ok, Enum.map(rows, &card(&1, me, following, followers))}
    end
  end

  # ── private ──────────────────────────────────────────────────────────

  defp card(%{did: did, username: username}, me, following, followers) do
    account =
      case Directory.account(did) do
        {:ok, a} -> a
        _ -> %{}
      end

    %{
      did: did,
      nickname: account["nickname"] || username,
      display_name: account["display_name"] || account["nickname"] || username,
      avatar_cid: account["avatar_cid"],
      is_me: did == me,
      follow_status: follow_state(Map.get(following, did)),
      follows_me: MapSet.member?(followers, did)
    }
  end

  # none | requested | following, from the caller's own following documents
  defp follow_state("active"), do: "following"
  defp follow_state("requested"), do: "requested"
  defp follow_state(_), do: "none"

  defp follow_states(me) do
    case Follows.following_all(me) do
      {:ok, rows} -> Map.new(rows, &{&1["target_did"], &1["follow_status"]})
      _ -> %{}
    end
  end

  defp follower_set(me) do
    case Follows.followers(me) do
      {:ok, rows} -> MapSet.new(rows, & &1["follower_did"])
      _ -> MapSet.new()
    end
  end

  defp escape_like(text), do: String.replace(text, ~r/([\\%_])/, "\\\\\\1")
end
