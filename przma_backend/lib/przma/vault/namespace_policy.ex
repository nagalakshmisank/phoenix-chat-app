defmodule Przma.Vault.NamespacePolicy do
  @moduledoc """
  Maps namespace (service) strings onto this conversation's vault_scope
  enum (:private | :social) and per-namespace operation ceilings.

  As of the generic-namespace redesign, "personal" is no longer a
  hard-coded namespace name (the old special case for "vault") — it's
  a SPACE value, checked via personal_space?/1, and applies uniformly
  to any namespace's "personal" space. "vault" is now an ordinary
  namespace like any other, with its own vault_scope/ceiling entries
  below, same as "files" or "chat".

  This mapping table is deliberately the ONLY place namespace strings
  are interpreted — PzdbAuthorization calls into this rather than
  duplicating the mapping, so there's one place to update if a new
  namespace is added.
  """

  @vault_scope_by_namespace %{
    "vault" => :private,
    "moments" => :private,
    "holnn" => :private,
    "notes" => :private,
    "calendar" => :private,
    "chat" => :social,
    "social" => :social,
    "workflow" => :private,
    "files" => :private,
    "practices" => :private,
    "public" => :social,
    "circle" => :social,
    "professional" => :social
  }

  @personal_space "personal"

  @doc """
  Whether this SPACE value is the absolute, never-grantable boundary —
  applies uniformly across every namespace (a "personal" space in
  "vault" and a "personal" space in "files" carry the identical
  guarantee: owner-only, no grant can ever reach it, no exceptions
  besides the narrow memorial case).
  """
  @spec personal_space?(space :: String.t()) :: boolean()
  def personal_space?(@personal_space), do: true
  def personal_space?(_other), do: false

  @internal_spaces ["cas"]

  # Commons: the "public" space of these namespaces may be READ by any
  # signed-in PRZMA user (like posting a file in a forum). Writes stay
  # owner-only. Only "files" for now — other namespaces' "public" spaces
  # (social, circle) keep the normal owner/grant rule.
  @public_read_namespaces ["files"]
  @public_space "public"

  @doc """
  Whether any signed-in local user may READ this namespace's space
  without a grant. True only for files/public (the Commons).
  """
  @spec public_readable?(namespace :: String.t(), space :: String.t()) :: boolean()
  def public_readable?(namespace, space), do: space == @public_space and namespace in @public_read_namespaces

  @doc """
  Internal folders that are not user spaces — "cas" holds a user's
  content-addressed ledger (files:cas:cas_meta:{hash}). Owner-only,
  never grantable, and (unlike "personal") no memorial exception.
  """
  @spec internal_space?(space :: String.t()) :: boolean()
  def internal_space?(space), do: space in @internal_spaces

  @doc """
  The vault_scope a namespace maps to, for grant/governance checks.
  Unrecognized namespace -> error, fails closed.
  """
  @spec vault_scope(namespace :: String.t()) :: {:ok, :private | :social} | {:error, atom()}
  def vault_scope(namespace) do
    case Map.fetch(@vault_scope_by_namespace, namespace) do
      {:ok, scope} -> {:ok, scope}
      :error -> {:error, :unknown_namespace}
    end
  end

  # Per-namespace operation CEILING — independent of, and checked before,
  # ownership or any grant. Applies regardless of which space a request
  # targets: a namespace listed read-only here stays read-only even for
  # its "personal" space, same as it would for "private" or "public".
  #
  # calendar: writable — the calendar service (lib/przma/calendar/*)
  # creates and updates calendars, events, shares, invites and reminders.
  @allowed_operations_by_namespace %{
    "vault" => [:read, :write],
    "moments" => [:read, :write, :compact],
    "holnn" => [:read, :write, :compact],
    "notes" => [:read, :write, :compact],
    "calendar" => [:read, :write, :compact],
    "chat" => [:read, :write],
    "social" => [:read, :write, :compact],
    "workflow" => [:read, :write],
    "files" => [:read, :write, :compact],
    "practices" => [:read, :write, :compact],
    "public" => [:read, :write],
    "circle" => [:read, :write],
    "professional" => [:read, :write]
  }

  @doc """
  Whether a namespace supports a given operation at all, regardless of
  any grant. Unknown namespace -> false (fails closed, same posture as
  vault_scope/1's :unknown_namespace error).
  """
  @spec operation_allowed?(namespace :: String.t(), operation :: :read | :write | :compact) :: boolean()
  def operation_allowed?(namespace, operation) do
    operation in Map.get(@allowed_operations_by_namespace, namespace, [])
  end

  @doc "Builds the VerbRegistry-style verb string for a namespace + operation, per the design doc's Section 3 mapping."
  @spec verb_for(namespace :: String.t(), operation :: :read | :write | :compact) :: String.t()
  def verb_for(namespace, operation), do: "vault.#{namespace}.#{operation}"

  @doc """
  Every namespace this policy knows. Used by DocKey and tests so
  the namespace list is never duplicated anywhere else.
  """
  @spec namespaces() :: [String.t()]
  def namespaces, do: @allowed_operations_by_namespace |> Map.keys() |> Enum.sort()

  @doc """
  Namespaces whose ceiling includes `operation`.
  """
  @spec namespaces_allowing(:read | :write | :compact) :: [String.t()]
  def namespaces_allowing(operation) do
    for {namespace, ops} <- @allowed_operations_by_namespace, operation in ops, do: namespace
  end
end