defmodule HexpmWeb.Endpoint do
  use Sentry.PlugCapture
  use Phoenix.Endpoint, otp_app: :hexpm

  plug HexpmWeb.Plugs.Forwarded
  plug HexpmWeb.Plugs.CDNRequest

  @session_options [
    signing_salt: "NOcCmerj",
    encryption_salt: "Zb5cCLE7",
    store: :cookie,
    serializer: HexpmWeb.Session.JSON,
    key: "_hexpm_key",
    max_age: 60 * 60 * 24 * 30,
    # Where force_ssl redirects plain HTTP, browsers only send the cookie over
    # HTTPS.
    secure: Application.compile_env(:hexpm, [__MODULE__, :force_ssl]) != nil
  ]

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phoenix.digest
  # when deploying your static files in production.
  #
  # only_matching also serves the digested /favicon-<hash>.ico that
  # ~p"/favicon.ico" resolves to when the static manifest is loaded.
  plug Plug.Static,
    at: "/",
    from: :hexpm,
    gzip: true,
    only: HexpmWeb.static_paths(),
    only_matching: ~w(favicon)

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [
      compress: true,
      log: false,
      serializer: [{HexpmWeb.SocketSerializer, "~> 2.0.0"}],
      connect_info: [:peer_data, :x_headers, session: @session_options]
    ]
  )

  if Code.ensure_loaded?(Tidewave) do
    plug Tidewave
  end

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :hexpm
  end

  plug HexpmWeb.Plugs.Status

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  # Plug.RequestId keeps a client-supplied x-request-id; ours is always generated.
  plug :drop_request_id
  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: false
  plug HexpmWeb.Plugs.RequestLog

  plug HexpmWeb.Plugs.CacheRawBody

  plug Plug.Parsers,
    parsers: [:urlencoded, :json, HexpmWeb.PlugParser],
    pass: ["*/*"],
    json_decoder: JSON

  plug HexpmWeb.Plugs.ValidateParams

  plug Sentry.PlugContext,
    body_scrubber: {HexpmWeb.SentryScrubber, :scrub_body},
    header_scrubber: {HexpmWeb.SentryScrubber, :scrub_headers},
    url_scrubber: {HexpmWeb.SentryScrubber, :scrub_url}

  plug Plug.MethodOverride
  plug Plug.Head
  plug HexpmWeb.Plugs.Vary, ["accept-encoding"]

  plug Plug.Session, @session_options

  plug HexpmWeb.Plugs.CanonicalHost

  plug :router

  defp drop_request_id(conn, _opts), do: delete_req_header(conn, "x-request-id")

  # Phoenix.Router hands a raised error to the endpoint's error rendering with
  # the conn, so the 500 goes through the before_send callbacks above. An exit
  # or a throw is rethrown without it and the 500 would be rendered from the
  # conn the endpoint was called with, unseen by Plug.Telemetry and RequestLog.
  defp router(conn, opts) do
    HexpmWeb.Router.call(conn, opts)
  catch
    kind, reason when kind in [:exit, :throw] ->
      stack = __STACKTRACE__
      error = %Plug.Conn.WrapperError{conn: conn, kind: kind, reason: reason, stack: stack}
      :erlang.raise(:error, error, stack)
  end
end
