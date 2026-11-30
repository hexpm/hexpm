defmodule HexpmWeb.API.SSOAuthorizationController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.Accounts.{SSO, User}
  alias Hexpm.OAuth.Token
  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :authorize, authentication: :required

  tags(["OAuth"])

  operation(:create,
    summary: "Authorize a session for organizations",
    description: """
    Requests access for the caller's OAuth session to organizations that require single sign-on
    or two-factor authentication the session doesn't currently satisfy, the organizations a
    token response lists in `organization_reauth_required`. Open `verification_uri` in a
    browser signed in to the same account and complete the organizations' requirements there,
    then refresh the token to get the organization scopes.

    The request must authenticate with an access token from a user's OAuth session, such as
    one from the device authorization grant. API keys and tokens from the client credentials
    grant have no session to authorize. Names that don't exist, that the user isn't a member
    of, or that don't require authentication are skipped, and the request fails if no name
    is left.
    """,
    operation_id: "createSSOAuthorization",
    security: ApiSpec.authenticated(),
    request_body:
      {"Organizations", %{"application/json" => [], "application/x-www-form-urlencoded" => []},
       Schemas.SSOAuthorizationRequest, required: true},
    responses: [
      created: {"Authorization request", "application/json", Schemas.SSOAuthorization},
      bad_request: ApiSpec.error("The account is deactivated"),
      unauthorized: ApiSpec.error("Missing or invalid credentials"),
      forbidden:
        ApiSpec.error(
          "Email address not verified, a workload identity token, or a blocked address"
        ),
      unprocessable_entity:
        ApiSpec.error("""
        The credential has no OAuth session that can hold organization access, `organizations`
        isn't a list of 1 to 20 names, or none of the organizations requires authentication
        """),
      too_many_requests: ApiSpec.error("Too many failed authentication attempts")
    ]
  )

  def create(conn, params) do
    with {:ok, user_session_id} <- session(conn),
         {:ok, authorization} <-
           SSO.request_authorization(
             conn.assigns.current_user,
             user_session_id,
             params["organizations"]
           ) do
      conn
      |> put_status(201)
      |> render(:show, authorization: authorization)
    else
      {:error, reason} -> render_error(conn, 422, message: message(reason))
    end
  end

  # The session in hand is the one being authorized, so it has to be one that
  # can hold organization access. A static key has nowhere to put it, and a
  # token exchanged from one holds the key's standing: enforcement reads it as a
  # key, so an organization access session written against it would never be
  # looked at and the caller would be refused again after the round trip.
  defp session(conn) do
    case {conn.assigns.current_user, conn.assigns.auth_credential} do
      {%User{}, %Token{grant_type: "client_credentials"}} ->
        {:error, :invalid_session}

      {%User{}, %Token{user_session_id: user_session_id}} when is_integer(user_session_id) ->
        {:ok, user_session_id}

      _other ->
        {:error, :invalid_session}
    end
  end

  defp message(:invalid_session) do
    "Organization reauthorization requires an OAuth session, sign in from your Hex client to get one"
  end

  defp message(:invalid_organizations) do
    "organizations must be a list of organization names"
  end

  # One answer for a name that does not exist, one the caller is not a member
  # of, and one that does not require SSO, so asking tells them nothing they
  # did not already know.
  defp message(:not_governed) do
    "Organization authentication is not required for the requested organizations"
  end
end
