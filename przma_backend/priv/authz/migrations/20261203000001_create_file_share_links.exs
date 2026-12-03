defmodule Przma.Authz.Repo.Migrations.CreateFileShareLinks do
  @moduledoc """
  Share links for files (Przma.Vault.FileSharing), in schema `przma_share`
  (same Postgres as przma_authz). A link lets OTHER PRZMA users download
  ONE file from the owner's private (or public) space. Links work only for
  signed-in PRZMA users; there are no anonymous internet links.

    token_hash      SHA-256 of the link token (the token itself is shown
                    once, in the link; it is never stored)
    audience        przma_users | circle | user   (+ audience_ref:
                    circle id or user DID)
    expires_at      link stops working after this time
    max_downloads   NULL = unlimited
    downloads       counted on every download URL handed out
    revoked_at      set by the owner (revokeFileShareLink)

  Run with:  mix ecto.migrate -r Przma.Authz.Repo
  Every statement uses IF NOT EXISTS, so it is safe to run twice.
  """
  use Ecto.Migration

  def up do
    execute "CREATE SCHEMA IF NOT EXISTS przma_share"

    execute """
    CREATE TABLE IF NOT EXISTS przma_share.file_links (
      id             bigserial PRIMARY KEY,
      token_hash     text NOT NULL UNIQUE,
      token_prefix   text NOT NULL,
      owner_did      text NOT NULL,
      file_id        text NOT NULL,
      file_space     text NOT NULL CHECK (file_space IN ('private', 'public')),
      content_cas    text NOT NULL,
      file_name      text,
      mime_type      text,
      size_bytes     bigint,
      audience       text NOT NULL CHECK (audience IN ('przma_users', 'circle', 'user')),
      audience_ref   text,
      expires_at     timestamptz NOT NULL,
      max_downloads  integer,
      downloads      integer NOT NULL DEFAULT 0,
      created_at     timestamptz NOT NULL DEFAULT now(),
      last_used_at   timestamptz,
      revoked_at     timestamptz
    )
    """

    execute "CREATE INDEX IF NOT EXISTS file_links_owner_idx ON przma_share.file_links (owner_did, created_at DESC)"
  end

  def down do
    execute "DROP TABLE IF EXISTS przma_share.file_links"
  end
end
