defmodule Przma.Circle.InviteLinks do
  @moduledoc """
  Shareable join links for a circle (owner / admin), like WhatsApp group
  links:

      createCircleInviteLink(circleId, expiresInHours, maxUses, asAudience)
          -> { code, url: "{PRZMA_APP_URL}/join/{code}", expiresAt, maxUses, uses, asAudience }
      circleInviteLinks(circleId)        the circle's links (owner / admin)
      revokeCircleInviteLink(circleId, code)
      circleInvitePreview(code)          what the link opens, BEFORE joining (any signed-in user)
      joinCircle(inviteCode: code)       unchanged API; now also checks expiry / uses

  Where it is stored:

      shared directory   circle:public:invites:{code}       circle_id, owner_did, status, kind "link",
                                                            expires_at, max_uses, uses, as_audience
      owner's database   circle:private:join_links:{circle_id}_{code}    the owner's list of links

  The circle's original invite code (created with the circle) keeps
  working as before: no expiry, no use limit.

  Rules:
    * only owner / admin (permission "add_member") create, list, revoke;
    * expiry 1 hour .. 30 days (default 7 days); max uses 1 .. 10000 or unlimited;
    * as_audience = everyone joining through this link joins read-only;
    * "join approval required" on the circle still applies: the joiner
      becomes a pending request that the owner / admin approves.
  The use limit is checked before the join and counted after it, so two
  people joining at the same moment can take the last use together.
  """

  alias Przma.AppLinks
  alias Przma.Circle.{Circles, Members}
  alias Przma.Social.{Directory, Key, Store}

  # Owner copy of each link. Table name join_links (registered in
  # config :doc_store_tables). "invite_links" is NOT used: an early test
  # wrote it with the wrong adapter, so that S3 path holds a non doc-store table.
  @table "join_links"

  @default_hours 168
  @max_hours 720
  @max_uses 10_000

  def create(%{did: did}, circle_id, opts \\ %{}) do
    hours = (opts[:expires_in_hours] || @default_hours) |> max(1) |> min(@max_hours)
    max_uses = if is_integer(opts[:max_uses]) and opts[:max_uses] > 0, do: min(opts[:max_uses], @max_uses), else: nil
    as_audience = opts[:as_audience] == true

    with {:ok, %{owner: owner, circle: circle}} <- Members.authorize(did, circle_id, "add_member"),
         :ok <- check(not as_audience or circle["allow_audience"] != false, :audience_not_allowed) do
      now = System.os_time(:microsecond)
      code = Key.invite_code()

      fields = %{
        "circle_id" => circle_id,
        "owner_did" => owner,
        "kind" => "link",
        "expires_at" => now + hours * 3_600_000_000,
        "max_uses" => max_uses,
        "uses" => 0,
        "as_audience" => as_audience,
        "created_by" => did,
        "link_created_at" => now
      }

      with :ok <- Directory.put_invite_link(code, fields),
           :ok <- Store.put(owner, "circle", @table, link_id(circle_id, code), Map.merge(fields, %{"code" => code, "status" => "active"})) do
        {:ok, view(code, Map.put(fields, "status", "active"))}
      end
    end
  end

  def list(did, circle_id) do
    with {:ok, %{owner: owner}} <- Members.authorize(did, circle_id, "add_member"),
         {:ok, rows} <- Store.list(owner, "circle", @table, prefix: circle_id <> "_", limit: 1000) do
      {:ok,
       rows
       |> Enum.map(fn row ->
         # uses / status are counted in the directory row
         live = case Directory.invite_row(row["code"]) do
           {:ok, d} -> d
           _ -> %{}
         end

         view(row["code"], Map.merge(row, Map.take(live, ["uses", "status"])))
       end)
       |> Enum.sort_by(& &1.created_at, :desc)}
    end
  end

  def revoke(%{did: did}, circle_id, code) do
    with {:ok, %{owner: owner}} <- Members.authorize(did, circle_id, "add_member"),
         {:ok, %{"circle_id" => ^circle_id} = row} <- Store.get(owner, "circle", @table, link_id(circle_id, code)),
         :ok <- Directory.close_invite(code),
         :ok <- Store.put(owner, "circle", @table, link_id(circle_id, code), %{"status" => "revoked"}) do
      {:ok, view(code, Map.put(row, "status", "revoked"))}
    else
      {:ok, _} -> {:error, :invite_not_found}
      {:error, :not_found} -> {:error, :invite_not_found}
      err -> err
    end
  end

  @doc "What a code opens, for someone who is not a member yet."
  def preview(code) do
    with {:ok, %{"circle_id" => circle_id, "owner_did" => owner} = invite} <- Directory.invite(code),
         :ok <- check_valid(invite),
         {:ok, circle} <- Circles.get(owner, circle_id) do
      {:ok,
       %{
         code: code,
         circle_id: circle_id,
         name: circle["name"],
         visibility: circle["visibility"],
         member_count: circle["member_count"] || 0,
         audience_count: circle["audience_count"] || 0,
         join_approval_required: circle["join_approval_required"] != false,
         as_audience: invite["as_audience"] == true,
         expires_at: invite["expires_at"],
         owner_name: Directory.display_name(owner)
       }}
    end
  end

  @doc "Called by Members.join: is this code still usable? (plain circle codes always are)"
  def check_valid(%{"kind" => "link"} = invite) do
    now = System.os_time(:microsecond)

    cond do
      is_integer(invite["expires_at"]) and invite["expires_at"] <= now -> {:error, :invite_expired}
      is_integer(invite["max_uses"]) and (invite["uses"] || 0) >= invite["max_uses"] -> {:error, :invite_used_up}
      true -> :ok
    end
  end

  def check_valid(_invite), do: :ok

  @doc "Counts one join through a link (no-op for plain circle codes)."
  def used(code, %{"kind" => "link"}), do: Directory.invite_used(code)
  def used(_code, _invite), do: :ok

  # ── private ──────────────────────────────────────────────────────────

  defp link_id(circle_id, code), do: circle_id <> "_" <> code

  defp view(code, row) do
    %{
      code: code,
      url: AppLinks.join_url(code),
      circle_id: row["circle_id"],
      expires_at: row["expires_at"],
      max_uses: row["max_uses"],
      uses: row["uses"] || 0,
      as_audience: row["as_audience"] == true,
      status: row["status"] || "active",
      created_by: row["created_by"],
      created_at: row["link_created_at"] || row["created_at"] || 0
    }
  end

  defp check(true, _reason), do: :ok
  defp check(false, reason), do: {:error, reason}
end