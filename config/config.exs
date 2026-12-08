import Config

config :hexpm,
  user_confirm: true,
  user_agent_req: true,
  billing_report: true,
  stats_expect_downloads: true,
  cache_enabled: true,
  email_base_url: "http://localhost:4000",
  support_email: "support@hex.pm",
  repo_bucket: {Hexpm.Store.Local, "repo_bucket"},
  logs_bucket: {Hexpm.Store.Local, "logs_bucket"},
  audit_bucket: {Hexpm.Store.Local, "audit_bucket"},
  docs_bucket: {Hexpm.Store.Local, "docs_bucket"},
  docs_private_bucket: {Hexpm.Store.Local, "docs_private_bucket"},
  preview_bucket: {Hexpm.Store.Local, "preview_bucket"},
  diff_bucket: {Hexpm.Store.Local, "diff_bucket"},
  deletions_bucket: {Hexpm.Store.Local, "deletions_bucket"},
  access_logs_private_bucket: {Hexpm.Store.Local, "access_logs_private_bucket"},
  slack_webhook_url: nil,
  organization_deletions: :off,
  diff_cache_version: 1,
  diff_max_changed_files: 5_000,
  diff_max_changed_bytes: 32_000_000,
  diff_timeout: 260_000,
  cdn_impl: Hexpm.CDN.Local,
  hexdocs_search_impl: Hexpm.Hexdocs.Search.Local,
  hexdocs_source_repo_impl: Hexpm.Hexdocs.SourceRepo.GitHub,
  hexdocs_queue_id: "test",
  hexdocs_queue_producer: Broadway.DummyProducer,
  hexdocs_queue_concurrency: 1,
  hexdocs_gcs_put_debounce: 0,
  preview_queue_id: "test",
  preview_queue_producer: Broadway.DummyProducer,
  preview_queue_concurrency: 1,
  hexdocs_special_packages: %{
    "eex" => "elixir-lang/elixir",
    "elixir" => "elixir-lang/elixir",
    "ex_unit" => "elixir-lang/elixir",
    "iex" => "elixir-lang/elixir",
    "logger" => "elixir-lang/elixir",
    "mix" => "elixir-lang/elixir",
    "hex" => "hexpm/hex"
  },
  billing_impl: Hexpm.Billing.Local,
  pwned_impl: Hexpm.Pwned.Local,
  geo_impl: Hexpm.Geo.Local,
  sudo_timeout: Duration.new!(hour: 1),
  sudo_force_timeout: Duration.new!(second: 30)

# Detection and recording are always on. Mail stays off until the corpus scan
# has settled which rules are precise enough to notify strangers about.
config :hexpm, secret_scan_notify: false

config :hexpm, :workload_identity, audience: "hexpm", github_lookup_timeout: 15_000

config :hexpm, :organization_sso,
  all_organizations: false,
  oidc_impl: Hexpm.Accounts.SSO.OIDC.Oidcc

config :hexpm, :varsel_impl, Hexpm.PackageReports.Varsel.Client

config :hexpm, :varsel,
  report_url: "https://cna.erlef.org/api/hex/reports",
  audience: "https://cna.erlef.org/api/hex/reports",
  erasure_url: "https://cna.erlef.org/api/hex/erasures"

config :hexpm, :user_repository_keys_disable_date, ~D[2027-01-21]

config :hexpm, ecto_repos: [Hexpm.RepoBase]

config :hexpm, Oban,
  repo: Hexpm.RepoBase,
  queues: [periodic: 2, heavy: 1, registry: 1, purge: 5, email: 1],
  shutdown_grace_period: 300_000

config :hexpm, registry_lock_wait: 60_000

