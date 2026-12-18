defmodule HexpmWeb.EmailVerificationControllerTest do
  use HexpmWeb.ConnCase, async: true
  import Swoosh.TestAssertions
  alias Hexpm.Accounts.{User, Users}

  describe "GET /email/verify" do
    setup do
      key = Hexpm.Accounts.Auth.gen_key()

      email =
        build(
          :email,
          verified_at: nil,
          verification_key: key,
          verification_key_hash: :crypto.hash(:sha256, key),
          verification_expiry: DateTime.utc_now()
        )

      user = insert(:user, emails: [email])
      %{user: user}
    end

    test "verify email with invalid key", c do
      email = hd(c.user.emails)

      conn =
        get(build_conn(), "/email/verify", %{
          username: c.user.username,
          email: email.email,
          key: "invalid"
        })

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "failed to verify"

      user = Users.get(c.user.username, [:emails])
      refute Hexpm.Accounts.Email.verified?(hd(user.emails))
    end

    test "verify email with invalid username" do
      conn =
        get(build_conn(), "/email/verify", %{
          username: "invalid",
          email: "invalid",
          key: "invalid"
        })

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "failed to verify"
    end

    test "verify email with valid key", c do
      email = hd(c.user.emails)

      conn =
        get(build_conn(), "/email/verify", %{
          username: c.user.username,
          email: email.email,
          key: email.verification_key
        })

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "has been verified"

      user = Users.get(c.user.username, [:emails])
      assert Hexpm.Accounts.Email.verified?(hd(user.emails))
    end
  end

  describe "GET /email/verify for an address other than an unverified primary" do
    setup do
      user = insert(:user)
      {:ok, user} = Users.add_email(user, %{email: "new@example.com"}, audit: audit_data(user))
      %{user: user, key: email_verification_key()}
    end

    test "asks the owner to log in first", c do
      params = %{username: c.user.username, email: "new@example.com", key: c.key}
      conn = get(build_conn(), "/email/verify", params)

      "/login?return=" <> return = redirected_to(conn)
      return = URI.parse(URI.decode_www_form(return))
      assert return.path == "/email/verify"
      assert URI.decode_query(return.query) == Map.new(params, fn {k, v} -> {to_string(k), v} end)

      refute verified?("new@example.com")
    end

    test "verifies for the logged in owner", c do
      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/email/verify", %{username: c.user.username, email: "new@example.com", key: c.key})

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "has been verified"
      assert verified?("new@example.com")
    end

    test "refuses another logged in user", c do
      conn =
        build_conn()
        |> test_login(insert(:user))
        |> get("/email/verify", %{username: c.user.username, email: "new@example.com", key: c.key})

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Log in as #{c.user.username}"
      refute verified?("new@example.com")
    end

    defp verified?(address),
      do: Hexpm.Accounts.Email.verified?(Hexpm.Repo.get_by!(Hexpm.Accounts.Email, email: address))
  end

  describe "GET /email/verification" do
    test "show verification form" do
      conn = get(build_conn(), "/email/verification")
      assert response(conn, 200) =~ "Verify email"
    end
  end

  describe "POST /email/verification" do
    setup :mock_captcha_success

    test "send verification email" do
      user = insert(:user, emails: [build(:email, verified_at: nil)])
      email = User.email(user, :primary)

      conn =
        post(build_conn(), "/email/verification", %{
          "username" => user.username,
          "email" => email,
          "h-captcha-response" => "captcha"
        })

      assert redirected_to(conn) == "/"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
               "If this email exists in our database and is not already verified"

      user = Users.get(user.username, [:emails])
      key = email_verification_key()
      assert hd(user.emails).verification_key_hash == :crypto.hash(:sha256, key)
    end

    test "dont send verification email for already verified email" do
      user = insert(:user, emails: [build(:email)])
      email = User.email(user, :primary)

      conn =
        post(build_conn(), "/email/verification", %{
          "username" => user.username,
          "email" => email,
          "h-captcha-response" => "captcha"
        })

      assert redirected_to(conn) == "/"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
               "If this email exists in our database and is not already verified"

      user = Users.get(user.username, [:emails])
      assert_no_email_sent()
      refute hd(user.emails).verification_key_hash
    end

    test "dont send verification email for non-existent email" do
      user = insert(:user)

      conn =
        post(build_conn(), "/email/verification", %{
          "username" => user.username,
          "email" => "foo@example.com",
          "h-captcha-response" => "captcha"
        })

      assert redirected_to(conn) == "/"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
               "If this email exists in our database and is not already verified"
    end

    test "dont send verification email for wrong user" do
      user1 = insert(:user, emails: [build(:email, verified_at: nil)])
      user2 = insert(:user, emails: [build(:email, verified_at: nil)])
      email = User.email(user2, :primary)

      conn =
        post(build_conn(), "/email/verification", %{
          "username" => user1.username,
          "email" => email,
          "h-captcha-response" => "captcha"
        })

      assert redirected_to(conn) == "/"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
               "If this email exists in our database and is not already verified"

      assert_no_email_sent()

      user1 = Users.get(user1.username, [:emails])
      refute hd(user1.emails).verification_key_hash

      user2 = Users.get(user2.username, [:emails])

      refute hd(user2.emails).verification_key_hash
    end
  end

  test "POST /email/verification captha failed" do
    mock_captcha_failure()

    user = insert(:user, emails: [build(:email, verified_at: nil)])
    email = User.email(user, :primary)

    conn =
      post(build_conn(), "/email/verification", %{
        "username" => user.username,
        "email" => email,
        "h-captcha-response" => "captcha"
      })

    assert response(conn, 400) =~ "Please complete the captcha to send verification email"
  end
end
