defmodule Przma.Chat.Dedupe do
  @moduledoc """
  No double messages: a client that resends a message with the same
  `client_id` (for example after losing the connection) gets the first
  message back instead of a second copy. Ids are kept 7 days
  (przma_chat.client_ids, cleaned by Przma.Chat.Sync.cleanup/0).
  """

  alias Przma.Authz.Db

  @doc ":new when this client_id is first seen, {:existing, msg_id, thread_key} otherwise."
  def claim(_did, nil, _msg_id, _thread_key), do: :new
  def claim(_did, "", _msg_id, _thread_key), do: :new

  def claim(did, client_id, msg_id, thread_key) when is_binary(client_id) do
    case Db.one(
           """
           INSERT INTO przma_chat.client_ids (did, client_id, msg_id, thread_key) VALUES ($1, $2, $3, $4)
           ON CONFLICT (did, client_id) DO NOTHING RETURNING msg_id
           """,
           [did, client_id, msg_id, thread_key]
         ) do
      {:ok, %{msg_id: _}} ->
        :new

      {:ok, nil} ->
        case Db.one("SELECT msg_id, thread_key FROM przma_chat.client_ids WHERE did = $1 AND client_id = $2", [
               did,
               client_id
             ]) do
          {:ok, %{msg_id: id, thread_key: key}} -> {:existing, id, key}
          _ -> :new
        end

      # Postgres down: send anyway (a rare double is better than a lost message)
      {:error, _} ->
        :new
    end
  end

  def claim(_did, _client_id, _msg_id, _thread_key), do: :new

  @doc "Frees a client_id after a failed send, so a retry is sent normally."
  def release(did, client_id) when is_binary(client_id) and client_id != "" do
    Db.exec("DELETE FROM przma_chat.client_ids WHERE did = $1 AND client_id = $2", [did, client_id])
  end

  def release(_did, _client_id), do: :ok
end
