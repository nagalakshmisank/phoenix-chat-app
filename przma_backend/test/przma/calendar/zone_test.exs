defmodule Przma.Calendar.ZoneTest do
  # Real time zones through the tzdata library (daylight saving).
  use ExUnit.Case, async: true

  alias Przma.Calendar.Zone

  setup_all do
    Application.ensure_all_started(:tzdata)
    :ok
  end

  defp utc(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.to_unix(dt, :microsecond)
  end

  test "knows real zone names and refuses made-up ones" do
    assert Zone.valid?("Asia/Kolkata")
    assert Zone.valid?("America/New_York")
    refute Zone.valid?("Mars/Base")
    refute Zone.valid?(nil)
  end

  test "local time text has no offset" do
    assert Zone.parse_local("2026-12-15T10:00:00") == {:ok, ~N[2026-12-15 10:00:00]}
    assert Zone.parse_local("2026-12-15T10:00") == {:ok, ~N[2026-12-15 10:00:00]}
    assert Zone.parse_local("2026-12-15T10:00:00+05:30") == {:error, :invalid_local_time}
    assert Zone.parse_local("2026-12-15T10:00:00Z") == {:error, :invalid_local_time}
  end

  test "India has no daylight saving: always +05:30" do
    assert Zone.to_utc_us(~N[2026-12-15 10:00:00], "Asia/Kolkata") == utc("2026-12-15T04:30:00Z")
    assert Zone.to_utc_us(~N[2026-06-15 10:00:00], "Asia/Kolkata") == utc("2026-06-15T04:30:00Z")
  end

  test "New York 10:00 is 15:00 UTC in winter and 14:00 UTC in summer" do
    assert Zone.to_utc_us(~N[2026-12-15 10:00:00], "America/New_York") == utc("2026-12-15T15:00:00Z")
    assert Zone.to_utc_us(~N[2026-07-15 10:00:00], "America/New_York") == utc("2026-07-15T14:00:00Z")
    assert Zone.to_iso(utc("2026-07-15T14:00:00Z"), "America/New_York") == "2026-07-15T10:00:00-04:00"
  end

  test "a time inside the spring-forward gap moves forward, an ambiguous one takes the first" do
    # 8 Mar 2026: 02:00 -> 03:00 in New York, so 02:30 does not exist
    assert Zone.to_iso(Zone.to_utc_us(~N[2026-03-08 02:30:00], "America/New_York"), "America/New_York") ==
             "2026-03-08T03:30:00-04:00"

    # 1 Nov 2026: 01:30 happens twice; the first one is still daylight time (-04:00)
    assert Zone.to_iso(Zone.to_utc_us(~N[2026-11-01 01:30:00], "America/New_York"), "America/New_York") ==
             "2026-11-01T01:30:00-04:00"
  end

  test "offset and readable text" do
    assert Zone.offset_min(utc("2026-12-15T04:30:00Z"), "Asia/Kolkata") == 330
    assert Zone.human(utc("2026-12-15T04:30:00Z"), "Asia/Kolkata") == "15 Dec 2026, 10:00 (Asia/Kolkata)"
  end
end
