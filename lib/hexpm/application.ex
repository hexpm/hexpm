defmodule Hexpm.Application do
  use Application

  @environment Mix.env()

  def start(_type, _args) do
    :logger.add_handler(:sentry_handler, Sentry.LoggerHandler, %{
      filters: [crash_reason: {&__MODULE__.sentry_log_filter/2, []}]
    })

    Hexpm.Emails.Telemetry.attach()
    HexpmWeb.BanditTelemetry.attach()

    read_only_mode()
    setup_tmp_dir()

    mode = mode()
    if web_mode?(mode), do: Hexpm.BlockAddress.start()
    if web_mode?(mode) and Application.fetch_env!(:hexpm, :cache_enabled), do: Hexpm.Cache.start()
    configure_httpc_proxy()
    configure_req_proxy()
    Hexpm.WorkloadIdentities.OIDC.start()
    children = children(mode, Hexpm.Repo.write_mode?())

    shutdown_on_eof()

    Lumis.Languages.async_load(~w(erlang elixir))

    opts = [strategy: :one_for_one, name: Hexpm.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # httpc's default profile carries the AWS web identity exchange, GitHub
  # sign-in (oauth2's default Tesla adapter) and libcluster's requests to the
  # Kubernetes API. The API is in the cluster, so it stays off the proxy.
  # aws_credentials makes its first exchange while it starts, before this
  # application does, so Hexpm.AwsWebIdentity calls this too.
  @doc false
  def configure_httpc_proxy() do
    case Hexpm.HTTP.proxy() do
      nil ->
        :ok

      {:http, host, port, []} ->
        :httpc.set_options(https_proxy: {{String.to_charlist(host), port}, [~c"*.cluster.local"]})
    end
  end

  # BroadwaySQS builds its Req requests without naming a Finch, so with a
  # proxy Req's default options name Hexpm.Finch, whose pools go through it.
  @doc false
  def configure_req_proxy() do
    if Hexpm.HTTP.proxy(), do: Req.default_options(finch: [name: Hexpm.Finch])
    :ok
  end

  def config_change(changed, _new, removed) do
    if Process.whereis(HexpmWeb.Endpoint) do
      HexpmWeb.Endpoint.config_change(changed, removed)
    end

    :ok
  end

  def mode(value \\ System.get_env("HEXPM_MODE")), do: mode(@environment, value)

  def mode(:prod, value) when value in [nil, "", "web"], do: :web
  def mode(:prod, "worker"), do: :worker

  def mode(:prod, value) do
    raise ArgumentError,
          "invalid HEXPM_MODE #{inspect(value)}; expected \"web\" or \"worker\""
  end

  def mode(environment, _value) when environment in [:dev, :test, :hex], do: :all

  def children(mode) when mode in [:web, :worker, :all] do
    children(mode, Hexpm.Repo.write_mode?())
  end

  @doc false
  def children(mode, write_mode?)
      when mode in [:web, :worker, :all] and is_boolean(write_mode?) do
    worker_mode? = mode in [:worker, :all] and write_mode?

    common_children(write_mode?) ++
      if(worker_mode?, do: worker_before_oban_children(), else: []) ++
      if(write_mode?, do: [oban_child()], else: []) ++
      if(worker_mode?, do: worker_after_oban_children(), else: []) ++
      if(mode in [:web, :all], do: web_children(), else: [])
  end

  defp web_mode?(mode), do: mode in [:web, :all]

  # A process that exits with a reason other than an exception reaches
  # sentry_before_send/1 with the reason inspected into a string, so exits from
  # connection errors are filtered from the crash report, which has the term.
  def sentry_log_filter(
        %{
          meta: %{domain: [:otp | _], crash_reason: {{%DBConnection.ConnectionError{}, _}, _}}
        },
        _extra
      ) do
    count_sentry_filtered(:db_connection_exit)
    :stop
  end

  def sentry_log_filter(_log_event, _extra), do: :ignore

  def sentry_before_send(%Sentry.Event{original_exception: exception} = event) do
    cond do
      Plug.Exception.status(exception) < 500 ->
        nil

      class = metric_only_class(event) ->
        count_sentry_filtered(class)
        nil

      Sentry.DefaultEventFilter.exclude_exception?(exception, event.source) ->
        nil

      true ->
        drop_frame_vars(event)
    end
  end

  # The SDK reports the arguments of the frame that raised as inspected
  # `vars`, scrubbed only of the keys password, passwd and secret. Those
  # arguments are whatever the crashing function was given: a LiveView's event
  # params and socket, whose assigns hold the user's emails and the browser
  # session token, or a controller's params under names like code and key.
  defp drop_frame_vars(event) do
    %{
      event
      | exception: Enum.map(event.exception, &%{&1 | stacktrace: drop_vars(&1.stacktrace)}),
        threads:
          event.threads && Enum.map(event.threads, &%{&1 | stacktrace: drop_vars(&1.stacktrace)})
    }
  end

  defp drop_vars(%Sentry.Interfaces.Stacktrace{frames: frames} = stacktrace) do
    %{stacktrace | frames: Enum.map(frames, &%{&1 | vars: %{}})}
  end

  defp drop_vars(nil), do: nil

  # Oban retries a failed job until max_attempts and its exception telemetry
  # counts every attempt, so only the attempt that exhausts the retries is
  # reported as an issue.
  def report_oban_error?(_worker, %Oban.Job{attempt: attempt, max_attempts: max_attempts}) do
    attempt >= max_attempts
  end

  defp count_sentry_filtered(class) do
    :telemetry.execute([:hexpm, :sentry, :filtered], %{}, %{class: class})
  end

  # Saturation and transport failures carry no per-event signal, so they are
  # counted in the hexpm.sentry.filtered.total metric instead of reported as
  # issues. Query-level failures arrive as Postgrex.Error and stay reported,
  # except the two saturation symptoms.
  defp metric_only_class(%Sentry.Event{
         original_exception: %DBConnection.ConnectionError{} = error
       }) do
    case error do
      %{reason: :queue_timeout} -> :pool_timeout
      %{message: "tcp connect" <> _} -> :db_connect
      _other -> :db_disconnect
    end
  end

  defp metric_only_class(%Sentry.Event{
         original_exception: %Postgrex.Error{postgres: %{code: code}}
       })
       when code in [:too_many_connections, :query_canceled] do
    code
  end

  defp metric_only_class(%Sentry.Event{original_exception: %Bandit.TransportError{}}) do
    :client_transport
  end

  defp metric_only_class(%Sentry.Event{original_exception: %Plug.Conn.NotSentError{}}) do
    :response_not_sent
  end

  defp metric_only_class(%Sentry.Event{}), do: nil

  # Make sure we exit after hex client tests are finished running
  if Mix.env() == :hex do
    def shutdown_on_eof() do
      spawn_link(fn ->
        IO.gets(:stdio, ~c"") == :eof && System.halt(0)
      end)
    end
  else
    def shutdown_on_eof(), do: nil
  end

  defp read_only_mode() do
    mode = System.get_env("HEXPM_READ_ONLY_MODE") == "1"
    Application.put_env(:hexpm, :read_only_mode, mode)
  end

  defp setup_tmp_dir() do
    if dir = Application.get_env(:hexpm, :tmp_dir) do
      File.mkdir_p!(dir)
      Application.put_env(:hexpm, :tmp_dir, Path.expand(dir))
    end
  end

  defp setup() do
    fun = fn ->
      if System.get_env("HEXPM_SETUP") == "1" do
        Hexpm.setup()
      end
    end

    %{
      id: :task_setup,
      start: {Task, :start_link, [fun]},
      restart: :temporary
    }
  end

  defp load_caches() do
    fun = fn ->
      Hexpm.OAuth.Clients.load_cache()
    end

    %{
      id: :load_caches,
      start: {Task, :start_link, [fun]},
      restart: :temporary
    }
  end

  defp cluster_topologies() do
    if System.get_env("HEXPM_CLUSTER") == "1" do
      Application.get_env(:hexpm, :topologies) || []
    else
      []
    end
  end

  defp common_children(write_mode?) do
    [
      Hexpm.PromEx,
      %{id: :initialize_counters, start: {Hexpm.PromEx, :initialize_counters, []}},
      {DBConnection.TelemetryListener, name: Hexpm.RepoBase.TelemetryListener},
      Hexpm.RepoBase,
      {Finch, name: Hexpm.Finch, pools: finch_pools()},
      {Finch, name: Hexpm.RDAPFinch, pools: rdap_finch_pools()},
      Hexpm.TmpDir,
      {Task.Supervisor, name: Hexpm.Tasks},
      goth_spec(),
      if(write_mode?, do: setup()),
      HexpmWeb.Telemetry,
      metrics_server_spec(),
      HexpmWeb.SyntaxHighlight
    ]
    |> Enum.reject(&is_nil/1)
  end

  # Serves Prometheus metrics, and the worker pods' readiness check, on a port
  # separate from the main endpoint so that worker pods, which run no Phoenix
  # endpoint, can be scraped and probed too
  defp metrics_server_spec() do
    if port = Application.get_env(:hexpm, :metrics_port) do
      {Bandit, plug: Hexpm.MetricsPlug, port: port}
    end
  end

  defp oban_child, do: {Oban, Application.fetch_env!(:hexpm, Oban)}

  # With a proxy (Hexpm.HTTP.proxy/0) every pool connects through it, except
  # billing's, which is in the cluster.
  @doc false
  def finch_pools() do
    cdn_url = Application.fetch_env!(:hexpm, :cdn_url)
    gcs_url = Application.get_env(:hexpm, :gcs_url, "https://storage.googleapis.com")

    pools = %{
      :default => [conn_max_idle_time: 5_000],
      cdn_url => [conn_max_idle_time: 5_000],
      gcs_url => [size: 50, count: 8, conn_max_idle_time: 5_000]
    }

    case Hexpm.HTTP.proxy() do
      nil ->
        pools

      proxy ->
        pools
        |> Map.new(fn {key, opts} -> {key, Keyword.put(opts, :conn_opts, proxy: proxy)} end)
        |> Map.put(Application.fetch_env!(:hexpm, :billing_url), conn_max_idle_time: 5_000)
    end
  end

  # Some RDAP servers answer a TLS 1.3 ClientHello with a HelloRetryRequest
  # but no dummy change_cipher_spec, which ssl rejects in middlebox
  # compatibility mode. The option is passed to the transport, so it only
  # suits pools that only make https requests.
  @doc false
  def rdap_finch_pools() do
    conn_opts =
      case Hexpm.HTTP.proxy() do
        nil -> []
        proxy -> [proxy: proxy]
      end

    %{
      default: [
        conn_max_idle_time: 5_000,
        conn_opts: [transport_opts: [middlebox_comp_mode: false]] ++ conn_opts
      ]
    }
  end

  defp web_children do
    [
      {Cluster.Supervisor, [cluster_topologies(), [name: Hexpm.ClusterSupervisor]]},
      {Phoenix.PubSub, name: Hexpm.PubSub, adapter: Phoenix.PubSub.PG2},
      HexpmWeb.RateLimitPubSub,
      Hexpm.WriteModePubSub,
      {PlugAttack.Storage.Ets, name: HexpmWeb.Plugs.Attack.Storage, clean_period: 60_000},
      load_caches(),
      HexpmWeb.Endpoint
    ]
  end

  defp worker_before_oban_children,
    do: [{Hexpm.Hexdocs.Debouncer, name: Hexpm.Hexdocs.Debouncer}]

  defp worker_after_oban_children, do: [Hexpm.Hexdocs.Queue, Hexpm.Preview.Queue]

  if Mix.env() == :prod do
    defp goth_spec() do
      {Goth, name: Hexpm.Goth, source: {:metadata, []}}
    end
  else
    defp goth_spec, do: nil
  end
end
