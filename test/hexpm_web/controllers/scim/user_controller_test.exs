defmodule HexpmWeb.SCIM.UserControllerTest do
  use HexpmWeb.ConnCase, async: false

  alias Hexpm.Accounts.{Organizations, SSO}

  setup do
    organization = insert(:organization, billing_seats: 4)
    admin = insert(:user)
    insert(:organization_user, organization: organization, user: admin, role: "admin")
    insert(:organization_sso_connection, organization: organization)
    enable_beta_for(organization)

    Hexpm.Repo.insert!(%Hexpm.Accounts.OrganizationDomain{
      organization_id: organization.id,
      domain: "example.com",
      verification_token: "token",
      verified_at: DateTime.utc_now()
    })

    {:ok, connection} =
      SSO.generate_scim_token(
        organization,
        %{"scim_seat_policy" => "block", "scim_role" => "read"},
        audit: audit_data(admin)
      )

    %{organization: organization, admin: admin, token: connection.scim_token}
  end

  test "provisioning a person with a Hex account creates the membership", context do
    user = insert(:user)
    email = hd(user.emails).email

    conn =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => email, "externalId" => "okta-1"}))

    body = scim_json_response(conn, 201)

    assert body["userName"] == email
    assert body["active"] == true
    assert body["externalId"] == "okta-1"
    assert body["displayName"] == user.username
    assert [location] = get_resp_header(conn, "location")
    assert location =~ body["id"]
    assert Organizations.get_role(context.organization, user) == "read"
  end

  test "an address on another domain is invited without naming its account", context do
    user = insert(:user, emails: [build(:email, email: "person@elsewhere.test", public: false)])

    conn =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "person@elsewhere.test"}))

    body = scim_json_response(conn, 201)

    assert body["userName"] == "person@elsewhere.test"
    refute Map.has_key?(body, "displayName")
    refute Organizations.get_role(context.organization, user)
  end

  test "an account block doesn't apply to an unverified address", context do
    alias Hexpm.Accounts.OrganizationInvitations
    user = insert(:user)

    unverified =
      insert(:email, user: user, verified_at: nil, primary: false, public: false, gravatar: false)

    {:ok, invitation} =
      OrganizationInvitations.invite_user(
        context.organization,
        user,
        %{"role" => "read"},
        context.admin,
        audit: audit_data(context.admin)
      )

    {:ok, _blocked} = OrganizationInvitations.block(invitation, user, audit: audit_data(user))

    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => unverified.email}))
      |> scim_json_response(201)

    assert body["userName"] == unverified.email
    assert body["active"]
    refute Organizations.get_role(context.organization, user)

    assert [email_invitation] =
             context.organization
             |> OrganizationInvitations.all_pending()
             |> Enum.filter(& &1.email)

    assert email_invitation.user_id == nil
    assert email_invitation.email == unverified.email
    assert [_block] = OrganizationInvitations.all_blocks_for_user(user)
  end

  test "provisioning an unknown address answers active with a pending invitation", context do
    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "new@example.com"}))
      |> scim_json_response(201)

    assert body["active"] == true
    refute body["displayName"]
  end

  test "an inactive create past the connection's limit is a 409", context do
    connection = Repo.get_by!(SSO.Connection, organization_id: context.organization.id)
    now = DateTime.utc_now()

    rows =
      for index <- 1..1_000 do
        %{
          connection_id: connection.id,
          organization_id: context.organization.id,
          scim_id: Ecto.UUID.generate(),
          user_name: "inactive-#{index}@example.com",
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(Hexpm.Accounts.SCIM.Resource, rows)

    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "over@example.com", "active" => false}))
      |> scim_json_response(409)

    assert body["detail"] =~ "1000 inactive users"
  end

  test "a duplicate create is a 409 the provider recovers from by filtering", context do
    params = scim_body(%{"userName" => "dup@example.com"})

    assert scim_conn(context.token) |> post("/scim/v2/Users", params) |> response(201)

    body = scim_conn(context.token) |> post("/scim/v2/Users", params) |> scim_json_response(409)
    assert body["scimType"] == "uniqueness"

    listing =
      scim_conn(context.token)
      |> get("/scim/v2/Users", %{"filter" => ~s(userName eq "dup@example.com")})
      |> scim_json_response(200)

    assert [%{"userName" => "dup@example.com"}] = listing["Resources"]
  end

  test "a full sync lists every member with pagination", context do
    for _index <- 1..2 do
      user = insert(:user)
      insert(:organization_user, organization: context.organization, user: user)
    end

    page =
      scim_conn(context.token)
      |> get("/scim/v2/Users", %{"startIndex" => "1", "count" => "2"})
      |> scim_json_response(200)

    assert page["totalResults"] == 3
    assert length(page["Resources"]) == 2

    rest =
      scim_conn(context.token)
      |> get("/scim/v2/Users", %{"startIndex" => "3", "count" => "2"})
      |> scim_json_response(200)

    assert length(rest["Resources"]) == 1
  end

  test "an unsupported filter is refused", context do
    body =
      scim_conn(context.token)
      |> get("/scim/v2/Users", %{"filter" => ~s(emails co "corp")})
      |> scim_json_response(400)

    assert body["scimType"] == "invalidFilter"
  end

  test "Okta's PUT deactivate removes the membership", context do
    user = insert(:user)
    email = hd(user.emails).email

    created =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => email}))
      |> scim_json_response(201)

    body =
      scim_conn(context.token)
      |> put(
        "/scim/v2/Users/#{created["id"]}",
        scim_body(%{"userName" => email, "active" => false})
      )
      |> scim_json_response(200)

    assert body["active"] == false
    refute Organizations.get_role(context.organization, user)
  end

  test "Entra's PATCH with string booleans deactivates and reactivates", context do
    user = insert(:user)
    email = hd(user.emails).email

    created =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => email}))
      |> scim_json_response(201)

    patch_body = fn value ->
      scim_body(%{
        "schemas" => ["urn:ietf:params:scim:api:messages:2.0:PatchOp"],
        "Operations" => [%{"op" => "Replace", "path" => "active", "value" => value}]
      })
    end

    body =
      scim_conn(context.token)
      |> patch("/scim/v2/Users/#{created["id"]}", patch_body.("False"))
      |> scim_json_response(200)

    assert body["active"] == false
    refute Organizations.get_role(context.organization, user)

    body =
      scim_conn(context.token)
      |> patch("/scim/v2/Users/#{created["id"]}", patch_body.("True"))
      |> scim_json_response(200)

    assert body["active"] == true
    assert Organizations.get_role(context.organization, user) == "read"
  end

  test "DELETE deactivates, drops the handle, and frees the name", context do
    user = insert(:user)
    email = hd(user.emails).email

    created =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => email}))
      |> scim_json_response(201)

    conn = scim_conn(context.token) |> delete("/scim/v2/Users/#{created["id"]}")
    assert response(conn, 204)
    refute Organizations.get_role(context.organization, user)

    assert scim_conn(context.token)
           |> get("/scim/v2/Users/#{created["id"]}")
           |> scim_json_response(404)

    assert scim_conn(context.token)
           |> post("/scim/v2/Users", scim_body(%{"userName" => email}))
           |> response(201)
  end

  test "an address invited too often recently is a 429", context do
    inviter = insert(:user)

    for _ <- 1..5 do
      {:ok, _invitation} =
        Hexpm.Accounts.OrganizationInvitations.invite(
          insert(:organization),
          %{"email" => "new@example.com", "role" => "read"},
          inviter,
          audit: audit_data(inviter)
        )
    end

    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "new@example.com"}))
      |> scim_json_response(429)

    assert body["detail"] =~ "Too many invitations"
  end

  test "an organization that provisioned too many invitations today is a 429", context do
    now = DateTime.utc_now()

    rows =
      for index <- 1..500 do
        %{
          organization_id: context.organization.id,
          email: "provisioned#{index}@example.com",
          role: "read",
          token_hash: :crypto.strong_rand_bytes(32),
          expires_at: DateTime.add(now, 7 * 24 * 60 * 60),
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(Hexpm.Accounts.OrganizationInvitation, rows)

    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "new@example.com"}))
      |> scim_json_response(429)

    assert body["detail"] =~ "by this organization's provisioning"
    refute Repo.get_by(Hexpm.Accounts.OrganizationInvitation, email: "new@example.com")
  end

  test "seat exhaustion is a 409 naming the fix", context do
    Repo.update!(Ecto.Changeset.change(context.organization, billing_seats: 1))
    user = insert(:user)

    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => hd(user.emails).email}))
      |> scim_json_response(409)

    assert body["detail"] =~ "no seats left"
  end

  test "removing the last member is refused", context do
    listing =
      scim_conn(context.token)
      |> get("/scim/v2/Users")
      |> scim_json_response(200)

    assert [%{"id" => id}] = listing["Resources"]

    assert scim_conn(context.token)
           |> delete("/scim/v2/Users/#{id}")
           |> scim_json_response(409)

    assert Organizations.get_role(context.organization, context.admin) == "admin"
  end

  test "removing the last administrator is a 409 naming the refusal", context do
    insert(:organization_user,
      organization: context.organization,
      user: insert(:user),
      role: "read"
    )

    admin_email = hd(context.admin.emails).email

    listing =
      scim_conn(context.token)
      |> get("/scim/v2/Users", filter: ~s(userName eq "#{admin_email}"))
      |> scim_json_response(200)

    assert [%{"id" => id}] = listing["Resources"]

    body =
      scim_conn(context.token)
      |> delete("/scim/v2/Users/#{id}")
      |> scim_json_response(409)

    assert body["detail"] =~ "last administrator"
    assert Organizations.get_role(context.organization, context.admin) == "admin"
  end

  test "a 2FA policy the person has not met is a 409 naming the fix", context do
    put_feature_flag(:organization_tfa, mode: :enabled, beta_organizations: [])

    context.organization
    |> Ecto.Changeset.change(tfa_required_at: DateTime.add(DateTime.utc_now(), 14 * 86_400))
    |> Repo.update!()

    user = insert(:user)

    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => hd(user.emails).email}))
      |> scim_json_response(409)

    assert body["detail"] =~ "two-factor authentication"
    refute Organizations.get_role(context.organization, user)
  end

  test "an unknown or malformed id is not found", context do
    assert scim_conn(context.token)
           |> get("/scim/v2/Users/#{Ecto.UUID.generate()}")
           |> scim_json_response(404)

    assert scim_conn(context.token)
           |> get("/scim/v2/Users/not-a-uuid")
           |> scim_json_response(404)
  end

  test "a userName that is not an email is refused", context do
    body =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "just-a-name"}))
      |> scim_json_response(400)

    assert body["scimType"] == "invalidValue"
  end

  test "a huge startIndex is clamped rather than sent to the database", context do
    body =
      scim_conn(context.token)
      |> get("/scim/v2/Users", %{"startIndex" => "99999999999999999999"})
      |> scim_json_response(200)

    assert body["Resources"] == []
  end

  test "a filter that is not a string is refused", context do
    body =
      scim_conn(context.token)
      |> get("/scim/v2/Users?filter[]=a&filter[]=b")
      |> scim_json_response(400)

    assert body["scimType"] == "invalidFilter"
  end

  test "a PATCH past the operation cap is refused", context do
    created =
      scim_conn(context.token)
      |> post("/scim/v2/Users", scim_body(%{"userName" => "capped@example.com"}))
      |> scim_json_response(201)

    operations =
      for index <- 1..50 do
        %{"op" => "replace", "path" => "userName", "value" => "capped#{index}@example.com"}
      end

    body =
      scim_conn(context.token)
      |> patch("/scim/v2/Users/#{created["id"]}", scim_body(%{"Operations" => operations}))
      |> scim_json_response(400)

    assert body["scimType"] == "invalidValue"
  end

  test "a non-boolean active is refused rather than activating", context do
    user = insert(:user)

    body =
      scim_conn(context.token)
      |> post(
        "/scim/v2/Users",
        scim_body(%{"userName" => hd(user.emails).email, "active" => "0"})
      )
      |> scim_json_response(400)

    assert body["scimType"] == "invalidValue"
    refute Organizations.get_role(context.organization, user)
  end

  test "an externalId carrying a NUL byte is refused", context do
    {400, headers, body} =
      assert_error_sent(400, fn ->
        scim_conn(context.token)
        |> post(
          "/scim/v2/Users",
          scim_body(%{"userName" => "nul@example.com", "externalId" => "okta\u00001"})
        )
      end)

    assert {"content-type", "application/scim+json" <> _} =
             List.keyfind(headers, "content-type", 0)

    assert JSON.decode!(body)["schemas"] == ["urn:ietf:params:scim:api:messages:2.0:Error"]
    refute Repo.exists?(Hexpm.Accounts.SCIM.Resource)
  end

  defp scim_conn(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("accept", "application/scim+json")
    |> put_req_header("content-type", "application/scim+json")
  end

  defp scim_body(map) do
    JSON.encode!(map)
  end

  defp scim_json_response(conn, status) do
    assert response_content_type(conn, :scim) =~ "application/scim+json"

    conn
    |> response(status)
    |> JSON.decode!()
  end

  defp enable_beta_for(organization) do
    put_feature_flag(:organization_sso, mode: :beta, beta_organizations: [organization.name])
  end
end
