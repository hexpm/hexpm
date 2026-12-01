defmodule Hexpm.MetricsPlug do
  @moduledoc """
  The plug on the port `:metrics_port` names. `GET /ready` answers the worker
  pods' readiness probe: 200 when Oban runs the periodic and heavy queues and
  the Hexdocs and Preview Broadway pipelines are up, 503 with what is missing
  otherwise. Every other request goes to PromEx's metrics.

  A web pod has none of those running, so its `/ready` answers 503; its probe
  is the endpoint's `/status`.
  """

  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts) do
    {Keyword.get(opts, :oban, Oban), PromEx.Plug.init(prom_ex_module: Hexpm.PromEx)}
  end

  @impl true
  def call(%Plug.Conn{method: "GET", path_info: ["ready"]} = conn, {oban, _prom_ex}) do
    case missing(oban) do
      [] -> send_resp(conn, 200, "ok\n")
      missing -> send_resp(conn, 503, Enum.map_join(missing, "", &"#{&1} is not running\n"))
    end
  end

  def call(conn, {_oban, prom_ex}), do: PromEx.Plug.call(conn, prom_ex)

  defp missing(oban) do
    queues =
      for queue <- [:periodic, :heavy],
          !Oban.check_queue(oban, queue: queue),
          do: "Oban #{queue} queue"

    pipelines =
      for {name, pipeline} <- [
            {"Hexdocs Broadway reader", Hexpm.Hexdocs.Queue},
            {"Preview Broadway reader", Hexpm.Preview.Queue}
          ],
          !Process.whereis(pipeline),
          do: name

    queues ++ pipelines
  end
end
