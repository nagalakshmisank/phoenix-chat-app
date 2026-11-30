defmodule Przma.Chat.Media do
  @moduledoc """
  Attachment rules for chat messages (direct and circle).

  The file is uploaded first (uploadFile / uploadBlob), then sent as a
  message with its hash (`object_cas`). Before the message is accepted:

    * the size is taken from the sender's own CAS ledger
      (files/cas/cas_meta.lance), not from the client, and
    * compared with the plan's limit for its media type
      (Przma.Chat.Limits: image / audio / video / document MB).

  The message then carries media_type, object_size_bytes, and for audio /
  video the client's duration_ms; `voice: true` marks a voice note.
  """

  alias Przma.Chat.Limits
  alias Przma.Social.Directory
  alias Przma.Vault.CasMeta

  @doc "{:ok, extra message fields} or {:error, reason}. No attachment: {:ok, %{}}."
  def check(sender, attrs) do
    case attrs[:object_cas] do
      cas when is_binary(cas) and cas != "" -> check_attachment(sender, cas, attrs)
      _ -> {:ok, %{}}
    end
  end

  defp check_attachment(sender, cas, attrs) do
    type = Limits.media_type(attrs[:object_mime])
    max = Limits.max_bytes(sender, type)

    with {:ok, size} <- size_of(sender, cas) do
      if size <= max do
        {:ok,
         %{
           "media_type" => type,
           "object_size_bytes" => size,
           "duration_ms" => duration(type, attrs[:duration_ms]),
           "voice" => type == "audio" and attrs[:voice] == true
         }}
      else
        {:error, "attachment_too_large: #{type} files can be at most #{div(max, 1024 * 1024)} MB on your plan"}
      end
    end
  end

  defp size_of(sender, cas) do
    with {:ok, gid} <- Directory.gid_for(sender),
         {:ok, doc} <- CasMeta.get(%{did: sender, origin_instance_id: nil, portable_grant: nil}, gid, sender, cas) do
      {:ok, doc["size_bytes"] || 0}
    else
      _ -> {:error, :attachment_not_found}
    end
  end

  defp duration(type, ms) when type in ["audio", "video"] and is_integer(ms) and ms >= 0, do: ms
  defp duration(_type, _ms), do: nil
end
