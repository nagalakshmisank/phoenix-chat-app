defmodule PRZMAWeb.Graphql.Names do
  @moduledoc """
  Shows people by name instead of DID.

  Every API object that carries a DID (owner_did, member_did, peer_did,
  actor_did, ...) also offers `<prefix>_name` (display name, else
  nickname) and `<prefix>_nickname`. The DID stays in the response: the
  app hides it but still sends it back in calls like followUser(did).

  Names come from the shared Directory (cached), so a list of 100 rows
  costs 100 cache reads, not 100 database reads.
  """

  alias Przma.Social.Directory

  @doc "Absinthe resolver: display name for the DID in field `key` of the parent."
  def name(parent, key), do: {:ok, with_did(parent, key, &display_name/1)}

  @doc "Absinthe resolver: nickname for the DID in field `key` of the parent."
  def nickname(parent, key), do: {:ok, with_did(parent, key, &nickname_of/1)}

  def display_name(did) do
    case account(did) do
      %{"display_name" => n} when is_binary(n) and n != "" -> n
      %{"nickname" => n} when is_binary(n) and n != "" -> n
      _ -> fallback_nickname(did)
    end
  end

  def nickname_of(did) do
    case account(did) do
      %{"nickname" => n} when is_binary(n) and n != "" -> n
      _ -> fallback_nickname(did)
    end
  end

  @doc ~S"""
  Nickname guessed from the DID itself when the directory has none:
  "did:przma:guna" -> "guna". Not a PRZMA user DID -> nil.
  """
  def fallback_nickname("did:przma:" <> username) when username != "", do: username
  def fallback_nickname(_), do: nil

  @doc "Reads a field from an atom- or string-keyed parent map."
  def field(parent, key) when is_map(parent), do: Map.get(parent, key) || Map.get(parent, to_string(key))
  def field(_, _), do: nil

  defp with_did(parent, key, fun) do
    case field(parent, key) do
      did when is_binary(did) and did != "" -> fun.(did)
      _ -> nil
    end
  end

  defp account(did) do
    case Directory.account(did) do
      {:ok, account} -> account
      _ -> nil
    end
  rescue
    _ -> nil
  end
end
