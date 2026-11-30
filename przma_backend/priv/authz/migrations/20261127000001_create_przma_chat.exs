defmodule Przma.Authz.Repo.Migrations.CreatePrzmaChat do
  @moduledoc """
  Chat delivery tables, in schema `przma_chat` (same Postgres as przma_authz).

  These are SHORT-LIVED working tables. The permanent home of every saved
  message is still the user's own Lance vault (chat/private/inbox, outbox,
  threads). Nothing here is kept longer than needed:

    write_queue        pending Lance writes; deleted right after they are
                       written to Lance (every few seconds). Rows of chats
                       with history OFF are never written to Lance; they are
                       deleted once every device has received them.
    pending_deliveries which device still has to receive which message;
                       deleted when the device acks (max 30 days).
    devices            one row per phone / desktop app of a user.
    chat_settings      "keep history" switch per user and chat.
    privacy            last seen / online / read receipts settings.
    last_seen          when the user's last device went offline.
    client_ids         recent client_id of sent messages (no double send);
                       kept 7 days.

  Run with:  mix ecto.migrate -r Przma.Authz.Repo
  Every statement uses IF NOT EXISTS, so it is safe to run twice.
  """
  use Ecto.Migration

  def up do
    execute "CREATE SCHEMA IF NOT EXISTS przma_chat"

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.devices (
      did              text NOT NULL,
      device_id        text NOT NULL,
      platform         text,
      name             text,
      push_token       text,
      last_ack_msg_id  text,
      last_seen_at     timestamptz,
      created_at       timestamptz NOT NULL DEFAULT now(),
      revoked_at       timestamptz,
      PRIMARY KEY (did, device_id)
    )
    """

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.write_queue (
      id          bigserial PRIMARY KEY,
      owner_did   text NOT NULL,
      tbl         text NOT NULL CHECK (tbl IN ('inbox', 'outbox', 'threads')),
      record_id   text NOT NULL,
      gid         text,
      op          jsonb NOT NULL,
      persist     boolean NOT NULL DEFAULT true,
      attempts    integer NOT NULL DEFAULT 0,
      last_error  text,
      created_at  timestamptz NOT NULL DEFAULT now()
    )
    """

    execute "CREATE INDEX IF NOT EXISTS write_queue_owner_idx ON przma_chat.write_queue (owner_did, tbl, record_id)"
    execute "CREATE INDEX IF NOT EXISTS write_queue_flush_idx ON przma_chat.write_queue (id) WHERE persist"

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.pending_deliveries (
      did         text NOT NULL,
      device_id   text NOT NULL,
      box         text NOT NULL DEFAULT 'inbox' CHECK (box IN ('inbox', 'outbox')),
      record_id   text NOT NULL,
      thread_key  text NOT NULL,
      msg_id      text NOT NULL,
      created_at  timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (did, device_id, record_id)
    )
    """

    execute(
      "CREATE INDEX IF NOT EXISTS pending_deliveries_msg_idx ON przma_chat.pending_deliveries (did, device_id, msg_id)"
    )

    execute(
      "CREATE INDEX IF NOT EXISTS pending_deliveries_record_idx ON przma_chat.pending_deliveries (did, record_id)"
    )

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.chat_settings (
      did           text NOT NULL,
      thread_key    text NOT NULL,
      keep_history  boolean NOT NULL,
      updated_at    timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (did, thread_key)
    )
    """

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.privacy (
      did            text PRIMARY KEY,
      last_seen      text NOT NULL DEFAULT 'contacts' CHECK (last_seen IN ('contacts', 'nobody')),
      online         text NOT NULL DEFAULT 'contacts' CHECK (online IN ('contacts', 'nobody')),
      read_receipts  boolean NOT NULL DEFAULT true,
      updated_at     timestamptz NOT NULL DEFAULT now()
    )
    """

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.last_seen (
      did  text PRIMARY KEY,
      at   timestamptz NOT NULL
    )
    """

    execute """
    CREATE TABLE IF NOT EXISTS przma_chat.client_ids (
      did         text NOT NULL,
      client_id   text NOT NULL,
      msg_id      text NOT NULL,
      thread_key  text NOT NULL,
      created_at  timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (did, client_id)
    )
    """
  end

  def down do
    execute "DROP TABLE IF EXISTS przma_chat.client_ids"
    execute "DROP TABLE IF EXISTS przma_chat.last_seen"
    execute "DROP TABLE IF EXISTS przma_chat.privacy"
    execute "DROP TABLE IF EXISTS przma_chat.chat_settings"
    execute "DROP TABLE IF EXISTS przma_chat.pending_deliveries"
    execute "DROP TABLE IF EXISTS przma_chat.write_queue"
    execute "DROP TABLE IF EXISTS przma_chat.devices"
  end
end
