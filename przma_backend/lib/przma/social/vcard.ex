defmodule Przma.Social.VCard do
  @moduledoc """
  vCard (.vcf) — the standard contact file format phones and email apps
  use (like ICS for calendars). Pure functions, no database.

  Export (one card per contact):

      BEGIN:VCARD
      VERSION:3.0
      FN:Guna
      NICKNAME:pz_basic9
      X-PRZMA-DID:did:przma:pz_basic9
      CATEGORIES:friend,favourite
      END:VCARD

  Import reads FN, NICKNAME, EMAIL, X-PRZMA-DID and CATEGORIES from any
  vCard (phone exports have extra lines; they are ignored).
  """

  @doc "List of contact maps (string keys) -> vCard text."
  @spec encode([map()]) :: String.t()
  def encode(contacts) when is_list(contacts) do
    Enum.map_join(contacts, "", fn c ->
      labels = c["labels"] || []

      [
        "BEGIN:VCARD",
        "VERSION:3.0",
        "FN:" <> escape(c["display_name"] || c["nickname"] || c["contact_did"] || ""),
        c["nickname"] && "NICKNAME:" <> escape(c["nickname"]),
        c["contact_did"] && "X-PRZMA-DID:" <> c["contact_did"],
        labels != [] && "CATEGORIES:" <> Enum.map_join(labels, ",", &escape/1),
        "END:VCARD"
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.map_join("", &(&1 <> "\r\n"))
    end)
  end

  @doc """
  vCard text -> list of %{"name", "nickname", "email", "did", "categories"}.
  Cards with none of nickname / email / did are skipped (cannot be matched
  to a PRZMA user).
  """
  @spec decode(String.t()) :: [map()]
  def decode(text) when is_binary(text) do
    text
    |> String.replace(~r/\r?\n[ \t]/, "")
    |> String.split(~r/\r?\n/)
    |> Enum.reduce({[], nil}, fn line, {cards, current} ->
      case {String.upcase(String.trim(line)), current} do
        {"BEGIN:VCARD", _} -> {cards, %{}}
        {"END:VCARD", %{} = card} -> {[card | cards], nil}
        {_, nil} -> {cards, nil}
        {_, card} -> {cards, put_line(card, line)}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.map(&finish/1)
    |> Enum.filter(&(&1["nickname"] || &1["email"] || &1["did"]))
  end

  defp put_line(card, line) do
    case String.split(line, ":", parts: 2) do
      [key, value] ->
        name = key |> String.split(";") |> hd() |> String.upcase() |> String.split(".") |> List.last()
        value = unescape(String.trim(value))

        case name do
          "FN" -> Map.put(card, "name", value)
          "NICKNAME" -> Map.put(card, "nickname", value |> String.split(",") |> hd())
          "EMAIL" -> Map.put_new(card, "email", String.downcase(value))
          "X-PRZMA-DID" -> Map.put(card, "did", value)
          "CATEGORIES" -> Map.put(card, "categories", value |> String.split(",") |> Enum.map(&String.trim/1))
          _ -> card
        end

      _ ->
        card
    end
  end

  defp finish(card) do
    card
    |> Map.update("nickname", nil, &blank/1)
    |> Map.update("email", nil, &blank/1)
    |> Map.update("did", nil, &blank/1)
    |> Map.put_new("categories", [])
  end

  defp blank(""), do: nil
  defp blank(v), do: v

  defp escape(v), do: v |> to_string() |> String.replace("\\", "\\\\") |> String.replace(",", "\\,") |> String.replace(";", "\;") |> String.replace("\n", "\\n")

  defp unescape(v), do: v |> String.replace("\\n", "\n") |> String.replace("\\,", ",") |> String.replace("\;", ";") |> String.replace("\\\\", "\\")
end
