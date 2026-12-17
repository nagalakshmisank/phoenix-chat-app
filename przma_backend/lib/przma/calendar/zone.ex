defmodule Przma.Calendar.Zone do
  @moduledoc """
  Real time zones ("Asia/Kolkata", "America/New_York") for the calendar.

  JSCalendar keeps a schedule as LOCAL time + zone name:

      "start": "2026-12-15T10:00:00", "timeZone": "America/New_York"

  This module turns that into one exact moment (UTC microseconds) and
  back, using the IANA time-zone database from the tzdata library
  (config :elixir, :time_zone_database). That is what makes daylight
  saving correct: "every Monday 10:00 New York" is 15:00 UTC in winter
  and 14:00 UTC in summer.

  Two rare clock problems on daylight-saving days:
    * gap       (clocks jump forward, 02:30 does not exist) -> the time
                 is moved forward by the gap, like Google / Outlook do
    * ambiguous (clocks go back, 01:30 happens twice) -> the FIRST one
  """

  @local_re ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$/

  @doc "true when the zone name is known to the time-zone database."
  def valid?(tz) when is_binary(tz) and tz != "" do
    match?({:ok, _}, DateTime.now(tz))
  end

  def valid?(_), do: false

  @doc "Zone or {:error, :invalid_time_zone}."
  def check(tz), do: if(valid?(tz), do: {:ok, tz}, else: {:error, :invalid_time_zone})

  @doc ~S|JSCalendar LocalDateTime "2026-12-15T10:00:00" -> {:ok, ~N[2026-12-15 10:00:00]}. No offset or Z allowed.|
  def parse_local(text) when is_binary(text) do
    text = String.trim(text)

    with true <- Regex.match?(@local_re, text),
         text = if(String.length(text) == 16, do: text <> ":00", else: text),
         {:ok, naive} <- NaiveDateTime.from_iso8601(text) do
      {:ok, NaiveDateTime.truncate(naive, :second)}
    else
      _ -> {:error, :invalid_local_time}
    end
  end

  def parse_local(_), do: {:error, :invalid_local_time}

  @doc ~S|~N[2026-12-15 10:00:00] -> "2026-12-15T10:00:00"|
  def format_local(%NaiveDateTime{} = naive), do: naive |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_iso8601()

  @doc "Local wall time in `tz` -> UTC microseconds (gap: moved forward, ambiguous: first)."
  def to_utc_us(%NaiveDateTime{} = naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:ok, dt} -> DateTime.to_unix(dt, :microsecond)
      {:ambiguous, first, _second} -> DateTime.to_unix(first, :microsecond)
      {:gap, before, _just_after} -> naive_as_utc_us(naive) - (before.utc_offset + before.std_offset) * 1_000_000
      {:error, _} -> naive_as_utc_us(naive)
    end
  end

  @doc "UTC microseconds -> local NaiveDateTime in `tz`."
  def to_local(us, tz) when is_integer(us) do
    dt = DateTime.from_unix!(us, :microsecond)

    case DateTime.shift_zone(dt, tz) do
      {:ok, local} -> local |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
      _ -> dt |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
    end
  end

  @doc ~S|UTC microseconds -> "2026-12-15T10:00:00+05:30" in `tz` (nil stays nil).|
  def to_iso(nil, _tz), do: nil

  def to_iso(us, tz) when is_integer(us) do
    dt = DateTime.from_unix!(us, :microsecond)

    case DateTime.shift_zone(dt, tz || "Etc/UTC") do
      {:ok, local} -> local |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      _ -> dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    end
  end

  @doc "UTC offset in minutes of `tz` at that moment (330 for India)."
  def offset_min(us, tz) when is_integer(us) do
    case DateTime.shift_zone(DateTime.from_unix!(us, :microsecond), tz || "Etc/UTC") do
      {:ok, local} -> div(local.utc_offset + local.std_offset, 60)
      _ -> 0
    end
  end

  @doc "Readable local time for notifications: \"15 Dec 2026, 10:00 (Asia/Kolkata)\"."
  def human(us, tz) do
    n = to_local(us, tz)
    months = ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
    "#{two(n.day)} #{Enum.at(months, n.month - 1)} #{n.year}, #{two(n.hour)}:#{two(n.minute)} (#{tz})"
  end

  @doc "Midnight at the start of `date` in `tz`, as UTC microseconds."
  def day_start_us(%Date{} = date, tz), do: to_utc_us(NaiveDateTime.new!(date, ~T[00:00:00]), tz)

  @doc "A handful of common zones for the app's picker (any valid IANA name is accepted)."
  def common do
    ~w(Asia/Kolkata Asia/Dubai Asia/Singapore Asia/Tokyo Europe/London Europe/Berlin
       America/New_York America/Chicago America/Denver America/Los_Angeles
       Australia/Sydney Etc/UTC)
  end

  # In a gap the wall time is read with the offset that was valid just
  # BEFORE the jump, so 02:30 on a 02:00 -> 03:00 day becomes 03:30.
  defp naive_as_utc_us(naive), do: naive |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(:microsecond)

  defp two(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")
end
