import Config

config :hexpm,
  billing_impl: Hexpm.Billing.Hexpm,
  cdn_impl: Hexpm.CDN.Fastly,
  geo_impl: Hexpm.Geo.Geolix,
  hexdocs_search_impl: Hexpm.Hexdocs.Search.Typesense,
  hexdocs_queue_producer: BroadwaySQS.Producer,
  hexdocs_gcs_put_debounce: 3000,
  preview_queue_producer: BroadwaySQS.Producer,
  pwned_impl: Hexpm.Pwned.HaveIBeenPwned,
  tmp_dir: "tmp"

# disksup keeps a shell open for the life of the node, and nothing reads its
# data. The image has no shell at the path the Nix build of OTP starts.
config :os_mon, start_disksup: false

config :hexpm, HexpmWeb.Endpoint,
  url: [scheme: "https", port: 443],
  # Phoenix runs Plug.SSL before the endpoint's plugs and sockets. The load
  # balancer forwards plain HTTP with X-Forwarded-Proto: http, and the readiness
  # probe calls /status without it. host: nil redirects to the requested host,
  # which can be the readme host.
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    host: nil,
    exclude: [hosts: ["localhost", "127.0.0.1"], paths: ["/status"]]
  ],
  cache_static_manifest: "priv/static/cache_manifest.json"

config :bcrypt_elixir, log_rounds: 12

config :sentry,
  enable_source_code_context: true,
  root_source_code_paths: [File.cwd!()],
  before_send: {Hexpm.Application, :sentry_before_send},
  integrations: [
    oban: [
      capture_errors: true,
      should_report_error_callback: &Hexpm.Application.report_oban_error?/2
    ]
  ]

config :hexpm,
  topologies: [
    kubernetes: [
      strategy: Cluster.Strategy.Kubernetes,
      config: [
        mode: :dns,
        kubernetes_node_basename: "hexpm",
        kubernetes_selector: "app=hexpm",
        polling_interval: 10_000
      ]
    ]
  ]

config :phoenix, :serve_endpoints, true

config :logger, level: :info

config :logger, :default_handler,
  formatter:
    {LoggerJSON.Formatters.GoogleCloud,
     metadata: {:from_application_env, {:hexpm, :log_metadata}},
     reported_levels: [],
     project_id: nil}

config :hexpm, Oban,
  peer: Oban.Peers.Database,
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       {"* * * * *", Hexpm.Billing.Report},
       {"* * * * *", Hexpm.Emails.OutboxReconciler},
       {"*/30 * * * *", Hexpm.Security.Updater},
       {"30 0 * * *", Hexpm.Repository.TyposquatWorker},
       {"0 1 * * *", Hexpm.Repository.DownloadsWorker},
       {"0 2 * * *", Hexpm.PurgeExpiredRecords},
       {"*/15 * * * *", Hexpm.Repository.StagedReleaseExpiryWorker},
       {"15 3 * * *", Hexpm.Accounts.OrganizationDomains.RecheckWorker},
       {"30 3 * * *", Hexpm.Accounts.EmailDomains.CheckWorker},
       {"45 3 * * *", Hexpm.Accounts.SSO.EnforcementWorker},
       {"*/15 * * * *", Hexpm.Accounts.OrganizationTFAWorker},
       {"0 5 * * *", Hexpm.Accounts.OrganizationDeletions.Worker},
       {"*/15 * * * *", Hexpm.Accounts.OrganizationRecoveries.Worker},
       {"30 6 * * *", Hexpm.Accounts.PrivateAccessLogsSweep}
     ],
     timezone: "Etc/UTC"},
    # Successful jobs are read by nobody and are the bulk of the table, which
    # Oban's queue length metric counts on a timer. Failures are worth keeping.
    {Hexpm.Oban.Pruner, max_age: 3 * 24 * 60 * 60, discarded_max_age: 365 * 24 * 60 * 60},
    # Lifeline rescues on elapsed time alone and does not check whether the job
    # is still running, so a window shorter than a worker's timeout hands a live
    # job to a second node and runs it twice. Stats declares an hour.
    {Oban.Plugins.Lifeline, interval: 60_000, rescue_after: :timer.minutes(90)}
  ]
