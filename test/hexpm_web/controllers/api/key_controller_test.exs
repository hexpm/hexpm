defmodule HexpmWeb.API.KeyControllerTest do
  use HexpmWeb.ConnCase, async: true
  import Swoosh.TestAssertions

  alias Hexpm.Repo
  alias Hexpm.Accounts.{AuditLog, Key, KeyPermission, TFA}
  alias Hexpm.OAuth.Tokens

  setup do
    eric = insert(:user_with_tfa)
    other = insert(:user_with_tfa)
    organization = insert(:organization)
    unowned_organization = insert(:organization)
    insert(:organization_user, organization: organization, user: eric)

    %{
      organization: organization,
      unowned_organization: unowned_organization,
      eric: eric,
      other: other
    }
  end

  describe "GET /api/keys" do
    test "all keys", c do
      Key.build(c.eric, %{name: "macbook"}) |> Repo.insert!()
      key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()

      body =
        build_conn()
        |> put_req_header("authorization", key.user_secret)
        |> get("/api/keys")
        |> json_response(200)

      assert length(body) == 2
      [a, b] = body
      assert a["name"] == "computer"
      assert a["secret"] == nil
      assert a["url"] =~ "/api/keys/computer"
      assert a["authing_key"]
      assert b["name"] == "macbook"
      # inserted_at ISO8601 datetime string should include a Z to indicate UTC
      assert String.slice(b["inserted_at"], -1, 1) == "Z"
      assert b["secret"] == nil
      assert b["url"] =~ "/api/keys/macbook"
      refute b["authing_key"]
    end

    test "key authorizes", c do
      key = Key.build(c.eric, %{name: "macbook"}) |> Repo.insert!()

      conn =
        build_conn()
        |> put_req_header("authorization", key.user_secret)
        |> get("/api/keys")

      body = json_response(conn, 200)
      assert length(body) == 1

      build_conn()
      |> put_req_header("authorization", "wrong")
      |> get("/api/keys")
      |> json_response(401)
    end
  end

  describe "GET api/orgs/:organization/keys" do
    test "all keys", c do
      Key.build(c.organization, %{name: "macbook"}) |> Repo.insert!()
      org_key = Key.build(c.organization, %{name: "computer"}) |> Repo.insert!()
      user_key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()

      body =
        build_conn()
        |> put_req_header("authorization", org_key.user_secret)
        |> get("/api/orgs/#{c.organization.name}/keys")
        |> json_response(200)

      assert length(body) == 2

      body =
        build_conn()
        |> put_req_header("authorization", user_key.user_secret)
        |> get("/api/orgs/#{c.organization.name}/keys")
        |> json_response(200)

      assert length(body) == 2
    end

    test "key authorizes", c do
      org_key = Key.build(c.organization, %{name: "computer"}) |> Repo.insert!()
      eric_key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()
      other_key = Key.build(c.other, %{name: "computer"}) |> Repo.insert!()

      build_conn()
      |> get("/api/orgs/#{c.organization.name}/keys")
      |> json_response(401)

      build_conn()
      |> put_req_header("authorization", org_key.user_secret)
      |> get("/api/orgs/#{c.unowned_organization.name}/keys")
      |> json_response(404)

      build_conn()
      |> put_req_header("authorization", eric_key.user_secret)
      |> get("/api/orgs/#{c.unowned_organization.name}/keys")
      |> json_response(404)

      build_conn()
      |> put_req_header("authorization", other_key.user_secret)
      |> get("/api/orgs/#{c.organization.name}/keys")
      |> json_response(404)

      build_conn()
      |> put_req_header("authorization", "wrong")
      |> get("/api/orgs/#{c.organization.name}/keys")
      |> json_response(401)
    end
  end

  describe "POST /api/keys" do
    test "create api key", c do
      body = %{name: "macbook"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", body)

      assert conn.status == 201
      key = Repo.one!(Key.get(c.eric, "macbook"))
      assert [%KeyPermission{domain: "api"}] = key.permissions

      log = Repo.one!(from(a in AuditLog, where: a.action == "key.generate"))
      assert log.user_id == c.eric.id
      assert log.action == "key.generate"
      assert %{"name" => "macbook"} = log.params
      assert [request_id] = get_resp_header(conn, "x-request-id")
      assert log.request_id == request_id
    end

    test "bounds the key name in codepoints", c do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", %{name: codepoints_string(256)})

      assert json_response(conn, 422)["errors"]["name"] == "should be at most 255 character(s)"
      refute Repo.exists?(from(a in AuditLog, where: a.action == "key.generate"))

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", %{name: codepoints_string(255)})

      assert conn.status == 201
      assert Repo.one!(Key.get(c.eric, codepoints_string(255)))
    end

    test "create key without authentication returns 401" do
      body = %{name: "macbook"}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/keys", body)

      body = json_response(conn, 401)
      assert body["message"] == "missing authentication information"
    end

    test "create user repository key is not allowed", c do
      body = %{
        name: "macbook",
        permissions: [%{domain: "repository", resource: c.organization.name}]
      }

      result =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", body)
        |> json_response(422)

      assert result["errors"]["permissions"]["domain"] ==
               "user keys cannot have repository permissions, generate an organization key instead"

      refute Repo.one(Key.get(c.eric, "macbook"))
    end

    test "an API key cannot create a key", c do
      key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", key.user_secret)
        |> post("/api/keys", %{name: "macbook"})

      message = json_response(conn, 403)["message"]
      assert message =~ "API keys cannot create API keys"
      assert message =~ "/dashboard/keys"
      refute Repo.one(Key.get(c.eric, "macbook"))
      refute Repo.exists?(from(a in AuditLog, where: a.action == "key.generate"))
    end

    test "a token exchanged for an API key cannot create a key", c do
      key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()
      client = insert(:oauth_client)

      %{"access_token" => access_token} =
        build_conn()
        |> post("/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api"
        })
        |> json_response(200)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> post("/api/keys", %{name: "macbook"})

      assert json_response(conn, 403)["message"] =~ "API keys cannot create API keys"
      refute Repo.one(Key.get(c.eric, "macbook"))
    end

    test "create organization repository key", c do
      admin = insert(:user_with_tfa)
      insert(:organization_user, organization: c.organization, user: admin, role: "admin")

      body = %{
        name: "macbook",
        permissions: [%{domain: "repository", resource: c.organization.name}]
      }

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> test_oauth_login(admin)
      |> post("/api/orgs/#{c.organization.name}/keys", body)
      |> json_response(201)

      key = Repo.one!(Key.get(c.organization, "macbook"))
      repo_name = c.organization.name
      assert [%KeyPermission{domain: "repository", resource: ^repo_name}] = key.permissions
    end

    test "create repository key for unknown repository is not allowed", c do
      body = %{
        name: "macbook",
        permissions: [%{domain: "repository", resource: "SOME_UNKNOWN_REPO"}]
      }

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> test_oauth_login(c.eric)
      |> post("/api/keys", body)
      |> json_response(422)

      refute Repo.one(Key.get(c.eric, "macbook"))
    end

    test "create api key with future revoke_at", c do
      revoke_at =
        DateTime.utc_now()
        |> DateTime.add(30, :day)
        |> DateTime.truncate(:second)
        |> DateTime.to_iso8601()

      body = %{name: "expiring", revoke_at: revoke_at}

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", body)

      assert conn.status == 201
      response = json_response(conn, 201)
      assert response["revoke_at"]

      key = Repo.one!(Key.get(c.eric, "expiring"))
      assert key.revoke_at != nil
    end

    test "create api key with past revoke_at returns 422", c do
      revoke_at =
        DateTime.utc_now()
        |> DateTime.add(-1, :day)
        |> DateTime.truncate(:second)
        |> DateTime.to_iso8601()

      body = %{name: "expired", revoke_at: revoke_at}

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> test_oauth_login(c.eric)
      |> post("/api/keys", body)
      |> json_response(422)

      refute Repo.one(Key.get(c.eric, "expired"))
    end

    test "create user repositories key is not allowed", c do
      body = %{name: "macbook", permissions: [%{domain: "repositories"}]}

      result =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", body)
        |> json_response(422)

      assert result["errors"]["permissions"]["domain"] ==
               "user keys cannot have repository permissions, generate an organization key instead"

      refute Repo.one(Key.get(c.eric, "macbook"))
    end

    test "create repositories key with resource returns 422", c do
      body = %{
        name: "macbook",
        permissions: [%{domain: "repositories", resource: "something"}]
      }

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> test_oauth_login(c.eric)
      |> post("/api/keys", body)
      |> json_response(422)

      refute Repo.one(Key.get(c.eric, "macbook"))
    end
  end

  describe "POST /api/orgs/:organization/keys" do
    test "create organization key", c do
      admin = insert(:user_with_tfa)
      insert(:organization_user, organization: c.organization, user: admin, role: "admin")

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(admin)
        |> post("/api/orgs/#{c.organization.name}/keys", %{name: "ci"})

      assert json_response(conn, 201)["name"] == "ci"
      assert Repo.one!(Key.get(c.organization, "ci"))
    end

    test "an organization key cannot create a key", c do
      org_key = Key.build(c.organization, %{name: "computer"}) |> Repo.insert!()

      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", org_key.user_secret)
        |> post("/api/orgs/#{c.organization.name}/keys", %{name: "ci"})

      message = json_response(conn, 403)["message"]
      assert message =~ "API keys cannot create API keys"
      assert message =~ "/dashboard/orgs/#{c.organization.name}"
      assert message =~ "mix hex.organization key #{c.organization.name} generate"
      refute Repo.one(Key.get(c.organization, "ci"))
    end
  end

  describe "GET /api/keys with an OAuth token" do
    test "marks no key as the authing key" do
      user = insert(:user)
      token = oauth_token(user, ["api:read"])
      insert(:key, id: token.id, user: user)

      keys =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token.access_token}")
        |> get("/api/keys")
        |> json_response(200)

      assert [%{"authing_key" => false}] = keys
    end
  end

  describe "POST /api/keys (token format)" do
    test "new key has hex_ prefixed secret and v2 token_format", c do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> test_oauth_login(c.eric)
        |> post("/api/keys", %{name: "mykey"})

      assert conn.status == 201
      body = json_response(conn, 201)
      assert String.starts_with?(body["secret"], "hex_")
      assert body["token_format"] == "v2"
    end

    test "v2 key authenticates with Bearer hex_ prefix", c do
      key = Key.build(c.eric, %{name: "ci"}) |> Repo.insert!()
      assert String.starts_with?(key.user_secret, "hex_")

      build_conn()
      |> put_req_header("authorization", "Bearer " <> key.user_secret)
      |> get("/api/keys")
      |> json_response(200)
    end

    test "whitespace in raw token header is trimmed", c do
      key = Key.build(c.eric, %{name: "ci"}) |> Repo.insert!()

      build_conn()
      |> put_req_header("authorization", " " <> key.user_secret <> " ")
      |> get("/api/keys")
      |> json_response(200)
    end

    test "hex_ key with a wrong checksum is refused as an invalid key" do
      bad_key = "hex_" <> String.duplicate("a", 40)

      for header <- [bad_key, "Bearer " <> bad_key] do
        build_conn()
        |> put_req_header("authorization", header)
        |> get("/api/keys")
        |> json_response(401)
      end
    end
  end

  describe "DELETE /api/keys" do
    test "delete all keys", c do
      key_a = Key.build(c.eric, %{name: "key_a"}) |> Repo.insert!()
      key_b = Key.build(c.eric, %{name: "key_b"}) |> Repo.insert!()

      conn =
        build_conn()
        |> test_oauth_login(c.eric)
        |> delete("/api/keys")

      assert json_response(conn, 200) == nil
      refute Repo.one(Key.get(c.eric, "key_a"))
      refute Repo.one(Key.get(c.eric, "key_b"))

      assert Repo.one(Key.get_revoked(c.eric, "key_a"))
      assert Repo.one(Key.get_revoked(c.eric, "key_b"))

      assert [log_a, log_b] =
               from(a in AuditLog, where: a.action == "key.remove")
               |> Repo.all()
               |> Enum.sort_by(fn %{params: %{"name" => name}} -> name end)

      assert log_a.user_id == c.eric.id
      assert log_a.action == "key.remove"
      key_a_name = key_a.name
      assert %{"name" => ^key_a_name} = log_a.params
      assert log_b.user_id == c.eric.id
      assert log_b.action == "key.remove"
      key_b_name = key_b.name
      assert %{"name" => ^key_b_name} = log_b.params

      conn =
        build_conn()
        |> put_req_header("authorization", key_a.user_secret)
        |> get("/api/keys")

      assert conn.status == 401
      body = JSON.decode!(conn.resp_body)
      assert %{"message" => "API key revoked", "status" => 401} == body
    end

    test "with an OAuth token renders no key", c do
      user = insert(:user_with_tfa)
      token = oauth_token(user, ["api:write"])
      own_key = insert(:key, user: user)
      other_key = insert(:key, id: token.id, user: c.other)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token.access_token}")
        |> put_req_header("x-hex-otp", TFA.time_based_token(hd(user.tfa.apps).secret))
        |> delete("/api/keys")

      assert json_response(conn, 200) == nil
      assert Key.revoked?(Repo.get!(Key, own_key.id))
      refute Key.revoked?(Repo.get!(Key, other_key.id))
    end

    test "with an OAuth token accepts a code from any authenticator app" do
      user = insert(:user_with_tfa)
      [first_app] = user.tfa.apps
      secret = TFA.generate_secret()
      code = TFA.time_based_token(secret)
      audit = test_audit_data(user)

      {:ok, user} =
        Hexpm.Accounts.Users.tfa_add_app(user, "Backup phone", secret, code, audit: audit)

      token = oauth_token(user, ["api:write"])

      for app_secret <- [first_app.secret, secret] do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token.access_token}")
          |> put_req_header("x-hex-otp", TFA.time_based_token(app_secret))
          |> delete("/api/keys")

        assert json_response(conn, 200) == nil
      end

      {:ok, _user} =
        Hexpm.Accounts.Users.tfa_remove_app(user, first_app.id, audit: audit)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token.access_token}")
        |> put_req_header("x-hex-otp", TFA.time_based_token(first_app.secret))
        |> delete("/api/keys")

      assert json_response(conn, 401)["message"] == "Invalid two-factor authentication code"
    end

    test "revoking all keys sends a single consolidated notification", c do
      Key.build(c.eric, %{name: "notif-key-a"}) |> Repo.insert!()
      Key.build(c.eric, %{name: "notif-key-b"}) |> Repo.insert!()

      build_conn()
      |> test_oauth_login(c.eric)
      |> delete("/api/keys")

      user = Hexpm.Repo.preload(c.eric, :emails)
      assert_email_sent(Hexpm.Emails.api_keys_all_revoked(user))
    end

    test "a key cannot revoke keys", c do
      key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()
      Key.build(c.eric, %{name: "macbook"}) |> Repo.insert!()

      message =
        build_conn()
        |> put_req_header("authorization", key.user_secret)
        |> delete("/api/keys")
        |> json_response(403)
        |> Map.fetch!("message")

      assert message =~ "API keys cannot revoke API keys"
      assert message =~ "/dashboard/keys"
      assert Repo.one(Key.get(c.eric, "computer"))
      assert Repo.one(Key.get(c.eric, "macbook"))
      refute Repo.exists?(from(a in AuditLog, where: a.action == "key.remove"))
    end
  end

  describe "GET /api/keys/:name" do
    test "get key", c do
      c.eric
      |> Key.build(%{name: "macbook"})
      |> Repo.insert!()

      conn =
        build_conn()
        |> put_req_header("authorization", key_for(c.eric))
        |> get("/api/keys/macbook")

      assert conn.status == 200
      body = JSON.decode!(conn.resp_body)
      assert body["name"] == "macbook"
      assert body["secret"] == nil
      assert body["url"] =~ "/api/keys/macbook"
      assert body["permissions"] == [%{"domain" => "api", "resource" => nil}]
      refute body["authing_key"]
    end

    test "get key authorizes" do
      build_conn()
      |> get("/api/keys/macbook")
      |> json_response(401)
    end
  end

  describe "DELETE /api/keys/:name" do
    test "delete key", c do
      Key.build(c.eric, %{name: "macbook"}) |> Repo.insert!()
      Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()

      conn =
        build_conn()
        |> test_oauth_login(c.eric)
        |> delete("/api/keys/computer")

      assert conn.status == 200
      body = JSON.decode!(conn.resp_body)
      assert body["name"] == "computer"
      assert body["revoke_at"]
      assert body["updated_at"]
      assert body["inserted_at"]
      refute body["secret"]
      refute body["authing_key"]
      assert Repo.one(Key.get(c.eric, "macbook"))
      refute Repo.one(Key.get(c.eric, "computer"))

      assert Repo.one(Key.get_revoked(c.eric, "computer"))

      log = Repo.one!(from(a in AuditLog, where: a.action == "key.remove"))
      assert log.user_id == c.eric.id
      assert log.action == "key.remove"
      assert %{"name" => "computer"} = log.params
    end

    test "a key cannot revoke a key", c do
      key = Key.build(c.eric, %{name: "current"}) |> Repo.insert!()

      message =
        build_conn()
        |> put_req_header("authorization", key.user_secret)
        |> delete("/api/keys/current")
        |> json_response(403)
        |> Map.fetch!("message")

      assert message =~ "API keys cannot revoke API keys"
      assert Repo.one(Key.get(c.eric, "current"))
      refute Repo.exists?(from(a in AuditLog, where: a.action == "key.remove"))
    end

    test "a token exchanged for a key cannot revoke a key", c do
      key = Key.build(c.eric, %{name: "computer"}) |> Repo.insert!()
      client = insert(:oauth_client)

      %{"access_token" => access_token} =
        build_conn()
        |> post("/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api"
        })
        |> json_response(200)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> delete("/api/keys/computer")

      assert json_response(conn, 403)["message"] =~ "API keys cannot revoke API keys"
      assert Repo.one(Key.get(c.eric, "computer"))
    end
  end

  # The token's id is negative, which neither sequence hands out, so a test can
  # insert a key with the same id without colliding with any other key.
  defp oauth_token(user, scopes) do
    client = insert(:oauth_client)
    session = insert(:oauth_session, user: user, client_id: client.client_id)

    user
    |> Tokens.create_for_user(
      client.client_id,
      scopes,
      "authorization_code",
      "test",
      user_session_id: session.id
    )
    |> Ecto.Changeset.put_change(:id, -System.unique_integer([:positive]))
    |> Repo.insert!()
  end
end
