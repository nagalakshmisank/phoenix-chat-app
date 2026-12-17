defmodule Przma.MixProject do
  use Mix.Project

  def project do
    [
      app: :przma,
      version: "0.1.0",
      elixir: "~> 1.16",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      mod: {Przma.Application, []},
      extra_applications: [:logger, :runtime_tools, :inets, :ssl]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.7.14"},
      {:plug_cowboy, "~> 2.7"},
      {:jason, "~> 1.4"},
      # JWT/JWKS verification for the KeycloakAuth plug
      {:jose, "~> 1.11"},
      # Real LanceDB NIF, found in the mentor's other repo
      # (phoenix-chat-app-circle) and confirmed as genuine (not a
      # stub) — see native/przma_pzdb_nif/src/lib.rs and
      # lib/przma/pzdb/{nif,pzdb}.ex. NOT verified compiling by me —
      # this sandbox's Rust toolchain is too old (apt-only, 1.75.0;
      # a transitive dep needs edition2024). Build it with your real
      # toolchain (per the crate's own Cargo.toml notes: lancedb 0.9 +
      # arrow 52.2.0, or fall back to lancedb 0.10 + arrow 53 if you
      # hit the lance recursion-overflow error).
      {:rustler, "~> 0.36"},
      # Swagger UI — same version and wiring pattern as your real,
      # already-working project (lib/przma_web/api_spec.ex ports that
      # project's PRZMAWeb.ApiSpec, scoped to this project's 4 real
      # endpoints). Ships its own SwaggerUI assets — no CDN dependency,
      # unlike the version this replaces.
      {:open_api_spex, "~> 3.18"},
      {:absinthe, "~> 1.7"},
      {:absinthe_plug, "~> 1.5"},
      # GraphQL subscriptions over Phoenix channels (live notifications).
      {:absinthe_phoenix, "~> 2.0"},
      {:ex_aws, "~> 2.5"},
      {:ex_aws_s3, "~> 2.5"},
      {:sweet_xml, "~> 0.7"},
      {:hackney, "~> 1.20"},
      {:ecto_sql, "~> 3.11"},
      {:postgrex, ">= 0.0.0"},
      # Calendar Phase 1: real time zones (IANA database) for JSCalendar
      # "timeZone" — daylight saving for US / Europe users.
      {:tzdata, "~> 1.1"},
      {:cowlib, "~> 2.13.0", override: true},
      # Pinned below 2.2 — ranch 2.2+ calls :proc_lib.set_label/1,
      # which only exists on OTP 27+. This container runs OTP 26
      # (erts-14.2.5.12), so anything >= 2.2 crashes
      # PRZMAWeb.Endpoint on boot with an UndefinedFunctionError.
      {:ranch, "~> 2.1.0", override: true},
      {:cowboy, "~> 2.12.0", override: true}
    ]
  end
end