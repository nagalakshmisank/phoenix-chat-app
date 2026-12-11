defmodule Przma.Chat.ShareTest do
  use ExUnit.Case, async: true

  alias Przma.Chat.{Messages, Share}

  describe "Chat with Family / Friends (filter_threads/3)" do
    setup do
      threads = [
        %{"thread_key" => "amma", "kind" => "dm", "peer_did" => "did:przma:amma"},
        %{"thread_key" => "ravi", "kind" => "dm", "peer_did" => "did:przma:ravi"},
        %{"thread_key" => "stranger", "kind" => "dm", "peer_did" => "did:przma:x"},
        %{"thread_key" => "c_1", "kind" => "circle", "circle_id" => "1"}
      ]

      contacts = %{
        "did:przma:amma" => %{"labels" => ["family", "favourite"]},
        "did:przma:ravi" => %{"labels" => ["friend"]}
      }

      %{threads: threads, contacts: contacts}
    end

    test "family shows only chats with family contacts", %{threads: t, contacts: c} do
      assert Enum.map(Share.filter_threads(t, c, "family"), & &1["thread_key"]) == ["amma"]
    end

    test "friend shows only friends", %{threads: t, contacts: c} do
      assert Enum.map(Share.filter_threads(t, c, "friend"), & &1["thread_key"]) == ["ravi"]
    end

    test "no label shows everything", %{threads: t, contacts: c} do
      assert length(Share.filter_threads(t, c, nil)) == 4
    end
  end

  describe "contact card" do
    test "uses display name, falls back to nickname" do
      card = Share.card_fields("did:przma:guna", %{"nickname" => "guna", "display_name" => ""})
      assert card == %{"category" => "contact_card", "card_did" => "did:przma:guna", "card_nickname" => "guna", "card_name" => "guna"}
      assert Share.card_text(card) == "Contact: guna (@guna)"
    end

    test "nickname comes from the DID when the directory has none" do
      assert Share.card_fields("did:przma:teju", %{})["card_nickname"] == "teju"
    end
  end

  describe "forward" do
    test "a forwarded copy keeps text and file and remembers the first sender" do
      msg = %{"content" => "hi", "object_cas" => "cas1", "object_name" => "a.pdf", "object_mime" => "application/pdf", "actor_did" => "did:przma:ravi"}
      attrs = Share.forward_attrs(msg)
      assert attrs.content == "hi"
      assert attrs.object_cas == "cas1"
      assert attrs.extra == %{"forwarded" => true, "forwarded_from" => "did:przma:ravi"}
    end

    test "forwarding a forwarded message keeps the ORIGINAL sender" do
      msg = %{"content" => "hi", "actor_did" => "did:przma:me", "forwarded_from" => "did:przma:ravi"}
      assert Share.forward_attrs(msg).extra["forwarded_from"] == "did:przma:ravi"
    end
  end

  describe "Messages.allowed_extra/1 – clients cannot inject other fields" do
    test "only card / forward fields pass" do
      extra = %{"forwarded" => true, "actor_did" => "did:przma:hacker", "status" => "read", "category" => "contact_card"}
      assert Messages.allowed_extra(extra) == %{"forwarded" => true, "category" => "contact_card"}
    end

    test "other categories are not allowed" do
      assert Messages.allowed_extra(%{"category" => "follow"}) == %{}
      assert Messages.allowed_extra(nil) == %{}
    end
  end

  describe "share circle invite – one or many targets" do
    test "targets: no blanks, no duplicates, never myself" do
      assert Share.targets("did:przma:me", ["did:przma:a", "", "did:przma:a", "did:przma:me", nil, "did:przma:b"], ["g1", "g1"]) ==
               {["did:przma:a", "did:przma:b"], ["g1"]}
    end

    test "targets: nothing sent = empty lists" do
      assert Share.targets("did:przma:me", nil, nil) == {[], []}
    end

    test "invite card carries the code, name, count and link" do
      preview = %{code: "abc123", circle_id: "c1", name: "Karur Family", member_count: 4}
      card = Share.invite_card_fields(preview, "https://app.przma.com/join/abc123")

      assert card["category"] == "circle_invite"
      assert card["invite_code"] == "abc123"
      assert card["invite_member_count"] == 4
      assert Share.invite_text(card) == "Join my group Karur Family: https://app.przma.com/join/abc123"
    end

    test "summary counts sent and lists failures with a readable reason" do
      link = %{code: "abc", url: "u"}
      results = [{"did:przma:a", {:ok, %{}}}, {"did:przma:x", {:error, :unknown_user}}, {"g1", {:ok, %{}}}]

      assert Share.summarize(link, results) ==
               %{code: "abc", url: "u", sent: 2, failed: [%{target: "did:przma:x", reason: "unknown_user"}]}
    end

    test "invite card fields pass the message filter" do
      extra = %{"category" => "circle_invite", "invite_code" => "abc", "invite_url" => "u", "actor_did" => "x"}
      assert Messages.allowed_extra(extra) == %{"category" => "circle_invite", "invite_code" => "abc", "invite_url" => "u"}
    end

    test "forwarding an invite card keeps it a card" do
      msg = %{"content" => "Join", "actor_did" => "did:przma:a", "category" => "circle_invite", "invite_code" => "abc"}
      extra = Share.forward_attrs(msg).extra
      assert extra["category"] == "circle_invite"
      assert extra["invite_code"] == "abc"
    end
  end
end
