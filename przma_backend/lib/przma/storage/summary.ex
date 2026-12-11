defmodule Przma.Storage.Summary do
  @moduledoc """
  Everything the Storage tab shows, in one call (GraphQL `myStorage`):

      plan                 individual | family | business
      quota / used / free  bytes, and used_percent (0.0 - 100.0)
      file counts          private / public / business (from the index table)
      upgrade_plans        bigger plans the user can buy

  Data comes from two places that already exist:
    * the access profile (Przma.Authz.profile/1): plan, quota, used bytes
    * the index table   (Przma.CommonsCas.Catalogue.get/1): file counts
  """

  alias Przma.Authz.PlanChange

  def for_did(did) do
    with {:ok, %{} = profile} <- Przma.Authz.profile(did) do
      catalogue =
        case Przma.CommonsCas.Catalogue.get(did) do
          {:ok, %{} = row} -> row
          _ -> %{}
        end

      {:ok, build(profile, catalogue)}
    else
      {:ok, nil} -> {:error, :not_registered}
      err -> err
    end
  end

  @doc "Pure: profile + catalogue row -> summary map."
  def build(profile, catalogue) do
    quota = get(profile, :quota_bytes) || 0
    used = get(profile, :used_bytes) || 0
    plan = PlanChange.normalize(get(profile, :plan) || "individual")

    %{
      plan: plan,
      quota_bytes: quota,
      used_bytes: used,
      free_bytes: max(quota - used, 0),
      used_percent: percent(used, quota),
      private_files: get(catalogue, :private_count) || 0,
      public_files: get(catalogue, :public_count) || 0,
      business_files: get(catalogue, :business_count) || 0,
      upgrade_plans: Enum.filter(PlanChange.self_service_plans(), &PlanChange.upgrade?(plan, &1))
    }
  end

  @doc "used / quota as a percentage with one decimal; 0.0 when there is no quota."
  def percent(_used, quota) when quota in [0, nil], do: 0.0
  def percent(used, quota), do: Float.round(min(used / quota * 100, 100.0), 1)

  defp get(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, to_string(key))
  defp get(_, _), do: nil
end
