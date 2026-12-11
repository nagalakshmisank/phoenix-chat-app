defmodule Przma.Chat.LimitsTest do
  use ExUnit.Case, async: true

  alias Przma.Chat.Limits

  test "individual has the old free limits, family the old premium limits" do
    assert Limits.default("individual", :group_members) == 50
    assert Limits.default("family", :group_members) == 256
    assert Limits.default("business", :group_members) == 1024
  end

  test "old plan names map to the new limits" do
    assert Limits.plan_key("free") == "individual"
    assert Limits.plan_key("premium") == "family"
  end

  test "unknown plan falls back to individual" do
    assert Limits.plan_key("something_else") == "individual"
  end
end
