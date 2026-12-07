defmodule HexpmWeb.Dashboard.SecurityControllerTest do
  use HexpmWeb.ConnCase, async: true
  import Swoosh.TestAssertions

  alias Hexpm.Accounts.Auth

  setup do
    mock_pwned()
    user = insert(:user_with_tfa)
    %{user: user}
  end

  defp add_app(user, name) do
    secret = Hexpm.Accounts.TFA.generate_secret()

    {:ok, user} =
      Hexpm.Accounts.Users.tfa_add_app(
        user,
        name,
        secret,
        Hexpm.Accounts.TFA.time_based_token(secret),
        audit: test_audit_data(user)
      )

    user
  end

  describe "get /dashboard/security" do
    test "lists the authenticator apps", c do
      user = add_app(c.user, "Backup <phone>")
      [first, second] = user.tfa.apps

      result =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")
        |> response(200)

      assert result =~ "Authenticator app"
      assert result =~ "Backup &lt;phone&gt;"
      assert result =~ "/dashboard/security/remove-tfa-app/#{first.id}"
      assert result =~ "/dashboard/security/remove-tfa-app/#{second.id}"
      assert result =~ "Add Authenticator App"
    end

    test "titles the setup modal for adding an app when 2FA is enabled", c do
      result =
        build_conn()
        |> test_login(c.user)
        |> put_session(:tfa_setup_secret, Hexpm.Accounts.TFA.generate_secret())
        |> get("/dashboard/security?show_tfa_modal=true")
        |> response(200)

      assert result =~ ~s(id="tfa-setup-modal")
      assert result =~ "Add Authenticator App"
      refute result =~ "Two-Factor Authentication Setup"
    end

    test "hides removal of the only authenticator app", c do
      [app] = c.user.tfa.apps

      result =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/security")
        |> response(200)

      refute result =~ "/dashboard/security/remove-tfa-app/#{app.id}"
      assert result =~ "Your only authenticator app can&#39;t be removed"
    end

    test "shows Two-Factor Authentication section with disable button when enabled", c do
      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/security")

      result = response(conn, 200)
      assert result =~ "Two-Factor Authentication"
      assert result =~ "Disable"
    end

    test "shows enable link if tfa is not enabled" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")

      result = response(conn, 200)
      assert result =~ "Two-Factor Authentication"
      assert result =~ "Enable"
    end

    test "keeps a local return path for after 2FA is enabled" do
      user = insert(:user)
      return = "/dashboard/orgs/acme/workload-identities"

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security", %{"return" => return})

      assert response(conn, 200)
      assert get_session(conn, :tfa_return_to) == return

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security", %{"return" => "//example.com"})

      assert response(conn, 200)
      refute get_session(conn, :tfa_return_to)
    end

    test "ignores the return path when 2FA is already enabled", c do
      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/security", %{"return" => "/dashboard/orgs/acme/workload-identities"})

      assert response(conn, 200)
      refute get_session(conn, :tfa_return_to)
    end

    test "shows modal when tfa_setup_secret is in session" do
      user = insert(:user)
      secret = Hexpm.Accounts.TFA.generate_secret()

      conn =
        build_conn()
        |> test_login(user)
        |> put_session(:tfa_setup_secret, secret)
        |> get("/dashboard/security?show_tfa_modal=true")

      result = response(conn, 200)
      assert result =~ "Two-Factor Authentication"
      assert result =~ secret
    end

    test "does NOT show remove password button when user has no providers" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")

      result = response(conn, 200)

      refute result =~ "Remove password"
      assert result =~ "You must connect a GitHub account before you can remove your password"
    end

    test "shows remove password button when user has GitHub connected" do
      user = insert(:user)
      insert(:user_provider, user: user, provider: "github")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")

      result = response(conn, 200)

      assert result =~ "Remove Password"
      refute result =~ "You must connect a GitHub account before you can remove your password"
    end

    test "allows GitHub in form-action for the Connect GitHub form" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")

      assert response(conn, 200) =~ "/dashboard/security/connect-github"

      [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "form-action 'self' https://github.com;"
    end

    test "keeps form-action closed when GitHub is connected" do
      user = insert(:user)
      insert(:user_provider, user: user, provider: "github")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")

      refute response(conn, 200) =~ "/dashboard/security/connect-github"

      [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "form-action 'self';"
    end
  end

  describe "post /dashboard_security/enable-tfa" do
    test "generates secret and stores in session" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/enable-tfa")

      # Secret should be stored in session
      assert get_session(conn, :tfa_setup_secret)

      # Should redirect to security page with modal open
      assert redirected_to(conn) == "/dashboard/security?show_tfa_modal=true"

      # TFA should NOT be enabled in DB
      updated_user = Hexpm.Repo.get(Hexpm.Accounts.User, user.id)
      refute Hexpm.Accounts.User.tfa_enabled?(updated_user)
    end
  end

  describe "post /dashboard_security/disable-tfa" do
    test "sets the users tfa to disabled", c do
      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/security/disable-tfa")

      updated_user =
        Hexpm.Accounts.User
        |> Hexpm.Repo.get(c.user.id)
        |> Hexpm.Repo.preload(:emails)

      refute Hexpm.Accounts.User.tfa_enabled?(updated_user)
      assert redirected_to(conn) == "/dashboard/security"

      assert_email_sent(Hexpm.Emails.tfa_disabled(updated_user))
    end
  end

  describe "post /dashboard_security/rotate-recovery-codes" do
    test "changes the recovery codes", c do
      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/security/rotate-recovery-codes")

      updated_user =
        Hexpm.Accounts.User
        |> Hexpm.Repo.get(c.user.id)
        |> Hexpm.Repo.preload(:emails)

      assert updated_user.tfa.recovery_codes != c.user.tfa.recovery_codes
      assert redirected_to(conn) == "/dashboard/security/recovery-codes"

      assert_email_sent(Hexpm.Emails.tfa_rotate_recovery_codes(updated_user))
    end
  end

  describe "get /dashboard/security/recovery-codes" do
    test "the security page links to the codes without showing them", c do
      [code | _] = c.user.tfa.recovery_codes

      result =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/security")
        |> response(200)

      refute result =~ code.code
      assert result =~ "/dashboard/security/recovery-codes"

      unused = Enum.count(c.user.tfa.recovery_codes, &is_nil(&1.used_at))
      assert result =~ "#{unused} of #{length(c.user.tfa.recovery_codes)} codes unused"
    end

    test "shows the codes and marks used ones", c do
      [used | unused] = c.user.tfa.recovery_codes
      {:ok, user} = Hexpm.Accounts.Users.tfa_recover(c.user, used.code)

      result =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security/recovery-codes")
        |> response(200)

      for code <- [used | unused], do: assert(result =~ code.code)
      assert result =~ "Used"
      assert result =~ "line-through"
    end

    test "requires sudo", c do
      conn =
        build_conn()
        |> test_login(c.user, sudo: false)
        |> get("/dashboard/security/recovery-codes")

      assert redirected_to(conn) == "/sudo"
    end

    test "redirects users without two-factor authentication" do
      conn =
        build_conn()
        |> test_login(insert(:user))
        |> get("/dashboard/security/recovery-codes")

      assert redirected_to(conn) == "/dashboard/security"
    end
  end

  describe "post /dashboard/security/remove-tfa-app/:id" do
    test "removes the authenticator app", c do
      user = add_app(c.user, "Backup phone")
      [old_app, new_app] = user.tfa.apps

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/remove-tfa-app/#{old_app.id}")

      assert redirected_to(conn) == "/dashboard/security"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Authenticator app has been removed."

      updated_user =
        Hexpm.Accounts.User
        |> Hexpm.Repo.get(user.id)
        |> Hexpm.Repo.preload(:emails)

      assert [%{id: id}] = updated_user.tfa.apps
      assert id == new_app.id
      assert updated_user.tfa.recovery_codes == user.tfa.recovery_codes
      assert_email_sent(Hexpm.Emails.tfa_app_removed(updated_user, old_app))

      assert %{params: %{"app" => %{"name" => "Authenticator app"}}} =
               Hexpm.Repo.get_by!(Hexpm.Accounts.AuditLog,
                 user_id: user.id,
                 action: "security.tfa_app.remove"
               )
    end

    test "refuses to remove the only authenticator app", c do
      [app] = c.user.tfa.apps

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/security/remove-tfa-app/#{app.id}")

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You can't remove your only authenticator app. Disable two-factor authentication instead."

      assert Hexpm.Repo.get(Hexpm.Accounts.User, c.user.id).tfa.apps == c.user.tfa.apps
      refute_email_sent()
    end

    test "refuses an unknown app", c do
      user = add_app(c.user, "Backup phone")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/remove-tfa-app/#{Ecto.UUID.generate()}")

      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Authenticator app not found."
      assert length(Hexpm.Repo.get(Hexpm.Accounts.User, user.id).tfa.apps) == 2
    end

    test "requires sudo", c do
      user = add_app(c.user, "Backup phone")
      [app, _] = user.tfa.apps

      conn =
        build_conn()
        |> test_login(user, sudo: false)
        |> post("/dashboard/security/remove-tfa-app/#{app.id}")

      assert redirected_to(conn) == "/sudo"
      assert length(Hexpm.Repo.get(Hexpm.Accounts.User, user.id).tfa.apps) == 2
    end
  end

  describe "post /dashboard/security/change-password" do
    test "shows password change form on security page" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/security")

      result = response(conn, 200)
      assert result =~ "Current Password"
      assert result =~ "Revoke all keys"
    end

    test "changes password and verifies in DB", _c do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/change-password", %{
          "user" => %{
            "password_current" => "password",
            "password" => "newpassxx",
            "password_confirmation" => "newpassxx"
          }
        })

      assert redirected_to(conn) == "/dashboard/security"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Your password has been updated"
      assert {:ok, _} = Auth.password_auth(user.username, "newpassxx")
      assert {:error, :wrong_password} = Auth.password_auth(user.username, "password")

      assert_email_sent(Hexpm.Emails.password_changed(user))
    end

    test "changing the password revokes the API keys when asked to" do
      for {revoke_keys, revoked?} <- [{"no", false}, {"yes", true}] do
        user = insert(:user)
        key = insert(:key, user: user)

        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/change-password", %{
          "user" => %{
            "password_current" => "password",
            "password" => "newpassxx",
            "password_confirmation" => "newpassxx",
            "revoke_keys" => revoke_keys
          }
        })
        |> redirected_to()

        assert Hexpm.Accounts.Key.revoked?(Hexpm.Repo.get!(Hexpm.Accounts.Key, key.id)) ==
                 revoked?
      end
    end

    test "changing the password signs out the other browser sessions" do
      user = insert(:user)
      other_browser = build_conn() |> test_login(user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/change-password", %{
          "user" => %{
            "password_current" => "password",
            "password" => "newpassxx",
            "password_confirmation" => "newpassxx"
          }
        })

      assert redirected_to(conn) == "/dashboard/security"
      assert html_response(get(recycle(conn), "/dashboard/security"), 200)
      assert redirected_to(get(other_browser, "/dashboard/security")) =~ "/login"
    end

    test "fails to change password with incorrect old password", _c do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/change-password", %{
          "user" => %{
            "password_current" => "wrong_password",
            "password" => "newpassxx",
            "password_confirmation" => "newpassxx"
          }
        })

      result = response(conn, 400)
      assert result =~ "incorrect password"
      assert {:ok, _} = Auth.password_auth(user.username, "password")
    end

    test "fails to change password with wrong confirmation", _c do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/change-password", %{
          "user" => %{
            "password_current" => "password",
            "password" => "newpassxx",
            "password_confirmation" => "WRONG"
          }
        })

      response(conn, 400)
      assert {:ok, _} = Auth.password_auth(user.username, "password")
      assert {:error, :wrong_password} = Auth.password_auth(user.username, "newpassxx")
    end

    test "fails to change password without current password", _c do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/change-password", %{
          "user" => %{
            "password" => "newpassxx",
            "password_confirmation" => "newpassxx"
          }
        })

      response(conn, 400)
      assert {:ok, _} = Auth.password_auth(user.username, "password")
      assert {:error, :wrong_password} = Auth.password_auth(user.username, "newpassxx")
    end
  end

  describe "post /dashboard/security/verify-tfa-code" do
    test "enables TFA with valid code" do
      user = insert(:user)
      secret = Hexpm.Accounts.TFA.generate_secret()
      token = Hexpm.Accounts.TFA.time_based_token(secret)

      conn =
        build_conn()
        |> test_login(user)
        |> put_session(:tfa_setup_secret, secret)
        |> post("/dashboard/security/verify-tfa-code", %{
          "name" => "Phone",
          "verification_code" => token
        })

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Two-factor authentication has been enabled."

      updated_user =
        Hexpm.Accounts.User
        |> Hexpm.Repo.get(user.id)
        |> Hexpm.Repo.preload(:emails)

      assert Hexpm.Accounts.User.tfa_enabled?(updated_user)
      assert [%{name: "Phone", secret: ^secret}] = updated_user.tfa.apps
      assert length(updated_user.tfa.recovery_codes) == 10
      assert_email_sent(Hexpm.Emails.tfa_enabled(updated_user))

      # Session secret should be cleared
      refute get_session(conn, :tfa_setup_secret)
    end

    test "fails with invalid code" do
      user = insert(:user)
      secret = Hexpm.Accounts.TFA.generate_secret()

      conn =
        build_conn()
        |> test_login(user)
        |> put_session(:tfa_setup_secret, secret)
        |> post("/dashboard/security/verify-tfa-code", %{
          "name" => "Backup phone",
          "verification_code" => "000000"
        })

      result = html_response(conn, 400)
      assert result =~ "Incorrect code, enter the current code from your app"
      assert result =~ ~s(value="Backup phone")
      assert result =~ secret
      assert get_session(conn, :tfa_setup_secret) == secret

      updated_user = Hexpm.Repo.get(Hexpm.Accounts.User, user.id)
      refute Hexpm.Accounts.User.tfa_enabled?(updated_user)
    end

    test "fails without session secret" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/verify-tfa-code", %{"verification_code" => "123456"})

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Two-factor authentication setup has not been started."
    end

    test "redirects to login if user is not logged in" do
      conn =
        build_conn()
        |> post("/dashboard/security/verify-tfa-code", %{"verification_code" => "123456"})

      assert redirected_to(conn) =~ "/login?return="
    end

    test "adds an authenticator app when already enabled", c do
      secret = Hexpm.Accounts.TFA.generate_secret()
      token = Hexpm.Accounts.TFA.time_based_token(secret)

      conn =
        build_conn()
        |> test_login(c.user)
        |> put_session(:tfa_setup_secret, secret)
        |> post("/dashboard/security/verify-tfa-code", %{
          "name" => "Backup phone",
          "verification_code" => token
        })

      assert redirected_to(conn) == "/dashboard/security"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Authenticator app has been added."
      refute get_session(conn, :tfa_setup_secret)

      updated_user =
        Hexpm.Accounts.User
        |> Hexpm.Repo.get(c.user.id)
        |> Hexpm.Repo.preload(:emails)

      [old_app] = c.user.tfa.apps
      assert [^old_app, new_app] = updated_user.tfa.apps
      assert %{name: "Backup phone", secret: ^secret} = new_app
      assert updated_user.tfa.recovery_codes == c.user.tfa.recovery_codes
      assert_email_sent(Hexpm.Emails.tfa_app_added(updated_user, new_app))

      new_app_id = new_app.id

      assert %{params: %{"app" => %{"id" => ^new_app_id, "name" => "Backup phone"}}} =
               Hexpm.Repo.get_by!(Hexpm.Accounts.AuditLog,
                 user_id: c.user.id,
                 action: "security.tfa_app.add"
               )
    end

    test "a repeated submit adds the app once", c do
      secret = Hexpm.Accounts.TFA.generate_secret()

      params = %{
        "name" => "Backup phone",
        "verification_code" => Hexpm.Accounts.TFA.time_based_token(secret)
      }

      for _ <- 1..2 do
        conn =
          build_conn()
          |> test_login(c.user)
          |> put_session(:tfa_setup_secret, secret)
          |> post("/dashboard/security/verify-tfa-code", params)

        assert redirected_to(conn) == "/dashboard/security"
        assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Authenticator app has been added."
      end

      assert [_, %{secret: ^secret}] = Hexpm.Repo.get(Hexpm.Accounts.User, c.user.id).tfa.apps
    end

    test "fails with a blank app name", c do
      secret = Hexpm.Accounts.TFA.generate_secret()
      token = Hexpm.Accounts.TFA.time_based_token(secret)

      conn =
        build_conn()
        |> test_login(c.user)
        |> put_session(:tfa_setup_secret, secret)
        |> post("/dashboard/security/verify-tfa-code", %{
          "name" => " ",
          "verification_code" => token
        })

      result = html_response(conn, 400)
      assert result =~ "can&#39;t be blank"
      assert result =~ secret
      assert get_session(conn, :tfa_setup_secret) == secret
      assert Hexpm.Repo.get(Hexpm.Accounts.User, c.user.id).tfa.apps == c.user.tfa.apps
    end

    test "keeps a too long app name in the form", c do
      secret = Hexpm.Accounts.TFA.generate_secret()
      token = Hexpm.Accounts.TFA.time_based_token(secret)
      name = String.duplicate("a", 65)

      result =
        build_conn()
        |> test_login(c.user)
        |> put_session(:tfa_setup_secret, secret)
        |> post("/dashboard/security/verify-tfa-code", %{
          "name" => name,
          "verification_code" => token
        })
        |> html_response(400)

      assert result =~ "should be at most 64 character(s)"
      assert result =~ ~s(value="#{name}")
      assert Hexpm.Repo.get(Hexpm.Accounts.User, c.user.id).tfa.apps == c.user.tfa.apps
    end

    test "refuses more than the maximum number of authenticator apps", c do
      user = Enum.reduce(2..Hexpm.Accounts.TFA.max_apps(), c.user, &add_app(&2, "App #{&1}"))
      secret = Hexpm.Accounts.TFA.generate_secret()
      token = Hexpm.Accounts.TFA.time_based_token(secret)

      conn =
        build_conn()
        |> test_login(user)
        |> put_session(:tfa_setup_secret, secret)
        |> post("/dashboard/security/verify-tfa-code", %{
          "name" => "One too many",
          "verification_code" => token
        })

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You can't add more than 5 authenticator apps. Remove one before adding another."

      updated_user = Hexpm.Repo.get(Hexpm.Accounts.User, user.id)
      assert length(updated_user.tfa.apps) == Hexpm.Accounts.TFA.max_apps()
    end
  end

  describe "POST /dashboard/security/connect-github" do
    test "records the started flow and sends the user to the provider" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/connect-github")

      assert redirected_to(conn) == "/auth/github"
      assert %{"provider" => "github", "at" => _} = get_session(conn, "provider_link")
    end

    test "requires sudo" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user, sudo: false)
        |> post("/dashboard/security/connect-github")

      assert redirected_to(conn) == "/sudo"
      refute get_session(conn, "provider_link")
    end
  end

  describe "POST /dashboard/security/disconnect-github" do
    test "disconnects GitHub when user has password" do
      user = insert(:user)
      insert(:user_provider, user: user, provider: "github", provider_uid: "12345")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/disconnect-github")

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, "info") ==
               "GitHub account disconnected successfully."

      refute Hexpm.Accounts.UserProviders.get_by_provider("github", "12345")
    end

    test "fails to disconnect GitHub when user has no password" do
      user = insert(:user, password: nil)
      insert(:user_provider, user: user, provider: "github", provider_uid: "54321")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/disconnect-github")

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, "error") ==
               "Cannot disconnect GitHub account. Please add a password first."

      # GitHub should still be connected
      assert Hexpm.Accounts.UserProviders.get_by_provider("github", "54321")
    end

    test "shows error when GitHub is not connected" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/disconnect-github")

      assert redirected_to(conn) == "/dashboard/security"
      assert Phoenix.Flash.get(conn.assigns.flash, "error") == "GitHub account is not connected."
    end

    test "requires login" do
      conn = post(build_conn(), "/dashboard/security/disconnect-github")
      assert redirected_to(conn) =~ "/login"
    end
  end

  describe "POST /dashboard/security/add-password" do
    test "adds password to GitHub-only account" do
      user = insert(:user, password: nil)
      insert(:user_provider, user: user, provider: "github")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/add-password", %{
          "user" => %{
            "password" => "newpassword123",
            "password_confirmation" => "newpassword123"
          }
        })

      assert redirected_to(conn) == "/dashboard/security"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Password added successfully."

      updated_user = Hexpm.Accounts.Users.get_by_id(user.id)
      assert updated_user.password
    end

    test "validates password strength" do
      user = insert(:user, password: nil)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/add-password", %{
          "user" => %{
            "password" => "weak",
            "password_confirmation" => "weak"
          }
        })

      response(conn, 400)
    end

    test "validates password confirmation" do
      user = insert(:user, password: nil)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/add-password", %{
          "user" => %{
            "password" => "password123",
            "password_confirmation" => "different123"
          }
        })

      response(conn, 400)
    end

    test "requires login" do
      conn = post(build_conn(), "/dashboard/security/add-password", %{"user" => %{}})
      assert redirected_to(conn) =~ "/login"
    end
  end

  describe "POST /dashboard/security/remove-password" do
    test "removes password when GitHub is connected" do
      user = insert(:user)
      insert(:user_provider, user: user, provider: "github")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/remove-password")

      assert redirected_to(conn) == "/dashboard/security"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Password removed successfully."

      updated_user = Hexpm.Accounts.Users.get_by_id(user.id)
      refute updated_user.password
    end

    test "fails to remove password when no GitHub is connected" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/security/remove-password")

      assert redirected_to(conn) == "/dashboard/security"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
               "Failed to remove password: cannot remove last authentication method"

      # Password should still exist
      updated_user = Hexpm.Accounts.Users.get_by_id(user.id)
      assert updated_user.password
    end

    test "requires login" do
      conn = post(build_conn(), "/dashboard/security/remove-password")
      assert redirected_to(conn) =~ "/login"
    end
  end
end
