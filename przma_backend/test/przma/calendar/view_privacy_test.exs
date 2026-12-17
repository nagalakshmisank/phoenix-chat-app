defmodule Przma.Calendar.ViewPrivacyTest do
  # What the API shows for a schedule: JSCalendar names, Busy for private ones.
  use ExUnit.Case, async: true

  alias Przma.Calendar.{JSCal, View}

  setup_all do
    Application.ensure_all_started(:tzdata)
    :ok
  end

  defp row(extra) do
    {:ok, js} = JSCal.build(Map.merge(%{title: "Doctor", start: "2026-12-18T16:00:00", description: "Check-up", location: "Clinic"}, extra), nil, %{time_zone: "Asia/Kolkata"})
    %{"event_id" => "e1", "calendar_id" => "cal_1", "owner_did" => "did:przma:a", "created_by" => "did:przma:a", "status" => "confirmed", "jscal" => js}
  end

  test "the API uses JSCalendar names and shows the occurrence with its offset" do
    v = View.event(row(%{}), nil, "owner")
    assert v["type"] == "Event"
    assert v["start"] == "2026-12-18T16:00:00"
    assert v["time_zone"] == "Asia/Kolkata"
    assert v["duration"] == "PT1H"
    assert v["occurrence_start"] == "2026-12-18T16:00:00+05:30"
    assert v["occurrence_end"] == "2026-12-18T17:00:00+05:30"
    assert v["location"] == "Clinic"
    assert v["jscalendar"]["@type"] == "Event"
  end

  test "only a viewer of someone else's private schedule is masked" do
    r = row(%{privacy: "private"})
    assert View.masked?(r, "viewer", "did:przma:b")
    refute View.masked?(r, "editor", "did:przma:b")
    refute View.masked?(r, "guest", "did:przma:b")
    refute View.masked?(r, "viewer", "did:przma:a")
    refute View.masked?(row(%{}), "viewer", "did:przma:b")
  end

  test "a masked schedule shows Busy and the time, nothing else" do
    v = View.event(row(%{privacy: "private"}), nil, "viewer", nil, true)
    assert v["title"] == "Busy"
    assert v["is_masked"] == true
    assert v["occurrence_start"] == "2026-12-18T16:00:00+05:30"
    refute Map.has_key?(v, "description")
    refute Map.has_key?(v, "location")
    refute Map.has_key?(v, "attachments")
    assert v["jscalendar"]["title"] == "Busy"
  end

  test "old pending RSVP reads as the JSCalendar word" do
    assert View.rsvp("pending") == "needs-action"
    assert View.rsvp("accepted") == "accepted"
  end
end
