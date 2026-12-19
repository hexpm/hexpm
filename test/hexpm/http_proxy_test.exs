defmodule Hexpm.HTTPProxyTest do
  # The proxy is read from the application environment, which every test in
  # the suite shares.
  use ExUnit.Case, async: false

  alias Hexpm.HTTP

  @timeout 10_000

  setup do
    previous = Application.get_env(:hexpm, :https_proxy)
    on_exit(fn -> Application.put_env(:hexpm, :https_proxy, previous) end)
  end

  test "a pinned request connects to the hostname through the proxy" do
    {url, cacerts, server} = open_tls_server()
    %URI{host: host, port: port} = URI.parse(url)
    proxy = open_tunnel_proxy()
    Application.put_env(:hexpm, :https_proxy, {"127.0.0.1", proxy})

    # TEST-NET-1 is never routed, so the response can only have come through
    # the proxy's tunnel to the hostname.
    assert {:ok, 200, _headers, "tls-response"} =
             HTTP.get(url, [],
               connect_address: {192, 0, 2, 1},
               connect_hostname: host,
               connect_cacerts: cacerts,
               receive_timeout: 5_000,
               request_timeout: 5_000
             )

    assert_receive {:connect, request_line}, @timeout
    assert request_line == "CONNECT #{host}:#{port} HTTP/1.1"
    assert :ok = Task.await(server, @timeout)
  end

  test "a pinned request's timeout covers a proxy that doesn't answer the CONNECT" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listener)
    on_exit(fn -> :gen_tcp.close(listener) end)
    # Holds the accepted connection open without answering.
    Task.start(fn ->
      {:ok, _socket} = :gen_tcp.accept(listener, @timeout)
      Process.sleep(@timeout)
    end)

    Application.put_env(:hexpm, :https_proxy, {"127.0.0.1", port})

    {time, result} =
      :timer.tc(fn ->
        HTTP.get("https://idp.example.com/", [],
          connect_address: {192, 0, 2, 1},
          connect_hostname: "idp.example.com",
          receive_timeout: 500,
          request_timeout: 500
        )
      end)

    assert {:error, _reason} = result
    assert time < 5_000_000
  end

  test "every Finch pool but billing's connects through the proxy" do
    Application.put_env(:hexpm, :https_proxy, {"egress-proxy", 4750})
    proxy = {:http, "egress-proxy", 4750, []}
    billing_url = Application.fetch_env!(:hexpm, :billing_url)

    pools = Hexpm.Application.finch_pools()

    assert pools[billing_url] == [conn_max_idle_time: 5_000]

    for {key, opts} <- Map.delete(pools, billing_url) do
      assert opts[:conn_opts] == [proxy: proxy], "pool #{inspect(key)} has no proxy"
    end

    assert Hexpm.SentryClient.pool()[:conn_opts] == [proxy: proxy]

    assert Hexpm.Application.rdap_finch_pools()[:default][:conn_opts] == [
             transport_opts: [middlebox_comp_mode: false],
             proxy: proxy
           ]
  end

  test "without a proxy no pool has one" do
    Application.put_env(:hexpm, :https_proxy, nil)

    for {_key, opts} <- Hexpm.Application.finch_pools() do
      refute Keyword.has_key?(opts, :conn_opts)
    end

    refute Keyword.has_key?(Hexpm.SentryClient.pool(), :conn_opts)

    assert Hexpm.Application.rdap_finch_pools()[:default][:conn_opts] == [
             transport_opts: [middlebox_comp_mode: false]
           ]
  end

  test "Req's own requests use Hexpm.Finch's pools with a proxy" do
    previous = Req.default_options()
    on_exit(fn -> Application.put_env(:req, :default_options, previous) end)

    Application.put_env(:hexpm, :https_proxy, nil)
    assert :ok = Hexpm.Application.configure_req_proxy()
    assert Req.default_options() == previous

    Application.put_env(:hexpm, :https_proxy, {"egress-proxy", 4750})
    assert :ok = Hexpm.Application.configure_req_proxy()
    assert Req.default_options() == [finch: [name: Hexpm.Finch]]
  end

  test "httpc goes through the proxy except to the cluster" do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, [https_proxy: previous]} = :httpc.get_options([:https_proxy])
    on_exit(fn -> :httpc.set_options(https_proxy: previous) end)
    Application.put_env(:hexpm, :https_proxy, {"egress-proxy", 4750})

    assert :ok = Hexpm.Application.configure_httpc_proxy()

    assert {:ok, [https_proxy: {{~c"egress-proxy", 4750}, no_proxy}]} =
             :httpc.get_options([:https_proxy])

    assert ~c"*.cluster.local" in no_proxy
  end

  # Accepts one CONNECT, reports its request line to the test and tunnels the
  # connection to 127.0.0.1 on the requested port.
  defp open_tunnel_proxy() do
    test = self()

    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, active: false, packet: :line, reuseaddr: true])

    {:ok, port} = :inet.port(listener)
    on_exit(fn -> :gen_tcp.close(listener) end)

    Task.start(fn ->
      {:ok, client} = :gen_tcp.accept(listener, @timeout)
      {:ok, request_line} = :gen_tcp.recv(client, 0, @timeout)
      skip_headers(client)
      request_line = String.trim_trailing(request_line)
      send(test, {:connect, request_line})

      ["CONNECT", host_port, _version] = String.split(request_line, " ")
      [_host, upstream_port] = String.split(host_port, ":")

      {:ok, upstream} =
        :gen_tcp.connect(~c"127.0.0.1", String.to_integer(upstream_port), [
          :binary,
          active: false
        ])

      :ok = :gen_tcp.send(client, "HTTP/1.1 200 Connection established\r\n\r\n")
      :ok = :inet.setopts(client, packet: :raw)
      spawn_link(fn -> pipe(upstream, client) end)
      pipe(client, upstream)
    end)

    port
  end

  defp skip_headers(socket) do
    case :gen_tcp.recv(socket, 0, @timeout) do
      {:ok, "\r\n"} -> :ok
      {:ok, _header} -> skip_headers(socket)
    end
  end

  defp pipe(from, to) do
    case :gen_tcp.recv(from, 0) do
      {:ok, data} ->
        :gen_tcp.send(to, data)
        pipe(from, to)

      {:error, _reason} ->
        :gen_tcp.close(to)
    end
  end

  defp open_tls_server do
    certificate_options = [key: {:rsa, 2048, 65_537}, digest: :sha256]

    certificate =
      :public_key.pkix_test_data(%{root: certificate_options, peer: certificate_options})

    {:ok, listener} =
      :ssl.listen(0,
        cert: certificate[:cert],
        key: certificate[:key],
        active: false,
        reuseaddr: true
      )

    {:ok, {_address, port}} = :ssl.sockname(listener)
    hostname = :net_adm.localhost() |> to_string()
    on_exit(fn -> :ssl.close(listener) end)

    server =
      Task.async(fn ->
        with {:ok, socket} <- :ssl.transport_accept(listener, @timeout),
             {:ok, socket} <- :ssl.handshake(socket, @timeout),
             {:ok, _request} <- :ssl.recv(socket, 0, @timeout) do
          :ssl.send(
            socket,
            "HTTP/1.1 200 OK\r\nContent-Length: 12\r\nConnection: close\r\n\r\ntls-response"
          )
        end
      end)

    {"https://#{hostname}:#{port}/pinned", certificate[:cacerts], server}
  end
end
