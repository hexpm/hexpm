defmodule HexpmWeb.API.OrganizationController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.Billing
  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :fetch_organization

  plug :authorize,
       [domains: [{"api", "read"}]]
       when action == :index

  plug :authorize,
       [domains: [{"api", "read"}], fun: {AuthHelpers, :organization_access}]
       when action in [:show, :audit_logs]

  plug :authorize,
       [
         domains: ["administration"],
         fun: {AuthHelpers, :organization_access, [organization_role: "admin"]}
       ]
       when action == :update

  tags(["Organizations"])

  @organization_parameter [
    in: :path,
    type: :string,
    description: "Organization name",
    required: true
  ]

  operation(:index,
    summary: "List organizations",
    description: """
    Organizations the authenticated user is a member of, or the organization of an organization
    key, by name. Organizations whose single sign-on the user hasn't signed in with are left out.
    Without credentials the list is empty.
    """,
    operation_id: "listOrganizations",
    security: ApiSpec.optionally_authenticated(),
    responses: [
      ok: {"Organizations", "application/json", Schemas.Organizations},
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, or an OAuth token without `api` read access"
        )
    ]
  )

  operation(:show,
    summary: "Fetch an organization",
    description: "Includes the number of seats in the organization's plan.",
    operation_id: "getOrganization",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter],
    responses: [
      ok: {"Organization", "application/json", Schemas.Organization},
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, an OAuth token without `api` read access, or the organization's single sign-on or two-factor requirement refuses the member"
        ),
      not_found: ApiSpec.error("Organization not found or not accessible")
    ]
  )

  operation(:update,
    summary: "Update an organization",
    description: """
    Changes the number of seats in the organization's plan and updates the subscription. Needs
    the admin role and the `administration` permission. The number of seats can't be less than
    the number of members.
    """,
    operation_id: "updateOrganization",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter],
    request_body:
      {"Organization changes", "application/json", Schemas.OrganizationUpdateRequest,
       required: true},
    responses: [
      ok: {"Organization", "application/json", Schemas.Organization},
      unauthorized:
        ApiSpec.error(
          "Missing or invalid credentials, an API key without the `administration` permission, or an OAuth token request without a valid one-time password"
        ),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, an OAuth token without the `administration` permission or without two-factor authentication on the account, the public `hexpm` organization, or the organization's single sign-on or two-factor requirement refuses the member"
        ),
      not_found:
        ApiSpec.error("Organization not found, not accessible, or the caller isn't an admin"),
      unprocessable_entity: ApiSpec.error("Missing seats, or fewer seats than members"),
      too_many_requests: ApiSpec.error("Too many failed one-time passwords")
    ]
  )

  operation(:audit_logs,
    summary: "List organization audit logs",
    description: "Actions performed on the organization, newest first.",
    operation_id: "listOrganizationAuditLogs",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter, page: ApiSpec.page_parameter()],
    responses: [
      ok: {"Audit logs", "application/json", Schemas.AuditLogs},
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, an OAuth token without `api` read access, or the organization's single sign-on or two-factor requirement refuses the member"
        ),
      not_found: ApiSpec.error("Organization not found or not accessible")
    ]
  )

  def index(conn, _params) do
    organizations =
      (all_organizations_by_user(conn) ++
         current_organization(conn.assigns.current_organization))
      |> Enum.sort_by(& &1.name)

    conn
    |> api_cache(:private)
    |> render(:index, organizations: organizations)
  end

  def show(conn, %{"organization" => name}) do
    organization = Organizations.get(name)
    customer = Billing.get(name)

    conn
    |> api_cache(:private)
    |> render(:show, organization: organization, customer: customer)
  end

  @not_enough_seats "number of seats cannot be less than number of members"

  def update(conn, %{"organization" => name} = params) do
    organization = Organizations.get(name)
    seats = safe_to_integer(params["seats"])

    if seats do
      result =
        Seats.update_quantity(organization, seats, fn quantity ->
          Hexpm.Billing.update(organization.name, %{"quantity" => quantity})
        end)

      case result do
        {:ok, customer} ->
          conn
          |> api_cache(:private)
          |> render(:show, organization: organization, customer: customer)

        {:error, {:seats_below_members, _used}} ->
          validation_failed(conn, @not_enough_seats)
      end
    else
      validation_failed(conn, @not_enough_seats)
    end
  end

  def audit_logs(conn, params) do
    organization = conn.assigns.organization
    audit_logs = AuditLogs.all_by(organization, Hexpm.Utils.safe_int(params["page"]), 100)

    render(conn, :audit_logs, audit_logs: audit_logs)
  end

  defp current_organization(nil), do: []
  defp current_organization(organization), do: [organization]

  defp all_organizations_by_user(conn) do
    case conn.assigns.current_user do
      %User{} = user ->
        HexpmWeb.SSOEnforcement.reachable(conn, Organizations.all_by_user(user))

      nil ->
        []
    end
  end
end
