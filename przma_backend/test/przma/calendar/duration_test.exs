defmodule Przma.Calendar.DurationTest do
  # JSCalendar durations: "PT1H", "P1D", "-PT15M" (pure, no database)
  use ExUnit.Case, async: true

  alias Przma.Calendar.Duration

  test "parses hours, minutes, days and weeks" do
    assert Duration.parse("PT1H") == {:ok, %{sign: 1, days: 0, seconds: 3600}}
    assert Duration.parse("PT1H30M") == {:ok, %{sign: 1, days: 0, seconds: 5400}}
    assert Duration.parse("P1D") == {:ok, %{sign: 1, days: 1, seconds: 0}}
    assert Duration.parse("P2W") == {:ok, %{sign: 1, days: 14, seconds: 0}}
    assert Duration.parse("-PT15M") == {:ok, %{sign: -1, days: 0, seconds: 900}}
  end

  test "refuses bad text, years / months and negative lengths" do
    for bad <- ["", "1H", "PT", "P", "P1Y", "P1M", "PT1X", "abc", nil] do
      assert Duration.parse(bad) == {:error, :invalid_duration}, "should refuse #{inspect(bad)}"
    end

    assert Duration.parse_positive("-PT1H") == {:error, :invalid_duration}
  end

  test "formats back to the shortest standard text" do
    assert Duration.format(%{sign: 1, days: 0, seconds: 5400}) == "PT1H30M"
    assert Duration.format(%{sign: 1, days: 7, seconds: 0}) == "P1W"
    assert Duration.format(%{sign: 1, days: 1, seconds: 7200}) == "P1DT2H"
    assert Duration.format(%{sign: 1, days: 0, seconds: 0}) == "PT0S"
    assert Duration.from_minutes(-15) == "-PT15M"
    assert Duration.from_minutes(-1440) == "-P1D"
  end

  test "alert offsets become minutes before the start" do
    {:ok, d} = Duration.parse("-P1D")
    assert Duration.to_minutes(d) == -1440
  end

  test "adding a day moves the calendar date, not 24 exact hours" do
    {:ok, d} = Duration.parse("P1DT30M")
    assert Duration.add(~N[2026-12-31 23:45:00], d) == ~N[2027-01-02 00:15:00]
  end
end
