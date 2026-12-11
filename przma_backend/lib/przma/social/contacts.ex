defmodule Przma.Social.Contacts do
  @moduledoc """
  The caller's address book, in the caller's own database:

      social:private:contacts:{did_key}        one document per contact
      social:private:contact_types:{slug}      the caller's custom labels

  Ways a contact is created (field `source`):
    "direct"    the user typed/looked up a DID or nickname  -> add/3, add_by_nickname/3
    "follow"    the user accepted one of their followers     -> add_from_follower/2
    "import"    from a vCard file (phone / business address book) -> import_vcard/3
  (Circle approval by the owner also adds one, source "circle".)

  Labels: built-in (favourite, friend, family, business, colleague,
  related_person, ai_contact) plus the user's own (create_type/3).
  A contact can have SEVERAL labels (`labels`, e.g. ["favourite","business"]).
  `contact_type` (one label) is kept for older app versions; it is always
  also inside `labels`.

  Adding a contact writes nothing to the other user.
  """

  alias Przma.Social.{Directory, Follows, Key, Store, VCard}

  @system_types ~w(favourite friend family business colleague related_person ai_contact)
  @max_labels 10
  @max_import 1000

  @doc "Built-in labels every user has."
  def system_types, do: @system_types

  def add(%{did: owner}, contact_did, opts \\ []) do
    labels = normalize_labels([opts[:contact_type] | List.wrap(opts[:labels])])

    with :ok <- check(contact_did != owner, :cannot_add_yourself),
         {:ok, account} <- Directory.account(contact_did),
         :ok <- check_types(owner, labels) do
      fields =
        %{
          "contact_did" => contact_did,
          "nickname" => account["nickname"],
          "display_name" => account["display_name"],
          "source" => Keyword.get(opts, :source, "direct"),
          "status" => "active",
          "labels" => labels,
          "added_at" => System.os_time(:microsecond)
        }
        |> put_present("contact_type", opts[:contact_type] || List.first(labels))

      with :ok <- Store.put(owner, "social", "contacts", Key.did_key(contact_did), fields) do
        get(owner, contact_did)
      end
    end
  end

  @doc "Adds a contact by nickname (the PRZMA username, the part after did:przma:)."
  def add_by_nickname(me, nickname, opts \\ []) when is_binary(nickname) do
    case Directory.lookup_nickname(nickname |> String.trim() |> String.trim_leading("@")) do
      {:ok, %{"account_did" => did}} -> add(me, did, opts)
      _ -> {:error, :unknown_user}
    end
  end

  @doc "Adds one of the caller's active followers as a contact."
  def add_from_follower(%{did: owner} = me, follower_did) do
    with {:ok, %{"follow_status" => "active"}} <- Follows.follower(owner, follower_did) do
      add(me, follower_did, source: "follow")
    else
      _ -> {:error, :not_a_follower}
    end
  end

  @doc "Keeps an existing contact as it is, otherwise adds one with the given source."
  def ensure(%{did: owner} = me, contact_did, source) do
    case get(owner, contact_did) do
      {:ok, contact} -> {:ok, contact}
      _ -> add(me, contact_did, source: source)
    end
  end

  def get(owner, contact_did) do
    case Store.get(owner, "social", "contacts", Key.did_key(contact_did)) do
      {:ok, %{"status" => "active"} = contact} -> {:ok, with_labels(contact)}
      _ -> {:error, :not_found}
    end
  end

  @doc "My contacts, optionally only those with one label."
  def list(owner, label \\ nil) do
    with {:ok, rows} <- Store.list(owner, "social", "contacts", limit: 1000) do
      {:ok,
       rows
       |> Enum.filter(&(&1["status"] == "active"))
       |> Enum.map(&with_labels/1)
       |> Enum.filter(&has_label?(&1, label))
       |> Enum.sort_by(&(&1["display_name"] || &1["nickname"] || &1["contact_did"]))}
    end
  end

  @doc "true when label is nil (no filter) or the contact has that label."
  def has_label?(_contact, nil), do: true
  def has_label?(contact, label), do: label in (contact["labels"] || [])

  def remove(%{did: owner}, contact_did) do
    with {:ok, _} <- get(owner, contact_did),
         :ok <- Store.put(owner, "social", "contacts", Key.did_key(contact_did), %{"status" => "removed"}) do
      {:ok, %{"contact_did" => contact_did, "status" => "removed"}}
    end
  end

  @doc "Older single-label API: sets contact_type and adds it to labels."
  def classify(%{did: owner}, contact_did, contact_type) do
    with {:ok, contact} <- get(owner, contact_did),
         :ok <- check_types(owner, [contact_type]),
         labels = normalize_labels([contact_type | contact["labels"]]),
         :ok <-
           Store.put(owner, "social", "contacts", Key.did_key(contact_did), %{
             "contact_type" => contact_type,
             "labels" => labels
           }) do
      get(owner, contact_did)
    end
  end

  @doc "Replaces ALL labels of a contact (empty list = no labels). Max 10."
  def set_labels(%{did: owner}, contact_did, labels) when is_list(labels) do
    labels = normalize_labels(labels)

    with {:ok, _} <- get(owner, contact_did),
         :ok <- check(length(labels) <= @max_labels, :too_many_labels),
         :ok <- check_types(owner, labels),
         :ok <-
           Store.put(owner, "social", "contacts", Key.did_key(contact_did), %{
             "labels" => labels,
             "contact_type" => List.first(labels)
           }) do
      get(owner, contact_did)
    end
  end

  # ── import / export (vCard) ──────────────────────────────────────────

  @doc "My contacts (optionally one label) as vCard text."
  def export_vcard(owner, label \\ nil) do
    with {:ok, contacts} <- list(owner, label), do: {:ok, VCard.encode(contacts)}
  end

  @doc """
  Imports a vCard file. Each card is matched to a PRZMA user by
  X-PRZMA-DID, else NICKNAME (username), else EMAIL. Matched users are
  added with `label` (e.g. "business" for a business address book) plus
  any known labels from the card's CATEGORIES. Returns counts and the
  names that could not be matched (they are not PRZMA users).
  """
  def import_vcard(%{did: owner} = me, text, label \\ nil) when is_binary(text) do
    cards = VCard.decode(text)

    with :ok <- check(byte_size(text) <= 2_000_000, :file_too_large),
         :ok <- check(length(cards) <= @max_import, :too_many_contacts),
         :ok <- check_types(owner, normalize_labels([label])) do
      known = MapSet.new(known_types(owner))

      Enum.reduce(cards, %{added: 0, already: 0, not_found: []}, fn card, acc ->
        with {:ok, did} <- match_card(card),
             :ok <- check(did != owner, :self) do
          case get(owner, did) do
            {:ok, _} ->
              %{acc | already: acc.already + 1}

            _ ->
              labels = normalize_labels([label | card["categories"]]) |> Enum.filter(&MapSet.member?(known, &1))

              case add(me, did, labels: labels, source: "import") do
                {:ok, _} -> %{acc | added: acc.added + 1}
                _ -> %{acc | not_found: [card_name(card) | acc.not_found]}
              end
          end
        else
          {:error, :self} -> acc
          _ -> %{acc | not_found: [card_name(card) | acc.not_found]}
        end
      end)
      |> then(fn r -> {:ok, %{r | not_found: Enum.reverse(r.not_found)}} end)
    end
  end

  # ── contact types ────────────────────────────────────────────────────

  def types(owner) do
    with {:ok, custom} <- Store.list(owner, "social", "contact_types", limit: 1000) do
      system = Enum.map(@system_types, &%{"name" => &1, "is_system" => true})
      {:ok, system ++ Enum.map(custom, &Map.put(&1, "is_system", false))}
    end
  end

  def create_type(%{did: owner}, name, description \\ nil) do
    slug = slug(name)

    with :ok <- check(slug != "" and slug != "_", :invalid_name),
         :ok <- check(slug not in @system_types, :already_exists),
         :ok <- Store.put(owner, "social", "contact_types", slug, %{"name" => slug, "description" => description}) do
      {:ok, %{"name" => slug, "description" => description, "is_system" => false}}
    end
  end

  @doc "Label list cleaned: lower-case slugs, no blanks, no duplicates, order kept."
  def normalize_labels(labels) do
    labels
    |> List.wrap()
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.map(&slug/1)
    |> Enum.reject(&(&1 in ["", "_"]))
    |> Enum.uniq()
  end

  @doc "Adds `labels` to a stored row that only has contact_type (older rows)."
  def with_labels(contact) do
    labels = normalize_labels([contact["contact_type"] | List.wrap(contact["labels"])])
    Map.put(contact, "labels", labels)
  end

  # ── private ──────────────────────────────────────────────────────────

  defp slug(name), do: name |> to_string() |> String.trim() |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "_")

  defp match_card(%{"did" => did} = card) when is_binary(did) do
    case Directory.account(did) do
      {:ok, _} -> {:ok, did}
      _ -> match_card(Map.delete(card, "did"))
    end
  end

  defp match_card(%{"nickname" => nick} = card) when is_binary(nick) do
    case Directory.lookup_nickname(nick) do
      {:ok, %{"account_did" => did}} -> {:ok, did}
      _ -> match_card(Map.delete(card, "nickname"))
    end
  end

  defp match_card(%{"email" => email}) when is_binary(email) do
    case Przma.Authz.Db.one(
           "SELECT did FROM przma_authz.accounts WHERE lower(email) = lower($1) AND status = 'active' LIMIT 1",
           [email]
         ) do
      {:ok, %{did: did}} -> {:ok, did}
      _ -> {:error, :not_found}
    end
  end

  defp match_card(_), do: {:error, :not_found}

  defp card_name(card), do: card["name"] || card["nickname"] || card["email"] || "?"

  defp known_types(owner) do
    case types(owner) do
      {:ok, types} -> Enum.map(types, & &1["name"])
      _ -> @system_types
    end
  end

  defp check_types(owner, labels), do: Enum.reduce_while(labels, :ok, fn l, :ok ->
    case check_type(owner, l) do
      :ok -> {:cont, :ok}
      err -> {:halt, err}
    end
  end)

  defp check_type(_owner, nil), do: :ok
  defp check_type(_owner, type) when type in @system_types, do: :ok

  defp check_type(owner, type) when is_binary(type) do
    with true <- Key.valid_id?(type),
         {:ok, _} <- Store.get(owner, "social", "contact_types", type) do
      :ok
    else
      _ -> {:error, :unknown_contact_type}
    end
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp check(true, _reason), do: :ok
  defp check(false, reason), do: {:error, reason}
end
