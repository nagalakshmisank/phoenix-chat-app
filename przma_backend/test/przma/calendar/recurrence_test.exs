defmodule Przma.Calendar.RecurrenceTest do
  # Repeating schedules on JSCalendar objects (replaces the pre-Phase-1 test).
  use ExUnit.Case, async: true

  alias Przma.Calendar.{JSCal, Recurrence, Zone}

  setup_all do
    Application.ensure_all_started(:tzdata)
    :ok
  end

  defp utc(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.to_unix(dt, :microsecond)
  end

  defp js(start, tz, rule, extra \\ %{}) do
    input = Map.merge(%{title: "x", start: start, time_zone: tz, recurrence_rules: rule && [rule]}, extra)
    {:ok, js} = JSCal.build(input, nil, %{})
    js
  end

  defp starts(js, from, to, tz), do: js |> Recurrence.occurrences(utc(from), utc(to)) |> Enum.map(&Zone.to_iso(&1.start, tz))

  test "one-off schedule inside and outside the range" do
    ev = js("2026-11-03T17:00:00", "Asia/Kolkata", nil)
    assert starts(ev, "2026-11-01T00:00:00Z", "2026-11-08T00:00:00Z", "Asia/Kolkata") == ["2026-11-03T17:00:00+05:30"]
    assert starts(ev, "2026-11-04T00:00:00Z", "2026-11-08T00:00:00Z", "Asia/Kolkata") == []
  end

  test "weekly on Monday and Wednesday keeps the local time" do
    ev = js("2026-11-02T09:00:00", "Asia/Kolkata", %{frequency: "weekly", by_day: ["mo", "we"]})

    assert starts(ev, "2026-11-01T00:00:00Z", "2026-11-12T00:00:00Z", "Asia/Kolkata") == [
             "2026-11-02T09:00:00+05:30",
             "2026-11-04T09:00:00+05:30",
             "2026-11-09T09:00:00+05:30",
             "2026-11-11T09:00:00+05:30"
           ]
  end

  test "New York weekly meeting stays at 10:00 across the daylight-saving change" do
    ev = js("2026-10-26T10:00:00", "America/New_York", %{frequency: "weekly"})

    assert starts(ev, "2026-10-25T00:00:00Z", "2026-11-10T00:00:00Z", "America/New_York") == [
             "2026-10-26T10:00:00-04:00",
             "2026-11-02T10:00:00-05:00",
             "2026-11-09T10:00:00-05:00"
           ]
  end

  test "count, until and skipped occurrences" do
    daily = js("2026-12-01T08:00:00", "Asia/Kolkata", %{frequency: "daily", count: 3})
    assert length(Recurrence.occurrences(daily, utc("2026-11-01T00:00:00Z"), utc("2027-01-01T00:00:00Z"))) == 3

    until = js("2026-12-01T08:00:00", "Asia/Kolkata", %{frequency: "daily", until: "2026-12-04T08:00:00"})
    assert length(Recurrence.occurrences(until, utc("2026-11-01T00:00:00Z"), utc("2027-01-01T00:00:00Z"))) == 4

    skipped = JSCal.exclude(until, "2026-12-02T08:00:00")
    assert starts(skipped, "2026-11-01T00:00:00Z", "2027-01-01T00:00:00Z", "Asia/Kolkata") == [
             "2026-12-01T08:00:00+05:30",
             "2026-12-03T08:00:00+05:30",
             "2026-12-04T08:00:00+05:30"
           ]
  end

  test "monthly on the 31st skips months without that day" do
    ev = js("2027-01-31T10:00:00", "Asia/Kolkata", %{frequency: "monthly"})
    days = ev |> Recurrence.occurrences(utc("2027-01-01T00:00:00Z"), utc("2027-06-01T00:00:00Z")) |> Enum.map(& &1.rid)
    assert days == ["2027-01-31T10:00:00", "2027-03-31T10:00:00", "2027-05-31T10:00:00"]
  end

  test "occurrence keys, next occurrence and occurs?" do
    ev = js("2026-12-01T08:00:00", "Asia/Kolkata", %{frequency: "daily"})
    second = utc("2026-12-02T02:30:00Z")

    assert Recurrence.rid_at(ev, second) == "2026-12-02T08:00:00"
    assert Recurrence.occurs?(ev, second)
    refute Recurrence.occurs?(ev, second + 60_000_000)
    assert Recurrence.next_after(ev, second) == utc("2026-12-03T02:30:00Z")
    assert Recurrence.first(ev).rid == "2026-12-01T08:00:00"
  end

  test "an occurrence knows its end from the duration" do
    ev = js("2026-12-01T08:00:00", "Asia/Kolkata", nil, %{duration: "PT1H30M"})
    [occ] = Recurrence.occurrences(ev, utc("2026-12-01T00:00:00Z"), utc("2026-12-02T00:00:00Z"))
    assert occ.end - occ.start == 90 * 60_000_000
  end
end
