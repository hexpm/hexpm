import Config

config :hexpm,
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
  tmp_dir: Path.expand("tmp/hex"),
  private_key: File.read!("test/fixtures/private.pem"),
  user_confirm: false,
  email_base_url: "http://localhost:4043",
  docs_url: "http://localhost:4043",
  private_docs_url: "http://localhost:4043",
  cdn_url: "http://localhost:4043"

# The hex client tests publish and resolve straight after, so background work
# runs in the publishing request instead of a queue.
config :hexpm, Oban, testing: :inline

config :hexpm, purge_wait: 0, purge_verify_grace: 0

config :hexpm, HexpmWeb.Endpoint,
  http: [port: 4043],
  debug_errors: false,
  secret_key_base: "38K8orQfRHMC6ZWXIdgItQEiumeY+L2Ls0fvYfTMt4AoG5+DSFsLG6vMajNcd5Td",
  live_view: [signing_salt: "2UTSB72sZsF9KTlxefkIrFFPXTO7d+Ep"]

config :hexpm, Hexpm.RepoBase,
  username: "postgres",
  password: "postgres",
  database: "hexpm_hex",
  hostname: "localhost",
  pool_size: 10

config :hexpm, Hexpm.Emails.Mailer, adapter: Swoosh.Adapters.Local

config :logger, level: :error
