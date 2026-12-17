defmodule Przma.Calendar.FreeBusyTest do
  # The pure slot finder behind commonFreeSlots (no database).
  use ExUnit.Case, async: true

  alias Przma.Calendar.{FreeBusy, Zone}

  setup_all do
    Application.ensure_all_started(:tzdata)
    :ok
  end

  @h 3_600_000_000
  @m 60_000_000

  defp utc(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.to_unix(dt, :microsecond)
  end

  test "overlapping and touching busy blocks are joined" do
    assert FreeBusy.merge([{5, 8}, {1, 3}, {2, 4}, {4, 5}, {10, 12}]) == [{1, 8}, {10, 12}]
  end

  test "blocks are cut to the range" do
    assert FreeBusy.clip([{0, 10}, {20, 30}, {40, 50}], 5, 25) == [{5, 10}, {20, 25}]
  end

  test "working-hour windows skip the weekend" do
    # Fri 18 Dec 2026 .. Mon 21 Dec 2026, India
    windows = FreeBusy.work_windows(utc("2026-12-18T00:00:00+05:30"), utc("2026-12-22T00:00:00+05:30"), "Asia/Kolkata", ~T[09:00:00], ~T[18:00:00], true)
    days = Enum.map(windows, fn {s, _} -> Zone.to_local(s, "Asia/Kolkata") |> NaiveDateTime.to_date() |> Date.to_iso8601() end)
    assert days == ["2026-12-18", "2026-12-21"]
  end

  test "free slots avoid busy times and line up on the step" do
    day = utc("2026-12-18T09:00:00+05:30")
    window = [{day, day + 3 * @h}]
    # busy 09:45-10:30
    busy = [{day + 45 * @m, day + 90 * @m}]

    slots = FreeBusy.free_slots(busy, window, 30 * @m, 30 * @m)
    starts = Enum.map(slots, fn {s, _} -> Zone.to_iso(s, "Asia/Kolkata") end)

    assert starts == [
             "2026-12-18T09:00:00+05:30",
             "2026-12-18T10:30:00+05:30",
             "2026-12-18T11:00:00+05:30",
             "2026-12-18T11:30:00+05:30"
           ]
  end

  test "a meeting longer than any gap gives no slot" do
    day = utc("2026-12-18T09:00:00+05:30")
    busy = [{day + 1 * @h, day + 2 * @h}]
    assert FreeBusy.free_slots(busy, [{day, day + 3 * @h}], 90 * @m, 30 * @m) == []
  end
end
