defmodule HexpmWeb.API.OrganizationUserController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :fetch_organization
  plug :assign_tfa_visibility

  plug :authorize,
       [
         domains: [{"api", "read"}],
         fun: {AuthHelpers, :organization_access}
       ]
       when action in [:index, :show]

  plug :authorize,
       [
         domains: ["members"],
         fun: {AuthHelpers, :organization_access, [organization_role: "admin"]}
       ]
       when action in [:create, :update, :delete]

  tags(["Organizations"])

  @organization_parameter [
    in: :path,
    type: :string,
    description: "Organization name",
    required: true
  ]

  @member_parameter [
    in: :path,
    type: :string,
    description: "Username, or the user's public email address",
    required: true
  ]

  @read_unauthorized "Missing or invalid credentials, or an API key without `api` read access"

  @read_forbidden "The user's email isn't verified, an OAuth token without `api` read access, " <>
                    "or the organization's single sign-on or two-factor authentication policy " <>
                    "refuses the caller"

  @write_unauthorized "Missing or invalid credentials, an API key without the `members` " <>
                        "permission, or an OAuth token request without a valid one-time password"

  @write_forbidden "The user's email isn't verified, an OAuth token without the `members` " <>
                     "permission or without two-factor authentication on the account, the " <>
                     "public `hexpm` organization, or the organization's single sign-on or " <>
                     "two-factor authentication policy refuses the caller"

  @write_not_found "Organization not found, not accessible, or the caller isn't an admin"

  operation(:index,
    summary: "List organization members",
    description: """
    Members of the organization with their roles. Admins of the organization also see each
    member's two-factor authentication status.
    """,
    operation_id: "listOrganizationMembers",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter],
    responses: [
      ok: {"Members", "application/json", Schemas.Members},
      unauthorized: ApiSpec.error(@read_unauthorized),
      forbidden: ApiSpec.error(@read_forbidden),
      not_found: ApiSpec.error("Organization not found or not accessible")
    ]
  )

  operation(:create,
    summary: "Invite an organization member",
    description: """
    Invites a user to the organization with a role. The user joins when they accept the
    invitation, so the response is the pending invitation. Needs the admin role, the `members`
    permission and a user's credentials, an organization key can't invite.

    An organization can invite the same user once every 24 hours, and the number of invitations
    sent to a user or by an inviter in a period is limited.
    """,
    operation_id: "inviteOrganizationMember",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter],
    request_body:
      {"Invitation", "application/json", Schemas.MemberInvitationRequest, required: true},
    responses: [
      accepted: {"Invitation sent", "application/json", Schemas.MemberInvitation},
      unauthorized: ApiSpec.error(@write_unauthorized),
      forbidden:
        ApiSpec.error(@write_forbidden <> ", or the credentials belong to an organization"),
      not_found: ApiSpec.error(@write_not_found),
      unprocessable_entity:
        ApiSpec.error(
          "Unknown user, a user who is already a member, who blocked invitations from the organization or hasn't verified their primary email, an organization account, or an invalid role"
        ),
      too_many_requests:
        ApiSpec.error(
          "The user was invited in the last 24 hours, too many invitations were sent, or too many failed one-time passwords"
        )
    ]
  )

  operation(:show,
    summary: "Fetch an organization member",
    description: """
    A member's profile and role. Admins of the organization also see the member's two-factor
    authentication status.
    """,
    operation_id: "getOrganizationMember",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter, name: @member_parameter],
    responses: [
      ok: {"Member", "application/json", Schemas.Member},
      unauthorized: ApiSpec.error(@read_unauthorized),
      forbidden: ApiSpec.error(@read_forbidden),
      not_found:
        ApiSpec.error("Organization not found or not accessible, or the user isn't a member")
    ]
  )

  operation(:update,
    summary: "Update an organization member",
    description: """
    Changes a member's role. Needs the admin role and the `members` permission. The last admin
    who meets the organization's requirements for admins can't be demoted.
    """,
    operation_id: "updateOrganizationMember",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter, name: @member_parameter],
    request_body: {"Role", "application/json", Schemas.MemberUpdateRequest, required: true},
    responses: [
      ok: {"Member", "application/json", Schemas.Member},
      unauthorized: ApiSpec.error(@write_unauthorized),
      forbidden: ApiSpec.error(@write_forbidden),
      not_found: ApiSpec.error(@write_not_found <> ", or the user doesn't exist"),
      unprocessable_entity:
        ApiSpec.error(
          "The user isn't a member (`errors` is `unknown_user`), the last admin, or an invalid role"
        ),
      too_many_requests: ApiSpec.error("Too many failed one-time passwords")
    ]
  )

  operation(:delete,
    summary: "Remove an organization member",
    description: """
    Removes a member from the organization and as owner of the organization's packages. Needs
    the admin role and the `members` permission. Removing a user who isn't a member, or doesn't
    exist, succeeds without a change. The last member, and the last admin who meets the
    organization's requirements for admins, can't be removed.
    """,
    operation_id: "removeOrganizationMember",
    security: ApiSpec.authenticated(),
    parameters: [organization: @organization_parameter, name: @member_parameter],
    responses: [
      no_content: "Member removed",
      unauthorized: ApiSpec.error(@write_unauthorized),
      forbidden: ApiSpec.error(@write_forbidden),
      not_found: ApiSpec.error(@write_not_found),
      unprocessable_entity: ApiSpec.error("The last member or the last admin"),
      too_many_requests: ApiSpec.error("Too many failed one-time passwords")
    ]
  )

  defp assign_tfa_visibility(conn, _opts) do
    user = conn.assigns[:current_user]

    assign(
      conn,
      :tfa_visible?,
      user != nil and Organizations.access?(conn.assigns.organization, user, "admin")
    )
  end

  def index(conn, %{"organization" => name}) do
    organization = Organizations.get(name)
    organization_users = Organizations.all_members(organization, user: :emails)

    conn
    |> api_cache(:private)
    |> render(:index,
      organization_users: organization_users,
      organization: organization,
      tfa_visible?: conn.assigns.tfa_visible?
    )
  end

  def show(conn, %{"organization" => name, "name" => username}) do
    organization = Organizations.get(name)
    user = Users.public_get(username, [:emails])
    role = user && Organizations.get_role(organization, user)

    if role do
      conn
      |> api_cache(:private)
      |> render(:show,
        user: user,
        role: role,
        organization: organization,
        tfa_visible?: conn.assigns.tfa_visible?
      )
    else
      not_found(conn)
    end
  end

  # The member joins once they accept, so this answers 202 with the invitation.
  # An organization key has no person to count the invitation against.
  def create(conn, %{"organization" => name, "name" => username} = params) do
    organization = Organizations.get(name)
    inviter = conn.assigns.current_user

    cond do
      is_nil(inviter) ->
        render_error(conn, 403,
          message: "inviting a member requires a user's credentials, not an organization key"
        )

      user = Users.public_get(username, [:emails]) ->
        params = %{"role" => params["role"]}

        case OrganizationInvitations.invite_user(organization, user, params, inviter,
               audit: audit_data(conn)
             ) do
          {:ok, invitation} ->
            conn
            |> api_cache(:private)
            |> put_status(202)
            |> render(:invitation, user: user, invitation: invitation)

          {:error, :already_member} ->
            validation_failed(conn, "user is already a member of this organization")

          {:error, :blocked} ->
            validation_failed(
              conn,
              "user has blocked invitations from this organization"
            )

          {:error, :invitation_cooldown} ->
            render_error(conn, 429,
              message: "this organization can invite this user once every 24 hours"
            )

          {:error, :too_many_invitations} ->
            render_error(conn, 429,
              message: "too many invitations have been sent to this user or by you recently"
            )

          {:error, :organization_user} ->
            validation_failed(conn, "cannot add an organization as member to an organization")

          {:error, :unverified_primary_email} ->
            validation_failed(
              conn,
              "cannot invite a user who has not verified their primary email"
            )

          {:error, changeset} ->
            validation_failed(conn, changeset)
        end

      true ->
        validation_failed(conn, %{"name" => "unknown user"})
    end
  end

  def update(conn, %{"organization" => name, "name" => username} = params) do
    organization = Organizations.get(name)

    if user = Users.public_get(username, [:emails]) do
      params = %{"role" => params["role"]}

      case Organizations.change_role(organization, user, params, audit: audit_data(conn)) do
        {:ok, organization_user} ->
          conn
          |> api_cache(:private)
          |> render(:show,
            user: user,
            role: organization_user.role,
            organization: organization,
            tfa_visible?: conn.assigns.tfa_visible?
          )

        {:error, :last_admin} ->
          validation_failed(conn, "cannot demote last admin member")

        {:error, changeset} ->
          validation_failed(conn, changeset)
      end
    else
      not_found(conn)
    end
  end

  def delete(conn, %{"organization" => name, "name" => username}) do
    organization = Organizations.get(name)
    user = Users.public_get(username)

    case Organizations.remove_member(organization, user, audit: audit_data(conn)) do
      :ok ->
        conn
        |> api_cache(:private)
        |> send_resp(204, "")

      {:error, :last_admin} ->
        validation_failed(conn, "cannot remove the last eligible administrator")

      {:error, :last_member} ->
        validation_failed(conn, "cannot remove last member")
    end
  end
end
