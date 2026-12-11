defmodule Przma.Authz.PlanChange do
  @moduledoc """
  Self-service plan change (GraphQL `changeMyPlan`, scope profile:rw,
  5 calls a minute).

  Plans, smallest to biggest:

      individual  (was "free":    5 GB, basic_user)
      family      (was "premium": 10 GB, privileged_user)
      business    (200 GB, business_user)

  Rules:
    * moving DOWN (or to the same plan) is always allowed, no payment;
    * moving UP needs an active paid subscription for the target plan
      (Przma.Authz.Subscriptions, recorded by an admin until a payment
      gateway exists), otherwise {:error, :payment_required};
    * old names are still accepted: free -> individual, premium -> family,
      basic -> individual.

  The actual switch is Przma.Authz.Admin.set_plan/4 (role, quota,
  features, storage tier, audit row "plan.changed").
  """

  alias Przma.Authz.{Admin, Db, Subscriptions}

  @plans ["individual", "family", "business"]
  @rank %{"individual" => 1, "family" => 2, "business" => 3}
  @aliases %{"free" => "individual", "basic" => "individual", "premium" => "family"}

  def self_service_plans, do: @plans
  @doc "Plans that cost money (moving onto them needs a payment)."
  def paid_plans, do: ["family", "business"]

  @doc "Lower-case, trimmed, old names mapped to new ones."
  @spec normalize(String.t()) :: String.t()
  def normalize(plan) when is_binary(plan) do
    plan = plan |> String.trim() |> String.downcase()
    Map.get(@aliases, plan, plan)
  end

  @doc "Is `target` a bigger plan than `current` (so payment is needed)?"
  @spec upgrade?(String.t(), String.t()) :: boolean()
  def upgrade?(current, target) do
    Map.get(@rank, normalize(target), 0) > Map.get(@rank, normalize(current), 0)
  end

  @doc """
  Switches the caller's own plan. Returns %{did, plan, role, storage} like
  adminSetPlan. Picking the plan you already have changes nothing.
  """
  @spec change_my_plan(String.t(), String.t()) :: {:ok, map()} | {:error, atom()}
  def change_my_plan(did, plan) when is_binary(did) and is_binary(plan) do
    plan = normalize(plan)

    with true <- plan in @plans || {:error, :unknown_plan},
         {:ok, current} <- current_plan(did) do
      current_code = normalize(current.plan_code || "individual")

      cond do
        current_code == plan ->
          {:ok, %{did: did, plan: plan, role: current.default_role, storage: "no change"}}

        upgrade?(current_code, plan) and not Subscriptions.active?(did, plan) ->
          {:error, :payment_required}

        true ->
          Admin.set_plan(did, did, plan, source: "self_service")
      end
    end
  end

  def change_my_plan(_did, _plan), do: {:error, :unknown_plan}

  defp current_plan(did) do
    case Db.one(
           """
           SELECT a.plan_code, p.default_role
             FROM przma_authz.accounts a
             LEFT JOIN przma_authz.plans p ON p.code = a.plan_code
            WHERE a.did = $1
           """,
           [did]
         ) do
      {:ok, %{} = row} -> {:ok, row}
      {:ok, nil} -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end
end
