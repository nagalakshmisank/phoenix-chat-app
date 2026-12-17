defmodule Przma.Calendar.Duration do
  @moduledoc """
  ISO-8601 durations as JSCalendar uses them ("duration", alert "offset").

      "PT1H"      1 hour            "P1D"      1 day
      "PT1H30M"   1 hour 30 min     "P1W"      1 week
      "-PT15M"    15 min BEFORE     "P1DT2H"   1 day 2 hours

  A duration is kept as %{sign: 1 | -1, days: n, seconds: n}:
  days are "calendar days" (added on the local date, so a 1-day event
  stays 1 day even on a daylight-saving change day), seconds are exact.
  Years and months are not allowed (JSCalendar forbids them too).

  Pure functions only: safe to unit-test.
  """

  @re ~r/^(?<sign>[+-])?P(?:(?<w>\d+)W)?(?:(?<d>\d+)D)?(?:T(?:(?<h>\d+)H)?(?:(?<m>\d+)M)?(?:(?<s>\d+)S)?)?$/

  @doc ~S|"PT1H" -> {:ok, %{sign: 1, days: 0, seconds: 3600}}|
  def parse(text) when is_binary(text) do
    text = String.trim(text)

    case Regex.named_captures(@re, text) do
      nil ->
        {:error, :invalid_duration}

      caps ->
        if text in ["P", "PT", "-P", "+P", "-PT", "+PT"] or String.ends_with?(text, "T") do
          {:error, :invalid_duration}
        else
          n = fn key -> if caps[key] in [nil, ""], do: 0, else: String.to_integer(caps[key]) end
          sign = if caps["sign"] == "-", do: -1, else: 1
          {:ok, %{sign: sign, days: n.("w") * 7 + n.("d"), seconds: n.("h") * 3600 + n.("m") * 60 + n.("s")}}
        end
    end
  end

  def parse(_), do: {:error, :invalid_duration}

  @doc "Parses and refuses negative values (event / task length)."
  def parse_positive(text) do
    case parse(text) do
      {:ok, %{sign: -1}} -> {:error, :invalid_duration}
      other -> other
    end
  end

  @doc ~S|%{sign: 1, days: 0, seconds: 5400} -> "PT1H30M"|
  def format(%{sign: sign, days: days, seconds: seconds}) do
    {w, d} = if days > 0 and rem(days, 7) == 0 and seconds == 0, do: {div(days, 7), 0}, else: {0, days}
    h = div(seconds, 3600)
    m = div(rem(seconds, 3600), 60)
    s = rem(seconds, 60)

    date = part(w, "W") <> part(d, "D")
    time = part(h, "H") <> part(m, "M") <> part(s, "S")

    body =
      cond do
        date == "" and time == "" -> "PT0S"
        time == "" -> "P" <> date
        true -> "P" <> date <> "T" <> time
      end

    if sign < 0 and body != "PT0S", do: "-" <> body, else: body
  end

  @doc "Minutes -> duration text: 90 -> \"PT1H30M\", -15 -> \"-PT15M\"."
  def from_minutes(min) when is_integer(min) do
    sign = if min < 0, do: -1, else: 1
    m = abs(min)

    if m > 0 and rem(m, 1440) == 0,
      do: format(%{sign: sign, days: div(m, 1440), seconds: 0}),
      else: format(%{sign: sign, days: 0, seconds: m * 60})
  end

  @doc "Whole minutes of a duration (days counted as 24 h). Used for alert offsets."
  def to_minutes(%{sign: sign, days: days, seconds: seconds}), do: sign * div(days * 86_400 + seconds, 60)

  @doc "Approximate length in microseconds (days = 24 h). For limits and sorting only."
  def to_us(%{sign: sign, days: days, seconds: seconds}), do: sign * (days * 86_400 + seconds) * 1_000_000

  @doc "Adds a duration to a local NaiveDateTime: days on the calendar, then seconds."
  def add(%NaiveDateTime{} = naive, %{sign: sign, days: days, seconds: seconds}) do
    naive
    |> NaiveDateTime.add(sign * days * 86_400, :second)
    |> NaiveDateTime.add(sign * seconds, :second)
  end

  @doc "Exact duration between two UTC microsecond times."
  def between_us(from_us, to_us) when to_us >= from_us do
    secs = div(to_us - from_us, 1_000_000)
    %{sign: 1, days: 0, seconds: secs}
  end

  defp part(0, _), do: ""
  defp part(n, unit), do: Integer.to_string(n) <> unit
end
