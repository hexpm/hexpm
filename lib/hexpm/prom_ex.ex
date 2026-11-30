defmodule Hexpm.PromEx do
  use PromEx, otp_app: :hexpm

  alias PromEx.Plugins

  @impl true
  def plugins do
    [
      Plugins.Application,
      Plugins.Beam,
      {Hexpm.PromEx.Plugins.Phoenix, router: HexpmWeb.Router, endpoint: HexpmWeb.Endpoint},
      {Hexpm.PromEx.Plugins.Ecto, repos: [Hexpm.RepoBase]},
      Hexpm.PromEx.Plugins.Hexpm,
      Hexpm.PromEx.Plugins.DbConnection,
      Hexpm.PromEx.Plugins.OutboundHttp,
      Hexpm.PromEx.Plugins.Email
    ] ++ oban_plugins()
  end

  @doc """
  Reports a zero for every counter series with a bounded set of labels, so the
  first real event is an increase Prometheus can see. Started as a child right
  after `Hexpm.PromEx`, before the repo connects and the endpoint takes
  requests.
  """
  def initialize_counters() do
    Hexpm.PromEx.Plugins.Hexpm.initialize_counters()
    Hexpm.PromEx.Plugins.DbConnection.initialize_counters()
    Hexpm.PromEx.Plugins.Email.initialize_counters()
    :ignore
  end

  # Queue lengths are counted from the jobs table and zero-filled from the
  # node's own queue config, so a node that runs no queues never reports a
  # zero and its gauges keep the last count they saw. Only nodes that run the
  # queues report Oban metrics. The count is a scan of the table per node, so
  # it runs once a minute rather than the default five seconds. telemetry_poller
  # stops calling a measurement that raises, for good, so a failed count only
  # skips that minute.
  defp oban_plugins do
    case Application.fetch_env!(:hexpm, Oban)[:queues] do
      queues when queues in [false, []] ->
        []

      _queues ->
        [
          {Hexpm.PromEx.Plugins.Oban,
           poll_rate: :timer.minutes(1), opts: [detach_on_error: false]}
        ]
    end
  end

  @impl true
  def dashboard_assigns do
    [
      datasource_id: "prometheus",
      default_selected_interval: "5m"
    ]
  end

  @impl true
  def dashboards do
    [
      {:prom_ex, "application.json"},
      {:prom_ex, "beam.json"},
      {:prom_ex, "phoenix.json"},
      {:prom_ex, "ecto.json"},
      {:prom_ex, "oban.json"}
    ]
  end
end
