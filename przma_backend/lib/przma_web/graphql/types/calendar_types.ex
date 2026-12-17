defmodule PRZMAWeb.Graphql.Types.CalendarTypes do
  @moduledoc """
  Calendar service API. Schedules use JSCalendar (RFC 8984) field names:
  local "start" + real "timeZone" + "duration" (Phase 1). Query ranges
  (from / to) are ISO-8601 strings with an offset, e.g.
  "2026-11-03T17:00:00+05:30"; occurrenceStart / occurrenceEnd come back
  in the schedule's own zone.
  Logic lives in Przma.Calendar.*; results are string-keyed maps (the
  schema's middleware reads both string and atom keys).
  """
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.CalendarResolver

  @desc "A JSON object (the JSCalendar representation of a schedule)."
  scalar :calendar_json, name: "CalendarJSON" do
    serialize & &1

    parse fn
      %Absinthe.Blueprint.Input.String{value: v} ->
        case Jason.decode(v) do
          {:ok, %{} = m} -> {:ok, m}
          _ -> :error
        end

      %Absinthe.Blueprint.Input.Null{} ->
        {:ok, nil}

      _ ->
        :error
    end
  end

  # ── objects ──────────────────────────────────────────────────────────

  object :calendar do
    field :calendar_id, :string
    field :owner_did, :string
    @desc "Name to show for owner_did (display name, else nickname)"
    field :owner_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :owner_did) end
    end
    field :name, :string
    @desc "personal | family | friends | business | school"
    field :calendar_type, :string
    field :color, :string
    field :timezone, :string
    @desc "Holiday region: IN, IN_TN, ..."
    field :region, :string
    field :is_default, :boolean
    @desc "owner | editor | viewer"
    field :my_role, :string
    field :status, :string
  end

  object :calendar_share do
    field :calendar_id, :string
    @desc "user | circle"
    field :target_type, :string
    @desc "DID or circle id"
    field :target, :string
    @desc "viewer | editor"
    field :role, :string
    field :shared_by, :string
    field :status, :string
  end

  object :calendar_attachment do
    @desc "Content hash from uploadFile / uploadBlob"
    field :cas, :string
    field :name, :string
  end

  @desc "JSCalendar RecurrenceRule"
  object :calendar_recurrence_rule do
    @desc "daily | weekly | monthly | yearly"
    field :frequency, :string
    field :interval, :integer
    @desc "weekly only: mo tu we th fr sa su"
    field :by_day, list_of(:string)
    field :count, :integer
    @desc "Local time in the schedule's timeZone, e.g. 2027-03-31T23:59:59"
    field :until, :string
  end

  @desc """
  One occurrence of a schedule (a repeating one appears once per
  occurrence), or a holiday. Field names follow JSCalendar (RFC 8984);
  `jscalendar` is the whole standard object.
  """
  object :calendar_event do
    @desc "event | task | holiday"
    field :kind, :string
    field :event_id, :string
    field :calendar_id, :string
    field :owner_did, :string
    @desc "Name to show for owner_did (display name, else nickname)"
    field :owner_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :owner_did) end
    end
    field :created_by, :string
    field :edited_by, :string

    @desc "JSCalendar @type: Event | Task"
    field :type, :string
    field :uid, :string
    field :title, :string
    field :description, :string
    field :location, :string
    @desc "Local start time, no offset, e.g. 2026-12-15T10:00:00 (read it with timeZone)"
    field :start, :string
    @desc "IANA zone, e.g. Asia/Kolkata, America/New_York"
    field :time_zone, :string
    @desc "ISO-8601 duration, e.g. PT1H, PT30M, P1D (events)"
    field :duration, :string
    @desc "true = all-day"
    field :show_without_time, :boolean
    @desc "Tasks: local due time"
    field :due, :string
    @desc "Tasks: needs-action | in-process | completed | failed | cancelled (this occurrence)"
    field :progress, :string
    field :recurrence_rules, list_of(:calendar_recurrence_rule)
    @desc "recurrenceIds of skipped occurrences"
    field :excluded_occurrences, list_of(:string)
    field :is_recurring, :boolean
    @desc "Alert offsets before the start (tasks: due), e.g. -PT15M, -P1D"
    field :alerts, list_of(:string)
    @desc "public | private (private: viewers only see Busy)"
    field :privacy, :string
    @desc "busy | free (free = does not block free/busy or clash warnings)"
    field :free_busy_status, :string
    @desc "confirmed | cancelled"
    field :status, :string
    @desc "#RRGGBB"
    field :color, :string
    field :sequence, :integer
    field :created, :string
    field :updated, :string

    @desc "Shared notes: everyone who can see the schedule"
    field :notes, :string
    @desc "My private note (only I can see it)"
    field :my_note, :string
    @desc "meeting | appointment | birthday | ... (see scheduleTypes)"
    field :schedule_type, :string
    field :category, :string
    field :assigned_to, :string
    field :attachments, list_of(:calendar_attachment)

    @desc "This occurrence as ISO time with offset, e.g. 2026-12-15T10:00:00+05:30"
    field :occurrence_start, :string
    field :occurrence_end, :string
    @desc "This occurrence's key (its local start), for skipOccurrence / completeTask"
    field :recurrence_id, :string
    @desc "true = private schedule shown to a viewer: only the time is real"
    field :is_masked, :boolean
    @desc "owner | editor | viewer | guest (invited to this schedule only)"
    field :my_role, :string
    @desc "The whole JSCalendar object (masked for private schedules)"
    field :jscalendar, :calendar_json

    @desc "Holidays only: public | optional | festival"
    field :holiday_kind, :string
    field :region, :string
  end

  object :calendar_time_block do
    field :start, :string
    field :end, :string
  end

  @desc "Busy times of one person (no titles). visible = false: their calendar is not shared with you."
  object :calendar_free_busy do
    field :did, :string
    field :name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :did) end
    end
    field :visible, :boolean
    field :busy, list_of(:calendar_time_block)
  end

  object :calendar_free_slots do
    @desc "Times when everyone is free (in the requested timeZone)"
    field :slots, list_of(:calendar_time_block)
    @desc "People whose calendar we could not check"
    field :hidden, list_of(:string)
  end

  object :calendar_invite do
    field :calendar_id, :string
    field :event_id, :string
    field :invitee_did, :string
    @desc "Name to show for invitee_did (display name, else nickname)"
    field :invitee_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :invitee_did) end
    end
    field :invitee_nickname, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.nickname(parent, :invitee_did) end
    end
    @desc "needs-action | accepted | tentative | declined (JSCalendar participationStatus)"
    field :rsvp, :string
    field :invited_by, :string
    field :invited_at, :string
    field :responded_at, :string
  end

  @desc "Live change on a calendar: event_created, event_updated, event_cancelled, rsvp_changed, calendar_updated, calendar_shared."
  object :calendar_update do
    field :calendar_id, :string
    field :event, :string
    field :event_id, :string
    field :actor_did, :string
    field :at, :string
  end

  # ── inputs ───────────────────────────────────────────────────────────

  input_object :calendar_attachment_input do
    field :cas, non_null(:string)
    field :name, :string
  end

  input_object :calendar_recurrence_rule_input do
    @desc "daily | weekly | monthly | yearly"
    field :frequency, non_null(:string)
    field :interval, :integer
    @desc "weekly only: mo tu we th fr sa su"
    field :by_day, list_of(:string)
    @desc "count OR until, not both"
    field :count, :integer
    @desc "Local time, e.g. 2027-03-31T23:59:59"
    field :until, :string
  end

  @desc """
  A schedule in JSCalendar terms. Fields you leave out are not changed
  (update). Send null to clear a field.
  """
  input_object :calendar_event_input do
    @desc "Event (default) | Task"
    field :type, :string
    field :title, :string
    field :description, :string
    field :location, :string
    @desc "Local start, no offset: 2026-12-15T10:00:00"
    field :start, :string
    @desc "IANA zone; default = the calendar's timezone"
    field :time_zone, :string
    @desc "Events: PT1H (default), PT30M, P1D ..."
    field :duration, :string
    @desc "true = all-day"
    field :show_without_time, :boolean
    @desc "Tasks: local due time, e.g. 2027-01-01T18:00:00"
    field :due, :string
    @desc "At most one rule"
    field :recurrence_rules, list_of(:calendar_recurrence_rule_input)
    @desc "Offsets before the start / due: [\"-PT15M\", \"-P1D\"] (max 5). [] = no alerts"
    field :alerts, list_of(:string)
    @desc "public (default) | private"
    field :privacy, :string
    @desc "busy (default for events) | free"
    field :free_busy_status, :string
    field :notes, :string
    @desc "#RRGGBB, e.g. #1565C0"
    field :color, :string
    field :category, :string
    @desc "One of scheduleTypes"
    field :schedule_type, :string
    field :assigned_to, :string
    field :attachments, list_of(:calendar_attachment_input)
  end

  # ── queries ──────────────────────────────────────────────────────────

  object :calendar_queries do
    @desc "Every calendar I can see (my own + shared with me + shared with my circles). Creates my default calendar if missing."
    field :my_calendars, list_of(:calendar) do
      resolve &CalendarResolver.my_calendars/2
    end

    field :calendar, :calendar do
      arg :calendar_id, non_null(:string)
      resolve &CalendarResolver.calendar/2
    end

    @desc "Owner only."
    field :calendar_shares, list_of(:calendar_share) do
      arg :calendar_id, non_null(:string)
      resolve &CalendarResolver.shares/2
    end

    @desc "Occurrences of one calendar in [from, to), plus its region's holidays."
    field :calendar_events, list_of(:calendar_event) do
      arg :calendar_id, non_null(:string)
      arg :from, non_null(:string)
      arg :to, non_null(:string)
      resolve &CalendarResolver.calendar_events/2
    end

    @desc "My agenda in [from, to): all my calendars + events I'm invited to + holidays. calendarIds narrows it."
    field :my_agenda, list_of(:calendar_event) do
      arg :from, non_null(:string)
      arg :to, non_null(:string)
      arg :calendar_ids, list_of(:string)
      resolve &CalendarResolver.agenda/2
    end

    field :calendar_event, :calendar_event do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      resolve &CalendarResolver.event/2
    end

    field :event_invites, list_of(:calendar_invite) do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      resolve &CalendarResolver.invites/2
    end

    @desc "Schedule (event) types for the type selector."
    field :schedule_types, list_of(:string) do
      resolve &CalendarResolver.schedule_types/2
    end

    field :holidays, list_of(:calendar_event) do
      arg :region, non_null(:string)
      arg :from, non_null(:string)
      arg :to, non_null(:string)
      resolve &CalendarResolver.holidays/2
    end

    @desc "My tasks with a due time in [from, to). status: open (default) | done | all"
    field :my_tasks, list_of(:calendar_event) do
      arg :from, non_null(:string)
      arg :to, non_null(:string)
      arg :status, :string
      resolve &CalendarResolver.my_tasks/2
    end

    @desc "Overlap warning: my busy schedules that clash with [start, end). excludeEventId = the one being edited."
    field :check_conflicts, list_of(:calendar_event) do
      arg :start, non_null(:string)
      arg :end, non_null(:string)
      arg :exclude_event_id, :string
      resolve &CalendarResolver.check_conflicts/2
    end

    @desc "Busy times (no titles) of people who have me in their contacts. Max 20 people, 62 days."
    field :free_busy, list_of(:calendar_free_busy) do
      arg :user_dids, non_null(list_of(non_null(:string)))
      arg :from, non_null(:string)
      arg :to, non_null(:string)
      resolve &CalendarResolver.free_busy/2
    end

    @desc "Suggested times when I and everyone in userDids are free, inside working hours."
    field :common_free_slots, :calendar_free_slots do
      arg :user_dids, non_null(list_of(non_null(:string)))
      arg :from, non_null(:string)
      arg :to, non_null(:string)
      @desc "Default 30"
      arg :duration_minutes, :integer
      @desc "Default Asia/Kolkata"
      arg :time_zone, :string
      @desc "HH:MM, default 09:00"
      arg :work_start, :string
      @desc "HH:MM, default 18:00"
      arg :work_end, :string
      @desc "Default true (Mon-Fri)"
      arg :weekdays_only, :boolean
      @desc "Slot start step, default 30"
      arg :step_minutes, :integer
      @desc "Default 10, max 50"
      arg :limit, :integer
      resolve &CalendarResolver.common_free_slots/2
    end

    @desc "Common IANA time zones for a picker (any valid IANA name is accepted)."
    field :time_zones, list_of(:string) do
      resolve &CalendarResolver.time_zones/2
    end
  end

  # ── mutations ────────────────────────────────────────────────────────

  object :calendar_mutations do
    field :create_calendar, :calendar do
      arg :name, non_null(:string)
      arg :calendar_type, :string
      arg :color, :string
      arg :timezone, :string
      arg :region, :string
      resolve &CalendarResolver.create_calendar/2
    end

    @desc "Owner only."
    field :update_calendar, :calendar do
      arg :calendar_id, non_null(:string)
      arg :name, :string
      arg :color, :string
      arg :timezone, :string
      arg :region, :string
      resolve &CalendarResolver.update_calendar/2
    end

    @desc "Make one of my own calendars the default (only one default at a time)."
    field :set_default_calendar, :calendar do
      arg :calendar_id, non_null(:string)
      resolve &CalendarResolver.set_default_calendar/2
    end

    @desc "Owner only; not the default calendar."
    field :archive_calendar, :boolean do
      arg :calendar_id, non_null(:string)
      resolve &CalendarResolver.archive_calendar/2
    end

    @desc "Owner only. role: viewer | editor"
    field :share_calendar_with_user, :calendar_share do
      arg :calendar_id, non_null(:string)
      arg :user_did, non_null(:string)
      arg :role, non_null(:string)
      resolve &CalendarResolver.share_with_user/2
    end

    @desc "Owner only, and the owner must be a member of the circle. role: viewer | editor"
    field :share_calendar_with_circle, :calendar_share do
      arg :calendar_id, non_null(:string)
      arg :circle_id, non_null(:string)
      arg :role, non_null(:string)
      resolve &CalendarResolver.share_with_circle/2
    end

    @desc "Owner only. Pass userDid OR circleId."
    field :unshare_calendar, :boolean do
      arg :calendar_id, non_null(:string)
      arg :user_did, :string
      arg :circle_id, :string
      resolve &CalendarResolver.unshare/2
    end

    @desc "Owner or editor of the calendar."
    field :create_event, :calendar_event do
      arg :calendar_id, non_null(:string)
      arg :input, non_null(:calendar_event_input)
      resolve &CalendarResolver.create_event/2
    end

    field :update_event, :calendar_event do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :input, non_null(:calendar_event_input)
      resolve &CalendarResolver.update_event/2
    end

    field :cancel_event, :boolean do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      resolve &CalendarResolver.cancel_event/2
    end

    @desc "Repeating schedules: skip one occurrence (pass its occurrenceStart or recurrenceId)."
    field :skip_occurrence, :boolean do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :occurrence_start, non_null(:string)
      resolve &CalendarResolver.skip_occurrence/2
    end

    field :invite_to_event, list_of(:calendar_invite) do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :user_dids, non_null(list_of(non_null(:string)))
      resolve &CalendarResolver.invite/2
    end

    @desc "response: accepted | tentative | declined"
    field :rsvp_event, :boolean do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :response, non_null(:string)
      resolve &CalendarResolver.rsvp/2
    end

    field :remove_invite, :boolean do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :user_did, non_null(:string)
      resolve &CalendarResolver.remove_invite/2
    end

    @desc "Tasks: mark done. Repeating task: pass occurrence (occurrenceStart or recurrenceId)."
    field :complete_task, :calendar_event do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :occurrence, :string
      resolve &CalendarResolver.complete_task/2
    end

    @desc "Tasks: mark not done again."
    field :reopen_task, :calendar_event do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :occurrence, :string
      resolve &CalendarResolver.reopen_task/2
    end

    @desc "My private note on an event (empty string clears it)."
    field :set_private_note, :string do
      arg :calendar_id, non_null(:string)
      arg :event_id, non_null(:string)
      arg :text, non_null(:string)
      resolve &CalendarResolver.set_private_note/2
    end
  end
end
