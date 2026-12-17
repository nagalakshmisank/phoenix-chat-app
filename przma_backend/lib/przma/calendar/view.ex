defmodule Przma.Calendar.View do
  @moduledoc """
  Stored rows -> API maps.

  The API returns the JSCalendar fields by their JSCalendar names
  (title, start, timeZone, duration, showWithoutTime, due, progress,
  recurrenceRules, alerts, privacy, freeBusyStatus ...) plus a few helpers
  the app needs to draw a calendar grid:

      occurrenceStart / occurrenceEnd   this occurrence as ISO time with offset,
                                        e.g. "2026-12-15T10:00:00+05:30"
      recurrenceId                      this occurrence's key (local start text)
      jscalendar                        the whole standard object (JSON)

  PRIVATE schedules: a "viewer" of a shared calendar sees only the time,
  titled "Busy" (isMasked = true). The owner, editors, the person who
  created it and invited guests see everything.
  """

  alias Przma.Calendar.{JSCal, Recurrence, Zone}

  @doc "true when this viewer must only see \"Busy\" for this schedule."
  def masked?(row, role, viewer_did) do
    js = JSCal.of(row)
    JSCal.private?(js) and role == "viewer" and row["created_by"] != viewer_did
  end

  @doc """
  One occurrence of a schedule. `occ` = %{start, end, rid} from
  Recurrence.occurrences/3, or nil for the series view (first occurrence).
  """
  def event(row, occ, role, my_note \\ nil, masked \\ false) do
    js0 = JSCal.of(row)
    js = if masked, do: JSCal.mask(js0), else: js0
    tz = JSCal.time_zone(js)
    occ = occ || first(js0)
    rid = occ && occ.rid

    base = %{
      "kind" => JSCal.item_kind(js),
      "event_id" => row["event_id"],
      "calendar_id" => row["calendar_id"],
      "owner_did" => row["owner_did"],
      "created_by" => row["created_by"],
      "edited_by" => row["edited_by"],
      "type" => js["@type"],
      "uid" => js["uid"],
      "title" => js["title"],
      "start" => js["start"],
      "time_zone" => tz,
      "duration" => js["duration"],
      "show_without_time" => js["showWithoutTime"] == true,
      "due" => js["due"],
      "progress" => if(JSCal.task?(js), do: JSCal.progress(js0, rid)),
      "recurrence_rules" => rules(js["recurrenceRules"]),
      "excluded_occurrences" => excluded(js),
      "is_recurring" => JSCal.recurring?(js),
      "privacy" => js["privacy"] || "public",
      "free_busy_status" => js["freeBusyStatus"] || "busy",
      "status" => js["status"] || row["status"],
      "color" => js["color"],
      "is_masked" => masked,
      "my_role" => role,
      "my_note" => my_note,
      "occurrence_start" => occ && Zone.to_iso(occ.start, tz),
      "occurrence_end" => occ && Zone.to_iso(occ.end, tz),
      "recurrence_id" => rid,
      "sort_key" => (occ && occ.start) || 0,
      "jscalendar" => js
    }

    if masked do
      base
    else
      Map.merge(base, %{
        "description" => js["description"],
        "location" => JSCal.location(js),
        "notes" => JSCal.vendor(js, :notes),
        "schedule_type" => JSCal.vendor(js, :schedule_type),
        "category" => JSCal.vendor(js, :category),
        "assigned_to" => JSCal.vendor(js, :assigned_to),
        "attachments" => JSCal.attachments(js),
        "alerts" => alerts(js),
        "sequence" => js["sequence"],
        "created" => js["created"],
        "updated" => js["updated"]
      })
    end
  end

  def invite(row) do
    row
    |> Map.take(~w(calendar_id event_id invitee_did invited_by status))
    |> Map.put("rsvp", rsvp(row["rsvp"]))
    |> Map.put("invited_at", iso(row["invited_at"]))
    |> Map.put("responded_at", iso(row["responded_at"]))
  end

  @doc "Older rows said \"pending\"; JSCalendar says \"needs-action\"."
  def rsvp("pending"), do: "needs-action"
  def rsvp(other), do: other

  # First occurrence (series view).
  defp first(js), do: Recurrence.first(js)

  defp rules(nil), do: nil

  defp rules(list) do
    Enum.map(list, fn r ->
      %{
        "frequency" => r["frequency"],
        "interval" => r["interval"] || 1,
        "by_day" => r["byDay"] && Enum.map(r["byDay"], & &1["day"]),
        "count" => r["count"],
        "until" => r["until"]
      }
    end)
  end

  defp excluded(js) do
    for({rid, %{"excluded" => true}} <- js["recurrenceOverrides"] || %{}, do: rid) |> Enum.sort()
  end

  defp alerts(js) do
    (js["alerts"] || %{}) |> Enum.sort() |> Enum.map(fn {_id, a} -> get_in(a, ["trigger", "offset"]) end) |> Enum.reject(&is_nil/1)
  end

  defp iso(nil), do: nil
  defp iso(us) when is_integer(us), do: Zone.to_iso(us, "Etc/UTC")
end
