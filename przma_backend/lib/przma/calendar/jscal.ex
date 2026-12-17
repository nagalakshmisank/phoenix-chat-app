defmodule Przma.Calendar.JSCal do
  @moduledoc """
  PRZMA schedules are STORED in the JSCalendar format (IETF RFC 8984,
  "JSCalendar: A JSON Representation of Calendar Data"; we use the core
  properties that are the same in the 2.0 draft).

  One events.lance row = a few search-helper columns + the JSCalendar
  object under "jscal":

      {
        "calendar_id", "event_id", "owner_did", "created_by",
        "status"      "confirmed" | "cancelled"        (row life cycle)
        "item_type"   "event" | "task"
        "start_us"    first start (task: due) in UTC microseconds
        "end_us"      first end in UTC microseconds
        "is_recurring", "edited_by", "edited_at",
        "format"      "jscalendar"
        "jscal" => {
          "@type": "Event",                  ("Task" for to-dos)
          "uid": "<event_id>@przma",
          "title": "Team meeting",
          "start": "2026-12-15T10:00:00",    local time, no offset
          "timeZone": "Asia/Kolkata",        real IANA zone
          "duration": "PT1H",
          "showWithoutTime": false,          true = all-day
          "locations": {"l1": {"@type": "Location", "name": "Karur office"}},
          "links": {"f1": {"@type": "Link", "href": "urn:przma:cas:<hash>", "title": "agenda.pdf", "rel": "enclosure"}},
          "recurrenceRules": [{"@type": "RecurrenceRule", "frequency": "weekly",
                               "byDay": [{"@type": "NDay", "day": "mo"}]}],
          "recurrenceOverrides": {"2026-12-22T10:00:00": {"excluded": true}},
          "alerts": {"a1": {"@type": "Alert", "trigger": {"@type": "OffsetTrigger", "offset": "-PT15M"}}},
          "privacy": "public" | "private",
          "freeBusyStatus": "busy" | "free",
          "status": "confirmed" | "cancelled",          (Event)
          "due": "2027-01-01T18:00:00",                (Task)
          "progress": "needs-action" | "completed",    (Task)
          "color": "#1565C0",
          "created", "updated" (UTC), "sequence",
          "przma.com:scheduleType": "meeting",          our own fields use the
          "przma.com:category", "przma.com:notes",       vendor-extension form the
          "przma.com:assignedTo"                         standard allows
        }
      }

  Rows written before Phase 1 (starts_at / utc_offset_min / reminders)
  are read through from_legacy/1, so old test data keeps working.

  Pure functions (plus the time-zone database through Przma.Calendar.Zone).
  """

  alias Przma.Calendar.{Duration, Validate, Zone}

  @text %{title: 200, description: 5_000, location: 300, notes: 10_000, category: 50, assigned_to: 200}
  @max_alerts 5
  @max_alert_minutes 40_320
  @max_links 20
  @frequencies ~w(daily weekly monthly yearly)
  @days ~w(mo tu we th fr sa su)
  @privacy ~w(public private)
  @free_busy ~w(busy free)
  @progress ~w(needs-action in-process completed failed cancelled)

  @p_type "przma.com:scheduleType"
  @p_category "przma.com:category"
  @p_notes "przma.com:notes"
  @p_assigned "przma.com:assignedTo"

  def frequencies, do: @frequencies
  def days, do: @days

  # ── build from API input ─────────────────────────────────────────────

  @doc """
  Builds (create: existing = nil) or changes (update) a JSCalendar object
  from API input. `defaults` = %{time_zone: "Asia/Kolkata"} (the calendar's
  zone, used when the input has none). Returns {:ok, jscal}.
  """
  def build(input, existing, defaults \\ %{}) do
    input = Map.new(input, fn {k, v} -> {atomize(k), v} end)
    base = existing || %{}

    with {:ok, type} <- item_type(input, base),
         {:ok, js} <- {:ok, Map.put(base, "@type", type)},
         {:ok, js} <- texts(js, input),
         {:ok, js} <- color_and_type(js, input),
         {:ok, js} <- zone(js, input, defaults),
         {:ok, js} <- times(js, input, type),
         {:ok, js} <- rules(js, input),
         {:ok, js} <- alerts(js, input, existing, type),
         {:ok, js} <- links(js, input),
         {:ok, js} <- choice(js, input, :privacy, "privacy", @privacy, :invalid_privacy),
         {:ok, js} <- choice(js, input, :free_busy_status, "freeBusyStatus", @free_busy, :invalid_free_busy_status),
         :ok <- required(js, type) do
      js =
        js
        |> Map.put_new("privacy", "public")
        |> Map.put_new("freeBusyStatus", if(type == "Task", do: "free", else: "busy"))
        |> then(fn js -> if type == "Task", do: Map.put_new(js, "progress", "needs-action"), else: Map.put_new(js, "status", "confirmed") end)
        |> then(fn js -> if type == "Task", do: Map.delete(js, "duration"), else: js end)

      {:ok, js}
    end
  end

  @doc "Stamps uid / created / updated / sequence (create when `existing` is nil)."
  def stamp(js, event_id, now_us, existing) do
    now = utc_text(now_us)

    if existing do
      js |> Map.put("updated", now) |> Map.put("sequence", (existing["sequence"] || 0) + 1)
    else
      js
      |> Map.put("uid", event_id <> "@przma")
      |> Map.put("created", now)
      |> Map.put("updated", now)
      |> Map.put("sequence", 0)
    end
  end

  # ── reading ──────────────────────────────────────────────────────────

  @doc "The JSCalendar object of a stored row (converting a pre-Phase-1 row on the fly)."
  def of(%{"jscal" => %{} = js}), do: js
  def of(%{"starts_at" => s} = row) when is_integer(s), do: from_legacy(row)
  def of(_), do: %{}

  def task?(js), do: js["@type"] == "Task"
  def time_zone(js), do: js["timeZone"] || "Etc/UTC"
  def title(js), do: js["title"]
  def private?(js), do: js["privacy"] in ["private", "secret"]
  def blocks_time?(js), do: js["freeBusyStatus"] != "free" and not task?(js)

  @doc "The time the series is anchored to: start (Event) or due, else start (Task). Local NaiveDateTime or nil."
  def anchor(js) do
    text = if task?(js), do: js["due"] || js["start"], else: js["start"]

    case text && Zone.parse_local(text) do
      {:ok, naive} -> naive
      _ -> nil
    end
  end

  @doc "Length of one occurrence as a parsed duration (tasks: zero)."
  def occurrence_length(js) do
    cond do
      task?(js) -> %{sign: 1, days: 0, seconds: 0}
      true ->
        case Duration.parse_positive(js["duration"] || "PT0S") do
          {:ok, d} -> d
          _ -> %{sign: 1, days: 0, seconds: 0}
        end
    end
  end

  @doc "Alert offsets as minutes BEFORE the anchor, e.g. [15, 1440]."
  def alert_minutes(js) do
    (js["alerts"] || %{})
    |> Map.values()
    |> Enum.flat_map(fn alert ->
      with %{"offset" => offset} <- alert["trigger"] || %{},
           {:ok, d} <- Duration.parse(offset) do
        [-Duration.to_minutes(d)]
      else
        _ -> []
      end
    end)
    |> Enum.filter(&(&1 >= 0))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "Search-helper columns stored next to the object."
  def index(js) do
    case anchor(js) do
      nil ->
        %{"item_type" => item_kind(js), "start_us" => nil, "end_us" => nil, "is_recurring" => recurring?(js)}

      naive ->
        tz = time_zone(js)
        start = Zone.to_utc_us(naive, tz)
        finish = Zone.to_utc_us(Duration.add(naive, occurrence_length(js)), tz)
        %{"item_type" => item_kind(js), "start_us" => start, "end_us" => finish, "is_recurring" => recurring?(js)}
    end
  end

  def recurring?(js), do: (js["recurrenceRules"] || []) != []
  def item_kind(js), do: if(task?(js), do: "task", else: "event")

  @doc "Progress of a task occurrence (per-occurrence override first)."
  def progress(js, recurrence_id \\ nil) do
    override = recurrence_id && get_in(js, ["recurrenceOverrides", recurrence_id, "progress"])
    override || js["progress"] || "needs-action"
  end

  @doc "What a viewer of a PRIVATE schedule may see: the time only, titled \"Busy\"."
  def mask(js) do
    overrides =
      for {rid, %{"excluded" => true}} <- js["recurrenceOverrides"] || %{}, into: %{}, do: {rid, %{"excluded" => true}}

    js
    |> Map.take(~w(@type uid start timeZone duration showWithoutTime due recurrenceRules privacy freeBusyStatus status))
    |> Map.put("title", "Busy")
    |> then(fn m -> if overrides == %{}, do: m, else: Map.put(m, "recurrenceOverrides", overrides) end)
  end

  # ── changes after create ─────────────────────────────────────────────

  @doc "Skips one occurrence: recurrenceOverrides[<local start>] = {excluded: true}."
  def exclude(js, recurrence_id), do: put_override(js, recurrence_id, %{"excluded" => true})

  @doc "Marks a task (or one occurrence of a repeating task) done / not done."
  def set_progress(js, recurrence_id, progress, now_us) when progress in @progress do
    if recurring?(js) and is_binary(recurrence_id) do
      put_override(js, recurrence_id, %{"progress" => progress, "progressUpdated" => utc_text(now_us)})
    else
      js |> Map.put("progress", progress) |> Map.put("progressUpdated", utc_text(now_us))
    end
  end

  def cancel(js), do: if(task?(js), do: Map.put(js, "progress", "cancelled"), else: Map.put(js, "status", "cancelled"))

  defp put_override(js, rid, patch) do
    overrides = js["recurrenceOverrides"] || %{}
    Map.put(js, "recurrenceOverrides", Map.put(overrides, rid, Map.merge(overrides[rid] || %{}, patch)))
  end

  # ── pre-Phase-1 rows ────────────────────────────────────────────────

  @doc """
  Old row (starts_at / ends_at microseconds + utc_offset_min, recurrence
  freq/by_day, reminders in minutes) -> JSCalendar object. Read-only:
  the row is rewritten in the new format the next time it is updated.
  """
  def from_legacy(row) do
    offset = row["utc_offset_min"] || 330
    tz = legacy_zone(offset)
    start = Zone.to_local(row["starts_at"], tz)
    all_day = row["all_day"] == true

    duration =
      if is_integer(row["ends_at"]) and row["ends_at"] >= row["starts_at"],
        do: Duration.format(Duration.between_us(row["starts_at"], row["ends_at"])),
        else: if(all_day, do: "P1D", else: "PT1H")

    %{
      "@type" => "Event",
      "uid" => (row["event_id"] || "legacy") <> "@przma",
      "title" => row["title"],
      "description" => row["description"],
      "start" => Zone.format_local(start),
      "timeZone" => tz,
      "duration" => duration,
      "showWithoutTime" => all_day,
      "color" => row["color"],
      "status" => row["status"] || "confirmed",
      "privacy" => "public",
      "freeBusyStatus" => "busy",
      @p_type => row["schedule_type"],
      @p_category => row["category"],
      @p_notes => row["notes"],
      @p_assigned => row["assigned_to"]
    }
    |> put_if("locations", row["location"] && %{"l1" => %{"@type" => "Location", "name" => row["location"]}})
    |> put_if("links", legacy_links(row["attachments"]))
    |> put_if("alerts", alert_map(row["reminders"] || []))
    |> Map.merge(legacy_rules(row["recurrence"], tz))
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp legacy_zone(330), do: "Asia/Kolkata"
  defp legacy_zone(0), do: "Etc/UTC"

  defp legacy_zone(min) when rem(min, 60) == 0 do
    # Etc/GMT zones have the sign reversed: UTC+4 is "Etc/GMT-4".
    h = div(min, 60)
    if h > 0, do: "Etc/GMT-#{h}", else: "Etc/GMT+#{-h}"
  end

  defp legacy_zone(_), do: "Asia/Kolkata"

  defp legacy_links(list) when is_list(list) and list != [] do
    list |> Enum.with_index(1) |> Map.new(fn {a, i} -> {"f#{i}", link(a["cas"], a["name"])} end)
  end

  defp legacy_links(_), do: nil

  defp legacy_rules(%{"freq" => freq} = rule, tz) do
    by_day = if freq == "weekly" and rule["by_day"], do: Enum.map(rule["by_day"], &%{"@type" => "NDay", "day" => String.downcase(&1)})

    r =
      %{"@type" => "RecurrenceRule", "frequency" => freq, "interval" => rule["interval"] || 1}
      |> put_if("byDay", by_day)
      |> put_if("count", rule["count"])
      |> put_if("until", rule["until"] && Zone.format_local(Zone.to_local(rule["until"], tz)))

    excluded = for us <- rule["exdates"] || [], into: %{}, do: {Zone.format_local(Zone.to_local(us, tz)), %{"excluded" => true}}
    %{"recurrenceRules" => [r]} |> put_if("recurrenceOverrides", if(excluded == %{}, do: nil, else: excluded))
  end

  defp legacy_rules(_, _tz), do: %{}

  # ── build helpers ────────────────────────────────────────────────────

  defp item_type(input, base) do
    case Map.get(input, :type) do
      nil -> {:ok, base["@type"] || "Event"}
      t when t in ["Event", "event"] -> if base["@type"] in [nil, "Event"], do: {:ok, "Event"}, else: {:error, :cannot_change_type}
      t when t in ["Task", "task"] -> if base["@type"] in [nil, "Task"], do: {:ok, "Task"}, else: {:error, :cannot_change_type}
      _ -> {:error, :invalid_type}
    end
  end

  defp texts(js, input) do
    Enum.reduce_while(@text, {:ok, js}, fn {key, max}, {:ok, acc} ->
      case Map.fetch(input, key) do
        :error ->
          {:cont, {:ok, acc}}

        {:ok, nil} ->
          if key == :title, do: {:halt, {:error, :title_required}}, else: {:cont, {:ok, put_text(acc, key, nil)}}

        {:ok, value} when is_binary(value) ->
          value = String.trim(value)

          cond do
            key == :title and value == "" -> {:halt, {:error, :title_required}}
            String.length(value) > max -> {:halt, {:error, String.to_atom("#{key}_too_long")}}
            true -> {:cont, {:ok, put_text(acc, key, if(value == "", do: nil, else: value))}}
          end

        _ ->
          {:halt, {:error, String.to_atom("invalid_#{key}")}}
      end
    end)
  end

  defp put_text(js, :title, v), do: set(js, "title", v)
  defp put_text(js, :description, v), do: set(js, "description", v)
  defp put_text(js, :notes, v), do: set(js, @p_notes, v)
  defp put_text(js, :category, v), do: set(js, @p_category, v)
  defp put_text(js, :assigned_to, v), do: set(js, @p_assigned, v)
  defp put_text(js, :location, nil), do: Map.delete(js, "locations")
  defp put_text(js, :location, v), do: Map.put(js, "locations", %{"l1" => %{"@type" => "Location", "name" => v}})

  defp color_and_type(js, input) do
    with {:ok, color} <- Validate.color(input[:color]),
         {:ok, type} <- Validate.schedule_type(input[:schedule_type]) do
      js = if Map.has_key?(input, :color), do: set(js, "color", color), else: js
      js = if Map.has_key?(input, :schedule_type), do: set(js, @p_type, type), else: js
      {:ok, js}
    end
  end

  defp zone(js, input, defaults) do
    case Map.get(input, :time_zone) do
      nil ->
        if js["timeZone"], do: {:ok, js}, else: {:ok, Map.put(js, "timeZone", defaults[:time_zone] || "Asia/Kolkata")}

      tz ->
        with {:ok, tz} <- Zone.check(tz), do: {:ok, Map.put(js, "timeZone", tz)}
    end
  end

  # start / duration / showWithoutTime (Event); due / start (Task).
  defp times(js, input, type) do
    all_day =
      case Map.fetch(input, :show_without_time) do
        {:ok, v} -> v == true
        :error -> js["showWithoutTime"] == true
      end

    js = Map.put(js, "showWithoutTime", all_day)

    with {:ok, js} <- local_field(js, input, :start, "start", all_day),
         {:ok, js} <- local_field(js, input, :due, "due", all_day),
         {:ok, js} <- duration(js, input, type, all_day) do
      {:ok, js}
    end
  end

  # All-day values are kept at midnight (date only matters).
  defp local_field(js, input, key, field, all_day) do
    case Map.fetch(input, key) do
      :error ->
        {:ok, js}

      {:ok, nil} ->
        {:ok, Map.delete(js, field)}

      {:ok, text} ->
        with {:ok, naive} <- Zone.parse_local(text) do
          naive = if all_day, do: NaiveDateTime.new!(NaiveDateTime.to_date(naive), ~T[00:00:00]), else: naive
          {:ok, Map.put(js, field, Zone.format_local(naive))}
        end
    end
  end

  defp duration(js, _input, "Task", _all_day), do: {:ok, js}

  defp duration(js, input, "Event", all_day) do
    case Map.get(input, :duration) do
      nil ->
        cond do
          js["duration"] -> {:ok, js}
          all_day -> {:ok, Map.put(js, "duration", "P1D")}
          true -> {:ok, Map.put(js, "duration", "PT1H")}
        end

      text ->
        case Duration.parse_positive(text) do
          {:ok, d} ->
            if Duration.to_us(d) > 366 * 86_400_000_000,
              do: {:error, :duration_too_long},
              else: {:ok, Map.put(js, "duration", Duration.format(d))}

          err ->
            err
        end
    end
  end

  defp rules(js, input) do
    case Map.fetch(input, :recurrence_rules) do
      :error -> {:ok, js}
      {:ok, nil} -> {:ok, js |> Map.delete("recurrenceRules") |> Map.delete("recurrenceOverrides")}
      {:ok, []} -> {:ok, js |> Map.delete("recurrenceRules") |> Map.delete("recurrenceOverrides")}
      {:ok, [rule]} -> with {:ok, r} <- rule(rule), do: {:ok, Map.put(js, "recurrenceRules", [r])}
      {:ok, _many} -> {:error, :only_one_recurrence_rule}
    end
  end

  @doc "Validates one rule from the API (frequency, interval, byDay, count, until)."
  def rule(rule) when is_map(rule) do
    rule = Map.new(rule, fn {k, v} -> {atomize(k), v} end)
    freq = rule[:frequency] && String.downcase(to_string(rule[:frequency]))
    interval = rule[:interval] || 1
    by_day = rule[:by_day] && Enum.map(rule[:by_day], &String.downcase(to_string(&1)))

    with :ok <- check(freq in @frequencies, :invalid_recurrence_frequency),
         :ok <- check(is_integer(interval) and interval in 1..99, :invalid_recurrence_interval),
         :ok <- check(is_nil(by_day) or (by_day != [] and Enum.all?(by_day, &(&1 in @days))), :invalid_recurrence_by_day),
         :ok <- check(is_nil(by_day) or freq == "weekly", :by_day_only_for_weekly),
         :ok <- check(is_nil(rule[:count]) or (is_integer(rule[:count]) and rule[:count] in 1..1000), :invalid_recurrence_count),
         :ok <- check(is_nil(rule[:count]) or is_nil(rule[:until]), :count_or_until_not_both),
         {:ok, until} <- until(rule[:until]) do
      {:ok,
       %{"@type" => "RecurrenceRule", "frequency" => freq, "interval" => interval}
       |> put_if("byDay", by_day && Enum.map(by_day, &%{"@type" => "NDay", "day" => &1}))
       |> put_if("count", rule[:count])
       |> put_if("until", until)}
    end
  end

  def rule(_), do: {:error, :invalid_recurrence}

  defp until(nil), do: {:ok, nil}
  defp until(text), do: with({:ok, n} <- Zone.parse_local(text), do: {:ok, Zone.format_local(n)})

  # alerts: list of offsets like "-PT15M" (before the start / due).
  # New schedules without alerts get the configured default reminders.
  defp alerts(js, input, existing, _type) do
    case Map.fetch(input, :alerts) do
      :error ->
        if existing, do: {:ok, js}, else: {:ok, put_if(js, "alerts", alert_map(default_reminders()))}

      {:ok, nil} ->
        {:ok, Map.delete(js, "alerts")}

      {:ok, list} when is_list(list) and length(list) <= @max_alerts ->
        minutes =
          Enum.map(list, fn text ->
            case Duration.parse(to_string(text)) do
              {:ok, d} -> -Duration.to_minutes(d)
              _ -> :bad
            end
          end)

        if Enum.all?(minutes, &(is_integer(&1) and &1 in 0..@max_alert_minutes)),
          do: {:ok, js |> Map.delete("alerts") |> put_if("alerts", alert_map(minutes))},
          else: {:error, :invalid_alerts}

      _ ->
        {:error, :invalid_alerts}
    end
  end

  @doc "Minutes before -> JSCalendar alerts map (nil when empty)."
  def alert_map(minutes) do
    minutes = minutes |> Enum.uniq() |> Enum.sort()

    if minutes == [] do
      nil
    else
      minutes
      |> Enum.with_index(1)
      |> Map.new(fn {m, i} ->
        {"a#{i}", %{"@type" => "Alert", "trigger" => %{"@type" => "OffsetTrigger", "offset" => Duration.from_minutes(-m)}}}
      end)
    end
  end

  defp links(js, input) do
    case Map.fetch(input, :attachments) do
      :error ->
        {:ok, js}

      {:ok, nil} ->
        {:ok, Map.delete(js, "links")}

      {:ok, list} when is_list(list) and length(list) <= @max_links ->
        items = Enum.map(list, fn a -> Map.new(a, fn {k, v} -> {to_string(k), v} end) end)

        if Enum.all?(items, &(is_binary(&1["cas"]) and &1["cas"] != "")) do
          map = items |> Enum.with_index(1) |> Map.new(fn {a, i} -> {"f#{i}", link(a["cas"], a["name"])} end)
          {:ok, js |> Map.delete("links") |> put_if("links", if(map == %{}, do: nil, else: map))}
        else
          {:error, :invalid_attachments}
        end

      _ ->
        {:error, :invalid_attachments}
    end
  end

  defp link(cas, name),
    do: %{"@type" => "Link", "href" => "urn:przma:cas:" <> cas, "title" => name, "rel" => "enclosure"} |> Map.reject(fn {_, v} -> is_nil(v) end)

  @doc "Vault attachments of a schedule: [%{\"cas\", \"name\"}]."
  def attachments(js) do
    for {_id, %{"href" => "urn:przma:cas:" <> cas} = l} <- Enum.sort(js["links"] || %{}), do: %{"cas" => cas, "name" => l["title"]}
  end

  def location(js) do
    case js["locations"] do
      %{} = locs when map_size(locs) > 0 -> locs |> Enum.sort() |> hd() |> elem(1) |> Map.get("name")
      _ -> nil
    end
  end

  def vendor(js, :schedule_type), do: js[@p_type]
  def vendor(js, :category), do: js[@p_category]
  def vendor(js, :notes), do: js[@p_notes]
  def vendor(js, :assigned_to), do: js[@p_assigned]

  defp choice(js, input, key, field, allowed, error) do
    case Map.fetch(input, key) do
      :error -> {:ok, js}
      {:ok, nil} -> {:ok, Map.delete(js, field)}
      {:ok, v} -> if to_string(v) in allowed, do: {:ok, Map.put(js, field, to_string(v))}, else: {:error, error}
    end
  end

  defp required(js, "Event") do
    cond do
      not is_binary(js["title"]) -> {:error, :title_required}
      not is_binary(js["start"]) -> {:error, :start_required}
      true -> :ok
    end
  end

  defp required(js, "Task") do
    cond do
      not is_binary(js["title"]) -> {:error, :title_required}
      not is_binary(js["due"]) and not is_binary(js["start"]) -> {:error, :due_required}
      true -> :ok
    end
  end

  defp default_reminders do
    :przma |> Application.get_env(:calendar, []) |> Keyword.get(:default_reminders, [15])
  end

  defp set(js, key, nil), do: Map.delete(js, key)
  defp set(js, key, v), do: Map.put(js, key, v)

  defp put_if(map, _k, nil), do: map
  defp put_if(map, k, v), do: Map.put(map, k, v)

  defp check(true, _), do: :ok
  defp check(_, reason), do: {:error, reason}

  def utc_text(us), do: us |> DateTime.from_unix!(:microsecond) |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp atomize(k) when is_atom(k), do: k
  defp atomize(k) when is_binary(k), do: String.to_existing_atom(Macro.underscore(k))
end
