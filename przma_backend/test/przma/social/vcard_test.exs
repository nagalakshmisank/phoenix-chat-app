defmodule Przma.Social.VCardTest do
  use ExUnit.Case, async: true

  alias Przma.Social.VCard

  test "export then import gives back the same people" do
    contacts = [
      %{"contact_did" => "did:przma:guna", "nickname" => "guna", "display_name" => "Guna R", "labels" => ["friend", "favourite"]},
      %{"contact_did" => "did:przma:teju", "nickname" => "teju", "display_name" => nil, "labels" => []}
    ]

    text = VCard.encode(contacts)
    assert text =~ "BEGIN:VCARD"
    assert text =~ "X-PRZMA-DID:did:przma:guna"
    assert text =~ "CATEGORIES:friend,favourite"

    [guna, teju] = VCard.decode(text)
    assert guna["did"] == "did:przma:guna"
    assert guna["name"] == "Guna R"
    assert guna["categories"] == ["friend", "favourite"]
    assert teju["nickname"] == "teju"
  end

  test "a phone export with extra lines and an email is read" do
    text = """
    BEGIN:VCARD
    VERSION:3.0
    FN:Ravi Kumar
    TEL;TYPE=CELL:+91 98765 43210
    item1.EMAIL;TYPE=INTERNET:Ravi@Example.com
    END:VCARD
    """

    assert [%{"name" => "Ravi Kumar", "email" => "ravi@example.com", "did" => nil}] = VCard.decode(text)
  end

  test "a card with only a phone number is skipped (cannot match a PRZMA user)" do
    text = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Only Phone\r\nTEL:12345\r\nEND:VCARD\r\n"
    assert VCard.decode(text) == []
  end

  test "commas in names survive the round trip" do
    [card] = VCard.decode(VCard.encode([%{"contact_did" => "did:przma:a", "display_name" => "Kumar, Ravi", "labels" => []}]))
    assert card["name"] == "Kumar, Ravi"
  end
end
