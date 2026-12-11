defmodule Przma.Authz.PlanChangeTest do
  use ExUnit.Case, async: true

  alias Przma.Authz.PlanChange

  describe "normalize/1 – old plan names still work" do
    test "free and basic become individual" do
      assert PlanChange.normalize("free") == "individual"
      assert PlanChange.normalize("basic") == "individual"
    end

    test "premium becomes family" do
      assert PlanChange.normalize("premium") == "family"
    end

    test "new names, extra spaces and capitals" do
      assert PlanChange.normalize("  Business ") == "business"
      assert PlanChange.normalize("FAMILY") == "family"
    end
  end

  describe "upgrade?/2 – moving up needs payment" do
    test "individual -> family and family -> business are upgrades" do
      assert PlanChange.upgrade?("individual", "family")
      assert PlanChange.upgrade?("family", "business")
      assert PlanChange.upgrade?("individual", "business")
    end

    test "moving down or staying is not an upgrade" do
      refute PlanChange.upgrade?("business", "family")
      refute PlanChange.upgrade?("family", "individual")
      refute PlanChange.upgrade?("family", "family")
    end

    test "old names are compared like new ones" do
      assert PlanChange.upgrade?("free", "premium")
      refute PlanChange.upgrade?("premium", "family")
    end
  end

  test "only family and business cost money" do
    assert PlanChange.paid_plans() == ["family", "business"]
    assert PlanChange.self_service_plans() == ["individual", "family", "business"]
  end
end
