import Config

config :hexpm,
  github_key_cache_ttl: 0,
  repo_bucket: {Hexpm.Store.Memory, "repo_bucket"},
  logs_bucket: {Hexpm.Store.Memory, "logs_bucket"},
  audit_bucket: {Hexpm.Store.Memory, "audit_bucket"},
  docs_bucket: {Hexpm.Store.Memory, "docs_bucket"},
  docs_private_bucket: {Hexpm.Store.Memory, "docs_private_bucket"},
  preview_bucket: {Hexpm.Store.Memory, "preview_bucket"},
  diff_bucket: {Hexpm.Store.Memory, "diff_bucket"},
  deletions_bucket: {Hexpm.Store.Memory, "deletions_bucket"},
  access_logs_private_bucket: {Hexpm.Store.Memory, "access_logs_private_bucket"},
  organization_deletions: :on,
  diff_cache_version: 1,
  email_base_url: "http://localhost:5000",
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
  user_agent_req: false,
  tmp_dir: Path.expand("tmp/test"),
  private_key: File.read!("test/fixtures/private.pem"),
  public_key: File.read!("test/fixtures/public.pem"),
  registry_signing_keys: [
    {Hexpm.Repository.SigningKey.Local, File.read!("test/fixtures/registry_signing_key.pem")}
  ],
  cdn_url: "http://localhost:5000",
  docs_url: "http://localhost:5002",
  private_docs_url: "http://localhost:5002",
  img_url: "http://localhost:5000/img",
  img_proxy_secret: "test_img_proxy_secret_key_for_hmac",
  readme_host: "readme.localhost",
  readme_url: "http://readme.localhost:5000",
  fastly_hexrepo: "fastly_hexrepo",
  fastly_hexdocs: "fastly_hexdocs",
  fastly_hexdocs_private: "fastly_hexdocs_private",
  fastly_key: "fastly_key",
  fastly_docs_key: "fastly_docs_key",
  purge_wait: 0,
  purge_verify_grace: 0,
  purge_verify_rounds: 3,
  fastly_probe_pops: ["nrt-tokyo-jp"],
  registry_lock_wait: 100,
  billing_impl: Hexpm.Billing.Mock,
  billing_url: "http://localhost:4001",
  pwned_impl: Hexpm.Pwned.Mock,
  geo_impl: Hexpm.Geo.Mock,
  http_impl: Hexpm.HTTP.Mock,
  cache_enabled: false,
  skip_advisory_locks: true,
  # VACUUM cannot run inside the sandbox transaction that wraps each test.
  # Hexpm.Repository.DownloadsWorkerTest covers it unboxed.
  skip_maintenance_vacuum: true

config :hexpm, HexpmWeb.Endpoint,
  http: [port: 5000],
  server: false,
  # The prod options, except that a request without X-Forwarded-Proto skips
  # the redirect, so only tests that send the header get redirected.
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    host: nil,
    exclude: [
      hosts: ["localhost", "127.0.0.1"],
      paths: ["/status"],
      conn: {Hexpm.TestHelpers, :without_forwarded_proto?, []}
    ]
  ],
  secret_key_base: "38K8orQfRHMC6ZWXIdgItQEiumeY+L2Ls0fvYfTMt4AoG5+DSFsLG6vMajNcd5Td",
  live_view: [signing_salt: "2UTSB72sZsF9KTlxefkIrFFPXTO7d+Ep"],
  cache_static_manifest_latest: %{
    "assets/app.css" => "assets/app-11111111111111111111111111111111.css",
    "assets/app.js" => "assets/app-22222222222222222222222222222222.js"
  }

config :hexpm, Hexpm.Emails.Mailer, adapter: Swoosh.Adapters.Test
config :swoosh, :api_client, false

config :hexpm, Oban, testing: :manual, queues: false, plugins: false

config :hexpm, Hexpm.PromEx, disabled: true

# async tests highlight at the same time; the cap is tested on its own table
config :hexpm, syntax_highlight_max_concurrency: :infinity

config :hexpm, Hexpm.RepoBase,
  username: "postgres",
  password: "postgres",
  database: "hexpm_test",
  hostname: "localhost",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 20,
  ownership_timeout: 61_000

config :logger, level: :info
config :logger, :default_handler, level: :error

config :hexpm, Hexpm.SecurityLog, sink: :process

config :hexpm, :hcaptcha,
  sitekey: "sitekey",
  secret: "secret"

config :hexpm, :organization_sso, oidc_impl: Hexpm.Accounts.SSO.OIDC.Mock

config :hexpm, :varsel_impl, Hexpm.PackageReports.Varsel.Mock

config :hexpm, :varsel,
  key_id: "hexpm-test",
  jwks: """
  {"keys": [{"kty": "EC", "crv": "P-256", "kid": "varsel-test",
             "x": "E34oPnnGyf9799k058t0zBpEo6cMDYDaFmmEEt2ePLw",
             "y": "ajZ6c2ekFLfW1H-YBYlJKcKXpnfyu88FF2_PoewQCCU"}]}
  """

# Don't sleep waiting for Sentry to flush in tests.
config :hexpm, sentry_flush_ms: 0
