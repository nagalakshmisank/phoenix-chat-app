defmodule Przma.Calendar.Validate do
  @moduledoc """
  Small input checks for the calendar service. Pure functions (no
  database), so they are easy to unit test.

      color("#1565c0")       -> {:ok, "#1565C0"}       hex #RRGGBB only, stored upper-case
      color("blue")          -> {:error, :invalid_color}
      schedule_type("Meeting") -> {:ok, "meeting"}
      schedule_type("party") -> {:error, :invalid_schedule_type}
  """

  @schedule_types ~w(meeting appointment birthday anniversary class exam reminder task travel holiday personal other)

  @doc "The schedule (event) types the app can offer in its selector."
  def schedule_types, do: @schedule_types

  @doc "nil = not sent (keep as is). Otherwise must be #RRGGBB."
  @spec color(nil | String.t()) :: {:ok, nil | String.t()} | {:error, :invalid_color}
  def color(nil), do: {:ok, nil}

  def color(value) when is_binary(value) do
    value = String.trim(value)

    if Regex.match?(~r/^#[0-9A-Fa-f]{6}$/, value),
      do: {:ok, String.upcase(value)},
      else: {:error, :invalid_color}
  end

  def color(_), do: {:error, :invalid_color}

  @doc "nil = not sent. Otherwise one of schedule_types/0 (case-insensitive)."
  @spec schedule_type(nil | String.t()) :: {:ok, nil | String.t()} | {:error, :invalid_schedule_type}
  def schedule_type(nil), do: {:ok, nil}

  def schedule_type(value) when is_binary(value) do
    value = value |> String.trim() |> String.downcase()
    if value in @schedule_types, do: {:ok, value}, else: {:error, :invalid_schedule_type}
  end

  def schedule_type(_), do: {:error, :invalid_schedule_type}
end
