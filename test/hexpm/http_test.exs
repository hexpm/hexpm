defmodule Hexpm.HTTPTest do
  use ExUnit.Case, async: true

  import Hexpm.TestHelpers, only: [capture_final_requests: 1]

  alias Hexpm.HTTP
  alias Plug.Conn

  @receive_timeout 10_000
  @server_step_timeout 10_000
  @server_await_timeout 30_000

  # ThousandIsland's default num_acceptors, which Lasso's Bandit server uses
  @lasso_acceptors 100

  setup do
    {:ok, lasso: open_lasso()}
  end

  test "get/2", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/get", fn conn ->
      Conn.resp(conn, 200, "respbody")
    end)

    assert {:ok, 200, _headers, "respbody"} = HTTP.get(lasso_url(lasso, "/get"), [])
  end

  test "head/2 tolerates a json content-type with no body", %{lasso: lasso} do
    Lasso.expect_once(lasso, "HEAD", "/head", fn conn ->
      conn
      |> Conn.put_resp_content_type("application/json")
      |> Conn.resp(200, "")
    end)

    assert {:ok, 200, _headers, ""} = HTTP.head(lasso_url(lasso, "/head"), [])
  end

  test "get/3 can stop reading an oversized response", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/oversized", fn conn ->
      Conn.resp(conn, 200, String.duplicate("x", 100))
    end)

    assert {:error, :response_too_large} =
             HTTP.get(lasso_url(lasso, "/oversized"), [], max_body_bytes: 10)
  end

  test "get/3 sends the request through the named Finch", %{lasso: lasso} do
    Lasso.expect(lasso, "GET", "/finch", fn conn -> Conn.resp(conn, 200, "finch") end)
    url = lasso_url(lasso, "/finch")

    start_supervised!(
      {Finch, name: __MODULE__.Finch, pools: %{default: [start_pool_metrics?: true]}}
    )

    assert {:ok, 200, _headers, "finch"} = HTTP.get(url, [], finch: __MODULE__.Finch)
    assert {:ok, [_pool]} = Finch.get_pool_status(__MODULE__.Finch, url)

    assert {:ok, 200, _headers, "finch"} =
             HTTP.get(url, [], finch: __MODULE__.Finch, max_body_bytes: 10)
  end

  test "get/3 can connect to a pinned address while preserving the hostname", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/pinned", fn conn ->
      assert Conn.get_req_header(conn, "host") == ["localhost:#{lasso.port}"]
      Conn.resp(conn, 200, "pinned-response")
    end)

    assert {:ok, 200, _headers, "pinned-response"} =
             HTTP.get(lasso_url(lasso, "/pinned"), [],
               connect_address: {127, 0, 0, 1},
               connect_hostname: "localhost",
               receive_timeout: 5_000,
               request_timeout: 5_000
             )
  end

  test "get/3 bounds a response from a pinned address", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/pinned-oversized", fn conn ->
      Conn.resp(conn, 200, String.duplicate("x", 100))
    end)

    assert {:error, :response_too_large} =
             HTTP.get(lasso_url(lasso, "/pinned-oversized"), [],
               connect_address: {127, 0, 0, 1},
               connect_hostname: "localhost",
               max_body_bytes: 10,
               receive_timeout: 5_000,
               request_timeout: 5_000
             )
  end

  test "get/3 times out a pinned request", %{lasso: lasso} do
    test_process = self()

    Lasso.expect_once(lasso, "GET", "/pinned-timeout", fn conn ->
      send(test_process, {:pinned_request_received, self()})

      receive do
        :finish_request ->
          conn = Conn.resp(conn, 200, "late-response")
          send(test_process, :pinned_request_finished)
          conn
      end
    end)

    request =
      Task.async(fn ->
        HTTP.get(lasso_url(lasso, "/pinned-timeout"), [],
          connect_address: {127, 0, 0, 1},
          connect_hostname: "localhost",
          receive_timeout: 250,
          request_timeout: 250
        )
      end)

    assert_receive {:pinned_request_received, request_process}, @receive_timeout
    assert {:error, :timeout} = Task.await(request, @receive_timeout)
    send(request_process, :finish_request)
    assert_receive :pinned_request_finished, @receive_timeout
  end

  test "get/3 validates the original hostname over a pinned HTTPS connection" do
    {url, cacerts, server} = open_tls_server()

    assert {:ok, 200, _headers, "tls-response"} =
             HTTP.get(url, [],
               connect_address: {127, 0, 0, 1},
               connect_hostname: URI.parse(url).host,
               connect_cacerts: cacerts,
               receive_timeout: 5_000,
               request_timeout: 5_000
             )

    assert :ok = Task.await(server, @server_await_timeout)
  end

  test "get/3 rejects a certificate for a different hostname over a pinned connection" do
    {url, cacerts, server} = open_tls_server()

    assert {:error, %Mint.TransportError{reason: {:tls_alert, _reason}}} =
             HTTP.get(url, [],
               connect_address: {127, 0, 0, 1},
               connect_hostname: "wrong.example.com",
               connect_cacerts: cacerts,
               receive_timeout: 5_000,
               request_timeout: 5_000
             )

    assert {:error, _reason} = Task.await(server, @server_await_timeout)
  end

  test "get/3 leaves the caller's own messages in its mailbox", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/mailbox", fn conn ->
      Conn.resp(conn, 200, "ok")
    end)

    send(self(), :not_for_the_http_client)

    assert {:ok, 200, _headers, "ok"} =
             HTTP.get(lasso_url(lasso, "/mailbox"), [],
               connect_address: {127, 0, 0, 1},
               connect_hostname: "localhost",
               receive_timeout: 5_000,
               request_timeout: 5_000
             )

    assert_received :not_for_the_http_client
  end

  test "get/3 normalizes and closes a pinned Mint request error", %{lasso: lasso} do
    assert {:error, _reason} =
             HTTP.get(lasso_url(lasso, "/invalid-request"), [{"bad\nheader", "value"}],
               connect_address: {127, 0, 0, 1},
               connect_hostname: "localhost",
               receive_timeout: 5_000,
               request_timeout: 5_000
             )
  end

  test "stream/3 yields the body chunks in order", %{lasso: lasso} do
    body = Base.encode64(:crypto.strong_rand_bytes(600_000))

    Lasso.expect_once(lasso, "GET", "/stream", fn conn ->
      Conn.resp(conn, 200, body)
    end)

    assert {:ok, 200, headers, chunks} =
             HTTP.stream(lasso_url(lasso, "/stream"), [], receive_timeout: @receive_timeout)

    assert {"content-length", _} = List.keyfind(headers, "content-length", 0)

    chunks = Enum.to_list(chunks)
    assert length(chunks) > 1
    assert IO.iodata_to_binary(chunks) == body
  end

  test "stream/3 reads the next chunk only after the previous one was consumed", %{
    lasso: lasso
  } do
    test_process = self()

    Lasso.expect_once(lasso, "GET", "/lazy", fn conn ->
      conn = Conn.send_chunked(conn, 200)
      {:ok, conn} = Conn.chunk(conn, "first")
      send(test_process, {:first_sent, self()})

      receive do
        :send_second -> :ok
      after
        @server_step_timeout -> raise "the first chunk was never consumed"
      end

      {:ok, conn} = Conn.chunk(conn, "second")
      conn
    end)

    assert {:ok, 200, _headers, chunks} =
             HTTP.stream(lasso_url(lasso, "/lazy"), [], receive_timeout: @receive_timeout)

    assert_receive {:first_sent, server}, @server_await_timeout

    chunks =
      Enum.reduce(chunks, [], fn chunk, acc ->
        if acc == [], do: send(server, :send_second)
        [chunk | acc]
      end)

    assert Enum.reverse(chunks) == ["first", "second"]
  end

  test "stream/3 stops the request when the stream is halted early", %{lasso: lasso} do
    test_process = self()

    Lasso.expect_once(lasso, "GET", "/halt", fn conn ->
      conn = Conn.send_chunked(conn, 200)
      {:ok, conn} = Conn.chunk(conn, "first")
      send(test_process, {:first_sent, self()})

      receive do
        :finish -> :ok
      after
        @server_step_timeout -> :ok
      end

      conn
    end)

    assert {:ok, 200, _headers, chunks} =
             HTTP.stream(lasso_url(lasso, "/halt"), [], receive_timeout: @receive_timeout)

    assert_receive {:first_sent, server}, @server_await_timeout
    [task] = stream_tasks()

    assert Enum.take(chunks, 1) == ["first"]

    refute Process.alive?(task)
    refute_received {_ref, :data, _chunk}
    send(server, :finish)
  end

  test "stream/3 ends the request when a chunk is not consumed in time", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/unconsumed", fn conn ->
      Conn.resp(conn, 200, "body")
    end)

    assert {:ok, 200, _headers, chunks} =
             HTTP.stream(lasso_url(lasso, "/unconsumed"), [],
               ack_timeout: 100,
               receive_timeout: @receive_timeout
             )

    [task] = stream_tasks()
    ref = Process.monitor(task)
    assert_receive {:DOWN, ^ref, _, _, _}, @server_await_timeout

    assert_raise RuntimeError, ~r/not consumed within 100ms/, fn -> Enum.to_list(chunks) end
    assert stream_tasks() == []
  end

  test "stream/3 raises when the connection drops mid-body" do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listener)
    on_exit(fn -> :gen_tcp.close(listener) end)

    spawn_link(fn ->
      {:ok, socket} = :gen_tcp.accept(listener, @server_step_timeout)
      {:ok, _request} = :gen_tcp.recv(socket, 0, @server_step_timeout)
      :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\ncontent-length: 100\r\n\r\nfirst")
      :gen_tcp.close(socket)
    end)

    assert {:ok, 200, _headers, chunks} =
             HTTP.stream("http://127.0.0.1:#{port}/drop", [], receive_timeout: @receive_timeout)

    assert_raise Finch.TransportError, fn -> Enum.to_list(chunks) end
    assert stream_tasks() == []
  end

  test "head/2", %{lasso: lasso} do
    Lasso.expect_once(lasso, "HEAD", "/head", fn conn ->
      conn
      |> Conn.put_resp_header("content-length", "8")
      |> Conn.resp(200, "")
    end)

    assert {:ok, 200, headers, ""} = HTTP.head(lasso_url(lasso, "/head"), [])
    assert {"content-length", "8"} in headers
  end

  test "head/3 can return an empty raw json response", %{lasso: lasso} do
    Lasso.expect_once(lasso, "HEAD", "/raw-json", fn conn ->
      conn
      |> Conn.put_resp_header("content-type", "application/json")
      |> Conn.resp(200, "")
    end)

    assert {:ok, 200, _headers, ""} =
             HTTP.head(lasso_url(lasso, "/raw-json"), [], decode_body: false)
  end

  test "post/3", %{lasso: lasso} do
    Lasso.expect_once(lasso, "POST", "/post", fn conn ->
      {:ok, reqbody, conn} = Conn.read_body(conn)
      assert reqbody == "reqbody"
      Conn.resp(conn, 200, "respbody")
    end)

    assert {:ok, 200, _headers, "respbody"} =
             HTTP.post(lasso_url(lasso, "/post"), [], "reqbody")
  end

  test "post/3 accepts iodata", %{lasso: lasso} do
    Lasso.expect_once(lasso, "POST", "/iodata", fn conn ->
      {:ok, reqbody, conn} = Conn.read_body(conn)
      assert reqbody == "iodata"
      Conn.resp(conn, 200, "ok")
    end)

    assert {:ok, 200, _headers, "ok"} =
             HTTP.post(lasso_url(lasso, "/iodata"), [], ["io", ["data"]])
  end

  test "put/3", %{lasso: lasso} do
    Lasso.expect_once(lasso, "PUT", "/put", fn conn ->
      {:ok, reqbody, conn} = Conn.read_body(conn)
      assert reqbody == "reqbody"
      Conn.resp(conn, 200, "respbody")
    end)

    assert {:ok, 200, _headers, "respbody"} = HTTP.put(lasso_url(lasso, "/put"), [], "reqbody")
  end

  @tag :tmp_dir
  test "put_file/3 streams a file", %{lasso: lasso, tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "upload.txt")
    File.write!(path, String.duplicate("streamed", 20_000))

    Lasso.expect_once(lasso, "PUT", "/put-file", fn conn ->
      {:ok, body, conn} = Conn.read_body(conn)
      assert body == File.read!(path)
      Conn.resp(conn, 200, "ok")
    end)

    assert {:ok, 200, _headers, "ok"} = HTTP.put_file(lasso_url(lasso, "/put-file"), [], path)
  end

  test "retry keeps transport-only defaults" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    assert {:ok, 503, [], "unavailable"} =
             HTTP.retry(
               fn ->
                 Agent.update(counter, &(&1 + 1))
                 {:ok, 503, [], "unavailable"}
               end,
               "default",
               base_delay: 0
             )

    assert Agent.get(counter, & &1) == 1
  end

  test "retry supports configurable attempts and statuses" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    assert {:ok, 200, [], "ok"} =
             HTTP.retry(
               fn ->
                 attempt = Agent.get_and_update(counter, &{&1, &1 + 1})
                 if attempt < 4, do: {:ok, 429, [], "limited"}, else: {:ok, 200, [], "ok"}
               end,
               "configured",
               attempts: 5,
               base_delay: 0,
               statuses: [429, 500..599]
             )

    assert Agent.get(counter, & &1) == 5
  end

  test "retry returns the last response once the attempts are used up" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    assert {:ok, 503, [], "unavailable"} =
             HTTP.retry(
               fn ->
                 Agent.update(counter, &(&1 + 1))
                 {:ok, 503, [], "unavailable"}
               end,
               "exhausted",
               attempts: 3,
               base_delay: 0,
               statuses: [500..599]
             )

    assert Agent.get(counter, & &1) == 3
  end

  describe "track_request/3" do
    defp responses(responses) do
      {:ok, agent} = Agent.start_link(fn -> responses end)
      fn -> Agent.get_and_update(agent, fn [response | rest] -> {response, rest} end) end
    end

    test "records one success after retries without exposing request or response contents" do
      success = {:ok, 200, [{"set-cookie", "private"}], "private response"}

      fun =
        responses([{:error, %Mint.TransportError{reason: :closed}}, {:ok, 503, [], ""}, success])

      url = "https://user:password@storage.googleapis.com/private?token=secret"

      events =
        capture_final_requests(fn ->
          assert HTTP.track_request(:get, url, fn ->
                   HTTP.retry(fun, "test", attempts: 5, base_delay: 0, statuses: [500..599])
                 end) == success
        end)

      assert events == [%{host: "storage.googleapis.com", method: "GET", status: 200}]
    end

    for {failure, status} <- [
          {{:ok, 503, [], ""}, 503},
          {{:ok, 429, [], ""}, 429},
          {{:error, %Mint.TransportError{reason: :timeout}}, "error"}
        ] do
      test "records one final failure after exhausting #{inspect(failure)}" do
        failure = unquote(Macro.escape(failure))
        fun = responses(List.duplicate(failure, 5))

        events =
          capture_final_requests(fn ->
            assert HTTP.track_request(:put, "https://storage.googleapis.com/bucket/key", fn ->
                     HTTP.retry(fun, "test",
                       attempts: 5,
                       base_delay: 0,
                       statuses: [429, 500..599]
                     )
                   end) == failure
          end)

        assert events == [
                 %{host: "storage.googleapis.com", method: "PUT", status: unquote(status)}
               ]
      end
    end

    test "records a request that is not retried" do
      events =
        capture_final_requests(fn ->
          assert HTTP.track_request("POST", "http://localhost:4001/api/customers", fn ->
                   {:ok, 422, [], %{}}
                 end) == {:ok, 422, [], %{}}
        end)

      assert events == [%{host: "localhost", method: "POST", status: 422}]
    end
  end

  test "patch/3", %{lasso: lasso} do
    Lasso.expect_once(lasso, "PATCH", "/patch", fn conn ->
      {:ok, reqbody, conn} = Conn.read_body(conn)
      assert reqbody == "reqbody"
      Conn.resp(conn, 200, "respbody")
    end)

    assert {:ok, 200, _headers, "respbody"} =
             HTTP.patch(lasso_url(lasso, "/patch"), [], "reqbody")
  end

  test "delete/2", %{lasso: lasso} do
    Lasso.expect_once(lasso, "DELETE", "/delete", fn conn ->
      Conn.resp(conn, 200, "respbody")
    end)

    assert {:ok, 200, _headers, "respbody"} = HTTP.delete(lasso_url(lasso, "/delete"), [])
  end

  test "post/3 encode json", %{lasso: lasso} do
    Lasso.expect_once(lasso, "POST", "/post", fn conn ->
      {:ok, reqbody, conn} = Conn.read_body(conn)
      assert JSON.decode(reqbody) == {:ok, %{"key" => "value"}}
      Conn.resp(conn, 200, "respbody")
    end)

    headers = [{"content-type", "application/json"}]
    params = %{"key" => "value"}

    assert {:ok, 200, _headers, "respbody"} =
             HTTP.post(lasso_url(lasso, "/post"), headers, params)
  end

  test "post/3 encode urlencoded", %{lasso: lasso} do
    Lasso.expect_once(lasso, "POST", "/post", fn conn ->
      {:ok, reqbody, conn} = Conn.read_body(conn)
      assert URI.decode_query(reqbody) == %{"key" => "value"}
      Conn.resp(conn, 200, "respbody")
    end)

    headers = [{"content-type", "application/x-www-form-urlencoded"}]
    params = %{"key" => "value"}

    assert {:ok, 200, _headers, "respbody"} =
             HTTP.post(lasso_url(lasso, "/post"), headers, params)
  end

  test "get/2 decode json", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/get", fn conn ->
      conn
      |> Conn.put_resp_header("content-type", "application/json")
      |> Conn.resp(200, JSON.encode!(%{"key" => "value"}))
    end)

    assert {:ok, 200, _headers, %{"key" => "value"}} = HTTP.get(lasso_url(lasso, "/get"), [])
  end

  test "get/3 can return a raw json response", %{lasso: lasso} do
    Lasso.expect_once(lasso, "GET", "/raw-json", fn conn ->
      conn
      |> Conn.put_resp_header("content-type", "application/json")
      |> Conn.resp(200, ~s({"key":"value"}))
    end)

    assert {:ok, 200, _headers, ~s({"key":"value"})} =
             HTTP.get(lasso_url(lasso, "/raw-json"), [], decode_body: false)
  end

  test "passes receive_timeout, pool_timeout, and request_timeout to Finch.request/3", %{
    lasso: lasso
  } do
    Lasso.expect_once(lasso, "GET", "/get", fn conn ->
      Conn.resp(conn, 200, "ok")
    end)

    assert {:ok, 200, _headers, "ok"} =
             HTTP.get(lasso_url(lasso, "/get"), [],
               receive_timeout: 5_000,
               pool_timeout: 5_000,
               request_timeout: 5_000
             )
  end

  defp open_tls_server do
    certificate_options = [key: {:rsa, 2048, 65_537}, digest: :sha256]

    certificate =
      :public_key.pkix_test_data(%{
        root: certificate_options,
        peer: certificate_options
      })

    {:ok, listener} =
      :ssl.listen(0,
        cert: certificate[:cert],
        key: certificate[:key],
        active: false,
        reuseaddr: true
      )

    {:ok, {_address, port}} = :ssl.sockname(listener)
    hostname = :net_adm.localhost() |> to_string()

    # The task serves one request and nothing else. Closing the accepted socket
    # here would make the await wait on the peer's close_notify, and the
    # response is framed by Content-Length so the client does not need the
    # close. Sockets go with the processes that own them.
    on_exit(fn -> :ssl.close(listener) end)

    server =
      Task.async(fn ->
        with {:ok, socket} <- :ssl.transport_accept(listener, @server_step_timeout),
             {:ok, socket} <- :ssl.handshake(socket, @server_step_timeout),
             {:ok, _request} <- :ssl.recv(socket, 0, @server_step_timeout) do
          :ssl.send(
            socket,
            "HTTP/1.1 200 OK\r\nContent-Length: 12\r\nConnection: close\r\n\r\ntls-response"
          )
        end
      end)

    {"https://#{hostname}:#{port}/pinned", certificate[:cacerts], server}
  end

  defp stream_tasks() do
    for pid <- Task.Supervisor.children(Hexpm.Tasks),
        {:dictionary, dictionary} <- [Process.info(pid, :dictionary)],
        self() in List.wrap(dictionary[:"$callers"]),
        do: pid
  end

  test "get/3 returns an error when the pool has no free connection within the pool timeout",
       %{lasso: lasso} do
    test = self()

    Lasso.expect(lasso, "GET", "/held", fn conn ->
      send(test, {:held, self()})

      receive do
        :release -> Conn.resp(conn, 200, "released")
      end
    end)

    tasks = for _ <- 1..50, do: Task.async(fn -> HTTP.get(lasso_url(lasso, "/held"), []) end)

    held =
      for _ <- tasks do
        assert_receive {:held, pid}, @server_await_timeout
        pid
      end

    assert {:error, %RuntimeError{message: "Finch was unable to provide a connection" <> _}} =
             HTTP.get(lasso_url(lasso, "/held"), [], pool_timeout: 100)

    Enum.each(held, &send(&1, :release))

    for result <- Task.await_many(tasks, @server_await_timeout) do
      assert {:ok, 200, _headers, "released"} = result
    end
  end

  # Shutting down a ThousandIsland server closes the listener before the
  # acceptors stop, and an acceptor that hasn't fetched the listener socket yet
  # crashes. Wait until every acceptor has fetched it.
  defp open_lasso do
    ref =
      :telemetry_test.attach_event_handlers(self(), [
        [:thousand_island, :listener, :start],
        [:thousand_island, :acceptor, :start]
      ])

    on_exit(fn -> :telemetry.detach(ref) end)

    lasso = Lasso.open()
    port = lasso.port

    assert_receive {[:thousand_island, :listener, :start], ^ref, _,
                    %{local_port: ^port, telemetry_span_context: listener}},
                   @server_await_timeout

    for _ <- 1..@lasso_acceptors do
      assert_receive {[:thousand_island, :acceptor, :start], ^ref, _,
                      %{parent_telemetry_span_context: ^listener}},
                     @server_await_timeout
    end

    :telemetry.detach(ref)
    lasso
  end

  defp lasso_url(lasso, path) do
    "http://localhost:#{lasso.port}#{path}"
  end
end
