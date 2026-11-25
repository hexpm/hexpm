defmodule HexpmWeb.API.OIDCController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.WorkloadIdentities
  alias HexpmWeb.ApiSpec.Schemas

  plug :feature_enabled

  tags(["OAuth"])

  operation(:audience,
    summary: "Fetch the workload identity audience",
    description: """
    The audience (`aud` claim) the server expects in OIDC tokens for the JWT bearer grant of
    `POST /api/oauth/token`. Returns `404 Not Found` when workload identity isn't enabled.

    Clients must not request an OIDC token for the audience this endpoint returns. A CI provider
    issues a token for any audience the job asks for, and a server that isn't hex.pm could
    return the audience of another service, such as another package registry or a cloud
    provider, and receive a token that service accepts.

    Clients must use a configured audience, `hexpm` by default, and use this endpoint only to
    check that the server expects the same audience. If the audiences differ, the client must
    stop and not request an OIDC token.
    """,
    operation_id: "getOIDCAudience",
    responses: [
      ok: {"Audience", "application/json", Schemas.OIDCAudience},
      not_found:
        {"`not_found`: workload identity isn't enabled", "application/json", Schemas.OAuthError}
    ]
  )

  @doc """
  Returns the OIDC audience Hex expects for workload identity tokens.
  """
  def audience(conn, _params) do
    render(conn, :audience, audience: WorkloadIdentities.audience())
  end

  defp feature_enabled(conn, _opts) do
    if WorkloadIdentities.available?() do
      conn
    else
      conn
      |> put_status(404)
      |> render(:error, error_type: :not_found, description: "Not found")
      |> halt()
    end
  end
end
