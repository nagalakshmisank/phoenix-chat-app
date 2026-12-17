defmodule Przma.Calendar.JSCalTest do
  # Building and reading the JSCalendar object stored for each schedule.
  use ExUnit.Case, async: true

  alias Przma.Calendar.JSCal

  setup_all do
    Application.ensure_all_started(:tzdata)
    :ok
  end

  defp event(extra), do: JSCal.build(Map.merge(%{title: "Team meeting", start: "2026-12-15T10:00:00"}, extra), nil, %{time_zone: "Asia/Kolkata"})

  test "a new event gets the standard JSCalendar shape and sensible defaults" do
    {:ok, js} = event(%{location: "Karur office", alerts: ["-PT15M"]})

    assert js["@type"] == "Event"
    assert js["start"] == "2026-12-15T10:00:00"
    assert js["timeZone"] == "Asia/Kolkata"
    assert js["duration"] == "PT1H"
    assert js["showWithoutTime"] == false
    assert js["privacy"] == "public"
    assert js["freeBusyStatus"] == "busy"
    assert js["status"] == "confirmed"
    assert js["locations"]["l1"] == %{"@type" => "Location", "name" => "Karur office"}
    assert js["alerts"]["a1"]["trigger"] == %{"@type" => "OffsetTrigger", "offset" => "-PT15M"}
  end

  test "all-day events are one day long and start at midnight" do
    {:ok, js} = event(%{start: "2026-12-25T15:20:00", show_without_time: true})
    assert js["start"] == "2026-12-25T00:00:00"
    assert js["duration"] == "P1D"
  end

  test "a task has a due time, progress and does not block time" do
    {:ok, js} = JSCal.build(%{type: "Task", title: "Pay rent", due: "2027-01-01T18:00:00"}, nil, %{})

    assert js["@type"] == "Task"
    assert js["progress"] == "needs-action"
    assert js["freeBusyStatus"] == "free"
    refute Map.has_key?(js, "duration")
    refute JSCal.blocks_time?(js)
    assert JSCal.anchor(js) == ~N[2027-01-01 18:00:00]
  end

  test "bad input is refused with a clear reason" do
    assert event(%{time_zone: "Mars/Base"}) == {:error, :invalid_time_zone}
    assert event(%{duration: "1 hour"}) == {:error, :invalid_duration}
    assert event(%{start: "2026-12-15T10:00:00+05:30"}) == {:error, :invalid_local_time}
    assert event(%{privacy: "hidden"}) == {:error, :invalid_privacy}
    assert event(%{alerts: ["+PT15M"]}) == {:error, :invalid_alerts}
    assert event(%{recurrence_rules: [%{frequency: "daily"}, %{frequency: "weekly"}]}) == {:error, :only_one_recurrence_rule}
    assert event(%{recurrence_rules: [%{frequency: "daily", by_day: ["mo"]}]}) == {:error, :by_day_only_for_weekly}
    assert event(%{recurrence_rules: [%{frequency: "daily", count: 5, until: "2027-01-01T00:00:00"}]}) == {:error, :count_or_until_not_both}
    assert JSCal.build(%{title: "x"}, nil, %{}) == {:error, :start_required}
    assert JSCal.build(%{type: "Task", title: "x"}, nil, %{}) == {:error, :due_required}
  end

  test "update keeps what was not sent and cannot change Event into Task" do
    {:ok, js} = event(%{color: "#1565c0"})
    {:ok, js2} = JSCal.build(%{title: "Team sync"}, js, %{})
    assert js2["title"] == "Team sync"
    assert js2["color"] == "#1565C0"
    assert js2["start"] == js["start"]
    assert JSCal.build(%{type: "Task"}, js, %{}) == {:error, :cannot_change_type}
  end

  test "alerts are read back as minutes before" do
    {:ok, js} = event(%{alerts: ["-P1D", "-PT15M"]})
    assert JSCal.alert_minutes(js) == [15, 1440]
  end

  test "a private schedule is masked to Busy with only the time" do
    {:ok, js} = event(%{privacy: "private", description: "Doctor", location: "Clinic"})
    masked = JSCal.mask(js)

    assert masked["title"] == "Busy"
    assert masked["start"] == js["start"]
    refute Map.has_key?(masked, "description")
    refute Map.has_key?(masked, "locations")
  end

  test "skip and complete use recurrenceOverrides keyed by the local start" do
    {:ok, js} = event(%{recurrence_rules: [%{frequency: "weekly"}]})
    js = JSCal.exclude(js, "2026-12-22T10:00:00")
    assert js["recurrenceOverrides"]["2026-12-22T10:00:00"] == %{"excluded" => true}

    {:ok, task} = JSCal.build(%{type: "Task", title: "Water plants", due: "2026-12-15T08:00:00", recurrence_rules: [%{frequency: "daily"}]}, nil, %{})
    task = JSCal.set_progress(task, "2026-12-16T08:00:00", "completed", 0)
    assert JSCal.progress(task, "2026-12-16T08:00:00") == "completed"
    assert JSCal.progress(task, "2026-12-17T08:00:00") == "needs-action"
  end

  test "rows written before Phase 1 are read as JSCalendar" do
    # 15 Dec 2025 10:00 India time, 1 hour, weekly on Monday, 15 min reminder
    old = %{
      "event_id" => "e1",
      "title" => "Old meeting",
      "starts_at" => 1_765_773_000_000_000,
      "ends_at" => 1_765_776_600_000_000,
      "utc_offset_min" => 330,
      "reminders" => [15],
      "location" => "Karur",
      "recurrence" => %{"freq" => "weekly", "interval" => 1, "by_day" => ["MO"], "exdates" => []}
    }

    js = JSCal.of(old)
    assert js["start"] == "2025-12-15T10:00:00"
    assert js["timeZone"] == "Asia/Kolkata"
    assert js["duration"] == "PT1H"
    assert JSCal.alert_minutes(js) == [15]
    assert JSCal.location(js) == "Karur"
    assert [%{"frequency" => "weekly", "byDay" => [%{"day" => "mo"}]}] = js["recurrenceRules"]
  end
end
