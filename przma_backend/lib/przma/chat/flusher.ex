defmodule Przma.Chat.Flusher do
  @moduledoc """
  Background writer for Przma.Chat.Buffer.

  Every CHAT_FLUSH_MS (default 5000 ms):
    1. reads up to CHAT_FLUSH_BATCH (default 2000) queued writes,
    2. groups them by user and table and combines the writes of each
       record into one (Buffer.compose/1),
    3. writes each group to Lance in ONE commit (Store.put_many_direct/5),
    4. deletes the rows that were written. A failed group stays queued and
       is retried on the next pass (attempts / last_error are recorded).

  Every hour it also runs the clean-up (Przma.Chat.Sync.cleanup/0):
  unsaved messages everyone has received, deliveries older than 30 days,
  old client ids.

  Single node: run one instance per database (the dev server has one).
  """
  use GenServer

  require Logger

  alias Przma.Chat.{Buffer, Sync}
  alias Przma.Social.Store

  @cleanup_every_ms 60 * 60 * 1000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Runs one flush now (used by tests and iex)."
  def flush_now, do: GenServer.call(__MODULE__, :flush, 60_000)

  @impl true
  def init(_opts) do
    schedule(:flush, interval())
    schedule(:cleanup, @cleanup_every_ms)
    {:ok, %{}}
  end

  @impl true
  def handle_call(:flush, _from, state), do: {:reply, flush(), state}

  @impl true
  def handle_info(:flush, state) do
    flush()
    schedule(:flush, interval())
    {:noreply, state}
  end

  def handle_info(:cleanup, state) do
    Sync.cleanup()
    schedule(:cleanup, @cleanup_every_ms)
    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # ── flush ────────────────────────────────────────────────────────────

  defp flush do
    case Buffer.due(batch_size()) do
      {:ok, []} ->
        {:ok, 0}

      {:ok, rows} ->
        written =
          rows
          |> Enum.group_by(&{&1.owner_did, &1.tbl})
          |> Enum.map(fn {{did, table}, group} -> write_group(did, table, group) end)
          |> Enum.sum()

        {:ok, written}

      {:error, reason} ->
        Logger.warning("[ChatFlusher] cannot read the queue: #{inspect(reason)}")
        {:error, reason}
    end
  rescue
    e ->
      Logger.error("[ChatFlusher] flush crashed: #{Exception.message(e)}")
      {:error, e}
  end

  defp write_group(did, table, group) do
    ids = Enum.map(group, & &1.id)
    gid = Enum.find_value(group, & &1.gid)

    docs =
      group
      |> Enum.group_by(& &1.record_id, & &1.op)
      |> Enum.map(fn {record_id, ops} -> {record_id, Buffer.compose(ops)} end)

    case Store.put_many_direct(did, "chat", table, docs, gid: gid) do
      :ok ->
        Buffer.delete_rows(ids)
        length(ids)

      {:error, reason} ->
        Logger.error(
          "[ChatFlusher] Lance write failed did=#{did} table=#{table} rows=#{length(ids)}: #{inspect(reason)}"
        )

        Buffer.mark_failed(ids, reason)
        0
    end
  end

  defp schedule(msg, ms), do: Process.send_after(self(), msg, ms)
  defp interval, do: env_int("CHAT_FLUSH_MS", 5000)
  defp batch_size, do: env_int("CHAT_FLUSH_BATCH", 2000)

  defp env_int(name, default) do
    case Integer.parse(System.get_env(name, "")) do
      {n, ""} when n > 0 -> n
      _ -> default
    end
  end
end
