defmodule PRZMAWeb.Graphql.NamesTest do
  use ExUnit.Case, async: true

  alias PRZMAWeb.Graphql.Names

  test "nickname from the DID when nothing else is known" do
    assert Names.fallback_nickname("did:przma:guna") == "guna"
  end

  test "system DIDs and junk have no nickname" do
    assert Names.fallback_nickname("did:przma-system:directory") == nil
    assert Names.fallback_nickname("") == nil
  end

  test "field/2 reads atom and string keys" do
    assert Names.field(%{owner_did: "a"}, :owner_did) == "a"
    assert Names.field(%{"owner_did" => "b"}, :owner_did) == "b"
    assert Names.field(nil, :owner_did) == nil
  end
end
