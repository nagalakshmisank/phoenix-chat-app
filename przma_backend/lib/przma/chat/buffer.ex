defmodule Przma.Chat.Buffer do
  @moduledoc """
  Write-behind buffer for the chat tables (inbox, outbox, threads).

  BEFORE: every Store.put on a chat table was one Lance commit on S3
  (4 per direct message), which made many small files and slow sends.

  NOW: Store.put on a chat table only adds a row to Postgres
  przma_chat.write_queue (about 2 ms). Przma.Chat.Flusher writes the
  queued rows to Lance every few seconds, ONE commit per user and table,
  and deletes them. Reads (Store.get / Store.list) merge the queued rows
  on top of what Lance returns, so callers always see the latest state.

  persist = false marks a write of a chat with history OFF: it is never
  written to Lance and is deleted once every device has received it
  (see Przma.Chat.Sync).

  Safety: if Postgres is unreachable the write goes straight to Lance
  (the old behaviour), so chat never stops working. CHAT_BUFFER=off
  switches the buffer off completely (rows already queued are still
  flushed).
  """

  require Logger

  alias Przma.Authz.Db

  @tables ~w(inbox outbox threads)
  @max_pending 2000

  @doc "True when chat writes go through the buffer."
  def enabled?, do: System.get_env("CHAT_BUFFER", "on") != "off"

  @doc "True for writes the buffer can take (chat tables, private space, no $add_to_set)."
  def handles?(table, fields, opts) do
    enabled?() and table in @tables and Keyword.get(opts, :space, "private") == "private" and
      not Map.has_key?(fields, "$add_to_set") and not Map.has_key?(fields, :"$add_to_set")
  end

  @doc """
  Queues one write. `fallback` is called (direct Lance write) when the
  queue cannot be written. Options: :persist (true | false | :auto).
  """
  def put(did, table, record_id, gid, fields, opts, fallback) when is_function(fallback, 0) do
    op = Map.new(fields, fn {k, v} -> {to_string(k), v} end) |> Map.delete("id")
    persist = persist_value(did, table, record_id, Keyword.get(opts, :persist, :auto))

    case Db.exec(
           "INSERT INTO przma_chat.write_queue (owner_did, tbl, record_id, gid, op, persist) VALUES ($1, $2, $3, $4, $5, $6)",
           [did, table, record_id, gid, op, persist]
         ) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.error("[ChatBuffer] queue write failed, writing to Lance directly: #{inspect(reason)}")
        fallback.()
    end
  end

  @doc """
  Like merge_get/4, but takes the Lance read as a function so the read can
  be repeated: the queue is checked BEFORE and AFTER Lance is read. If a
  queued row disappeared in between, the Flusher moved it into Lance while
  we were reading, so Lance is read once more. Without this, a read that
  overlaps a flush could miss a brand-new message (not_found).
  """
  def merge_get(did, table, record_id, lance) when is_function(lance, 0) do
    if table in @tables do
      {result, ops} = consistent_read(did, table, [record_id: record_id], lance)
      apply_get(result, record_id, did, ops)
    else
      lance.()
    end
  end

  # Older form: the Lance result already read (kept for other callers).
  def merge_get(did, table, record_id, lance_result) do
    with true <- table in @tables,
         {:ok, [_ | _] = ops} <- pending_for(did, table, record_id: record_id) do
      base =
        case lance_result do
          {:ok, doc} -> doc
          _ -> nil
        end

      case lance_result do
        {:ok, _} -> {:ok, apply_ops(base, record_id, did, Enum.map(ops, & &1.op))}
        {:error, :not_found} -> {:ok, apply_ops(nil, record_id, did, Enum.map(ops, & &1.op))}
        other -> other
      end
    else
      _ -> lance_result
    end
  end

  @doc """
  Merges queued writes into the rows of Store.list/4 and applies the same
  prefix / after / before / limit / descending options again.
  """
  def merge_list(did, table, opts, {:ok, rows}) do
    with true <- table in @tables,
         {:ok, [_ | _] = ops} <-
           pending_for(did, table, prefix: opts[:prefix], after: opts[:after], before: opts[:before]) do
      by_id = Map.new(rows, &{&1["id"], &1})

      merged =
        ops
        |> Enum.group_by(& &1.record_id, & &1.op)
        |> Enum.reduce(by_id, fn {id, id_ops}, acc ->
          Map.put(acc, id, apply_ops(Map.get(acc, id), id, did, id_ops))
        end)
        |> Map.values()

      sorted = Enum.sort_by(merged, & &1["id"], if(opts[:descending], do: :desc, else: :asc))
      {:ok, if(limit = opts[:limit], do: Enum.take(sorted, limit), else: sorted)}
    else
      _ -> {:ok, rows}
    end
  end

  def merge_list(_did, _table, _opts, other), do: other

  @doc "merge_list/4 with the Lance read as a function (see merge_get/4 with a function)."
  def merge_list_read(did, table, opts, lance) when is_function(lance, 0) do
    if table in @tables do
      filters = [prefix: opts[:prefix], after: opts[:after], before: opts[:before]]
      {result, ops} = consistent_read(did, table, filters, lance)
      apply_list(result, did, opts, ops)
    else
      lance.()
    end
  end

  @doc """
  Pure: was any queued row flushed while Lance was being read? `before`
  = queue row ids seen before the Lance read, `after_ids` = ids seen after.
  """
  def flushed_between?(before, after_ids) do
    after_set = MapSet.new(after_ids)
    Enum.any?(before, &(not MapSet.member?(after_set, &1)))
  end

  defp consistent_read(did, table, filters, lance) do
    before =
      case pending_for(did, table, filters) do
        {:ok, ops} -> Enum.map(ops, & &1.id)
        _ -> []
      end

    result = lance.()

    case pending_for(did, table, filters) do
      {:ok, ops} ->
        if flushed_between?(before, Enum.map(ops, & &1.id)), do: {lance.(), ops}, else: {result, ops}

      _ ->
        {result, []}
    end
  end

  defp apply_get(result, _record_id, _did, []), do: result

  defp apply_get(result, record_id, did, ops) do
    record_ops = for %{record_id: ^record_id, op: op} <- ops, do: op

    case {record_ops, result} do
      {[], _} -> result
      {_, {:ok, doc}} -> {:ok, apply_ops(doc, record_id, did, record_ops)}
      {_, {:error, :not_found}} -> {:ok, apply_ops(nil, record_id, did, record_ops)}
      _ -> result
    end
  end

  defp apply_list({:ok, rows}, did, opts, [_ | _] = ops) do
    by_id = Map.new(rows, &{&1["id"], &1})

    merged =
      ops
      |> Enum.group_by(& &1.record_id, & &1.op)
      |> Enum.reduce(by_id, fn {id, id_ops}, acc ->
        Map.put(acc, id, apply_ops(Map.get(acc, id), id, did, id_ops))
      end)
      |> Map.values()

    sorted = Enum.sort_by(merged, & &1["id"], if(opts[:descending], do: :desc, else: :asc))
    {:ok, if(limit = opts[:limit], do: Enum.take(sorted, limit), else: sorted)}
  end

  defp apply_list(result, _did, _opts, _ops), do: result

  @doc """
  Combines a list of write operations (oldest first) into one, with the
  same result as applying them one after another: later fields win,
  "$inc" values add up, and a field set after an "$inc" replaces it.
  """
  def compose(ops) do
    {fields, incs} =
      Enum.reduce(ops, {%{}, %{}}, fn op, {fields, incs} ->
        {inc, set} = Map.pop(op, "$inc", %{})
        fields = Map.merge(fields, set)
        incs = Map.drop(incs, Map.keys(set))

        Enum.reduce(inc, {fields, incs}, fn {k, d}, {f, i} ->
          cond do
            is_number(f[k]) -> {Map.put(f, k, f[k] + d), i}
            Map.has_key?(f, k) -> {Map.put(f, k, d), i}
            true -> {f, Map.update(i, k, d, &(&1 + d))}
          end
        end)
      end)

    if incs == %{}, do: fields, else: Map.put(fields, "$inc", incs)
  end

  # ── used by Przma.Chat.Flusher ─────────────────────────────────────────

  @doc "Oldest queued writes that must go to Lance."
  def due(limit) do
    Db.all(
      "SELECT id, owner_did, tbl, record_id, gid, op FROM przma_chat.write_queue WHERE persist ORDER BY id LIMIT $1",
      [limit]
    )
  end

  @doc "Removes rows that are now in Lance."
  def delete_rows(ids), do: Db.exec("DELETE FROM przma_chat.write_queue WHERE id = ANY($1)", [ids])

  @doc "Records a failed flush (the rows stay queued and are retried)."
  def mark_failed(ids, reason) do
    Db.exec(
      "UPDATE przma_chat.write_queue SET attempts = attempts + 1, last_error = $2 WHERE id = ANY($1)",
      [ids, String.slice(inspect(reason), 0, 500)]
    )
  end

  # ── private ──────────────────────────────────────────────────────────

  # :auto keeps a later write (retract, saved_file_id, ...) in the same mode
  # as the record's first queued write: a history-OFF message stays out of Lance.
  defp persist_value(_did, _table, _id, value) when is_boolean(value), do: value
  # The chat list is always kept (it holds no text when history is off).
  defp persist_value(_did, "threads", _id, _value), do: true

  defp persist_value(did, table, record_id, :auto) do
    case Db.one(
           "SELECT persist FROM przma_chat.write_queue WHERE owner_did = $1 AND tbl = $2 AND record_id = $3 ORDER BY id LIMIT 1",
           [did, table, record_id]
         ) do
      {:ok, %{persist: false}} -> false
      _ -> true
    end
  end

  defp pending_for(did, table, filters) do
    {where, params} =
      Enum.reduce(filters, {["owner_did = $1", "tbl = $2"], [did, table]}, fn
        {_key, nil}, acc ->
          acc

        {:record_id, id}, {w, p} ->
          {w ++ ["record_id = $#{length(p) + 1}"], p ++ [id]}

        {:prefix, prefix}, {w, p} ->
          {w ++ ["left(record_id, length($#{length(p) + 1})) = $#{length(p) + 1}"], p ++ [prefix]}

        {:after, after_id}, {w, p} ->
          {w ++ ["record_id > $#{length(p) + 1}"], p ++ [after_id]}

        {:before, before_id}, {w, p} ->
          {w ++ ["record_id < $#{length(p) + 1}"], p ++ [before_id]}
      end)

    Db.all(
      "SELECT id, record_id, op FROM przma_chat.write_queue WHERE #{Enum.join(where, " AND ")} ORDER BY id LIMIT #{@max_pending}",
      params
    )
  end

  defp apply_ops(base, record_id, did, ops) do
    start = base || %{"id" => record_id, "did" => did}

    Enum.reduce(ops, start, fn op, doc ->
      {inc, set} = Map.pop(op, "$inc", %{})
      doc = Map.merge(doc, set)

      Enum.reduce(inc, doc, fn {k, d}, acc ->
        current = if is_number(acc[k]), do: acc[k], else: 0
        Map.put(acc, k, current + d)
      end)
    end)
  end
end
