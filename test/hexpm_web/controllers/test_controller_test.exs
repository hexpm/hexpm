defmodule HexpmWeb.TestControllerTest do
  use HexpmWeb.ConnCase

  test "GET /repo/names returns stored object" do
    Hexpm.Store.put(:repo_bucket, "names", "DATA", [])
    conn = get(build_conn(), "/repo/names")
    assert response(conn, 200) == "DATA"
  end

  test "GET /repo/versions returns stored object" do
    Hexpm.Store.put(:repo_bucket, "versions", "DATA", [])
    conn = get(build_conn(), "/repo/versions")
    assert response(conn, 200) == "DATA"
  end

  test "GET /repo/installs/hex-1.x.csv returns 200" do
    conn = get(build_conn(), "/repo/installs/hex-1.x.csv")
    assert conn.status == 200
  end

  test "GET /repo/packages/:package returns stored object" do
    Hexpm.Store.put(:repo_bucket, "packages/foo", "PKG", [])
    conn = get(build_conn(), "/repo/packages/foo")
    assert response(conn, 200) == "PKG"
  end

  test "GET /repo/repos/:repository/packages/:package returns stored object" do
    Hexpm.Store.put(:repo_bucket, "repos/acme/packages/foo", "PKG", [])
    conn = get(build_conn(), "/repo/repos/acme/packages/foo")
    assert response(conn, 200) == "PKG"
  end

  test "GET /repo/tarballs/:ball returns stored object" do
    Hexpm.Store.put(:repo_bucket, "tarballs/foo-1.0.0.tar", "TARBALL", [])
    conn = get(build_conn(), "/repo/tarballs/foo-1.0.0.tar")
    assert response(conn, 200) == "TARBALL"
  end

  test "GET /repo/repos/:repository/tarballs/:ball returns stored object" do
    Hexpm.Store.put(:repo_bucket, "repos/acme/tarballs/foo-1.0.0.tar", "TARBALL", [])
    conn = get(build_conn(), "/repo/repos/acme/tarballs/foo-1.0.0.tar")
    assert response(conn, 200) == "TARBALL"
  end

  test "GET /repo/repos/:repository/policies/:name returns stored object" do
    Hexpm.Store.put(:repo_bucket, "repos/acme/policies/strict-prod", "POLICY", [])
    conn = get(build_conn(), "/repo/repos/acme/policies/strict-prod")
    assert response(conn, 200) == "POLICY"
  end

  test "GET /repo/repos/:repository/policies/:name returns 404 when missing" do
    conn = get(build_conn(), "/repo/repos/acme/policies/missing")
    assert response(conn, 404) == ""
  end

  test "POST /api/user creates a user and returns 201" do
    username = "user_" <> Fake.sequence(:package)

    conn =
      json_post(build_conn(), "/api/user", %{
        "username" => username,
        "email" => "#{username}@example.com",
        "password" => "hunter42"
      })

    assert conn.status == 201
    user = Hexpm.Accounts.Users.get(username, [:emails])
    assert [%{email: email}] = user.emails
    assert email == "#{username}@example.com"
  end

  test "POST /api/user enables two-factor authentication with the given secret" do
    username = "user_" <> Fake.sequence(:package)
    secret = Hexpm.Accounts.TFA.generate_secret()

    conn =
      json_post(build_conn(), "/api/user", %{
        "username" => username,
        "email" => "#{username}@example.com",
        "password" => "hunter42",
        "tfa" => %{"secret" => secret}
      })

    assert conn.status == 201
    user = Hexpm.Accounts.Users.get(username)
    assert Hexpm.Accounts.User.tfa_enabled?(user)
    assert Hexpm.Accounts.TFA.token_valid?(user.tfa, Hexpm.Accounts.TFA.time_based_token(secret))
  end

  test "POST /api/user returns 400 on invalid params" do
    conn = json_post(build_conn(), "/api/user", %{"username" => "x", "password" => "hunter42"})

    assert json_response(conn, 400)["error"] == "Failed to create user"
  end

  test "POST /api/key creates an API key for the user and returns 201" do
    user = insert(:user)

    conn =
      json_post(build_conn(), "/api/key", %{
        "username" => user.username,
        "name" => "test_key",
        "permissions" => [%{"domain" => "api"}]
      })

    assert %{"name" => "test_key", "secret" => secret} = json_response(conn, 201)

    conn =
      build_conn()
      |> put_req_header("authorization", secret)
      |> get("/api/keys")

    assert [%{"name" => "test_key", "authing_key" => true}] = json_response(conn, 200)
  end

  test "POST /api/key returns 400 for an unknown user" do
    conn = json_post(build_conn(), "/api/key", %{"username" => "nobody", "name" => "test_key"})

    assert json_response(conn, 400)["error"] == "User not found"
  end

  test "POST /api/key creates a user key with repository permissions" do
    user = insert(:user)
    organization = insert(:organization)

    conn =
      json_post(build_conn(), "/api/key", %{
        "username" => user.username,
        "name" => "ci",
        "permissions" => [%{"domain" => "repository", "resource" => organization.name}]
      })

    assert %{"name" => "ci", "secret" => secret} = json_response(conn, 201)
    assert is_binary(secret)

    key = Hexpm.Repo.one!(Hexpm.Accounts.Key.get(user, "ci"))
    resource = organization.name

    assert [%Hexpm.Accounts.KeyPermission{domain: "repository", resource: ^resource}] =
             key.permissions
  end

  test "POST /api/key keeps the other permissions of a key with repository permissions" do
    user = insert(:user)

    conn =
      json_post(build_conn(), "/api/key", %{
        "username" => user.username,
        "name" => "dev",
        "permissions" => [%{"domain" => "api"}, %{"domain" => "repositories"}]
      })

    assert json_response(conn, 201)

    key = Hexpm.Repo.one!(Hexpm.Accounts.Key.get(user, "dev"))
    assert Enum.map(key.permissions, & &1.domain) == ["api", "repositories"]
  end

  test "POST /api/repo creates organization and returns 204" do
    user = insert(:user)
    org_name = "org_" <> Fake.sequence(:package)

    conn =
      build_conn()
      |> put_req_header("authorization", key_for(user))
      |> json_post("/api/repo", %{"name" => org_name})

    assert conn.status == 204
  end
end
