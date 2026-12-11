defmodule Przma.Authz.Repo.Migrations.IndividualFamilyPlans do
  @moduledoc """
  Plans are renamed for users:

      free    -> individual   (same quota, role and features: 5 GB, basic_user)
      premium -> family       (same quota, role and features: 10 GB, privileged_user)
      business stays business

  The old rows are kept (accounts, workspaces and audit rows point at them)
  but set active = false, so nobody can be moved onto them again.

  Also adds przma_authz.subscriptions: one row per paid period. Moving UP
  to family or business (changeMyPlan) needs an active paid row
  (status 'paid' and paid_until in the future).
  """
  use Ecto.Migration

  def up do
    # 1. new plan rows, copied from the old ones
    execute """
    INSERT INTO przma_authz.plans (code, name, storage_tier, storage_quota_bytes, default_role, active)
    SELECT 'individual', 'Individual', storage_tier, storage_quota_bytes, default_role, true
      FROM przma_authz.plans WHERE code = 'free'
    ON CONFLICT (code) DO NOTHING
    """

    execute """
    INSERT INTO przma_authz.plans (code, name, storage_tier, storage_quota_bytes, default_role, active)
    SELECT 'family', 'Family', storage_tier, storage_quota_bytes, default_role, true
      FROM przma_authz.plans WHERE code = 'premium'
    ON CONFLICT (code) DO NOTHING
    """

    # 2. same features as the old plans
    execute """
    INSERT INTO przma_authz.plan_features (plan_code, feature_code)
    SELECT 'individual', feature_code FROM przma_authz.plan_features WHERE plan_code = 'free'
    ON CONFLICT DO NOTHING
    """

    execute """
    INSERT INTO przma_authz.plan_features (plan_code, feature_code)
    SELECT 'family', feature_code FROM przma_authz.plan_features WHERE plan_code = 'premium'
    ON CONFLICT DO NOTHING
    """

    # 3. move existing users and their personal workspaces
    execute "UPDATE przma_authz.accounts   SET plan_code = 'individual', updated_at = now() WHERE plan_code = 'free'"
    execute "UPDATE przma_authz.accounts   SET plan_code = 'family',     updated_at = now() WHERE plan_code = 'premium'"
    execute "UPDATE przma_authz.workspaces SET plan_code = 'individual' WHERE plan_code = 'free'"
    execute "UPDATE przma_authz.workspaces SET plan_code = 'family'     WHERE plan_code = 'premium'"

    # 4. old plans can no longer be chosen
    execute "UPDATE przma_authz.plans SET active = false WHERE code IN ('free', 'premium')"

    # 5. paid periods
    execute """
    CREATE TABLE IF NOT EXISTS przma_authz.subscriptions (
      id           bigserial PRIMARY KEY,
      did          text NOT NULL,
      plan_code    text NOT NULL REFERENCES przma_authz.plans(code),
      status       text NOT NULL DEFAULT 'paid' CHECK (status IN ('paid', 'cancelled', 'refunded')),
      paid_from    timestamptz NOT NULL DEFAULT now(),
      paid_until   timestamptz NOT NULL,
      payment_ref  text,
      recorded_by  text NOT NULL,
      created_at   timestamptz NOT NULL DEFAULT now()
    )
    """

    execute "CREATE INDEX IF NOT EXISTS subscriptions_did_plan_idx ON przma_authz.subscriptions (did, plan_code, paid_until DESC)"
  end

  def down do
    execute "UPDATE przma_authz.plans SET active = true WHERE code IN ('free', 'premium')"
    execute "UPDATE przma_authz.accounts   SET plan_code = 'free'    WHERE plan_code = 'individual'"
    execute "UPDATE przma_authz.accounts   SET plan_code = 'premium' WHERE plan_code = 'family'"
    execute "UPDATE przma_authz.workspaces SET plan_code = 'free'    WHERE plan_code = 'individual'"
    execute "UPDATE przma_authz.workspaces SET plan_code = 'premium' WHERE plan_code = 'family'"
    execute "UPDATE przma_authz.plans SET active = false WHERE code IN ('individual', 'family')"
    # subscriptions table is kept (payment history must never be lost)
  end
end
