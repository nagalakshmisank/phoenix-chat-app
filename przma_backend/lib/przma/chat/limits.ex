defmodule Przma.Chat.Limits do
  @moduledoc """
  Chat limits per plan (individual / family / business), so the chat follows
  the same tiers as the authorisation scope.

      group_members   members (people who can send) in one circle
      group_audience  read-only audience in one circle
      image_mb / audio_mb / video_mb / document_mb
                      largest attachment per message

  Defaults below; each can be changed with an env var
  CHAT_<KEY>_<PLAN>, e.g. CHAT_VIDEO_MB_INDIVIDUAL=32, CHAT_GROUP_MEMBERS_BUSINESS=2000.
  The plan comes from the user's cached access profile (Przma.Authz).
  """

  @defaults %{
    "individual" => %{group_members: 50, group_audience: 500, image_mb: 16, audio_mb: 16, video_mb: 16, document_mb: 25},
    "family" => %{group_members: 256, group_audience: 5000, image_mb: 25, audio_mb: 50, video_mb: 64, document_mb: 100},
    "business" => %{
      group_members: 1024,
      group_audience: 50_000,
      image_mb: 50,
      audio_mb: 100,
      video_mb: 256,
      document_mb: 500
    }
  }

  @keys [:group_members, :group_audience, :image_mb, :audio_mb, :video_mb, :document_mb]

  @doc "All limits for the user's plan."
  def for_did(did) do
    plan = plan(did)
    Map.new(@keys, &{&1, get(plan, &1)}) |> Map.put(:plan, plan)
  end

  def get_for(did, key) when key in @keys, do: get(plan(did), key)

  @doc "Media type of a MIME type: image | audio | video | document."
  def media_type(mime) when is_binary(mime) do
    case String.split(mime, "/") do
      ["image" | _] -> "image"
      ["audio" | _] -> "audio"
      ["video" | _] -> "video"
      _ -> "document"
    end
  end

  def media_type(_), do: "document"

  @doc "Largest attachment (bytes) the user may send for a media type."
  def max_bytes(did, media_type) do
    key =
      case media_type do
        "image" -> :image_mb
        "audio" -> :audio_mb
        "video" -> :video_mb
        _ -> :document_mb
      end

    get_for(did, key) * 1024 * 1024
  end

  defp plan(did) do
    case Przma.Authz.profile(did) do
      {:ok, %{plan: plan}} when is_binary(plan) -> plan_key(plan)
      _ -> "individual"
    end
  end

  @doc "Limits key for a plan name (old names still work: free -> individual, premium -> family)."
  def plan_key(plan) do
    plan = Przma.Authz.PlanChange.normalize(plan)
    if Map.has_key?(@defaults, plan), do: plan, else: "individual"
  end

  @doc "The default limit for one plan and key (no env override)."
  def default(plan, key) when key in @keys, do: @defaults |> Map.fetch!(plan_key(plan)) |> Map.fetch!(key)

  defp get(plan, key) do
    env = "CHAT_" <> String.upcase(Atom.to_string(key)) <> "_" <> String.upcase(plan)

    case Integer.parse(System.get_env(env, "")) do
      {n, ""} when n > 0 -> n
      _ -> @defaults |> Map.fetch!(plan) |> Map.fetch!(key)
    end
  end
end
