import Config

debug_errors =
  case System.get_env("HEXPM_DEV_DEBUG_ERRORS", "true") do
    "true" -> true
    "false" -> false
    value -> raise "invalid HEXPM_DEV_DEBUG_ERRORS #{inspect(value)}; expected true or false"
  end

log_level =
  case System.get_env("HEXPM_DEV_LOG_LEVEL", "debug") do
    "debug" -> :debug
    "info" -> :info
    "notice" -> :notice
    "warning" -> :warning
    "error" -> :error
    "critical" -> :critical
    "alert" -> :alert
    "emergency" -> :emergency
    value -> raise "invalid HEXPM_DEV_LOG_LEVEL #{inspect(value)}"
  end

config :hexpm,
  billing_report: false,
  sudo: false,
  sudo_timeout: Duration.new!(minute: 60),
  sudo_force_timeout: Duration.new!(second: 30),
  secret: "796f75666f756e64746865686578",
  jwt_signing_key:
    {Hexpm.JWT.SigningKey.Local,
     """
     -----BEGIN EC PRIVATE KEY-----
     MIGkAgEBBDDNhqfuSSZ3pRvu+w6JT32th+bmZnl4xwAri78rLFbSTyH3r9dWqC6A
     19EpGKF9bdugBwYFK4EEACKhZANiAAQoXigM/rklv7e8jvB3PoDA+7IcxunKfMki
     u4c0H/rjL3jg4J4NL8/tBN66dnFX6wFsrD/YSKeQggqP73DwD7okvhGSReYxcLwo
     I2U13kg49K3g3EV0IFObI/okT9RX28I=
     -----END EC PRIVATE KEY-----
     """},
  jwt_public_keys: """
  -----BEGIN PUBLIC KEY-----
  MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEKF4oDP65Jb+3vI7wdz6AwPuyHMbpynzJ
  IruHNB/64y944OCeDS/P7QTeunZxV+sBbKw/2EinkIIKj+9w8A+6JL4RkkXmMXC8
  KCNlNd5IOPSt4NxFdCBTmyP6JE/UV9vC
  -----END PUBLIC KEY-----
  """,
  tmp_dir: Path.expand("../tmp/dev", __DIR__),
  local_store_dir:
    System.get_env("HEXPM_LOCAL_STORE_DIR") || Path.join(System.tmp_dir!(), "hexpm-dev/store"),
  private_key: Path.expand("../test/fixtures/private.pem", __DIR__) |> File.read!(),
  public_key: Path.expand("../test/fixtures/public.pem", __DIR__) |> File.read!(),
  registry_signing_keys: [
    {Hexpm.Repository.SigningKey.Local,
     Path.expand("../test/fixtures/registry_signing_key.pem", __DIR__) |> File.read!()}
  ],
  docs_url: "http://localhost:4002",
  private_docs_url: "http://localhost:4002",
  cdn_url: "http://localhost:4000",
  img_url: "http://localhost:4000/img",
  img_proxy_secret: "dev_img_proxy_secret_key_for_hmac",
  readme_host: "readme.localhost",
  readme_url: "http://readme.localhost:4000",
  billing_url: "http://localhost:4001",
  geo_local_lookups: %{
    "127.0.0.1" => %{iso_code: "US", name: "United States"},
    "::1" => %{iso_code: "US", name: "United States"},
    "8.8.8.8" => %{iso_code: "US", name: "United States"},
    "91.198.174.192" => %{iso_code: "NL", name: "Netherlands"},
    "195.135.220.3" => %{iso_code: "DE", name: "Germany"},
    "158.69.27.27" => %{iso_code: "CA", name: "Canada"},
    "203.0.113.42" => %{iso_code: "JP", name: "Japan"},
    "198.51.100.10" => %{iso_code: "BR", name: "Brazil"},
    "192.0.2.5" => %{iso_code: "GB", name: "United Kingdom"},
    "13.228.0.1" => %{iso_code: "SG", name: "Singapore"}
  }

config :hexpm, HexpmWeb.Endpoint,
  http: [port: 4000],
  debug_errors: debug_errors,
  code_reloader: true,
  cache_static_lookup: false,
  check_origin: false,
  pubsub_server: Hexpm.PubSub,
  secret_key_base: "38K8orQfRHMC6ZWXIdgItQEiumeY+L2Ls0fvYfTMt4AoG5+DSFsLG6vMajNcd5Td",
  live_view: [signing_salt: "2UTSB72sZsF9KTlxefkIrFFPXTO7d+Ep"],
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:hexpm, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:default, ~w(--watch)]}
  ]

config :hexpm, HexpmWeb.Endpoint,
  live_reload: [
    patterns: [
      ~r{priv/static/.*(js|css|png|jpeg|jpg|gif|svg)$},
      ~r{lib/hexpm_web/views/.*(ex)$},
      ~r{lib/hexpm_web/templates/.*(eex|md)$}
    ]
  ]

config :phoenix_live_view,
  debug_heex_annotations: true,
  debug_attributes: true

config :logger, level: log_level
config :logger, :default_formatter, format: "[$level] $message\n"

# Without credential providers aws_credentials logs "No credentials available"
# every 5 seconds. Setting :filters replaces Logger's default remote_gl filter,
# so it is listed again.
config :logger, :default_handler,
  filters: [
    remote_gl: {&:logger_filters.remote_gl/2, :stop},
    aws_credentials: {&:logger_filters.domain/2, {:stop, :sub, [:aws_credentials]}}
  ]

config :phoenix, :stacktrace_depth, 20

config :phoenix, :plug_init_mode, :runtime

config :hexpm, Hexpm.RepoBase,
  username: "postgres",
  password: "postgres",
  database: "hexpm_dev",
  hostname: "localhost",
  pool_size: 5

config :hexpm, Hexpm.Emails.Mailer, adapter: Swoosh.Adapters.Local

config :hexpm, Oban, plugins: []

config :hexpm, metrics_port: 9568

config :hexpm, :organization_sso, all_organizations: true

config :hexpm, :varsel,
  key_id: "hexpm-dev",
  jwks: """
  {"keys": [{"kty": "EC", "crv": "P-256", "kid": "varsel-dev",
             "x": "E34oPnnGyf9799k058t0zBpEo6cMDYDaFmmEEt2ePLw",
             "y": "ajZ6c2ekFLfW1H-YBYlJKcKXpnfyu88FF2_PoewQCCU"}]}
  """

config :ueberauth, Ueberauth.Strategy.Github.OAuth,
  client_id: System.get_env("HEXPM_GITHUB_CLIENT_ID"),
  client_secret: System.get_env("HEXPM_GITHUB_CLIENT_SECRET")
