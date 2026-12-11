defmodule Przma.Social.ContactLabelsTest do
  use ExUnit.Case, async: true

  alias Przma.Social.Contacts

  test "favourite and business are built-in labels" do
    assert "favourite" in Contacts.system_types()
    assert "business" in Contacts.system_types()
  end

  test "labels are cleaned: lower-case, no blanks, no duplicates" do
    assert Contacts.normalize_labels(["Favourite", nil, "", "favourite", "My Clients"]) == ["favourite", "my_clients"]
  end

  test "an old row with only contact_type gets labels" do
    assert Contacts.with_labels(%{"contact_type" => "friend"})["labels"] == ["friend"]
  end

  test "contact_type and labels are merged" do
    row = %{"contact_type" => "business", "labels" => ["favourite", "business"]}
    assert Contacts.with_labels(row)["labels"] == ["business", "favourite"]
  end

  test "has_label?/2 filters, nil means no filter" do
    contact = %{"labels" => ["family"]}
    assert Contacts.has_label?(contact, "family")
    refute Contacts.has_label?(contact, "business")
    assert Contacts.has_label?(contact, nil)
  end
end
