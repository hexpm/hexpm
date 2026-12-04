defmodule HexpmWeb.API.OAuthControllerTest do
  use HexpmWeb.ConnCase, async: true

  alias Hexpm.{Repo}
  alias Hexpm.OAuth.{DeviceCodes, Client, Clients, Token, Tokens}

  setup do
    # Create test OAuth client
    client_params = %{
      client_id: Clients.generate_client_id(),
      name: "Test OAuth Client",
      client_type: "public",
      allowed_grant_types: ["urn:ietf:params:oauth:grant-type:device_code", "refresh_token"],
      allowed_scopes: ["api", "api:read", "api:write"]
    }

    {:ok, client} =
      Client.build(client_params)
      |> Repo.insert()

    %{client: client}
  end

  describe "POST /api/oauth/device_authorization" do
    test "initiates device authorization with valid client_id", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)

      assert response["device_code"]
      assert response["user_code"]
      assert response["verification_uri"]
      assert response["verification_uri_complete"]
      assert response["expires_in"] in 599..600
      assert response["interval"] == 5

      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response["device_code"])
      assert device_code.scopes == ["api:read", "api:write"]
    end

    test "ignores a refused token in the Authorization header", %{client: client} do
      conn =
        build_conn()
        |> Map.put(:remote_ip, {198, 51, 100, 21})
        |> put_req_header("authorization", "Bearer invalid.jwt.token")
        |> post(~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api"
        })

      assert json_response(conn, 200)["device_code"]
      assert get_resp_header(conn, "x-ratelimit-limit") == ["100"]
    end

    # So clients behind one address don't share its limit
    test "rate limits by the account of a credential that authenticates", %{client: client} do
      conn =
        build_conn()
        |> Map.put(:remote_ip, {198, 51, 100, 22})
        |> put_req_header("authorization", key_for(insert(:user)))
        |> post(~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api"
        })

      assert json_response(conn, 200)["device_code"]
      assert get_resp_header(conn, "x-ratelimit-limit") == ["500"]
    end

    test "handles multiple scopes", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api:read api:write"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)

      # Verify device code was created with correct scopes
      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response["device_code"])
      assert device_code.scopes == ["api:read", "api:write"]
    end

    test "returns error for missing client_id" do
      conn = post(build_conn(), ~p"/api/oauth/device_authorization", %{})

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_client"
    end

    test "returns error for invalid client_id" do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => Ecto.UUID.generate()
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_client"
    end

    test "returns error for unsupported scope", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "invalid_scope"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_scope"
    end

    test "initiates device authorization with name parameter", %{client: client} do
      name = "TestMachine"

      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api",
          "name" => name
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)

      # Verify device code was created with the name
      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response["device_code"])
      assert device_code.name == name
    end

    test "bounds the name in codepoints", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api",
          "name" => codepoints_string(255)
        })

      response = json_response(conn, 200)
      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response["device_code"])
      assert device_code.name == codepoints_string(255)

      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api",
          "name" => codepoints_string(256)
        })

      response = json_response(conn, 400)
      assert response["error"] == "invalid_request"
      assert response["error_description"] == "name should be at most 255 character(s)"
      assert Repo.aggregate(Hexpm.OAuth.DeviceCode, :count) == 1
    end

    test "refuses a package scope containing a tab" do
      {:ok, client} =
        Client.build(%{
          client_id: Clients.generate_client_id(),
          name: "Package OAuth Client",
          client_type: "public",
          allowed_grant_types: ["urn:ietf:params:oauth:grant-type:device_code"],
          allowed_scopes: ["package"]
        })
        |> Repo.insert()

      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "package:acme/x\trepository:victim"
        })

      response = json_response(conn, 400)
      assert response["error"] == "invalid_request"
      assert Repo.aggregate(Hexpm.OAuth.DeviceCode, :count) == 0
    end

    test "returns error for scope as array (malformed JSON)", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => ["api:write"]
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_scope"
    end

    test "returns error for client_id as array (malformed JSON)" do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => ["invalid"],
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_client"
    end

    test "handles name as non-string gracefully", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/device_authorization", %{
          "client_id" => client.client_id,
          "scope" => "api",
          "name" => ["invalid", "name"]
        })

      # Should succeed but ignore the malformed name
      assert json_response(conn, 200)
      response = json_response(conn, 200)

      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response["device_code"])
      assert device_code.name == nil
    end
  end

  describe "POST /api/oauth/token with device_code grant" do
    setup %{client: client} do
      conn =
        build_conn()
        |> Map.put(:scheme, :https)
        |> Map.put(:host, "hex.pm")
        |> Map.put(:port, 443)

      {:ok, response} = DeviceCodes.initiate_device_authorization(conn, client.client_id, ["api"])
      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response.device_code)
      %{device_code: device_code, response: response}
    end

    test "returns authorization_pending for pending device code", %{
      client: client,
      response: response
    } do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "device_code" => response.device_code,
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response_body = json_response(conn, 400)
      assert response_body["error"] == "authorization_pending"
    end

    test "refuses a device authorized by an account deactivated since", %{
      client: client,
      device_code: device_code
    } do
      user = insert(:user)
      {:ok, _} = DeviceCodes.authorize_device(device_code.user_code, user, device_code.scopes)
      deactivate(user)

      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "device_code" => device_code.device_code,
          "client_id" => client.client_id
        })
        |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Account has been deactivated"
    end

    test "returns access token for authorized device code", %{
      client: client,
      device_code: device_code
    } do
      # Authorize the device first
      user = insert(:user)
      {:ok, _} = DeviceCodes.authorize_device(device_code.user_code, user, device_code.scopes)

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "device_code" => device_code.device_code,
          "client_id" => client.client_id
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)

      assert response["access_token"]
      assert response["token_type"] == "bearer"
      assert response["expires_in"] > 0
      assert response["scope"] == "api:read api:write"

      # RFC 6749 section 5.1
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "pragma") == ["no-cache"]
    end

    test "returns error for invalid grant type", %{client: client, response: response} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "invalid",
          "device_code" => response.device_code,
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response_body = json_response(conn, 400)
      assert response_body["error"] == "unsupported_grant_type"
    end

    test "returns error for missing device_code", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response_body = json_response(conn, 400)
      assert response_body["error"] == "invalid_grant"
    end

    test "returns error for invalid device_code", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "device_code" => "invalid_code",
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response_body = json_response(conn, 400)
      assert response_body["error"] == "invalid_grant"
    end

    test "returns error for mismatched client_id", %{response: response} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "device_code" => response.device_code,
          "client_id" => Ecto.UUID.generate()
        })

      assert json_response(conn, 400)
      response_body = json_response(conn, 400)
      assert response_body["error"] == "invalid_client"
    end
  end

  describe "POST /api/oauth/token with refresh_token grant" do
    setup %{client: client} do
      user = insert(:user)

      conn =
        build_conn()
        |> Map.put(:scheme, :https)
        |> Map.put(:host, "hex.pm")
        |> Map.put(:port, 443)

      {:ok, response} = DeviceCodes.initiate_device_authorization(conn, client.client_id, ["api"])
      device_code = Repo.get_by(Hexpm.OAuth.DeviceCode, device_code: response.device_code)

      # Authorize the device to get a token with refresh token
      {:ok, _} = DeviceCodes.authorize_device(device_code.user_code, user, device_code.scopes)

      # Get the token
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:device_code",
          "device_code" => device_code.device_code,
          "client_id" => client.client_id
        })

      token_response = json_response(conn, 200)

      %{
        user: user,
        access_token: token_response["access_token"],
        refresh_token: token_response["refresh_token"]
      }
    end

    test "returns new access token for valid refresh token", %{
      client: client,
      refresh_token: refresh_token
    } do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)

      assert response["access_token"]
      assert response["refresh_token"]
      assert response["token_type"] == "bearer"
      assert response["expires_in"] > 0
      assert response["scope"] == "api:read api:write"

      # New tokens should be different
      refute response["access_token"] == refresh_token
      refute response["refresh_token"] == refresh_token
    end

    # A client renewing a refused access token may still send it
    test "refreshes despite a refused token in the Authorization header", %{
      client: client,
      refresh_token: refresh_token
    } do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer invalid.jwt.token")
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })

      assert json_response(conn, 200)["access_token"]
    end

    test "re-expands repositories scope against current memberships", %{client: client} do
      user = insert(:user)
      org_left = insert(:organization)
      org_user = insert(:organization_user, organization: org_left, user: user)

      {:ok, token} =
        Tokens.create_and_insert_for_user(
          user,
          client.client_id,
          ["api", "repositories"],
          "authorization_code",
          nil,
          with_refresh_token: true
        )

      assert token.granted_scopes == ["api", "repositories"]
      assert "repository:#{org_left.name}" in token.scopes

      org_joined = insert(:organization)
      insert(:organization_user, organization: org_joined, user: user)
      Repo.delete!(org_user)

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => token.refresh_token,
          "client_id" => client.client_id
        })

      response = json_response(conn, 200)
      scopes = String.split(response["scope"], " ")
      assert "repository:#{org_joined.name}" in scopes
      refute "repository:#{org_left.name}" in scopes
    end

    test "refuses a refresh for a deactivated account", %{
      client: client,
      user: user,
      refresh_token: refresh_token
    } do
      deactivate(user)
      tokens = token_count(client)

      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })
        |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Account has been deactivated"
      assert token_count(client) == tokens
    end

    test "returns error for missing refresh_token", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Missing refresh token"
    end

    test "returns error for invalid refresh_token", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => "invalid_token",
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Invalid refresh token"

      assert_received {Hexpm.LogLines, :warning,
                       %{method: "refresh_token", reason: "invalid", path: "/api/oauth/token"}}
    end

    test "returns error for mismatched client_id", %{refresh_token: refresh_token} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => Ecto.UUID.generate()
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_client"
    end

    test "old refresh token becomes invalid after use", %{
      client: client,
      refresh_token: refresh_token
    } do
      # Use the refresh token
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })

      assert json_response(conn, 200)

      # Try to use the old refresh token again
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Refresh token has been revoked"
    end

    test "refuses a refresh once the session is revoked", %{
      client: client,
      refresh_token: refresh_token
    } do
      {:ok, token} = Tokens.lookup(refresh_token, :refresh, validate: false, preload: [])

      {:ok, _revoked} =
        Hexpm.UserSessions.revoke(Repo.get!(Hexpm.UserSession, token.user_session_id))

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })

      response = json_response(conn, 400)
      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Refresh token has been revoked"
      assert_received {Hexpm.LogLines, :warning, %{method: "refresh_token", reason: "revoked"}}
    end

    test "refuses a refresh for a live token whose session is revoked", %{
      client: client,
      refresh_token: refresh_token
    } do
      {:ok, token} = Tokens.lookup(refresh_token, :refresh, validate: false, preload: [])

      # Only the session, which is what a revocation that raced this token into
      # existence leaves behind.
      Repo.get!(Hexpm.UserSession, token.user_session_id)
      |> Ecto.Changeset.change(revoked_at: DateTime.utc_now())
      |> Repo.update!()

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => refresh_token,
          "client_id" => client.client_id
        })

      response = json_response(conn, 400)
      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Session has been revoked"
      assert Repo.get!(Token, token.id).revoked_at == nil

      assert_received {Hexpm.LogLines, :warning,
                       %{method: "refresh_token", reason: "session_revoked"}}
    end

    test "returns error for expired refresh token", %{user: user, client: client} do
      {:ok, session} =
        Hexpm.UserSessions.create_oauth_session(user, client.client_id, audit: audit_data(user))

      # Create a token with an expired refresh token
      token_changeset =
        Tokens.create_for_user(
          user,
          client.client_id,
          ["api:read"],
          "authorization_code",
          "test_code",
          user_session_id: session.id,
          with_refresh_token: true,
          audit: audit_data(user)
        )

      {:ok, token} = Hexpm.Repo.insert(token_changeset)

      # Manually expire the refresh token
      past_time = DateTime.add(DateTime.utc_now(), -3600, :second) |> DateTime.truncate(:second)

      {:ok, _} =
        token
        |> Ecto.Changeset.change(refresh_token_expires_at: past_time)
        |> Hexpm.Repo.update()

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "refresh_token",
          "refresh_token" => token.refresh_token,
          "client_id" => client.client_id
        })

      assert response = json_response(conn, 400)
      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Refresh token has expired"
      assert_received {Hexpm.LogLines, :warning, %{method: "refresh_token", reason: "expired"}}
    end
  end

  describe "POST /api/oauth/token with authorization_code grant" do
    setup do
      user = insert(:user)
      client = insert(:oauth_client)
      verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
      challenge = :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)

      {:ok, auth_code} =
        Hexpm.OAuth.AuthorizationCodes.create_and_insert_for_user(
          user,
          client.client_id,
          hd(client.redirect_uris),
          ["api"],
          code_challenge: challenge
        )

      %{code_user: user, code_client: client, auth_code: auth_code, verifier: verifier}
    end

    test "returns a token for a valid code", %{
      code_client: client,
      auth_code: auth_code,
      verifier: verifier
    } do
      response =
        build_conn()
        |> post(~p"/api/oauth/token", token_params(client, auth_code, verifier))
        |> json_response(200)

      assert response["access_token"]
      assert response["refresh_token"]
      assert Repo.get!(Hexpm.OAuth.AuthorizationCode, auth_code.id).used_at
    end

    test "refuses a second redemption of the same code", %{
      code_client: client,
      auth_code: auth_code,
      verifier: verifier
    } do
      params = token_params(client, auth_code, verifier)

      assert build_conn() |> post(~p"/api/oauth/token", params) |> json_response(200)

      response = build_conn() |> post(~p"/api/oauth/token", params) |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Authorization code expired or already used"
      assert token_count(client) == 1
      assert session_count(client) == 1
    end

    test "returns error for an expired code", %{
      code_client: client,
      auth_code: auth_code,
      verifier: verifier
    } do
      past = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
      auth_code |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()

      response =
        build_conn()
        |> post(~p"/api/oauth/token", token_params(client, auth_code, verifier))
        |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Authorization code expired or already used"
      assert token_count(client) == 0
    end

    test "refuses a code for a deactivated account", %{
      code_user: user,
      code_client: client,
      auth_code: auth_code,
      verifier: verifier
    } do
      deactivate(user)

      response =
        build_conn()
        |> post(~p"/api/oauth/token", token_params(client, auth_code, verifier))
        |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Account has been deactivated"
      assert token_count(client) == 0
    end

    test "returns error for an invalid code verifier", %{
      code_client: client,
      auth_code: auth_code
    } do
      response =
        build_conn()
        |> post(~p"/api/oauth/token", token_params(client, auth_code, "wrong-verifier"))
        |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Invalid code verifier"
      assert Repo.get!(Hexpm.OAuth.AuthorizationCode, auth_code.id).used_at == nil
    end

    defp token_params(client, auth_code, verifier) do
      %{
        "grant_type" => "authorization_code",
        "code" => auth_code.code,
        "client_id" => client.client_id,
        "redirect_uri" => auth_code.redirect_uri,
        "code_verifier" => verifier
      }
    end

    defp token_count(client) do
      Repo.aggregate(from(t in Token, where: t.client_id == ^client.client_id), :count)
    end

    defp session_count(client) do
      Repo.aggregate(
        from(s in Hexpm.UserSession, where: s.client_id == ^client.client_id),
        :count
      )
    end
  end

  describe "POST /api/oauth/revoke" do
    setup do
      user = insert(:user)

      client_params = %{
        client_id: Clients.generate_client_id(),
        name: "Test OAuth Client",
        client_type: "public",
        allowed_grant_types: ["authorization_code"],
        allowed_scopes: ["api", "api:read", "api:write", "repositories"]
      }

      {:ok, client} = Client.build(client_params) |> Repo.insert()

      {:ok, session} =
        Hexpm.UserSessions.create_oauth_session(user, client.client_id, audit: audit_data(user))

      # Create token with refresh token
      token_changeset =
        Tokens.create_for_user(
          user,
          client.client_id,
          ["api:read", "api:write", "repositories"],
          "authorization_code",
          "test_code",
          user_session_id: session.id,
          with_refresh_token: true,
          audit: audit_data(user)
        )

      {:ok, token} = Repo.insert(token_changeset)
      token = Repo.preload(token, :user)

      %{
        revoke_user: user,
        revoke_client: client,
        revoke_token: token,
        revoke_access_token: token.access_token,
        revoke_refresh_token: token.refresh_token
      }
    end

    test "successfully revokes access token", %{
      revoke_client: client,
      revoke_token: token,
      revoke_access_token: access_token
    } do
      params = %{
        token: access_token,
        client_id: client.client_id
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)

      updated_token = Repo.get(Token, token.id)
      assert Tokens.revoked?(updated_token)
    end

    # RFC 7009: revoking a refresh token also revokes what was issued from the
    # same grant. Marking only the row presented left the session and its
    # organization access alive, so a sibling token refreshed straight back into
    # the same scopes.
    test "revoking a refresh token takes the session with it", %{
      revoke_client: client,
      revoke_token: token,
      revoke_refresh_token: refresh_token
    } do
      params = %{
        token: refresh_token,
        client_id: client.client_id
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)

      assert Repo.get(Hexpm.UserSession, token.user_session_id).revoked_at
    end

    test "revoking an access token takes the session with it", %{
      revoke_client: client,
      revoke_token: token,
      revoke_access_token: access_token
    } do
      params = %{
        token: access_token,
        client_id: client.client_id
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)

      assert Tokens.revoked?(Repo.get(Token, token.id))
      assert Repo.get(Hexpm.UserSession, token.user_session_id).revoked_at
    end

    # `mix hex.user deauth` presents the access token, which lives 30 minutes
    # and so is usually expired by then. Revocation still has to find it and end
    # the session; otherwise the 30-day refresh token keeps working.
    test "revoking an expired access token still takes the session with it", %{
      revoke_client: client,
      revoke_token: token
    } do
      expired = expired_token(token, token.jti)

      assert {:error, _} = Tokens.lookup(expired, :access, validate: false)

      build_conn()
      |> post(~p"/api/oauth/revoke", %{token: expired, client_id: client.client_id})
      |> response(200)

      assert Repo.get(Hexpm.UserSession, token.user_session_id).revoked_at
    end

    test "revoking an expired refresh token still takes the session with it", %{
      revoke_client: client,
      revoke_token: token
    } do
      expired = expired_token(token, token.refresh_jti)

      assert {:error, _} = Tokens.lookup(expired, :refresh, validate: false)

      build_conn()
      |> post(~p"/api/oauth/revoke", %{token: expired, client_id: client.client_id})
      |> response(200)

      assert Repo.get(Hexpm.UserSession, token.user_session_id).revoked_at
    end

    test "revoking a token that belongs to no session marks the token", %{
      revoke_user: user,
      revoke_client: client
    } do
      {:ok, token} =
        user
        |> Tokens.create_for_user(client.client_id, ["api:read"], "client_credentials")
        |> Repo.insert()

      assert token.user_session_id == nil

      build_conn()
      |> post(~p"/api/oauth/revoke", %{
        token: token.access_token,
        client_id: client.client_id
      })
      |> response(200)

      assert Tokens.revoked?(Repo.get(Token, token.id))
    end

    test "returns 200 OK for invalid token (security per RFC 7009)", %{
      revoke_client: client
    } do
      params = %{
        token: "invalid_token_value",
        client_id: client.client_id
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)
    end

    test "returns 200 OK for invalid client_id (security per RFC 7009)", %{
      revoke_token: token,
      revoke_access_token: access_token
    } do
      params = %{
        token: access_token,
        client_id: Ecto.UUID.generate()
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)

      updated_token = Repo.get(Token, token.id)
      refute Tokens.revoked?(updated_token)
    end

    test "does not revoke a client's token without its client_id", %{
      revoke_token: token,
      revoke_access_token: access_token
    } do
      build_conn()
      |> post(~p"/api/oauth/revoke", %{token: access_token})
      |> response(200)

      refute Tokens.revoked?(Repo.get(Token, token.id))
    end

    test "returns 200 OK for missing parameters" do
      params = %{}

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)
    end

    test "returns 200 OK for missing token parameter", %{revoke_client: client} do
      params = %{client_id: client.client_id}

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)
    end

    test "returns 200 OK for missing client_id parameter", %{
      revoke_access_token: access_token
    } do
      params = %{token: access_token}

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)
    end

    test "handles revocation of already revoked token", %{
      revoke_client: client,
      revoke_token: token,
      revoke_access_token: access_token
    } do
      {:ok, _} = Tokens.revoke(token)

      params = %{
        token: access_token,
        client_id: client.client_id
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)
    end

    test "handles token from different client", %{
      revoke_token: token,
      revoke_access_token: access_token
    } do
      other_client_params = %{
        client_id: Clients.generate_client_id(),
        name: "Other OAuth Client",
        client_type: "public",
        allowed_grant_types: ["authorization_code"],
        allowed_scopes: ["api:read"]
      }

      {:ok, other_client} = Client.build(other_client_params) |> Repo.insert()

      params = %{
        token: access_token,
        client_id: other_client.client_id
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)

      updated_token = Repo.get(Token, token.id)
      refute Tokens.revoked?(updated_token)
    end

    test "supports token_type_hint parameter (optional per RFC 7009)", %{
      revoke_client: client,
      revoke_token: token,
      revoke_access_token: access_token
    } do
      params = %{
        token: access_token,
        client_id: client.client_id,
        token_type_hint: "access_token"
      }

      build_conn()
      |> post(~p"/api/oauth/revoke", params)
      |> response(200)

      updated_token = Repo.get(Token, token.id)
      assert Tokens.revoked?(updated_token)
    end
  end

  describe "POST /api/oauth/token with client_credentials grant" do
    setup do
      user = insert(:user_with_tfa)

      # Create API key for the user
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(user, %{name: "test-key"}, audit: audit_data(user))

      client_params = %{
        client_id: Clients.generate_client_id(),
        name: "Test OAuth Client",
        client_type: "public",
        allowed_grant_types: ["client_credentials"],
        allowed_scopes: ["api", "api:read", "api:write", "repositories"]
      }

      {:ok, client} = Client.build(client_params) |> Repo.insert()

      %{
        user: user,
        api_key: key.user_secret,
        client: client
      }
    end

    test "returns access token for valid API key", %{
      client: client,
      api_key: api_key
    } do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)

      assert response["access_token"]
      assert response["token_type"] == "bearer"
      assert response["expires_in"] > 0
      assert response["scope"] == "api"
      # No refresh token for client_credentials
      refute response["refresh_token"]
    end

    test "returns access token without a client_id", %{api_key: api_key} do
      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_secret" => api_key,
          "scope" => "api"
        })
        |> json_response(200)

      {:ok, token} =
        Tokens.lookup(response["access_token"], :access, preload: [:user_session])

      assert token.client_id == nil
      assert token.user_session.client_id == nil

      build_conn()
      |> put_req_header("authorization", "Bearer #{response["access_token"]}")
      |> get(~p"/api/users/me")
      |> json_response(200)
    end

    test "revokes a token issued without a client_id", %{api_key: api_key} do
      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_secret" => api_key,
          "scope" => "api"
        })
        |> json_response(200)

      build_conn()
      |> post(~p"/api/oauth/revoke", %{"token" => response["access_token"]})
      |> response(200)

      build_conn()
      |> put_req_header("authorization", "Bearer #{response["access_token"]}")
      |> get(~p"/api/users/me")
      |> json_response(401)
    end

    test "refuses an unknown client_id", %{api_key: api_key} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => Clients.generate_client_id(),
          "client_secret" => api_key,
          "scope" => "api"
        })

      assert json_response(conn, 400)["error"] == "invalid_client"
    end

    test "refuses a hex_ key with a wrong checksum as an invalid client", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => "hex_" <> String.duplicate("a", 40),
          "scope" => "api"
        })

      assert json_response(conn, 400)["error"] == "invalid_client"
    end

    test "revoking the API key refuses the token it minted", %{
      client: client,
      api_key: api_key,
      user: user
    } do
      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api"
        })
        |> json_response(200)

      access_token = response["access_token"]

      build_conn()
      |> put_req_header("authorization", "Bearer #{access_token}")
      |> get(~p"/api/users/me")
      |> json_response(200)

      key = Hexpm.Accounts.Keys.get(user, "test-key")
      {:ok, _} = Hexpm.Accounts.Keys.revoke(key, audit: audit_data(user))

      build_conn()
      |> put_req_header("authorization", "Bearer #{access_token}")
      |> get(~p"/api/users/me")
      |> json_response(401)
    end

    test "revoking every API key refuses the tokens they minted", %{
      client: client,
      api_key: api_key,
      user: user
    } do
      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api"
        })
        |> json_response(200)

      access_token = response["access_token"]

      {:ok, _} = Hexpm.Accounts.Keys.revoke_all(user, audit: audit_data(user))

      build_conn()
      |> put_req_header("authorization", "Bearer #{access_token}")
      |> get(~p"/api/users/me")
      |> json_response(401)
    end

    test "revoking an organization key revokes the token it minted", %{client: client} do
      org = insert(:organization)

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(org, %{name: "ci"}, audit: audit_data(org.user))

      build_conn()
      |> post(~p"/api/oauth/token", %{
        "grant_type" => "client_credentials",
        "client_id" => client.client_id,
        "client_secret" => key.user_secret,
        "scope" => "api"
      })
      |> json_response(200)

      token = Repo.one!(Ecto.Query.from(t in Token, where: t.organization_id == ^org.id))
      refute Tokens.revoked?(token)

      {:ok, _} = Hexpm.Accounts.Keys.revoke(key, audit: audit_data(org.user))

      assert Tokens.revoked?(Repo.get!(Token, token.id))
      assert Repo.get!(Hexpm.UserSession, token.user_session_id).revoked_at
    end

    test "creates session with access token expiration", %{
      client: client,
      api_key: api_key,
      user: user
    } do
      earliest_expires_at = DateTime.add(DateTime.utc_now(), 30 * 60, :second)

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api"
        })

      assert json_response(conn, 200)

      # Verify session was created with short expiration
      sessions = Hexpm.UserSessions.all_for_user(user)
      assert length(sessions) == 1
      [session] = sessions

      latest_expires_at = DateTime.add(DateTime.utc_now(), 30 * 60, :second)
      assert DateTime.compare(session.expires_at, earliest_expires_at) in [:eq, :gt]
      assert DateTime.compare(session.expires_at, latest_expires_at) in [:eq, :lt]
    end

    test "returns error for missing client_secret", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_request"
    end

    test "returns error for invalid client_id", %{api_key: api_key} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => Ecto.UUID.generate(),
          "client_secret" => api_key,
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_client"
    end

    test "returns error for invalid API key", %{client: client} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => "invalid_key",
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_client"

      assert_received {Hexpm.LogLines, :warning,
                       %{method: "api_key", reason: "invalid", path: "/api/oauth/token"}}
    end

    test "returns error for a revoked API key", %{client: client, user: user} do
      key = insert(:key, user: user, revoke_at: ~N[2018-01-01 00:00:00])

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api"
        })

      assert json_response(conn, 400)["error"] == "invalid_client"

      key_id = key.id
      user_id = user.id

      assert_received {Hexpm.LogLines, :warning,
                       %{method: "api_key", reason: "revoked", key_id: ^key_id, user_id: ^user_id}}
    end

    test "refuses the API key of a deactivated account", %{
      client: client,
      user: user,
      api_key: api_key
    } do
      deactivate(user)

      response =
        build_conn()
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api"
        })
        |> json_response(400)

      assert response["error"] == "invalid_grant"
      assert response["error_description"] == "Account has been deactivated"
      assert token_count(client) == 0

      user_id = user.id

      assert_received {Hexpm.LogLines, :warning,
                       %{method: "api_key", reason: "deactivated", user_id: ^user_id}}
    end

    test "returns error for unauthorized grant type", %{api_key: api_key} do
      # Create client that doesn't support client_credentials
      client_params = %{
        client_id: Clients.generate_client_id(),
        name: "Limited OAuth Client",
        client_type: "public",
        allowed_grant_types: ["authorization_code"],
        allowed_scopes: ["api"]
      }

      {:ok, client} = Client.build(client_params) |> Repo.insert()

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "unauthorized_client"
    end

    test "returns error for invalid scope", %{client: client, api_key: api_key} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "invalid_scope"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_scope"
    end

    test "supports custom name parameter", %{
      client: client,
      api_key: api_key,
      user: user
    } do
      name = "Custom Client Name"

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api",
          "name" => name
        })

      assert json_response(conn, 200)

      # Verify session was created with the custom name
      sessions = Hexpm.UserSessions.all_for_user(user)
      [session] = sessions
      assert session.name == name
    end

    test "enforces session limit of 5 per user", %{
      client: client,
      api_key: api_key,
      user: user
    } do
      # Create 5 sessions via client credentials
      for i <- 1..5 do
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api",
          "name" => "Session #{i}"
        })
      end

      # Verify we have 5 sessions
      assert Hexpm.UserSessions.count_for_user(user) == 5

      # Create a 6th session
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api",
          "name" => "Session 6"
        })

      assert json_response(conn, 200)

      # Verify we still only have 5 sessions (oldest was revoked)
      assert Hexpm.UserSessions.count_for_user(user) == 5
    end

    test "doesn't revoke the user's browser and OAuth sessions", %{
      client: client,
      api_key: api_key,
      user: user
    } do
      browser = test_login(build_conn(), user)

      {:ok, session} =
        Hexpm.UserSessions.create_oauth_session(user, client.client_id, audit: audit_data(user))

      {:ok, token} =
        Tokens.create_and_insert_for_user(
          user,
          client.client_id,
          ["api"],
          "urn:ietf:params:oauth:grant-type:device_code",
          "device_code:1",
          user_session_id: session.id
        )

      for _ <- 1..6 do
        conn =
          post(build_conn(), ~p"/api/oauth/token", %{
            "grant_type" => "client_credentials",
            "client_id" => client.client_id,
            "client_secret" => api_key,
            "scope" => "api"
          })

        assert json_response(conn, 200)
      end

      assert get(browser, ~p"/dashboard/keys").status == 200
      assert {:ok, _token} = Tokens.lookup(token.access_token, :access)
    end

    test "expands 'repositories' scope for API key with generic repositories permission", %{
      client: client,
      user: user
    } do
      org = insert(:organization)
      insert(:organization_user, organization: org, user: user)

      key =
        insert(:key, user: user, permissions: [build(:key_permission, domain: "repositories")])

      api_key = key.user_secret

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      # Should include all repositories the user has access to
      scopes = String.split(response["scope"], " ")
      assert "repository:#{org.name}" in scopes
    end

    test "expands 'repositories' scope for API key with specific repository permission", %{
      client: client,
      user: user
    } do
      org = insert(:organization)
      insert(:organization_user, organization: org, user: user)

      key =
        insert(:key,
          user: user,
          permissions: [build(:key_permission, domain: "repository", resource: org.name)]
        )

      api_key = key.user_secret

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      assert response["scope"] == "repository:#{org.name}"
    end

    test "constrains 'repositories' expansion to API key's specific repository permissions", %{
      client: client,
      user: user
    } do
      org1 = insert(:organization)
      org2 = insert(:organization)
      insert(:organization_user, organization: org1, user: user)
      insert(:organization_user, organization: org2, user: user)

      # API key only has access to org1, not org2
      key =
        insert(:key,
          user: user,
          permissions: [build(:key_permission, domain: "repository", resource: org1.name)]
        )

      api_key = key.user_secret

      # Request "repositories" scope - should only expand to org1, not org2
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      # Should only expand to org1, not org2
      assert response["scope"] == "repository:#{org1.name}"
    end

    test "constrains to multiple specific repositories when key has multiple permissions", %{
      client: client,
      user: user
    } do
      org1 = insert(:organization)
      org2 = insert(:organization)
      org3 = insert(:organization)
      insert(:organization_user, organization: org1, user: user)
      insert(:organization_user, organization: org2, user: user)
      insert(:organization_user, organization: org3, user: user)

      # API key has access to org1 and org2, but not org3
      key =
        insert(:key,
          user: user,
          permissions: [
            build(:key_permission, domain: "repository", resource: org1.name),
            build(:key_permission, domain: "repository", resource: org2.name)
          ]
        )

      api_key = key.user_secret

      # Request "repositories" scope - should expand to org1 and org2, not org3
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      # Should expand to both org1 and org2
      scopes = String.split(response["scope"], " ")
      assert "repository:#{org1.name}" in scopes
      assert "repository:#{org2.name}" in scopes
      refute "repository:#{org3.name}" in scopes
      assert length(scopes) == 2
    end

    test "supports mixed scopes with repositories", %{
      client: client,
      user: user
    } do
      org = insert(:organization)
      insert(:organization_user, organization: org, user: user)

      key =
        insert(:key,
          user: user,
          permissions: [
            build(:key_permission, domain: "api"),
            build(:key_permission, domain: "repositories")
          ]
        )

      api_key = key.user_secret

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "api repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      # Should include api scope and all repository scopes
      scopes = String.split(response["scope"], " ")
      assert "api" in scopes
      assert "repository:#{org.name}" in scopes
    end

    test "returns error when api:read key requests 'api' scope (CVE-2026-21621)", %{
      user: user,
      client: client
    } do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "read_only_key", permissions: [%{domain: "api", resource: "read"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_scope"
    end

    test "succeeds when api:read key requests 'api:read' scope", %{user: user, client: client} do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "read_only_key", permissions: [%{domain: "api", resource: "read"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api:read"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["scope"] == "api:read"
    end

    test "returns error when api:read key requests 'api:write' scope", %{
      user: user,
      client: client
    } do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "read_only_key", permissions: [%{domain: "api", resource: "read"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api:write"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_scope"
    end

    test "succeeds when api:write key requests 'api:write' scope", %{user: user, client: client} do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "write_key", permissions: [%{domain: "api", resource: "write"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api:write"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["scope"] == "api:write"
    end

    test "succeeds when api:write key requests 'api:read' scope (write implies read)", %{
      user: user,
      client: client
    } do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "write_key", permissions: [%{domain: "api", resource: "write"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api:read"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["scope"] == "api:read"
    end

    test "returns error when api:write key requests 'api' scope", %{user: user, client: client} do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "write_key", permissions: [%{domain: "api", resource: "write"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api"
        })

      assert json_response(conn, 400)
      response = json_response(conn, 400)
      assert response["error"] == "invalid_scope"
    end

    test "succeeds when full api key (resource: nil) requests 'api' scope", %{
      user: user,
      client: client
    } do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "full_api_key", permissions: [%{domain: "api"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "api"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["scope"] == "api"
    end

    test "succeeds when api-only key requests 'repositories' scope", %{
      user: user,
      client: client
    } do
      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          user,
          %{name: "api_only_key", permissions: [%{domain: "api"}]},
          audit: audit_data(user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
    end

    test "refuses a personal 'repositories' key naming an organization it cannot reach", %{
      user: user,
      client: client
    } do
      other = insert(:organization)

      key =
        insert(:key,
          user: user,
          name: "all_repos",
          permissions: [build(:key_permission, domain: "repositories")]
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repository:#{other.name}"
        })

      assert json_response(conn, 400)["error"] == "invalid_scope"
    end

    test "refuses an organization 'repositories' key naming another organization", %{
      client: client
    } do
      org = insert(:organization)
      other = insert(:organization)

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          org,
          %{name: "all_repos", permissions: [%{domain: "repositories"}]},
          audit: audit_data(org.user)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repository:#{other.name}"
        })

      assert json_response(conn, 400)["error"] == "invalid_scope"
    end

    test "allows a personal 'repositories' key naming an organization it is a member of", %{
      user: user,
      client: client
    } do
      org = insert(:organization)
      insert(:organization_user, organization: org, user: user)

      key =
        insert(:key,
          user: user,
          name: "all_repos",
          permissions: [build(:key_permission, domain: "repositories")]
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repository:#{org.name}"
        })

      assert json_response(conn, 200)["scope"] == "repository:#{org.name}"
    end

    test "succeeds for organization key requesting 'repositories' scope", %{client: client} do
      org = insert(:organization)

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          org,
          %{name: "org_key", permissions: [%{domain: "repository", resource: org.name}]},
          audit: audit_data(org)
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      assert response["scope"] == "repository:#{org.name}"
    end

    test "org key creates session with organization_id", %{client: client} do
      org = insert(:organization)

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          org,
          %{name: "org_key", permissions: [%{domain: "repository", resource: org.name}]},
          audit: audit_data(org)
        )

      post(build_conn(), ~p"/api/oauth/token", %{
        "grant_type" => "client_credentials",
        "client_id" => client.client_id,
        "client_secret" => key.user_secret,
        "scope" => "repositories"
      })

      session =
        Hexpm.Repo.one(
          from(s in Hexpm.UserSession,
            where: s.organization_id == ^org.id,
            order_by: [desc: s.inserted_at],
            limit: 1
          )
        )

      assert session
      assert session.organization_id == org.id
      assert is_nil(session.user_id)
    end

    test "org key creates token with organization_id", %{client: client} do
      org = insert(:organization)

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          org,
          %{name: "org_key", permissions: [%{domain: "repository", resource: org.name}]},
          audit: audit_data(org)
        )

      post(build_conn(), ~p"/api/oauth/token", %{
        "grant_type" => "client_credentials",
        "client_id" => client.client_id,
        "client_secret" => key.user_secret,
        "scope" => "repositories"
      })

      token =
        Hexpm.Repo.one(
          from(t in Hexpm.OAuth.Token,
            where: t.organization_id == ^org.id,
            order_by: [desc: t.inserted_at],
            limit: 1
          )
        )

      assert token
      assert token.organization_id == org.id
      assert is_nil(token.user_id)
    end

    test "enforces session limit for org key exchanges", %{client: client} do
      org = insert(:organization, billing_seats: 1)

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          org,
          %{name: "org_key", permissions: [%{domain: "repository", resource: org.name}]},
          audit: audit_data(org)
        )

      # Create max_sessions (5) sessions
      for _ <- 1..5 do
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })
      end

      # 6th should succeed but oldest should be revoked
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)

      active_count =
        Hexpm.Repo.one(
          from(s in Hexpm.UserSession,
            where:
              s.organization_id == ^org.id and is_nil(s.revoked_at) and
                (is_nil(s.expires_at) or s.expires_at > ^DateTime.utc_now()),
            select: count(s.id)
          )
        )

      assert active_count == 5
    end

    test "succeeds for legacy org key without virtual user", %{client: client} do
      # Create org without a virtual user (legacy scenario)
      org =
        Hexpm.Repo.insert!(%Hexpm.Accounts.Organization{
          name: "legacy_org_#{System.unique_integer([:positive])}",
          billing_active: true,
          trial_end: ~U[2020-01-01T00:00:00.000000Z]
        })

      # Create a repository for the org (required for key creation)
      Hexpm.Repo.insert!(%Hexpm.Repository.Repository{
        name: org.name,
        organization_id: org.id
      })

      {:ok, %{key: key}} =
        Hexpm.Accounts.Keys.create(
          org,
          %{name: "legacy_key", permissions: [%{domain: "repository", resource: org.name}]},
          audit: %{
            user: org,
            auth_credential: nil,
            user_agent: "TEST",
            remote_ip: "127.0.0.1"
          }
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      response = json_response(conn, 200)
      assert response["access_token"]
      assert response["scope"] == "repository:#{org.name}"
    end

    test "user key with repository permissions warns about deprecation", %{
      client: client,
      user: user
    } do
      org = insert(:organization)
      insert(:organization_user, organization: org, user: user)

      key =
        insert(:key, user: user, permissions: [build(:key_permission, domain: "repositories")])

      date = Application.fetch_env!(:hexpm, :user_repository_keys_disable_date)

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)

      assert get_resp_header(conn, "x-hex-message") == [
               "\"User API keys with repository permissions are deprecated and will stop " <>
                 "working on #{date}. Use mix hex.user auth for development or an organization " <>
                 "key (mix hex.organization key ORGANIZATION generate) for CI\";level=warn"
             ]
    end

    test "user key with repository permissions does not warn Hex 2.4", %{
      client: client,
      user: user
    } do
      key =
        insert(:key, user: user, permissions: [build(:key_permission, domain: "repositories")])

      conn =
        build_conn()
        |> put_req_header(
          "user-agent",
          "hex_core/0.11.0 hex/2.4.2 (elixir/1.18.4) (OTP/27) (erts/15.2)"
        )
        |> post(~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      assert get_resp_header(conn, "x-hex-message") == []
    end

    test "organization key does not warn about deprecation", %{client: client} do
      org = insert(:organization)

      key =
        insert(:key,
          organization: org,
          permissions: [build(:key_permission, domain: "repository", resource: org.name)]
        )

      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => key.user_secret,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      assert get_resp_header(conn, "x-hex-message") == []
    end

    test "user api key does not warn about deprecation", %{client: client, api_key: api_key} do
      conn =
        post(build_conn(), ~p"/api/oauth/token", %{
          "grant_type" => "client_credentials",
          "client_id" => client.client_id,
          "client_secret" => api_key,
          "scope" => "repositories"
        })

      assert json_response(conn, 200)
      assert get_resp_header(conn, "x-hex-message") == []
    end
  end

  describe "POST /api/oauth/revoke_by_hash" do
    setup do
      user = insert(:user)

      client_params = %{
        client_id: Clients.generate_client_id(),
        name: "Test OAuth Client",
        client_type: "public",
        allowed_grant_types: ["authorization_code"],
        allowed_scopes: ["api", "api:read", "api:write"]
      }

      {:ok, client} = Client.build(client_params) |> Repo.insert()

      {:ok, session} =
        Hexpm.UserSessions.create_oauth_session(user, client.client_id, audit: audit_data(user))

      token_changeset =
        Tokens.create_for_user(
          user,
          client.client_id,
          ["api:read"],
          "authorization_code",
          "test_code",
          user_session_id: session.id,
          with_refresh_token: true
        )

      {:ok, token} = Repo.insert(token_changeset)

      %{
        hash_user: user,
        hash_client: client,
        hash_session: session,
        hash_token: token,
        hash_refresh_token: token.refresh_token,
        hash_refresh_token_hash: token.refresh_token_hash
      }
    end

    test "successfully revokes session using valid hash", %{
      hash_user: user,
      hash_session: session,
      hash_token: token,
      hash_refresh_token_hash: hash
    } do
      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{token_hash: hash})
      |> response(200)

      updated_token = Repo.get(Token, token.id)
      updated_session = Repo.get(Hexpm.UserSession, session.id)

      assert Tokens.revoked?(updated_token)
      assert updated_session.revoked_at
      assert Hexpm.UserSessions.all_for_user(user) == []
    end

    test "revokes the current token when given a rotated token hash", %{
      hash_client: client,
      hash_token: token,
      hash_refresh_token_hash: hash
    } do
      token = Repo.preload(token, :user)

      {:ok, current_token} =
        Tokens.revoke_and_create_token(
          token,
          client.client_id,
          token.granted_scopes,
          "refresh_token",
          token.refresh_token,
          with_refresh_token: true,
          user_session_id: token.user_session_id
        )

      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{token_hash: hash})
      |> response(200)

      assert Repo.get(Token, current_token.id) |> Tokens.revoked?()
      assert Repo.get(Hexpm.UserSession, token.user_session_id).revoked_at
    end

    test "accepts uppercase hash", %{hash_token: token, hash_refresh_token_hash: hash} do
      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{token_hash: String.upcase(hash)})
      |> response(200)

      updated_token = Repo.get(Token, token.id)
      assert Tokens.revoked?(updated_token)
    end

    test "returns 200 OK for invalid hash (security per RFC 7009)" do
      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{token_hash: "invalid_hash_value"})
      |> response(200)
    end

    test "returns 200 OK for missing token_hash parameter" do
      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{})
      |> response(200)
    end

    test "returns 200 OK for empty token_hash parameter" do
      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{token_hash: ""})
      |> response(200)
    end

    test "revokes the session for an already revoked token", %{
      hash_session: session,
      hash_token: token,
      hash_refresh_token_hash: hash
    } do
      {:ok, _} = Tokens.revoke(token)

      build_conn()
      |> post(~p"/api/oauth/revoke_by_hash", %{token_hash: hash})
      |> response(200)

      assert Repo.get(Hexpm.UserSession, session.id).revoked_at
    end

    test "hash is computed correctly for new tokens", %{hash_refresh_token: refresh_token} do
      expected_hash = :crypto.hash(:sha256, refresh_token) |> Base.encode16(case: :lower)
      token = Repo.get_by(Token, refresh_token_hash: expected_hash)
      assert token != nil
    end
  end

  # A token carrying the row's jti but an expiry in the past, signed with
  # hexpm's key, as a stored token becomes over time.
  defp expired_token(token, jti) do
    signer =
      Joken.Signer.create("ES256", %{"pem" => Application.get_env(:hexpm, :jwt_signing_key)})

    now = System.system_time(:second)

    claims = %{
      "iss" => "hexpm",
      "aud" => "hexpm:api",
      "sub" => "user:#{token.user.username}",
      "jti" => jti,
      "iat" => now - 100,
      "nbf" => now - 100,
      "exp" => now - 10,
      "scope" => "api:read api:write repositories"
    }

    {:ok, jwt, _} = Joken.generate_and_sign(%{}, claims, signer)
    jwt
  end

  defp deactivate(user) do
    user
    |> Ecto.Changeset.change(deactivated_at: DateTime.utc_now())
    |> Repo.update!()
  end
end