# Fastly's own guidance is to purge twice, two seconds apart, to close the
# window in which an edge refetches from a shield that has not seen the purge
# yet. Verification waits another two seconds for propagation and gives a
# purge five rounds before it is reported. The probe POPs are asked through
# the Compute service's hex-cache-probe header: the IAD shield, which every
# other POP fetches through, and one POP per other continent.
config :hexpm,
  purge_wait: 2000,
  purge_verify_grace: 2000,
  purge_verify_rounds: 5,
  fastly_probe_pops: [
    "iad-va-us",
    "stockholm-bma",
    "nrt-tokyo-jp",
    "sydney-au",
    "gru-saopaulo-br",
    "jnb-johannesburg-za"
  ]

# Metrics are served by a standalone Bandit listener (see Hexpm.Application)
# on :metrics_port instead of PromEx's built-in cowboy server
config :hexpm, Hexpm.PromEx,
  disabled: false,
  metrics_server: :disabled,
  grafana: :disabled

# BroadwaySQS builds its Req requests without naming a Finch, so they take
# Req's defaults; this keeps them on Hexpm.Finch's pools, which go through
# the proxy when there is one.
config :req, :default_options, finch: [name: Hexpm.Finch]

config :ex_aws,
  json_codec: JSON,
  http_client: ExAws.Request.Req,
  req_opts: [finch: [name: Hexpm.Finch]]

# Hexpm.Store.S3 and BroadwaySQS.Producer sign their requests with the
# credentials aws_credentials returns. Outside of prod the stores are local and
# the queues use Broadway.DummyProducer. Prod's provider is set in
# config/runtime.exs.
config :aws_credentials, credential_providers: []

config :sentry,
  client: Hexpm.SentryClient,
  json_library: JSON

config :postgrex, :json_library, JSON

config :logger_json, encoder: JSON

# Logger metadata that reaches the log line in production. A line's own
# fields go in its message map; these are the keys processes carry.
config :hexpm, :log_metadata, [:request_id, :outbox_entry_id, :outbox_category]

config :bcrypt_elixir, log_rounds: 4

config :hexpm, HexpmWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  root: Path.dirname(__DIR__),
  render_errors: [
    view: HexpmWeb.ErrorView,
    accepts: ~w(html json elixir erlang scim),
    root_layout: {HexpmWeb.LayoutView, :root},
    layout: {HexpmWeb.LayoutView, :app}
  ],
  pubsub_server: Hexpm.PubSub

config :hexpm, Hexpm.RepoBase,
  priv: "priv/repo",
  migration_timestamps: [type: :utc_datetime_usec]

config :swoosh, :api_client, Swoosh.ApiClient.Finch
config :swoosh, :finch_name, Hexpm.Finch
config :swoosh, :json_library, JSON

config :hexpm, Hexpm.Emails.Mailer, adapter: Swoosh.Adapters.Sendgrid

config :phoenix, :template_engines, md: HexpmWeb.MarkdownEngine

config :phoenix, stacktrace_depth: 20

config :phoenix, :generators,
  migration: true,
  binary_id: false

config :phoenix, :format_encoders,
  elixir: HexpmWeb.ElixirFormat,
  erlang: HexpmWeb.ErlangFormat,
  json: JSON,
  scim: JSON

config :phoenix, :json_library, JSON

config :mime,
  types: %{
    "application/vnd.hex+json" => ["json"],
    "application/vnd.hex+elixir" => ["elixir"],
    "application/vnd.hex+erlang" => ["erlang"],
    "application/scim+json" => ["scim"]
  },
  extensions: %{
    "json" => "application/json"
  }

config :logger, :default_formatter, format: "[$level] $metadata$message\n"

# Replaces Phoenix's default ["password"] — keep this list a superset of the default.
config :phoenix, :filter_parameters, ["password", "secret", "user_secret", "authorization"]

config :esbuild,
  version: "0.25.0",
  hexpm: [
    args:
      ~w(js/app.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

config :tailwind,
  version: "4.1.11",
  default: [
    args: ~w(
      --input=./assets/css/tailwind.css
      --output=./priv/static/assets/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

config :ueberauth, Ueberauth,
  providers: [
    github: {Ueberauth.Strategy.Github, [default_scope: "user:email"]}
  ]

config :mdex_native, syntax_highlighter: :lumis

import_config "#{Mix.env()}.exs"
