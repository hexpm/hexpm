defmodule HexpmWeb.API.AuthController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.{Header, Schema}

  plug :required_params, ["domain"]
  plug :authorize, authentication: :required

  tags(["Miscellaneous"])

  operation(:show,
    summary: "Verify authentication",
    description: """
    Checks that the credentials are valid and allow an action, without performing it. The check
    passes when the API key or OAuth token has a permission covering the domain and resource,
    and the user or organization it belongs to has access to the resource: owns the package, or
    is a member of the organization. For a resource in an organization, the organization also
    needs active billing and its single sign-on policy has to allow the credentials.

    An API key gets the key's name and owner, an OAuth token gets an empty response.
    """,
    operation_id: "verifyAuthentication",
    security: ApiSpec.authenticated(),
    parameters: [
      domain: [
        in: :query,
        required: true,
        description: "Permission domain to check, see the `KeyPermission` schema",
        schema: %Schema{
          type: :string,
          example: "repository",
          enum:
            ~w(api package publish owners repository repositories docs keys members administration)
        }
      ],
      resource: [
        in: :query,
        type: :string,
        description:
          "Resource in the domain: `read` or `write` for `api`, an organization name for `repository` and `docs`, `repository/package` for `package`, `publish` and `owners`",
        example: "acme"
      ]
    ],
    responses: [
      ok:
        {"The API key passes the check", "application/json", Schemas.AuthKey,
         headers: %{
           "x-hex-key-id" => %Header{
             description: "ID of the API key",
             schema: %Schema{type: :string}
           }
         }},
      no_content: "The OAuth token passes the check",
      bad_request: ApiSpec.error("Missing `domain` parameter"),
      unauthorized:
        {"Missing or invalid credentials, or an API key without a permission covering the domain and resource. User API keys don't grant the `repository` and `repositories` domains.",
         "application/json", Schemas.Error,
         headers: %{
           "x-hex-message" => %Header{
             description:
               "Error for a user API key with `repository` or `repositories` permissions",
             schema: %Schema{type: :string}
           }
         }},
      forbidden:
        ApiSpec.error(
          "An OAuth token without a scope covering the domain and resource, a user or organization without access to the resource, an organization without active billing, a refusal by the organization's single sign-on policy, or a user whose email isn't verified"
        )
    ]
  )

  def show(conn, %{"domain" => domain} = params) do
    auth_credential = conn.assigns.auth_credential
    user_or_organization = conn.assigns.current_user || conn.assigns.current_organization
    resource = params["resource"]
    conn = maybe_put_user_repository_key_error(conn, auth_credential, domain)

    # Two-level permission check:
    # 1. API-level: Check if the API key/OAuth token has the required scopes/permissions
    if Hexpm.Permissions.verify_access?(auth_credential, domain, resource) do
      # 2. User-level: Check if the authenticated user/organization actually owns/has access to the resource
      case Hexpm.Permissions.verify_user_access(user_or_organization, domain, resource) do
        {:ok, nil} ->
          success(conn)

        {:ok, verified} ->
          organization = resource_organization(verified)

          with :ok <- organization_billing_active(organization, user_or_organization),
               :ok <-
                 sso_enforced_credential(
                   conn,
                   domain,
                   verified,
                   organization,
                   user_or_organization
                 ) do
            success(conn)
          else
            error -> error(conn, error)
          end

        :error ->
          error(conn, {:error, :auth})
      end
    else
      error(conn, {:error, :domain})
    end
  end

  # The repository and docs domains verify against an organization, the package
  # domain against a package. Billing is about who pays for the repository the
  # package lives in, which is the public organization for a public package and
  # is always active.
  defp resource_organization(%Package{} = package) do
    Hexpm.Repo.preload(package, repository: :organization).repository.organization
  end

  defp resource_organization(%Organization{} = organization), do: organization

  # An OAuth token's repository and docs scopes are minted against a live
  # organization access session when the token is refreshed, so the scope check
  # above already carries the decision. Re-deciding it here would make this
  # endpoint disagree with the edge, which verifies the same scopes without ever
  # reaching the database.
  #
  # The package domain carries no such decision: a bare `api` or `api:write`
  # scope satisfies it, and nothing filters those against an organization access
  # session, so this endpoint takes the decision itself. It also resolves the
  # organization differently from billing, because a public package's owner is
  # what enforcement is about rather than the repository it sits in.
  defp sso_enforced_credential(conn, domain, %Package{} = package, _organization, principal)
       when domain in ["package", "publish", "owners"] do
    package_sso_enforced(conn, package, principal)
  end

  defp sso_enforced_credential(conn, _domain, _verified, organization, user_or_organization) do
    case conn.assigns.auth_credential do
      %Hexpm.OAuth.Token{} -> :ok
      _credential -> sso_enforced(conn, organization, user_or_organization)
    end
  end

  defp success(conn) do
    case conn.assigns.auth_credential do
      %Key{} = key ->
        conn
        |> put_resp_header("x-hex-key-id", Integer.to_string(key.id))
        |> render(:show, key: key)

      _ ->
        send_resp(conn, 204, "")
    end
  end

  defp maybe_put_user_repository_key_error(conn, %Key{} = key, domain)
       when domain in ["repository", "repositories"] do
    if Key.user_repository_key?(key) do
      put_user_repository_key_message(conn, "fatal")
    else
      conn
    end
  end

  defp maybe_put_user_repository_key_error(conn, _auth_credential, _domain), do: conn
end
