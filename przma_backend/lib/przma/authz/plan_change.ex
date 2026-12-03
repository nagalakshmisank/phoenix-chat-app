defmodule Przma.Authz.PlanChange do
  @moduledoc """
  Self-service plan change (GraphQL `changeMyPlan`, scope profile:rw,
  5 calls a minute).

  Today there is no payment or approval step: the caller's own plan is
  switched at once, with exactly the same effect as `adminSetPlan` for
  that user (Przma.Authz.Admin.set_plan/4): plan role, storage quota,
  plan features, storage tier, and the audit row `plan.changed`
  (after.source = "self_service", actor = the user).

  When payment or approval is added later, only change_my_plan/2 below
  changes (for example: create a checkout or an approval request and
  return its status instead of calling Admin.set_plan right away). The
  GraphQL field, its rule in Przma.Authz.Endpoints and the result type
  stay the same.
  """

  alias Przma.Authz.{Admin, Db}

  # Plans a user may pick for themselves. Kept explicit so that a new
  # internal plan in przma_authz.plans is never self-selectable by accident.
  @self_service_plans ["free", "premium", "business"]

  def self_service_plans, do: @self_service_plans

  @doc """
  Switches the caller's own plan. Returns %{did, plan, role, storage} like
  adminSetPlan. Picking the plan you already have changes nothing (no
  audit row, no storage step) and returns storage = "no change".
  """
  @spec change_my_plan(String.t(), String.t()) :: {:ok, map()} | {:error, atom()}
  def change_my_plan(did, plan) when is_binary(did) and is_binary(plan) do
    plan = plan |> String.trim() |> String.downcase()

    with true <- plan in @self_service_plans || {:error, :unknown_plan},
         {:ok, current} <- current_plan(did) do
      if current.plan_code == plan do
        {:ok, %{did: did, plan: plan, role: current.default_role, storage: "no change"}}
      else
        # ── the step that changes when payment / approval exists ──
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
