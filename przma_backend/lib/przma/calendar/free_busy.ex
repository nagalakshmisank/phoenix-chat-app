defmodule Przma.Calendar.FreeBusy do
  @moduledoc """
  "When is everyone free?" — free/busy times and suggested meeting slots.

  Like a receptionist who can see that someone is busy 3–4 pm but not
  WHY: only start and end times are ever returned, never titles, places
  or guests (private schedules included).

  Whose times may I see?
    * my own
    * people who have ME in their contacts (they chose to know me)
  Everyone else comes back with `visible: false` and no times, so the app
  can say "Raj's calendar is not shared with you".

  The slot finder (free_slots/4) is a pure function: busy blocks in,
  free slots inside working hours out. No AI needed.
  """

  alias Przma.Calendar.{Events, Ids, Zone}
  alias Przma.Social.Contacts

  @max_people 20
  @max_range_days 62
  @max_slots 50

  @doc """
  Busy blocks of each person in [from, to):
  [%{"did", "visible", "busy" => [%{"start", "end"}]}] (times as ISO, UTC).
  """
  def free_busy(%{did: me}, dids, from_iso, to_iso) do
    with {:ok, from, to} <- range(from_iso, to_iso),
         {:ok, dids} <- people(me, dids, false) do
      {:ok,
       Enum.map(dids, fn did ->
         if allowed?(me, did) do
           busy = did |> Events.busy_blocks(from, to) |> clip(from, to) |> merge()
           %{"did" => did, "visible" => true, "busy" => Enum.map(busy, &iso/1)}
         else
           %{"did" => did, "visible" => false, "busy" => []}
         end
       end)}
    end
  end

  @doc """
  Suggested times when ME and every person in `dids` are free:
  opts = %{duration_minutes: 30, time_zone: "Asia/Kolkata",
           work_start: "09:00", work_end: "18:00", weekdays_only: true,
           step_minutes: 30, limit: 10}
  Returns {:ok, %{"slots" => [%{"start", "end"}], "hidden" => [dids we could not check]}}.
  """
  def common_free_slots(%{did: me}, dids, from_iso, to_iso, opts) do
    tz = opts[:time_zone] || "Asia/Kolkata"

    with {:ok, from, to} <- range(from_iso, to_iso),
         {:ok, dids} <- people(me, dids, true),
         {:ok, tz} <- Zone.check(tz),
         {:ok, minutes} <- minutes(opts[:duration_minutes] || 30, 5, 600, :invalid_duration_minutes),
         {:ok, step} <- minutes(opts[:step_minutes] || 30, 5, 240, :invalid_step_minutes),
         {:ok, ws} <- clock(opts[:work_start] || "09:00"),
         {:ok, we} <- clock(opts[:work_end] || "18:00"),
         :ok <- if(Time.compare(ws, we) == :lt, do: :ok, else: {:error, :invalid_working_hours}) do
      {visible, hidden} = Enum.split_with(dids, &allowed?(me, &1))
      busy = visible |> Enum.flat_map(&Events.busy_blocks(&1, from, to)) |> clip(from, to) |> merge()
      windows = work_windows(from, to, tz, ws, we, Map.get(opts, :weekdays_only, true))
      limit = min(opts[:limit] || 10, @max_slots)

      slots =
        busy
        |> free_slots(windows, minutes * Ids.minute_us(), step * Ids.minute_us())
        |> Enum.take(limit)
        |> Enum.map(&iso(&1, tz))

      {:ok, %{"slots" => slots, "hidden" => hidden}}
    end
  end

  # ── pure helpers (unit-tested) ───────────────────────────────────────

  @doc "Sorts and joins overlapping / touching {start, end} blocks."
  def merge(blocks) do
    blocks
    |> Enum.sort()
    |> Enum.reduce([], fn
      {s, e}, [{ps, pe} | rest] when s <= pe -> [{ps, max(pe, e)} | rest]
      block, acc -> [block | acc]
    end)
    |> Enum.reverse()
  end

  @doc "Cuts blocks to [from, to) and drops the ones outside."
  def clip(blocks, from, to) do
    for {s, e} <- blocks, e > from, s < to, do: {max(s, from), min(e, to)}
  end

  @doc """
  Free slots of exactly `length` inside the `windows` (working hours),
  avoiding merged `busy` blocks. Slot starts are aligned to `step` from
  the window start (10:00, 10:30, ...).
  """
  def free_slots(busy, windows, length, step) do
    for {ws, we} <- windows,
        gap <- gaps(busy, ws, we),
        slot <- fit(gap, length, step, ws),
        do: slot
  end

  @doc "Working-hour windows {start_us, end_us} for each local day in [from, to)."
  def work_windows(from, to, tz, %Time{} = work_start, %Time{} = work_end, weekdays_only) do
    first = Zone.to_local(from, tz) |> NaiveDateTime.to_date()
    last = Zone.to_local(to - 1, tz) |> NaiveDateTime.to_date()

    for date <- Date.range(first, last),
        not weekdays_only or Date.day_of_week(date) <= 5,
        ws = Zone.to_utc_us(NaiveDateTime.new!(date, work_start), tz),
        we = Zone.to_utc_us(NaiveDateTime.new!(date, work_end), tz),
        s = max(ws, from),
        e = min(we, to),
        s < e,
        do: {s, e}
  end

  # Free gaps between busy blocks inside one window.
  defp gaps(busy, ws, we) do
    inside = for {s, e} <- busy, e > ws, s < we, do: {max(s, ws), min(e, we)}

    {cursor, acc} =
      Enum.reduce(inside, {ws, []}, fn {s, e}, {cur, acc} ->
        acc = if s > cur, do: [{cur, s} | acc], else: acc
        {max(cur, e), acc}
      end)

    acc = if cursor < we, do: [{cursor, we} | acc], else: acc
    Enum.reverse(acc)
  end

  defp fit({gs, ge}, length, step, origin) do
    first = origin + ceil_div(gs - origin, step) * step

    Stream.iterate(first, &(&1 + step))
    |> Stream.take_while(&(&1 + length <= ge))
    |> Enum.map(&{&1, &1 + length})
  end

  defp ceil_div(a, _b) when a <= 0, do: 0
  defp ceil_div(a, b), do: div(a + b - 1, b)

  # ── private ──────────────────────────────────────────────────────────

  defp allowed?(me, me), do: true
  defp allowed?(me, did), do: match?({:ok, _}, Contacts.get(did, me))

  defp people(me, dids, include_me) do
    dids = (List.wrap(dids) ++ if(include_me, do: [me], else: [])) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()

    cond do
      dids == [] -> {:error, :no_people}
      length(dids) > @max_people -> {:error, :too_many_people}
      true -> {:ok, dids}
    end
  end

  defp range(from_iso, to_iso) do
    with {:ok, from, _} <- Ids.parse_time(from_iso),
         {:ok, to, _} <- Ids.parse_time(to_iso) do
      cond do
        to <= from -> {:error, :invalid_range}
        to - from > @max_range_days * 86_400_000_000 -> {:error, :range_too_long}
        true -> {:ok, from, to}
      end
    end
  end

  defp minutes(n, lo, hi, err), do: if(is_integer(n) and n >= lo and n <= hi, do: {:ok, n}, else: {:error, err})

  defp clock(text) when is_binary(text) do
    case Time.from_iso8601(if(String.length(text) == 5, do: text <> ":00", else: text)) do
      {:ok, t} -> {:ok, t}
      _ -> {:error, :invalid_working_hours}
    end
  end

  defp clock(_), do: {:error, :invalid_working_hours}

  defp iso({s, e}), do: %{"start" => Zone.to_iso(s, "Etc/UTC"), "end" => Zone.to_iso(e, "Etc/UTC")}
  defp iso({s, e}, tz), do: %{"start" => Zone.to_iso(s, tz), "end" => Zone.to_iso(e, tz)}
end
