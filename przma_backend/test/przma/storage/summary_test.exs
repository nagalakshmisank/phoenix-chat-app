defmodule Przma.Storage.SummaryTest do
  use ExUnit.Case, async: true

  alias Przma.Storage.Summary

  @gb 1_073_741_824

  test "storage tab numbers for an individual user" do
    profile = %{plan: "individual", quota_bytes: 5 * @gb, used_bytes: 1 * @gb}
    catalogue = %{private_count: 12, public_count: 3}

    s = Summary.build(profile, catalogue)
    assert s.plan == "individual"
    assert s.free_bytes == 4 * @gb
    assert s.used_percent == 20.0
    assert s.private_files == 12
    assert s.business_files == 0
    assert s.upgrade_plans == ["family", "business"]
  end

  test "old plan name premium shows as family, can only upgrade to business" do
    s = Summary.build(%{plan: "premium", quota_bytes: 10 * @gb, used_bytes: 0}, %{})
    assert s.plan == "family"
    assert s.upgrade_plans == ["business"]
  end

  test "percent never goes over 100 and is 0 without a quota" do
    assert Summary.percent(12, 10) == 100.0
    assert Summary.percent(5, 0) == 0.0
  end
end
