defmodule Hexpm.ApplicationTest do
  use ExUnit.Case, async: true

  alias Hexpm.Application

  describe "sentry_log_filter/2" do
    setup do
      {:ok, %{filters: filters}} = :logger.get_handler_config(:sentry_handler)
      {filter, extra} = Keyword.fetch!(filters, :crash_reason)

      %{
        filter: fn domain, reason ->
          filter.(%{meta: %{domain: domain, crash_reason: reason}}, extra)
        end
      }
    end

    test "counts and drops exits from connection errors", %{filter: filter} do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :sentry, :filtered]])
      error = DBConnection.ConnectionError.exception("tcp recv: closed")

      assert filter.([:otp, :elixir], {{error, []}, []}) == :stop
      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :db_connection_exit}}
    end

    test "keeps other crashes", %{filter: filter} do
      assert filter.([:otp, :elixir], {{:badmatch, :error}, []}) == :ignore
      assert filter.([:otp, :elixir], {%RuntimeError{message: "oops"}, []}) == :ignore
    end

    test "leaves connection errors in a request to the plug capture", %{filter: filter} do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :sentry, :filtered]])
      error = DBConnection.ConnectionError.exception("tcp recv: closed")

      assert filter.([:elixir, :bandit], {{error, []}, []}) == :ignore
      refute_received {[:hexpm, :sentry, :filtered], ^ref, _, _}
    end
  end

  describe "sentry_before_send/1" do
    test "drops the arguments of the frame that raised" do
      stacktrace = [
        {HexpmWeb.PackageReportLive, :handle_event,
         ["validate", %{"code" => "raw-code"}, %{session_token: "raw-token"}],
         [file: ~c"lib/hexpm_web/live/package_report_live.ex", line: 1]}
      ]

      exception_event =
        Sentry.Event.create_event(exception: %FunctionClauseError{}, stacktrace: stacktrace)

      message_event = Sentry.Event.create_event(message: "crash", stacktrace: stacktrace)

      assert [%{stacktrace: %{frames: [%{vars: vars}]}}] = exception_event.exception
      assert vars["arg1"] =~ "raw-code"

      for event <- [exception_event, message_event] do
        sent = Hexpm.Application.sentry_before_send(event)
        refute inspect(sent, limit: :infinity, printable_limit: :infinity) =~ "raw-"
        assert sent.message == event.message
      end
    end

    test "keeps events without a crash reason" do
      event = Sentry.Event.create_event(exception: %RuntimeError{message: "oops"})

      assert Hexpm.Application.sentry_before_send(event) == event
    end

    test "drops exceptions with a status below 500" do
      event =
        Sentry.Event.create_event(
          exception: %Phoenix.Router.NoRouteError{message: "no route", plug_status: 404}
        )

      assert Hexpm.Application.sentry_before_send(event) == nil
    end

    test "keeps unexpected read-only write exceptions" do
      event = Sentry.Event.create_event(exception: %Hexpm.WriteInReadOnlyMode{})

      assert Hexpm.Application.sentry_before_send(event) == event
    end

    test "counts and drops pool checkout timeouts" do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :sentry, :filtered]])

      exception =
        DBConnection.ConnectionError.exception(
          "connection not available and request was dropped from queue after 101ms",
          :queue_timeout
        )

      event = Sentry.Event.create_event(exception: exception)

      assert Hexpm.Application.sentry_before_send(event) == nil
      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :pool_timeout}}
    end

    test "counts and drops connection failures by shape" do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :sentry, :filtered]])

      connect = DBConnection.ConnectionError.exception("tcp connect (127.0.0.1:5432): refused")
      disconnect = DBConnection.ConnectionError.exception("tcp recv (idle): closed")

      assert Hexpm.Application.sentry_before_send(Sentry.Event.create_event(exception: connect)) ==
               nil

      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :db_connect}}

      assert Hexpm.Application.sentry_before_send(
               Sentry.Event.create_event(exception: disconnect)
             ) == nil

      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :db_disconnect}}
    end

    test "counts and drops saturation-level postgres errors, keeps the rest" do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :sentry, :filtered]])

      canceled = %Postgrex.Error{postgres: %{code: :query_canceled}}
      saturated = %Postgrex.Error{postgres: %{code: :too_many_connections}}
      query_bug = %Postgrex.Error{postgres: %{code: :object_not_in_prerequisite_state}}

      assert Hexpm.Application.sentry_before_send(Sentry.Event.create_event(exception: canceled)) ==
               nil

      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :query_canceled}}

      assert Hexpm.Application.sentry_before_send(Sentry.Event.create_event(exception: saturated)) ==
               nil

      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :too_many_connections}}

      event = Sentry.Event.create_event(exception: query_bug)
      assert Hexpm.Application.sentry_before_send(event) == event
    end

    test "counts and drops client transport errors" do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :sentry, :filtered]])

      transport = %Bandit.TransportError{message: "Unrecoverable error: closed", error: :closed}
      not_sent = %Plug.Conn.NotSentError{}

      assert Hexpm.Application.sentry_before_send(Sentry.Event.create_event(exception: transport)) ==
               nil

      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :client_transport}}

      assert Hexpm.Application.sentry_before_send(Sentry.Event.create_event(exception: not_sent)) ==
               nil

      assert_received {[:hexpm, :sentry, :filtered], ^ref, %{}, %{class: :response_not_sent}}
    end
  end

  describe "report_oban_error?/2" do
    test "reports only the attempt that exhausts the retries" do
      refute Application.report_oban_error?(Hexpm.Billing.Report, %Oban.Job{
               attempt: 1,
               max_attempts: 5
             })

      refute Application.report_oban_error?(Hexpm.Billing.Report, %Oban.Job{
               attempt: 4,
               max_attempts: 5
             })

      assert Application.report_oban_error?(Hexpm.Billing.Report, %Oban.Job{
               attempt: 5,
               max_attempts: 5
             })
    end

    test "reports the first failure of a job without retries" do
      assert Application.report_oban_error?(nil, %Oban.Job{attempt: 1, max_attempts: 1})
    end
  end

  describe "mode supervision" do
    test "web and worker select distinct role children and all is their union" do
      web_ids = child_ids(Application.children(:web))
      worker_ids = child_ids(Application.children(:worker))
      all_ids = child_ids(Application.children(:all))

      assert HexpmWeb.Endpoint in web_ids
      assert Oban in web_ids
      assert Oban in worker_ids
      assert Hexpm.Hexdocs.Queue in worker_ids
      assert Hexpm.Hexdocs.Debouncer in worker_ids
      assert Hexpm.Preview.Queue in worker_ids
      refute HexpmWeb.Endpoint in worker_ids
      refute Hexpm.Hexdocs.Queue in web_ids
      refute Hexpm.Preview.Queue in web_ids
      assert MapSet.union(web_ids, worker_ids) == all_ids

      worker_children = child_ids_in_order(Application.children(:worker))

      assert child_index(worker_children, Hexpm.Hexdocs.Debouncer) <
               child_index(worker_children, Oban)

      assert child_index(worker_children, Oban) <
               child_index(worker_children, Hexpm.Hexdocs.Queue)
    end

    test "production defaults to web and validates explicit modes" do
      assert Application.mode(:prod, nil) == :web
      assert Application.mode(:prod, "web") == :web
      assert Application.mode(:prod, "worker") == :worker

      assert_raise ArgumentError, ~r/invalid HEXPM_MODE/, fn ->
        Application.mode(:prod, "invalid")
      end
    end

    test "development and test always run all children" do
      assert Application.mode(:dev, "worker") == :all
      assert Application.mode(:test, "web") == :all
    end

    test "read-only mode keeps web reads available and quiesces write workers" do
      children = Application.children(:all, false)
      ids = child_ids(children)

      assert HexpmWeb.Endpoint in ids
      refute :task_setup in ids
      refute Oban in ids
      refute Hexpm.Hexdocs.Queue in ids
      refute Hexpm.Hexdocs.Debouncer in ids
      refute Hexpm.Preview.Queue in ids
    end

    test "starts the counters at zero once PromEx is attached and before the repo connects" do
      for mode <- [:web, :worker] do
        children = child_ids_in_order(Application.children(mode))
        index = child_index(children, :initialize_counters)

        assert index == child_index(children, Hexpm.PromEx) + 1
        assert index < child_index(children, DBConnection.TelemetryListener)
      end
    end
  end

  defp child_ids(children) do
    MapSet.new(children, fn child -> Supervisor.child_spec(child, []).id end)
  end

  defp child_ids_in_order(children) do
    Enum.map(children, fn child -> Supervisor.child_spec(child, []).id end)
  end

  defp child_index(children, child), do: Enum.find_index(children, &(&1 == child))
end
