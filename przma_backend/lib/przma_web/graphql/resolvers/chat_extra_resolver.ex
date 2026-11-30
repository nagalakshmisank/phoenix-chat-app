defmodule PRZMAWeb.Graphql.Resolvers.ChatExtraResolver do
  @moduledoc "Reactions, pins, privacy, limits."
  import PRZMAWeb.Graphql.Resolvers.Helpers, only: [run: 2]

  alias Przma.Chat.{Limits, Pins, Privacy, Reactions}

  def my_privacy(_args, res), do: run(res, fn me -> {:ok, Privacy.get(me.did)} end)
  def limits(_args, res), do: run(res, fn me -> {:ok, Limits.for_did(me.did)} end)

  def react(%{thread_key: key, id: id, emoji: emoji}, res), do: run(res, &Reactions.react(&1, key, id, emoji))
  def remove_reaction(%{thread_key: key, id: id}, res), do: run(res, &Reactions.react(&1, key, id, nil))

  def pin_chat(%{thread_key: key}, res), do: run(res, &Pins.pin_chat(&1, key))
  def unpin_chat(%{thread_key: key}, res), do: run(res, &Pins.unpin_chat(&1, key))
  def pin_message(%{thread_key: key, id: id}, res), do: run(res, &Pins.pin_message(&1, key, id))
  def unpin_message(%{thread_key: key, id: id}, res), do: run(res, &Pins.unpin_message(&1, key, id))

  def set_privacy(args, res), do: run(res, fn me -> Privacy.set(me.did, args) end)
end
