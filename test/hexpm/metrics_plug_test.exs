defmodule Hexpm.MetricsPlugTest do
  use Hexpm.DataCase, async: false

  import Plug.Test

  defp request(path, opts \\ []) do
    conn(:get, path) |> Hexpm.MetricsPlug.call(Hexpm.MetricsPlug.init(opts))
  end

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Hexpm.RepoBase, {:shared, self()})
    :ok
  end

  test "is ready when Oban runs the periodic and heavy queues and the pipelines are up" do
    start_supervised!(
      {Oban,
       name: __MODULE__.Oban,
       repo: Hexpm.RepoBase,
       queues: [periodic: 1, heavy: 1],
       notifier: Oban.Notifiers.Isolated,
       plugins: false,
       peer: false}
    )

    conn = request("/ready", oban: __MODULE__.Oban)
    assert conn.status == 200
    assert conn.resp_body == "ok\n"
  end

  test "names what is not running" do
    start_supervised!(
      {Oban,
       name: __MODULE__.Oban,
       repo: Hexpm.RepoBase,
       queues: [periodic: 1],
       notifier: Oban.Notifiers.Isolated,
       plugins: false,
       peer: false}
    )

    conn = request("/ready", oban: __MODULE__.Oban)
    assert conn.status == 503
    assert conn.resp_body == "Oban heavy queue is not running\n"
  end

  test "is not ready on a node without queues" do
    conn = request("/ready")
    assert conn.status == 503
    assert conn.resp_body =~ "Oban periodic queue is not running\n"
  end

  test "leaves every other request to PromEx" do
    prom_ex =
      conn(:get, "/metrics")
      |> PromEx.Plug.call(PromEx.Plug.init(prom_ex_module: Hexpm.PromEx))

    conn = request("/metrics")
    assert {conn.status, conn.resp_body} == {prom_ex.status, prom_ex.resp_body}
    refute conn.resp_body =~ "is not running"
  end
end
