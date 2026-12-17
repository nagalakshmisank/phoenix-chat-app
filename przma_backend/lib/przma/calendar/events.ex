defmodule Przma.Calendar.Events do
  @moduledoc """
  Schedules (events and tasks): create, update, cancel, skip one
  occurrence, complete a task, read one, read a date range (one calendar
  or the caller's whole agenda), and find clashes.

      {calendar owner}/calendar/private/events.lance   {calendar_id}-{event_id}

  Each row stores the schedule in the JSCalendar format under "jscal",
  plus search-helper columns (see Przma.Calendar.JSCal). A schedule
  always lives in the database of the CALENDAR's owner, whoever created
  it. Repeating schedules are one row, expanded on read
  (Przma.Calendar.Recurrence). Cancel = status "cancelled" (no deletes).

  Who can see a schedule: anyone with a role on its calendar (Access),
  plus people invited to that single schedule (role "guest", see Invites).
  A PRIVATE schedule shows only "Busy" to viewers (see View.masked?/3).
  """

  alias Przma.Calendar.{Access, Calendars, Holidays, Ids, Invites, JSCal, Live, Notes, Recurrence, Reminders, Rows, View, Zone}
  alias Przma.Notify.Notifications
  alias Przma.Social.{Directory, Store}

  @max_range_days 400
  @legacy_keys ~w(starts_at ends_at utc_offset_min recurrence reminders title description location notes
                  color category schedule_type all_day assigned_to attachments)
  @timing_keys ~w(start due timeZone duration showWithoutTime recurrenceRules recurrenceOverrides alerts)

  # ── writes ───────────────────────────────────────────────────────────

  def create(%{did: me}, calendar_id, input) do
    with {:ok, ctx} <- Access.resolve_edit(me, calendar_id),
         {:ok, js} <- JSCal.build(input, nil, %{time_zone: calendar_zone(ctx)}) do
      event_id = Ids.event_id()
      js = JSCal.stamp(js, event_id, Ids.now_us(), nil)

      row =
        js
        |> JSCal.index()
        |> Map.merge(%{
          "event_id" => event_id,
          "calendar_id" => calendar_id,
          "owner_did" => ctx.owner,
          "created_by" => me,
          "status" => "confirmed",
          "format" => "jscalendar",
          "jscal" => js
        })

      with :ok <- Store.put(ctx.owner, "calendar", "events", Ids.event_row(calendar_id, event_id), row) do
        Reminders.schedule(me, row)
        Live.publish(calendar_id, "event_created", me, %{"event_id" => event_id})
        {:ok, View.event(row, nil, ctx.role)}
      end
    end
  end

  @doc "Changes only the fields sent. Editors and owner only."
  def update(%{did: me}, calendar_id, event_id, input) do
    with {:ok, ctx} <- Access.resolve_edit(me, calendar_id),
         {:ok, row} <- fetch_active(ctx.owner, calendar_id, event_id),
         old = JSCal.of(row),
         {:ok, js} <- JSCal.build(input, old, %{time_zone: calendar_zone(ctx)}) do
      js = JSCal.stamp(js, event_id, Ids.now_us(), old)
      save(ctx.owner, me, row, js, old, "updated")
      |> case do
        {:ok, updated} -> {:ok, View.event(updated, nil, ctx.role, Notes.get(me, event_id))}
        err -> err
      end
    end
  end

  def cancel(%{did: me}, calendar_id, event_id) do
    with {:ok, ctx} <- Access.resolve_edit(me, calendar_id),
         {:ok, row} <- fetch_active(ctx.owner, calendar_id, event_id) do
      js = row |> JSCal.of() |> JSCal.cancel() |> JSCal.stamp(event_id, Ids.now_us(), JSCal.of(row))

      with :ok <-
             Store.put(ctx.owner, "calendar", "events", Ids.event_row(calendar_id, event_id), %{
               "status" => "cancelled",
               "jscal" => js,
               "format" => "jscalendar",
               "edited_by" => me,
               "edited_at" => Ids.now_us()
             }) do
        tell_invitees(me, ctx.owner, row, "EventCancelled", "cancelled")
        Live.publish(calendar_id, "event_cancelled", me, %{"event_id" => event_id})
        {:ok, true}
      end
    end
  end

  @doc """
  Repeating schedules: drop one occurrence (e.g. no meeting on a holiday).
  `occurrence` = its occurrenceStart ("2026-12-22T10:00:00+05:30") or its
  recurrenceId ("2026-12-22T10:00:00").
  """
  def skip_occurrence(%{did: me}, calendar_id, event_id, occurrence) do
    with {:ok, ctx} <- Access.resolve_edit(me, calendar_id),
         {:ok, row} <- fetch_active(ctx.owner, calendar_id, event_id),
         js = JSCal.of(row),
         :ok <- if(JSCal.recurring?(js), do: :ok, else: {:error, :not_recurring}),
         {:ok, rid} <- occurrence_id(js, occurrence) do
      new = js |> JSCal.exclude(rid) |> JSCal.stamp(event_id, Ids.now_us(), js)

      with {:ok, _} <- save(ctx.owner, me, row, new, js, nil), do: {:ok, true}
    end
  end

  @doc """
  Tasks: mark done ("completed") or not done ("needs-action"). For a
  repeating task pass `occurrence` to tick just that one.
  Anyone who may edit the calendar, or the person it is assigned to.
  """
  def set_progress(%{did: me}, calendar_id, event_id, occurrence, progress) do
    with {:ok, %{owner: owner, role: role}} <- Access.resolve(me, calendar_id),
         {:ok, row} <- fetch_active(owner, calendar_id, event_id),
         js = JSCal.of(row),
         :ok <- if(JSCal.task?(js), do: :ok, else: {:error, :not_a_task}),
         :ok <- if(Access.can_edit?(role) or JSCal.vendor(js, :assigned_to) == me, do: :ok, else: {:error, :forbidden}),
         {:ok, rid} <- task_occurrence(js, occurrence) do
      new = js |> JSCal.set_progress(rid, progress, Ids.now_us()) |> JSCal.stamp(event_id, Ids.now_us(), js)

      with {:ok, updated} <- save(owner, me, row, new, js, nil) do
        occ = if rid, do: Enum.find(occurrences_of(updated), &(&1.rid == rid)), else: nil
        {:ok, View.event(updated, occ, role, Notes.get(me, event_id))}
      end
    end
  end

  # ── reads ────────────────────────────────────────────────────────────

  @doc "One schedule (series view) with my role and my private note."
  def get(%{did: me}, calendar_id, event_id) do
    with {:ok, %{event: row, role: role}} <- visible(me, calendar_id, event_id) do
      {:ok, View.event(row, nil, role, Notes.get(me, event_id), View.masked?(row, role, me))}
    end
  end

  @doc "Occurrences in [from, to) of ONE calendar, plus its region's holidays."
  def list_calendar(%{did: me}, calendar_id, from_iso, to_iso) do
    with {:ok, from, to} <- range(from_iso, to_iso),
         {:ok, %{owner: owner, role: role, calendar: calendar}} <- Access.resolve(me, calendar_id) do
      notes = Notes.map_for(me)

      items =
        for {row, occ} <- expand_calendar(owner, calendar_id, from, to),
            do: View.event(row, occ, role, notes[row["event_id"]], View.masked?(row, role, me))

      {:ok, sort(items ++ Holidays.overlay([calendar["region"]], from, to))}
    end
  end

  @doc """
  The caller's agenda for [from, to): every calendar they can see, plus
  single schedules they were invited to, plus regional holidays.
  `calendar_ids` narrows it to some calendars (nil = all).
  """
  def agenda(%{did: me} = who, from_iso, to_iso, calendar_ids \\ nil) do
    with {:ok, from, to} <- range(from_iso, to_iso),
         {:ok, calendars} <- Calendars.list_mine(me) do
      calendars = if calendar_ids, do: Enum.filter(calendars, &(&1["calendar_id"] in calendar_ids)), else: calendars
      notes = Notes.map_for(me)

      items =
        for {row, occ, role} <- collect(who, calendars, from, to),
            do: View.event(row, occ, role, notes[row["event_id"]], View.masked?(row, role, me))

      regions = calendars |> Enum.map(& &1["region"]) |> Enum.reject(&is_nil/1) |> Enum.uniq()
      {:ok, sort(items ++ Holidays.overlay(regions, from, to))}
    end
  end

  @doc "My tasks in [from, to) by due time. status: open | done | all."
  def tasks(me, from_iso, to_iso, status \\ "open") do
    with {:ok, items} <- agenda(me, from_iso, to_iso) do
      tasks = Enum.filter(items, &(&1["kind"] == "task"))

      case status do
        "open" -> {:ok, Enum.reject(tasks, &(&1["progress"] in ~w(completed cancelled)))}
        "done" -> {:ok, Enum.filter(tasks, &(&1["progress"] == "completed"))}
        "all" -> {:ok, tasks}
        _ -> {:error, :invalid_status}
      end
    end
  end

  @doc """
  Overlap warning: my schedules that clash with [start, end). Only
  "busy" events count (not tasks, not "free" events, not holidays).
  `exclude_event_id` = the schedule being edited.
  """
  def conflicts(%{did: me} = who, start_iso, end_iso, exclude_event_id \\ nil) do
    with {:ok, from, to} <- range(start_iso, end_iso),
         {:ok, calendars} <- Calendars.list_mine(me) do
      notes = Notes.map_for(me)

      items =
        for {row, occ, role} <- collect(who, calendars, from, to),
            row["event_id"] != exclude_event_id,
            JSCal.blocks_time?(JSCal.of(row)),
            occ.start < to and occ.end > from,
            do: View.event(row, occ, role, notes[row["event_id"]], View.masked?(row, role, me))

      {:ok, sort(items)}
    end
  end

  @doc """
  Busy blocks of `did` in [from, to) (UTC microseconds) for free/busy:
  schedules on calendars `did` OWNS or EDITS, plus schedules they
  accepted. No titles, only times. "free" events and tasks are ignored.
  """
  def busy_blocks(did, from, to) do
    {:ok, calendars} = Calendars.list_mine(did)
    mine = Enum.filter(calendars, &Access.can_edit?(&1["my_role"]))

    own =
      for c <- mine,
          {row, occ} <- expand_calendar(c["owner_did"], c["calendar_id"], from, to),
          JSCal.blocks_time?(JSCal.of(row)),
          do: {occ.start, occ.end}

    seen = MapSet.new(mine, & &1["calendar_id"])

    invited =
      for p <- Invites.my_invited(did),
          p["rsvp"] in ~w(accepted tentative),
          not MapSet.member?(seen, p["calendar_id"]),
          {:ok, row} <- [fetch_active(p["owner_did"], p["calendar_id"], p["event_id"])],
          JSCal.blocks_time?(JSCal.of(row)),
          occ <- Recurrence.occurrences(JSCal.of(row), from, to),
          do: {occ.start, occ.end}

    own ++ invited
  end

  # ── shared helpers (also used by Invites, Notes, Reminders) ──────────

  def fetch(owner, calendar_id, event_id) do
    if Ids.valid?(calendar_id) and Ids.valid?(event_id),
      do: Store.get(owner, "calendar", "events", Ids.event_row(calendar_id, event_id)),
      else: {:error, :not_found}
  end

  def fetch_active(owner, calendar_id, event_id) do
    case fetch(owner, calendar_id, event_id) do
      {:ok, %{"status" => "cancelled"}} -> {:error, :not_found}
      other -> other
    end
  end

  @doc "{:ok, %{owner, event, role}} if `did` may see this schedule (calendar role or invite)."
  def visible(did, calendar_id, event_id) do
    case Access.resolve(did, calendar_id) do
      {:ok, ctx} ->
        with {:ok, event} <- fetch_active(ctx.owner, calendar_id, event_id),
             do: {:ok, %{owner: ctx.owner, event: event, role: ctx.role}}

      {:error, :forbidden} ->
        with {:ok, owner} <- Access.owner_of(calendar_id),
             {:ok, %{"status" => "active"}} <- Invites.get(owner, calendar_id, event_id, did),
             {:ok, event} <- fetch_active(owner, calendar_id, event_id) do
          {:ok, %{owner: owner, event: event, role: "guest"}}
        else
          _ -> {:error, :forbidden}
        end

      err ->
        err
    end
  end

  @doc "Readable start of a schedule for notification text."
  def human_start(row) do
    js = JSCal.of(row)

    case Recurrence.first(js) do
      %{start: us} -> Zone.human(us, JSCal.time_zone(js))
      _ -> ""
    end
  end

  # ── private ──────────────────────────────────────────────────────────

  # Writes the new object + helper columns; reminders / invitees / live.
  defp save(owner, me, row, js, old, verb) do
    cleared = Map.new(@legacy_keys, &{&1, nil})

    changes =
      cleared
      |> Map.merge(JSCal.index(js))
      |> Map.merge(%{"jscal" => js, "format" => "jscalendar", "edited_by" => me, "edited_at" => Ids.now_us()})

    updated = Map.merge(row, changes)

    with :ok <- Store.put(owner, "calendar", "events", Ids.event_row(row["calendar_id"], row["event_id"]), changes) do
      if timing_changed?(old, js), do: reschedule_all(owner, updated)
      if verb, do: tell_invitees(me, owner, updated, "EventUpdated", verb)
      Live.publish(row["calendar_id"], "event_updated", me, %{"event_id" => row["event_id"]})
      {:ok, updated}
    end
  end

  # {row, occurrence, role} for every visible schedule in [from, to).
  defp collect(%{did: me}, calendars, from, to) do
    seen = MapSet.new(calendars, & &1["calendar_id"])

    from_calendars =
      for c <- calendars,
          {row, occ} <- expand_calendar(c["owner_did"], c["calendar_id"], from, to),
          do: {row, occ, c["my_role"]}

    from_invites =
      for p <- Invites.my_invited(me),
          not MapSet.member?(seen, p["calendar_id"]),
          {:ok, row} <- [fetch_active(p["owner_did"], p["calendar_id"], p["event_id"])],
          occ <- Recurrence.occurrences(JSCal.of(row), from, to),
          do: {row, occ, "guest"}

    from_calendars ++ from_invites
  end

  defp expand_calendar(owner, calendar_id, from, to) do
    case Rows.all(owner, "events", Ids.event_prefix(calendar_id)) do
      {:ok, rows} ->
        for %{"status" => "confirmed"} = row <- rows,
            occ <- Recurrence.occurrences(JSCal.of(row), from, to),
            do: {row, occ}

      _ ->
        []
    end
  end

  defp occurrences_of(row) do
    js = JSCal.of(row)

    case Recurrence.first(js) do
      %{start: s} -> Recurrence.occurrences(js, s, s + 400 * 86_400_000_000)
      _ -> []
    end
  end

  defp occurrence_id(js, occurrence) when is_binary(occurrence) do
    tz = JSCal.time_zone(js)

    us =
      case Ids.parse_time(occurrence) do
        {:ok, us, _} ->
          us

        _ ->
          case Zone.parse_local(occurrence) do
            {:ok, naive} -> Zone.to_utc_us(naive, tz)
            _ -> nil
          end
      end

    case us && Recurrence.rid_at(js, us) do
      rid when is_binary(rid) -> {:ok, rid}
      _ -> {:error, :not_an_occurrence}
    end
  end

  defp occurrence_id(_js, _), do: {:error, :not_an_occurrence}

  # One-off task: no occurrence needed. Repeating task: occurrence required.
  defp task_occurrence(js, occurrence) do
    cond do
      not JSCal.recurring?(js) -> {:ok, nil}
      is_binary(occurrence) -> occurrence_id(js, occurrence)
      true -> {:error, :occurrence_required}
    end
  end

  defp calendar_zone(%{calendar: calendar}) do
    tz = calendar["timezone"]
    if Zone.valid?(tz), do: tz, else: "Asia/Kolkata"
  end

  defp sort(items), do: Enum.sort_by(items, & &1["sort_key"])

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

  defp timing_changed?(old, new), do: Enum.any?(@timing_keys, &(old[&1] != new[&1]))

  # Creator + everyone who accepted gets their reminders queued again.
  # Rows queued for the old time are skipped when they come due.
  defp reschedule_all(owner, row) do
    people = [row["created_by"] | Invites.dids(owner, row, ~w(accepted tentative))]
    Enum.each(Enum.uniq(people), &Reminders.schedule(&1, row))
  end

  defp tell_invitees(me, owner, row, activity, verb) do
    recipients = Invites.dids(owner, row, ~w(needs-action pending accepted tentative)) -- [me]

    if recipients != [] do
      Notifications.send(
        recipients,
        me,
        activity,
        "calendar",
        "#{Directory.display_name(me)} #{verb} \"#{JSCal.title(JSCal.of(row))}\" (#{human_start(row)}).",
        %{"calendar_id" => row["calendar_id"], "event_id" => row["event_id"]}
      )
    end

    :ok
  end
end
