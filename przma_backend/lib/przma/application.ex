defmodule Przma.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Small in-memory cache for the social services (account directory
    # lookups). Owned by the application process, so it lives as long as
    # the app does.
    Przma.Social.Cache.init()

    children = [
      {Phoenix.PubSub, name: Przma.PubSub},
      # Who is online (chat presence). Needs PubSub, so it starts right after it.
      PRZMAWeb.Presence,
      PRZMAWeb.Endpoint,
      # GraphQL subscriptions (notificationReceived, circleEvent).
      {Absinthe.Subscription, PRZMAWeb.Endpoint},
      # JWKS cache for KeycloakAuth — fetches Keycloak's signing key
      # once at boot, caches it, refetches on a verify failure (key
      # rotation). See lib/przma/auth/jwks_cache.ex.
      Przma.Auth.JwksCache,
      Przma.CommonsCas.Repo,
      # Authorisation scope: central Postgres tables (schema przma_authz on
      # the Olimyam server), the 60 s access cache, usage/rate counters and
      # background writes for security events and audit rows.
      Przma.Authz.Repo,
      Przma.Authz.Cache,
      {Task.Supervisor, name: Przma.Authz.TaskSupervisor},
      Przma.Authz.Telemetry,
      # Inserts any API missing from przma_authz.api_endpoints (runs once).
      Supervisor.child_spec({Task, &Przma.Authz.Endpoints.sync/0}, id: :authz_endpoint_sync, restart: :temporary),
      # LanceDB doc store: one writer process per user (started on demand)
      # and the background compactor. See lib/przma/storage/.
      {Registry, keys: :unique, name: Przma.Storage.DocWriterRegistry},
      {DynamicSupervisor, name: Przma.Storage.DocWriterSupervisor, strategy: :one_for_one},
      Przma.Storage.LanceCompactor,
      # Chat write-behind: writes queued chat rows to Lance every few seconds
      # and cleans up delivered history-off messages (lib/przma/chat/flusher.ex).
      Przma.Chat.Flusher,
      # Closes websockets whose token expired (lib/przma/chat/socket_expiry.ex).
      Przma.Chat.SocketExpiry,
      # Background FCM push notifications for closed apps (lib/przma/notify/push.ex).
      {Task.Supervisor, name: Przma.Notify.PushSupervisor},
      # Vector search: background indexing tasks (Przma.Search.Indexer).
      {Task.Supervisor, name: Przma.Search.TaskSupervisor},
      # Calendar: fires due reminders every minute (single node only).
      Przma.Calendar.ReminderScheduler
    ]

    opts = [strategy: :one_for_one, name: Przma.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    PRZMAWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
