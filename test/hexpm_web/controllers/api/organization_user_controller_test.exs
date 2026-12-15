defmodule HexpmWeb.API.OrganizationUserControllerTest do
  use HexpmWeb.ConnCase, async: true
  alias Hexpm.Accounts.{OrganizationInvitations, Organizations}

  defp mock_customer(context) do
    stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
      assert context.organization.name == token
      %{"quantity" => 2}
    end)

    context
  end

  setup do
    user1 = insert(:user)
    organization = insert(:organization)

    %{
      user1: user1,
      organization: organization
    }
  end

  describe "GET /api/orgs/:organization/members" do
    test "get all organization members authorizes", %{user1: user1, organization: organization} do
      build_conn()
      |> get("/api/orgs/#{organization.name}/members")
      |> response(404)

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> get("/api/orgs/#{organization.name}/members")
      |> response(404)
    end

    test "get all organization members", %{user1: user1, organization: organization} do
      insert(:organization_user, organization: organization, user: user1)

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> get("/api/orgs/#{organization.name}/members")

      assert [user] = json_response(conn, 200)
      assert user["username"] == user1.username
      assert user["role"] == "read"
    end

    test "sorts organization members by username", %{organization: organization} do
      zulu = insert(:user, username: "zulu_member")
      alpha = insert(:user, username: "alpha_member")
      insert(:organization_user, organization: organization, user: zulu)
      insert(:organization_user, organization: organization, user: alpha)

      usernames =
        build_conn()
        |> put_req_header("authorization", key_for(zulu))
        |> get("/api/orgs/#{organization.name}/members")
        |> json_response(200)
        |> Enum.map(& &1["username"])

      assert usernames == ["alpha_member", "zulu_member"]
    end
  end

  describe "POST /api/orgs/:organization/members" do
    setup :mock_customer

    test "new organization member authorizes", %{user1: user1, organization: organization} do
      user2 = insert(:user)
      params = %{"name" => user2.username, "role" => "read"}

      build_conn()
      |> post("/api/orgs/#{organization.name}/members", params)
      |> response(404)

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> post("/api/orgs/#{organization.name}/members", params)
      |> response(404)

      refute Organizations.get_role(organization, user2)

      insert(:organization_user, organization: organization, user: user1, role: "write")

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> post("/api/orgs/#{organization.name}/members", params)
      |> response(404)

      refute Organizations.get_role(organization, user2)
    end

    test "declining uses the resend cooldown and blocking refuses future invitations", %{
      user1: admin,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: admin, role: "admin")
      user = insert(:user)
      params = %{"name" => user.username, "role" => "read"}

      {:ok, invitation} =
        OrganizationInvitations.invite_user(organization, user, params, admin,
          audit: audit_data(admin)
        )

      {:ok, _declined} =
        OrganizationInvitations.decline(invitation, user, audit: audit_data(user))

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(admin))
        |> post("/api/orgs/#{organization.name}/members", params)

      assert json_response(conn, 429)["message"] ==
               "this organization can invite this user once every 24 hours"

      {:ok, _blocked} = OrganizationInvitations.block(invitation, user, audit: audit_data(user))

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(admin))
        |> post("/api/orgs/#{organization.name}/members", params)

      assert json_response(conn, 422)["errors"] ==
               "user has blocked invitations from this organization"

      refute Organizations.get_role(organization, user)
    end

    test "new organization member validates new member isn't also an organization", %{
      user1: user1,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      organization2 = insert(:organization)
      params = %{"name" => organization2.user.username, "role" => "read"}

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members", params)

      result = json_response(conn, 422)
      assert result["errors"] == "cannot add an organization as member to an organization"
      refute Organizations.get_role(organization, organization2.user)
    end

    test "new organization member validates primary email is verified", %{
      user1: user1,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      unverified = insert(:user, emails: [build(:email, verified_at: nil)])
      params = %{"name" => unverified.username, "role" => "read"}

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members", params)

      result = json_response(conn, 422)

      assert result["errors"] ==
               "cannot invite a user who has not verified their primary email"

      refute Organizations.get_role(organization, unverified)
      assert OrganizationInvitations.all_pending(organization) == []
    end

    test "new organization member is refused for an organization key", %{
      organization: organization
    } do
      user2 = insert(:user)
      params = %{"name" => user2.username, "role" => "read"}

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(organization))
        |> post("/api/orgs/#{organization.name}/members", params)

      assert json_response(conn, 403)["message"] ==
               "inviting a member requires a user's credentials, not an organization key"

      assert OrganizationInvitations.all_pending(organization) == []
    end

    test "new organization member validates already member", %{
      user1: user1,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      params = %{"name" => user1.username, "role" => "read"}

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members", params)

      result = json_response(conn, 422)
      assert result["errors"] == "user is already a member of this organization"
    end

    test "new organization member validates already invited", %{
      user1: user1,
      organization: organization
    } do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      params = %{"name" => user2.username, "role" => "read"}

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> post("/api/orgs/#{organization.name}/members", params)
      |> json_response(202)

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members", params)

      assert json_response(conn, 429)["message"] ==
               "this organization can invite this user once every 24 hours"
    end

    test "new organization member is invited and joins only after accepting", %{
      user1: user1,
      organization: organization
    } do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      params = %{"name" => user2.username, "role" => "write"}

      invitation =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members", params)
        |> json_response(202)

      assert invitation["username"] == user2.username
      assert invitation["role"] == "write"
      assert invitation["expires_at"]
      refute Organizations.get_role(organization, user2)

      assert [pending] = OrganizationInvitations.all_pending_for_user(user2)

      assert {:ok, _organization_user} =
               OrganizationInvitations.accept(pending, user2, audit: audit_data(user2))

      assert Organizations.get_role(organization, user2) == "write"
    end
  end

  describe "GET /api/orgs/:organization/members/:name" do
    test "get organization member authorizes", %{user1: user1, organization: organization} do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user2)

      build_conn()
      |> get("/api/orgs/#{organization.name}/members/#{user2.username}")
      |> response(404)

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> get("/api/orgs/#{organization.name}/members/#{user2.username}")
      |> response(404)
    end

    test "get organization member", %{user1: user1, organization: organization} do
      insert(:organization_user, organization: organization, user: user1)

      user =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> get("/api/orgs/#{organization.name}/members/#{user1.username}")
        |> json_response(200)

      assert user["username"] == user1.username
      assert user["role"] == "read"
    end
  end

  describe "POST /api/orgs/:organization/members/:name" do
    test "update organization member authorizes", %{user1: user1, organization: organization} do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user2)

      build_conn()
      |> post("/api/orgs/#{organization.name}/members/#{user2.username}", %{role: "write"})
      |> response(404)

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> post("/api/orgs/#{organization.name}/members/#{user2.username}", %{role: "write"})
      |> response(404)

      assert Organizations.get_role(organization, user2) == "read"

      insert(:organization_user, organization: organization, user: user1, role: "write")

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> post("/api/orgs/#{organization.name}/members/#{user2.username}", %{role: "write"})
      |> response(404)

      assert Organizations.get_role(organization, user2) == "read"
    end

    test "update organization member validates demote last admin", %{
      user1: user1,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user1, role: "admin")

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members/#{user1.username}", %{role: "write"})

      result = json_response(conn, 422)
      assert result["errors"] == "cannot demote last admin member"
      assert Organizations.get_role(organization, user1) == "admin"
    end

    test "update organization member", %{user1: user1, organization: organization} do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      insert(:organization_user, organization: organization, user: user2, role: "read")

      user =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> post("/api/orgs/#{organization.name}/members/#{user2.username}", %{role: "write"})
        |> json_response(200)

      assert user["username"] == user2.username
      assert user["role"] == "write"
      assert Organizations.get_role(organization, user2) == "write"
    end
  end

  describe "DELETE /api/orgs/:organization/members/:name" do
    test "delete organization member authorizes", %{user1: user1, organization: organization} do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user2)

      build_conn()
      |> delete("/api/orgs/#{organization.name}/members/#{user2.username}")
      |> response(404)

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> delete("/api/orgs/#{organization.name}/members/#{user2.username}")
      |> response(404)

      assert Organizations.get_role(organization, user2) == "read"

      insert(:organization_user, organization: organization, user: user1, role: "write")

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> delete("/api/orgs/#{organization.name}/members/#{user2.username}")
      |> response(404)

      assert Organizations.get_role(organization, user2) == "read"
    end

    test "delete organization member validates remove last member", %{
      user1: user1,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user1, role: "admin")

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(user1))
        |> delete("/api/orgs/#{organization.name}/members/#{user1.username}")

      result = json_response(conn, 422)
      assert result["errors"] == "cannot remove last member"
      assert Organizations.get_role(organization, user1) == "admin"
    end

    test "delete organization member", %{user1: user1, organization: organization} do
      user2 = insert(:user)
      insert(:organization_user, organization: organization, user: user1, role: "admin")
      insert(:organization_user, organization: organization, user: user2, role: "read")

      build_conn()
      |> put_req_header("authorization", key_for(user1))
      |> delete("/api/orgs/#{organization.name}/members/#{user2.username}")
      |> response(204)

      refute Organizations.get_role(organization, user2)
    end
  end
end
