defmodule Przma.Calendar.Recurrence do
  @moduledoc """
  Repeating schedules, kept as ONE stored row and expanded when read.

  Reads the JSCalendar properties of the object (see Przma.Calendar.JSCal):

      "start" / "due"         local time of the first occurrence
      "timeZone"              real zone, e.g. "America/New_York"
      "recurrenceRules"       [{"frequency": "daily" | "weekly" | "monthly" | "yearly",
                                "interval": 1,
                                "byDay": [{"day": "mo"}, {"day": "we"}],   (weekly only)
                                "count": 10  |  "until": "2027-03-31T23:59:59"}]
      "recurrenceOverrides"   {"2026-12-22T10:00:00": {"excluded": true}}

  Occurrences are generated in LOCAL time and only then turned into UTC
  with the zone's rules, so "every Monday 10:00 New York" stays at 10:00
  New York time across daylight-saving changes. The key of an occurrence
  ("recurrence id") is its local start text, as JSCalendar defines.

  Not supported yet: more than one rule, monthly "2nd Tuesday" style
  byDay, moving a single occurrence to another time.
  """

  alias Przma.Calendar.{Duration, JSCal, Zone}

  @days ~w(mo tu we th fr sa su)
  # Upper bound on generated periods, so a rule that never matches
  # (e.g. day 31 every 12 months starting in a 30-day month) still ends.
  @max_steps 20_000
  @max_results 2_000

  @doc """
  Occurrences overlapping [from_us, to_us):
  [%{start: utc_us, end: utc_us, rid: "2026-12-15T10:00:00"}].
  A one-off schedule returns zero or one.
  """
  def occurrences(js, from_us, to_us) do
    case JSCal.anchor(js) do
      nil ->
        []

      anchor ->
        tz = JSCal.time_zone(js)
        len = JSCal.occurrence_length(js)

        js
        |> stream(anchor)
        |> Stream.map(fn naive -> occurrence(naive, tz, len) end)
        |> Stream.take_while(&(&1.start < to_us))
        |> Stream.filter(&overlaps?(&1, from_us, to_us))
        |> Enum.take(@max_results)
    end
  end

  @doc "First occurrence of the series (%{start, end, rid}) or nil."
  def first(js) do
    with %NaiveDateTime{} = anchor <- JSCal.anchor(js),
         [naive] <- js |> stream(anchor) |> Enum.take(1) do
      occurrence(naive, JSCal.time_zone(js), JSCal.occurrence_length(js))
    else
      _ -> nil
    end
  end

  @doc "Start (UTC us) of the first occurrence starting strictly after `after_us`, or nil."
  def next_after(js, after_us) do
    with %NaiveDateTime{} = anchor <- JSCal.anchor(js) do
      tz = JSCal.time_zone(js)
      js |> stream(anchor) |> Stream.map(&Zone.to_utc_us(&1, tz)) |> Enum.find(&(&1 > after_us))
    end
  end

  @doc "Whether `occ_us` is still a valid occurrence start of this schedule."
  def occurs?(js, occ_us), do: rid_at(js, occ_us) != nil

  @doc "Recurrence id (local start text) of the occurrence starting at `occ_us`, or nil."
  def rid_at(js, occ_us) do
    with %NaiveDateTime{} = anchor <- JSCal.anchor(js) do
      tz = JSCal.time_zone(js)

      js
      |> stream(anchor)
      |> Stream.map(&{&1, Zone.to_utc_us(&1, tz)})
      |> Enum.find(fn {_naive, us} -> us >= occ_us end)
      |> case do
        {naive, ^occ_us} -> Zone.format_local(naive)
        _ -> nil
      end
    end
  end

  # ── generation ───────────────────────────────────────────────────────

  # All occurrence starts (local NaiveDateTime) in time order, after
  # count / until / excluded overrides.
  defp stream(js, anchor) do
    excluded = excluded(js)

    base =
      case js["recurrenceRules"] do
        [rule | _] ->
          until = until_naive(rule["until"])

          0..@max_steps
          |> Stream.flat_map(&step(rule["frequency"], anchor, rule, &1))
          |> maybe_take(rule["count"])
          |> Stream.take_while(&(is_nil(until) or NaiveDateTime.compare(&1, until) != :gt))

        _ ->
          [anchor]
      end

    Stream.reject(base, &MapSet.member?(excluded, Zone.format_local(&1)))
  end

  defp occurrence(naive, tz, len) do
    start = Zone.to_utc_us(naive, tz)
    finish = Zone.to_utc_us(Duration.add(naive, len), tz)
    %{start: start, end: max(finish, start), rid: Zone.format_local(naive)}
  end

  defp excluded(js) do
    for {rid, %{"excluded" => true}} <- js["recurrenceOverrides"] || %{}, into: MapSet.new(), do: rid
  end

  defp until_naive(nil), do: nil

  defp until_naive(text) do
    case Zone.parse_local(text) do
      {:ok, n} -> n
      _ -> nil
    end
  end

  defp maybe_take(stream, nil), do: stream
  defp maybe_take(stream, count), do: Stream.take(stream, count)

  defp step("daily", anchor, rule, k), do: [NaiveDateTime.add(anchor, k * interval(rule) * 86_400, :second)]

  defp step("weekly", anchor, rule, k) do
    date = NaiveDateTime.to_date(anchor)
    time = NaiveDateTime.to_time(anchor)
    week_start = Date.add(date, 1 - Date.day_of_week(date))
    base = Date.add(week_start, 7 * interval(rule) * k)

    wanted =
      case rule["byDay"] do
        [_ | _] = days -> Enum.map(days, &String.downcase(&1["day"] || ""))
        _ -> [Enum.at(@days, Date.day_of_week(date) - 1)]
      end

    wanted
    |> Enum.map(fn day -> Enum.find_index(@days, &(&1 == day)) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort()
    |> Enum.uniq()
    |> Enum.map(&NaiveDateTime.new!(Date.add(base, &1), time))
    |> Enum.filter(&(NaiveDateTime.compare(&1, anchor) != :lt))
  end

  defp step("monthly", anchor, rule, k) do
    total = anchor.year * 12 + (anchor.month - 1) + k * interval(rule)
    on_date(div(total, 12), rem(total, 12) + 1, anchor)
  end

  defp step("yearly", anchor, rule, k), do: on_date(anchor.year + k * interval(rule), anchor.month, anchor)
  defp step(_unknown, _anchor, _rule, _k), do: []

  # Same day-of-month and time; a month without that day is skipped
  # (31st in April, 29 Feb in a non-leap year).
  defp on_date(year, month, anchor) do
    case Date.new(year, month, anchor.day) do
      {:ok, date} -> [NaiveDateTime.new!(date, NaiveDateTime.to_time(anchor))]
      {:error, _} -> []
    end
  end

  defp interval(rule), do: rule["interval"] || 1

  defp overlaps?(%{start: s, end: s}, from, to), do: s >= from and s < to
  defp overlaps?(%{start: s, end: e}, from, to), do: s < to and e > from
end
