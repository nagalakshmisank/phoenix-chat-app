defmodule Przma.CommonsCas.Repo.Migrations.CreateCasCatalogue do
  @moduledoc """
  przma_commons_cas.cas_catalogue — the INDEX of every user's file
  catalogue. One row per user: file counts and pointers to the user's
  catalogue tables in their own Lance vault. No file metadata is stored
  here; names, sizes, hashes and shares stay in Lance.

  Used for analytics and AI learning (counts and a short context summary
  only). Replaces the old per-file copy in cas_table (which is no longer
  written; drop it only after the admin team confirms nothing reads it).

  Run with:  mix ecto.migrate -r Przma.CommonsCas.Repo
  """
  use Ecto.Migration

  def up do
    execute """
    CREATE TABLE IF NOT EXISTS cas_catalogue (
      uuid                uuid PRIMARY KEY,
      did                 text NOT NULL UNIQUE,
      name                text,
      private_count       integer NOT NULL DEFAULT 0,
      public_count        integer NOT NULL DEFAULT 0,
      business_count      integer NOT NULL DEFAULT 0,
      private_url         text,
      public_url          text,
      business_url        text,
      context             jsonb NOT NULL DEFAULT '{}'::jsonb,
      family_share_count  integer NOT NULL DEFAULT 0,
      public_share_count  integer NOT NULL DEFAULT 0,
      family_share_url    text,
      public_share_url    text,
      created_at          timestamptz NOT NULL DEFAULT now(),
      updated_at          timestamptz NOT NULL DEFAULT now()
    )
    """
  end

  def down do
    execute "DROP TABLE IF EXISTS cas_catalogue"
  end
end
