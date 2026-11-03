defmodule Hexpm.RuntimeConfigTest do
  # Sync: reading runtime.exs goes through the VM-global process environment.
  use ExUnit.Case, async: false

  @shared_env %{
    "HEXPM_SECRET" => "app-secret",
    "HEXPM_REPO_BUCKET" => "s3,us-east-1,repo",
    "HEXPM_LOGS_BUCKET" => "gcs,logs",
    "HEXPM_AUDIT_BUCKET" => "gcs,audit",
    "HEXPM_DOCS_BUCKET" => "gcs,docs",
    "HEXPM_PREVIEW_BUCKET" => "gcs,preview",
    "HEXPM_DIFF_BUCKET" => "gcs,diff",
    "HEXPM_DELETIONS_BUCKET" => "gcs,deletions",
    "HEXPM_DIFF_CACHE_VERSION" => "1",
    "HEXPM_CDN_URL" => "https://repo.example.com",
    "HEXPM_DOCS_URL" => "https://docs.example.com",
    "HEXPM_PRIVATE_DOCS_URL" => "https://private-docs.example.com",
    "HEXPM_FASTLY_KEY" => "fastly-key",
    "HEXPM_FASTLY_HEXREPO" => "fastly-hexrepo",
    "HEXPM_JWT_SIGNING_KEY" => "jwt-signing-key",
    "HEXPM_BILLING_TOKEN_PATH" => "/var/run/secrets/billing/token",
    "HEXPM_BILLING_URL" => "https://billing.example.com",
    "HEXPM_HOST" => "hex.example.com",
    "HEXPM_IMG_URL" => "https://img.example.com",
    "HEXPM_IMG_PROXY_SECRET" => "img-proxy-secret",
    "HEXPM_LOAD_BALANCER_SECRET" => "load-balancer-secret",
    "HEXPM_README_HOST" => "readme.hex.example.com",
    "HEXPM_README_URL" => "https://readme.hex.example.com",
    "HEXPM_VARSEL_REPORT_URL" => "https://cna.example.com/reports",
    "HEXPM_VARSEL_JWT_AUDIENCE" => "https://cna.example.com/reports",
    "HEXPM_ACCESS_LOGS_PRIVATE_BUCKET" => "access-logs-private",
    "HEXPM_VARSEL_ERASURE_URL" => "https://cna.example.com/erasures",
    "HEXPM_VARSEL_SIGNING_KEY" => "varsel-signing-key",
    "HEXPM_VARSEL_KEY_ID" => "varsel-key-id",
    "HEXPM_VARSEL_JWKS" => ~S({"keys":[]}),
    "HEXPM_WORKLOAD_IDENTITY_AUDIENCE" => "hexpm-staging",
    "HEXPM_HCAPTCHA_SITEKEY" => "hcaptcha-sitekey",
    "HEXPM_HCAPTCHA_SECRET" => "hcaptcha-secret",
    "HEXPM_GITHUB_CLIENT_ID" => "github-client-id",
    "HEXPM_GITHUB_CLIENT_SECRET" => "github-client-secret",
    "AWS_ROLE_ARN" => "arn:aws:iam::123456789012:role/hexpm-staging",
    "AWS_WEB_IDENTITY_TOKEN_FILE" => "/projected/token",
    "HEXPM_SENTRY_DSN" => "https://sentry.example.com/1",
    "HEXPM_ENV" => "prod",
    "HEXPM_EMAIL_HOST" => "hex.example.com",
    "HEXPM_LEVENSHTEIN_THRESHOLD" => "2",
    "HEXPM_SENDGRID_API_KEY" => "sendgrid-key",
    "HEXPM_REGISTRY_ROOT_KEYS" => "",
    "HEXPM_REGISTRY_PUBLIC_KEY" => "registry-public-key"
  }

  @web_env Map.merge(@shared_env, %{
             "HEXPM_MODE" => "web",
             "HEXPM_SECRET_KEY_BASE" => "secret-key-base",
             "HEXPM_LIVE_VIEW_SIGNING_SALT" => "live-view-salt",
             "BEAM_PORT" => "14000"
           })

  @worker_env Map.merge(@shared_env, %{
                "HEXPM_MODE" => "worker",
                "HEXPM_SIGNING_KEY" => "signing-key",
                "HEXPM_OBAN_PERIODIC_CONCURRENCY" => "5",
                "HEXPM_OBAN_HEAVY_CONCURRENCY" => "10",
                "HEXPM_OBAN_REGISTRY_CONCURRENCY" => "2",
                "HEXPM_OBAN_PURGE_CONCURRENCY" => "5",
                "HEXPM_OBAN_EMAIL_CONCURRENCY" => "5",
                "HEXPM_DOCS_PRIVATE_BUCKET" => "docs-private",
                "HEXPM_PREVIEW_QUEUE_ID" => "preview-queue",
                "HEXPM_DOCS_QUEUE_ID" => "docs-queue",
                "HEXPM_DOCS_TYPESENSE_URL" => "https://typesense.example.com",
                "HEXPM_DOCS_TYPESENSE_API_KEY" => "typesense-key",
                "HEXPM_DOCS_TYPESENSE_COLLECTION" => "hexdocs",
                "HEXPM_DOCS_GITHUB_USER" => "docs-user",
                "HEXPM_DOCS_GITHUB_TOKEN" => "docs-token",
                "HEXPM_FASTLY_DOCS_KEY" => "fastly-docs-key",
                "HEXPM_FASTLY_DOCS" => "fastly-docs",
                "HEXPM_FASTLY_PRIVATE_DOCS" => "fastly-private-docs"
              })

  # The secret scan runs on worker pods only: web pods disable the Oban queues.
  # It fingerprints findings with the app secret, so worker mode has to set it.
  test "worker mode configures the secret scan" do
    config = read_runtime(@worker_env)

    assert config[:hexpm][:secret] == "app-secret"
    assert config[:hexpm][:secret_scan_notify] == false

    config = read_runtime(Map.put(@worker_env, "HEXPM_SECRET_SCAN_NOTIFY", "true"))

    assert config[:hexpm][:secret_scan_notify] == true
  end

  # The registry and policy builds are jobs, so only worker pods sign.
  test "only worker mode reads the registry signing key" do
    assert read_runtime(@worker_env)[:hexpm][:private_key] == "signing-key"
    web = read_runtime(Map.put(@web_env, "HEXPM_SIGNING_KEY", nil))
    refute Keyword.has_key?(web[:hexpm], :private_key)

    assert_raise System.EnvError, ~r/HEXPM_SIGNING_KEY/, fn ->
      read_runtime(Map.put(@worker_env, "HEXPM_SIGNING_KEY", nil))
    end
  end

  test "worker mode sizes each queue from its own variable" do
    config = read_runtime(@worker_env)

    assert config[:hexpm][Oban][:queues] == [
             periodic: 5,
             heavy: 10,
             registry: 2,
             purge: 5,
             email: 5
           ]
  end

  # Oban jobs read the same app config web requests do, so any key set only in
  # web mode is a latent crash on worker pods. Web pods mount the shared config
  # maps and nothing else, so the reverse split (the worker-only keys) is real
  # and stays.
  test "only the web server's own wiring is web-only" do
    web = read_runtime(@web_env)
    worker = read_runtime(@worker_env)

    assert Keyword.keys(web) -- Keyword.keys(worker) == [:kernel]

    web_only = Keyword.keys(web[:hexpm]) -- Keyword.keys(worker[:hexpm])

    assert web_only == [HexpmWeb.Endpoint],
           "these :hexpm keys are set only in web mode: #{inspect(web_only)}. " <>
             "Worker pods mount every env var web pods do, so unless the key " <>
             "configures the web server itself it belongs in the shared block, " <>
             "where jobs can read it too."
  end

  test "reads the workload identity audience in prod" do
    assert read_runtime(@web_env)[:hexpm][:workload_identity] == [audience: "hexpm-staging"]

    assert_raise System.EnvError, ~r/HEXPM_WORKLOAD_IDENTITY_AUDIENCE/, fn ->
      read_runtime(Map.put(@web_env, "HEXPM_WORKLOAD_IDENTITY_AUDIENCE", nil))
    end
  end

  test "reads the load balancer secret in prod only" do
    assert read_runtime(@web_env)[:hexpm][:load_balancer_secret] == "load-balancer-secret"

    for env <- [:dev, :test] do
      assert read_runtime(@web_env, env)[:hexpm][:load_balancer_secret] == nil
    end
  end

  # Hexpm.Store.S3 and BroadwaySQS.Producer sign their requests with the
  # credentials aws_credentials gets from STS for the pod's service account token
  test "gives aws_credentials the AWS web identity role in prod only" do
    for env <- [@web_env, @worker_env] do
      assert read_runtime(env)[:aws_credentials] == [
               credential_providers: [Hexpm.AwsWebIdentity],
               provider_options: %{
                 role: "arn:aws:iam::123456789012:role/hexpm-staging",
                 token_path: "/projected/token"
               }
             ]
    end

    for env <- [:dev, :test] do
      assert read_runtime(@web_env, env)[:aws_credentials] == nil
    end
  end

  test "requires the AWS web identity role and token file in prod" do
    for var <- ["AWS_ROLE_ARN", "AWS_WEB_IDENTITY_TOKEN_FILE"] do
      assert_raise System.EnvError, ~r/#{var}/, fn ->
        read_runtime(Map.put(@worker_env, var, nil))
      end
    end
  end

  test "organization deletions default to off and accept each mode" do
    assert read_runtime(@worker_env)[:hexpm][:organization_deletions] == :off

    for {value, mode} <- [{"off", :off}, {"report", :report}, {"on", :on}] do
      config = read_runtime(Map.put(@worker_env, "HEXPM_ORGANIZATION_DELETIONS", value))
      assert config[:hexpm][:organization_deletions] == mode
    end

    assert_raise RuntimeError, ~r/must be off, report or on/, fn ->
      read_runtime(Map.put(@worker_env, "HEXPM_ORGANIZATION_DELETIONS", "yes"))
    end
  end

  test "organization 2FA defaults to off in every environment" do
    for env <- [:dev, :test, :prod] do
      config = read_runtime(@web_env, env)

      assert config[:hexpm][:feature_flags][:organization_tfa] == [
               mode: :off,
               beta_organizations: []
             ]
    end
  end

  test "organization 2FA accepts each mode in every environment" do
    for env <- [:dev, :test, :prod],
        {value, mode} <- [{"off", :off}, {"beta", :beta}, {"enabled", :enabled}] do
      config = read_runtime(Map.put(@web_env, "HEXPM_ORGANIZATION_TFA_MODE", value), env)

      assert config[:hexpm][:feature_flags][:organization_tfa] == [
               mode: mode,
               beta_organizations: []
             ]
    end
  end

  test "organization 2FA normalizes the beta organization allowlist" do
    config =
      read_runtime(
        Map.merge(@web_env, %{
          "HEXPM_ORGANIZATION_TFA_MODE" => "beta",
          "HEXPM_ORGANIZATION_TFA_BETA_ORGANIZATIONS" => " acme, , other,acme,\tthird\n,other,, "
        })
      )

    assert config[:hexpm][:feature_flags][:organization_tfa] == [
             mode: :beta,
             beta_organizations: ["acme", "other", "third"]
           ]
  end

  test "organization 2FA allows an empty beta organization allowlist" do
    for allowlist <- ["", " ,\t, \n,"] do
      config =
        read_runtime(
          Map.merge(@web_env, %{
            "HEXPM_ORGANIZATION_TFA_MODE" => "beta",
            "HEXPM_ORGANIZATION_TFA_BETA_ORGANIZATIONS" => allowlist
          })
        )

      assert config[:hexpm][:feature_flags][:organization_tfa] == [
               mode: :beta,
               beta_organizations: []
             ]
    end
  end

  test "organization 2FA rejects invalid modes in every environment" do
    for env <- [:dev, :test, :prod], mode <- ["invalid", "true", "Beta", "enabled ", ""] do
      assert_raise RuntimeError, ~r/invalid HEXPM_ORGANIZATION_TFA_MODE/, fn ->
        read_runtime(Map.put(@web_env, "HEXPM_ORGANIZATION_TFA_MODE", mode), env)
      end
    end
  end

  test "organization 2FA mode and beta organizations are independent of SSO" do
    for {tfa_value, tfa_mode} <- [{"off", :off}, {"beta", :beta}, {"enabled", :enabled}],
        {sso_value, sso_mode} <- [{"off", :off}, {"beta", :beta}, {"enabled", :enabled}] do
      config =
        read_runtime(
          Map.merge(@web_env, %{
            "HEXPM_ORGANIZATION_TFA_MODE" => tfa_value,
            "HEXPM_ORGANIZATION_TFA_BETA_ORGANIZATIONS" => "tfa_org",
            "HEXPM_SSO_MODE" => sso_value,
            "HEXPM_SSO_BETA_ORGANIZATIONS" => "sso_org"
          })
        )

      assert config[:hexpm][:feature_flags][:organization_tfa] == [
               mode: tfa_mode,
               beta_organizations: ["tfa_org"]
             ]

      assert config[:hexpm][:feature_flags][:organization_sso] == [
               mode: sso_mode,
               beta_organizations: ["sso_org"]
             ]
    end
  end

  test "workload identity defaults to enabled in every environment" do
    for env <- [:dev, :test, :prod] do
      assert read_runtime(@web_env, env)[:hexpm][:feature_flags][:workload_identity] == [
               mode: :enabled,
               beta_users: [],
               beta_organizations: []
             ]
    end
  end

  test "workload identity accepts each mode in every environment" do
    for env <- [:dev, :test, :prod],
        {value, mode} <- [{"off", :off}, {"beta", :beta}, {"enabled", :enabled}] do
      config = read_runtime(Map.put(@web_env, "HEXPM_WORKLOAD_IDENTITY_MODE", value), env)

      assert config[:hexpm][:feature_flags][:workload_identity][:mode] == mode
    end
  end

  test "workload identity normalizes the beta user and organization allowlists" do
    config =
      read_runtime(
        Map.merge(@web_env, %{
          "HEXPM_WORKLOAD_IDENTITY_MODE" => "beta",
          "HEXPM_WORKLOAD_IDENTITY_BETA_USERS" => " alice, , bob,alice,\tcarol\n,, ",
          "HEXPM_WORKLOAD_IDENTITY_BETA_ORGANIZATIONS" => "acme, ,other,acme"
        })
      )

    assert config[:hexpm][:feature_flags][:workload_identity] == [
             mode: :beta,
             beta_users: ["alice", "bob", "carol"],
             beta_organizations: ["acme", "other"]
           ]
  end

  test "workload identity rejects invalid modes in every environment" do
    for env <- [:dev, :test, :prod], mode <- ["invalid", "true", "Beta", "enabled ", ""] do
      assert_raise RuntimeError, ~r/invalid HEXPM_WORKLOAD_IDENTITY_MODE/, fn ->
        read_runtime(Map.put(@web_env, "HEXPM_WORKLOAD_IDENTITY_MODE", mode), env)
      end
    end
  end

  test "registry signing keys are KMS key versions from the environment" do
    for env <- [@web_env, @worker_env], value <- [nil, "", " , "] do
      config = read_runtime(Map.put(env, "HEXPM_REGISTRY_SIGNING_KMS_KEYS", value))
      assert config[:hexpm][:registry_signing_keys] == []
    end

    first = "projects/p/locations/l/keyRings/r/cryptoKeys/k/cryptoKeyVersions/1"
    second = "projects/p/locations/l/keyRings/r/cryptoKeys/k/cryptoKeyVersions/2"

    config =
      read_runtime(Map.put(@web_env, "HEXPM_REGISTRY_SIGNING_KMS_KEYS", " #{first}, #{second} "))

    assert config[:hexpm][:registry_signing_keys] == [
             {Hexpm.Repository.SigningKey.KMS, first},
             {Hexpm.Repository.SigningKey.KMS, second}
           ]
  end

  test "registry root keys are the PEM entries of the environment" do
    first = """
    -----BEGIN PUBLIC KEY-----
    MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEnlCjUIrDO5cr8pFCWnWKpCRZisCheOTn
    t62BsIIsE5TOoP9jcwJ1wmGOEaXN28gbhamkBoItm0APbxkRbcdgTxZdtbFkvOAF
    /vq9dmxjPja7cz64AVjQn0dXuObgIMLi
    -----END PUBLIC KEY-----
    """

    second = """
    -----BEGIN PUBLIC KEY-----
    MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE4dKUMP5hteBmf4XrZi8ELqDiLkO38ww5
    UOPoig+LvpHBXnDgVG7fOMWmgP7FFJaV7dOxCYdEGrVRhZYybVpZCfhUzpfIcJPs
    cZ1e9DG67fltCDpSzUU1PPx5+5bI9cf3
    -----END PUBLIC KEY-----
    """

    for env <- [@web_env, @worker_env] do
      config = read_runtime(Map.put(env, "HEXPM_REGISTRY_ROOT_KEYS", first <> second))
      assert config[:hexpm][:registry_root_keys] == [String.trim(first), String.trim(second)]
      assert config[:hexpm][:public_key] == "registry-public-key"
    end
  end

  test "registry signing keys are not read from the environment in dev and test" do
    for env <- [:dev, :test] do
      config =
        read_runtime(Map.put(@web_env, "HEXPM_REGISTRY_SIGNING_KMS_KEYS", "projects/p"), env)

      assert config[:hexpm][:registry_signing_keys] == nil
    end
  end

  test "release download breakdowns default to off in every environment" do
    for env <- [:dev, :test, :prod] do
      assert read_runtime(@web_env, env)[:hexpm][:feature_flags][:release_download_breakdowns] ==
               [mode: :off]
    end
  end

  test "release download breakdowns accept each mode in every environment" do
    for env <- [:dev, :test, :prod],
        {value, mode} <- [{"off", :off}, {"beta", :beta}, {"enabled", :enabled}] do
      config =
        read_runtime(Map.put(@web_env, "HEXPM_RELEASE_DOWNLOAD_BREAKDOWNS_MODE", value), env)

      assert config[:hexpm][:feature_flags][:release_download_breakdowns][:mode] == mode
    end
  end

  test "release download breakdowns reject invalid modes in every environment" do
    for env <- [:dev, :test, :prod], mode <- ["invalid", "true", "Beta", "enabled ", ""] do
      assert_raise RuntimeError, ~r/invalid HEXPM_RELEASE_DOWNLOAD_BREAKDOWNS_MODE/, fn ->
        read_runtime(Map.put(@web_env, "HEXPM_RELEASE_DOWNLOAD_BREAKDOWNS_MODE", mode), env)
      end
    end
  end

  defp read_runtime(env, config_env \\ :prod) do
    env =
      Map.merge(
        %{
          "HEXPM_REGISTRY_SIGNING_KMS_KEYS" => nil,
          "HEXPM_ORGANIZATION_TFA_MODE" => nil,
          "HEXPM_ORGANIZATION_TFA_BETA_ORGANIZATIONS" => nil,
          "HEXPM_SSO_MODE" => nil,
          "HEXPM_SSO_BETA_ORGANIZATIONS" => nil,
          "HEXPM_WORKLOAD_IDENTITY_MODE" => nil,
          "HEXPM_WORKLOAD_IDENTITY_BETA_USERS" => nil,
          "HEXPM_WORKLOAD_IDENTITY_BETA_ORGANIZATIONS" => nil,
          "HEXPM_RELEASE_DOWNLOAD_BREAKDOWNS_MODE" => nil
        },
        env
      )

    previous = Map.new(env, fn {key, _value} -> {key, System.get_env(key)} end)

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    Enum.each(env, fn
      {key, nil} -> System.delete_env(key)
      {key, value} -> System.put_env(key, value)
    end)

    Config.Reader.read!("config/runtime.exs", env: config_env)
  end
end
