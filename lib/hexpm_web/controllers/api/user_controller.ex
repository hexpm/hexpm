defmodule HexpmWeb.API.UserController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias HexpmWeb.SSOEnforcement

  plug :authorize,
       [authentication: :required, domains: [{"api", "read"}]]
       when action in [:test, :me, :audit_logs]

  tags(["Users"])

  operation(:me,
    summary: "Fetch the authenticated user",
    description: """
    The user the credentials belong to, with the organizations they are a member of and the
    packages they own that the credentials can see.
    """,
    operation_id: "getCurrentUser",
    security: ApiSpec.authenticated(),
    responses: [
      ok: {"User", "application/json", Schemas.UserCurrent},
      not_modified: ApiSpec.not_modified(),
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, or an OAuth token without `api` read access"
        ),
      not_found: ApiSpec.error("The credentials belong to an organization, not a user")
    ]
  )

  operation(:audit_logs,
    summary: "List the authenticated user's audit logs",
    description: "Actions performed by the authenticated user, newest first.",
    operation_id: "listCurrentUserAuditLogs",
    security: ApiSpec.authenticated(),
    parameters: [page: ApiSpec.page_parameter()],
    responses: [
      ok: {"Audit logs", "application/json", Schemas.AuditLogs},
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, or an OAuth token without `api` read access"
        ),
      not_found: ApiSpec.error("The credentials belong to an organization, not a user")
    ]
  )

  operation(:show,
    summary: "Fetch a user",
    description: """
    Public profile of a user. Packages in private repositories are only included when the
    credentials can see them.
    """,
    operation_id: "getUser",
    security: ApiSpec.optionally_authenticated(),
    parameters: [
      name: [
        in: :path,
        type: :string,
        description: "Username, or the user's public email address",
        required: true
      ]
    ],
    responses: [
      ok: {"User", "application/json", Schemas.User},
      not_modified: ApiSpec.not_modified(),
      not_found: ApiSpec.error("User not found, or without a verified primary email")
    ]
  )

  def me(conn, _params) do
    if user = conn.assigns.current_user do
      accessible_packages =
        Packages.accessible_user_owned_packages(
          user,
          SSOEnforcement.reachable_organizations(conn)
        )

      user = %{user | owned_packages: accessible_packages}

      when_stale(conn, user, fn conn ->
        conn
        |> api_cache(:private)
        |> render(:me, user: user)
      end)
    else
      not_found(conn)
    end
  end

  def audit_logs(conn, params) do
    if user = conn.assigns.current_user do
      audit_logs = AuditLogs.all_by(user, Hexpm.Utils.safe_int(params["page"]), 100)

      render(conn, :audit_logs, audit_logs: audit_logs)
    else
      not_found(conn)
    end
  end

  def show(conn, %{"name" => name}) do
    user = Users.public_get(name, [:emails, owned_packages: :repository])

    if user && User.public_profile?(user) do
      accessible_packages =
        Packages.accessible_user_owned_packages(
          user,
          SSOEnforcement.reachable_organizations(conn)
        )

      user = %{user | owned_packages: accessible_packages}

      when_stale(conn, user, fn conn ->
        conn
        |> api_cache(:private)
        |> render(:show, user: user)
      end)
    else
      not_found(conn)
    end
  end

  def test(conn, params) do
    show(conn, params)
  end
end
