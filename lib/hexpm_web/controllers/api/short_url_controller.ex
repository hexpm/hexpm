defmodule HexpmWeb.API.ShortURLController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.ShortURLs
  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias HexpmWeb.Plugs.Attack

  tags(["Miscellaneous"])

  operation(:create,
    summary: "Create a short URL",
    description: """
    Shortens a link to a package diff on `hex.pm/diffs` or `diff.hex.pm`. The link is stored in a
    canonical form, with comparisons of packages that don't exist in the public repository left
    out, and every link with the same canonical form gets the same short URL. Creating new short
    URLs is rate limited per IP address.
    """,
    operation_id: "createShortURL",
    request_body: {"Link", "application/json", Schemas.ShortURLRequest, required: true},
    responses: [
      created: {"Short URL", "application/json", Schemas.ShortURL},
      unprocessable_entity: ApiSpec.error("Missing or invalid diff link"),
      too_many_requests: ApiSpec.error("Too many short URLs created from the IP address")
    ]
  )

  def create(conn, params) do
    case ShortURLs.add(params, before_insert: fn -> throttle(conn) end) do
      {:ok, short_url} ->
        conn
        |> put_status(201)
        |> render(:show, url: url(~p"/l/#{short_url}"))

      {:error, {:throttle, _data} = throttle} ->
        Attack.block_action(conn, throttle, [])

      {:error, changeset} ->
        validation_failed(conn, changeset)
    end
  end

  defp throttle(conn) do
    case Attack.short_url_ip_throttle(conn.remote_ip) do
      {:allow, _data} -> :ok
      {:block, throttle} -> throttle
    end
  end
end
