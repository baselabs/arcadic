# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Arcadic.MixProject do
  use Mix.Project

  @version "3.0.0"
  @source_url "https://github.com/baselabs/arcadic"

  def project do
    [
      app: :arcadic,
      version: @version,
      elixir: "~> 1.16",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      consolidate_protocols: Mix.env() != :test,
      deps: deps(),
      package: package(),
      docs: docs(),
      aliases: aliases(),
      name: "Arcadic",
      description:
        "A lean, framework-agnostic Elixir client for ArcadeDB over the HTTP Cypher command API.",
      source_url: @source_url,
      homepage_url: @source_url,
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit],
        plt_core_path: "priv/plts",
        plt_local_path: "priv/plts"
      ]
    ]
  end

  def cli do
    # `test` is listed so the nested `mix test` inside the `quality` alias runs in the
    # test environment instead of refusing from dev (Mix's own recommended fix).
    [preferred_envs: [credo: :test, dialyzer: :test, test: :test, quality: :test]]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      # Runtime
      {:req, "~> 0.7"},
      # CVE floors for transitive runtime deps (a library's mix.lock does not govern
      # consumers' resolution): mint >= 1.11 closes CVE-2026-82728/94194 (via req/finch),
      # protobuf >= 0.17.1 closes CVE-2026-104635 (the gRPC transport's codec), grpc >= 1.1
      # pulls grpc_core >= 1.1.0, which closes EEF-CVE-2026-121808 (Erlpack codec memory
      # exhaustion), db_connection >= 2.10.3 closes EEF-CVE-2026-133555 (code execution via
      # the :log option of forged DBConnection.Stream structs).
      {:mint, "~> 1.11"},
      {:jason, "~> 1.4"},
      {:decimal, "~> 3.1 and >= 3.1.2"},
      {:telemetry, "~> 1.0"},
      {:db_connection, ">= 2.10.3 and < 3.0.0-0", optional: true},
      {:mint_web_socket, "~> 1.0", optional: true},
      {:grpc, "~> 1.1", optional: true},
      {:protobuf, "~> 0.17.1", optional: true},

      # Dev/Test
      {:plug, "~> 1.0", only: :test},
      {:bandit, "~> 1.0", only: :test},
      {:websock_adapter, "~> 0.5", only: :test},
      {:ex_doc, "~> 0.31", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:mix_audit, "~> 2.1", only: :dev, runtime: false},
      {:benchee, "~> 1.3", only: [:dev, :test], runtime: false}
    ]
  end

  defp package do
    [
      maintainers: ["rjpalermo"],
      files:
        ~w(lib .formatter.exs mix.exs README* LICENSE LICENSES CHANGELOG* usage-rules.md CONTRIBUTING.md SECURITY.md documentation),
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md"
      }
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "baselabs_arcadic-v#{@version}",
      source_url: @source_url,
      extras: extras(),
      groups_for_extras: [
        Tutorials: ~r"^documentation/tutorials/",
        Topics: ~r"^documentation/topics/",
        "How-to": ~r"^documentation/how-to/"
      ],
      groups_for_modules: [
        Core: [
          Arcadic,
          Arcadic.Conn,
          Arcadic.Result,
          Arcadic.Error,
          Arcadic.TransportError,
          Arcadic.Identifier,
          Arcadic.Telemetry,
          Arcadic.Param
        ],
        Transport: [
          Arcadic.Transport,
          Arcadic.Transport.HTTP,
          Arcadic.Transport.Bolt,
          Arcadic.Transport.Grpc,
          Arcadic.Transport.Grpc.ChannelPool
        ],
        "Schema & data": [
          Arcadic.Schema,
          Arcadic.Import,
          Arcadic.Export,
          Arcadic.Vector,
          Arcadic.FullText,
          Arcadic.Bulk,
          Arcadic.Ingest,
          Arcadic.Record
        ],
        Migrations: [
          Arcadic.Migration,
          Arcadic.MigrationRegistry,
          Arcadic.MigrationSource,
          Arcadic.Migrator
        ],
        "Admin & operations": [Arcadic.Server, Arcadic.Security, Arcadic.Backup],
        "Events & programmability": [
          Arcadic.Changes,
          Arcadic.Changes.Event,
          Arcadic.Function,
          Arcadic.Trigger,
          Arcadic.MaterializedView,
          Arcadic.Geo
        ],
        "Time-series": [Arcadic.TimeSeries],
        Transactions: [Arcadic.Transaction]
      ]
    ]
  end

  defp extras do
    [{"README.md", title: "Home"}] ++
      Path.wildcard("documentation/tutorials/*.livemd") ++
      Path.wildcard("documentation/topics/**/*.md") ++
      Path.wildcard("documentation/how-to/*.md") ++
      ["usage-rules.md", "CHANGELOG.md", "CONTRIBUTING.md", "SECURITY.md", "LICENSE"]
  end

  defp aliases do
    [
      # The quality bundle: format, compile, credo, unit tests, dialyzer.
      quality: [
        "format --check-formatted",
        "compile --warnings-as-errors",
        "credo --strict",
        "test --warnings-as-errors",
        "dialyzer"
      ],
      # `mix deps.audit` is MixAudit's own CVE-scan task — do NOT alias it (an alias of
      # the same name shadows it and can't call it without recursion). `mix audit` is the
      # composite: unused-lock check + retired-hex check + MixAudit's CVE scan.
      audit: ["deps.unlock --check-unused", "hex.audit", "deps.audit"]
    ]
  end
end
