defmodule Przma.Authz.Subscriptions do
  @moduledoc """
  Paid periods for a plan (table przma_authz.subscriptions).

  Until a payment gateway is connected, an admin records a payment with
  adminRecordSubscription (after checking the money arrived). Recording
  a payment also moves the user onto that plan right away.

      changeMyPlan("family")   individual -> family needs an active paid row
      changeMyPlan("individual")  moving down is always allowed (no payment)

  "Active" = status 'paid' and paid_until later than now.
  """

  alias Przma.Authz.{Admin, Db, PlanChange, Telemetry}

  @max_months 36

  @doc "Is there an active paid period for this plan?"
  @spec active?(String.t(), String.t()) :: boolean()
  def active?(did, plan) do
    case Db.one(
           """
           SELECT 1 AS ok FROM przma_authz.subscriptions
            WHERE did = $1 AND plan_code = $2 AND status = 'paid' AND paid_until > now()
            LIMIT 1
           """,
           [did, plan]
         ) do
      {:ok, %{}} -> true
      _ -> false
    end
  end

  @doc "Admin: record a payment of `months` for `plan`, then switch the user to that plan."
  def record(admin_did, did, plan, months, payment_ref) do
    plan = PlanChange.normalize(plan)

    with :ok <- check(plan in PlanChange.paid_plans(), :not_a_paid_plan),
         :ok <- check(is_integer(months) and months in 1..@max_months, :invalid_months),
         {:ok, %{} = row} <-
           Db.one(
             """
             INSERT INTO przma_authz.subscriptions (did, plan_code, status, paid_until, payment_ref, recorded_by)
             VALUES ($1, $2, 'paid', now() + make_interval(months => $3::int), $4, $5)
             RETURNING id, did, plan_code, status, paid_from, paid_until, payment_ref
             """,
             [did, plan, months, payment_ref, admin_did]
           ),
         :ok <-
           Telemetry.audit_now(%{
             actor: admin_did,
             action: "subscription.recorded",
             target_type: "account",
             target_id: did,
             after: %{plan: plan, months: months, payment_ref: payment_ref, subscription_id: row.id}
           }),
         {:ok, _} <- Admin.set_plan(admin_did, did, plan, source: "subscription") do
      {:ok, view(row)}
    end
  end

  @doc "A user's payment history, newest first."
  def list(did) do
    with {:ok, rows} <-
           Db.all(
             """
             SELECT id, did, plan_code, status, paid_from, paid_until, payment_ref
               FROM przma_authz.subscriptions WHERE did = $1 ORDER BY paid_until DESC LIMIT 100
             """,
             [did]
           ) do
      {:ok, Enum.map(rows, &view/1)}
    end
  end

  defp view(row) do
    %{
      id: row.id,
      did: row.did,
      plan: row.plan_code,
      status: row.status,
      paid_from: iso(row.paid_from),
      paid_until: iso(row.paid_until),
      payment_ref: row.payment_ref,
      active: row.status == "paid" and DateTime.compare(to_dt(row.paid_until), DateTime.utc_now()) == :gt
    }
  end

  defp to_dt(%DateTime{} = d), do: d
  defp to_dt(%NaiveDateTime{} = n), do: DateTime.from_naive!(n, "Etc/UTC")

  defp iso(nil), do: nil
  defp iso(v), do: v |> to_dt() |> DateTime.to_iso8601()

  defp check(true, _), do: :ok
  defp check(false, reason), do: {:error, reason}
end
