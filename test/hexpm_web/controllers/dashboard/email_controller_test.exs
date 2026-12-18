defmodule HexpmWeb.Dashboard.EmailControllerTest do
  use HexpmWeb.ConnCase, async: true
  import Swoosh.TestAssertions

  alias Hexpm.Accounts.Users

  defp add_email(user, email) do
    {:ok, user} = Users.add_email(user, %{email: email}, audit: audit_data(user))
    user
  end

  setup do
    email = Fake.sequence(:email)
    mock_pwned()

    %{
      user: insert(:user, emails: [build(:email, email: email)]),
      email: email
    }
  end

  test "show emails", c do
    conn =
      build_conn()
      |> test_login(c.user)
      |> get("/dashboard/email")

    assert response(conn, 200) =~ "Emails"
    assert response(conn, 200) =~ "Email Options"
    assert response(conn, 200) =~ "Organization invites"
  end

  test "update email options", c do
    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/options", %{
        "optional_emails" => %{"organization_invite" => "false"}
      })

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Email preferences updated."

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id)
    assert user.optional_emails["organization_invite"] == false
  end

  test "redirects to sudo when not in sudo mode", c do
    conn =
      build_conn()
      |> test_login(c.user, sudo: false)
      |> get("/dashboard/email")

    assert redirected_to(conn) == "/sudo"
  end

  test "requires login" do
    conn = get(build_conn(), "/dashboard/email")
    assert redirected_to(conn) == "/login?return=%2Fdashboard%2Femail"
  end

  test "add email", c do
    email = Fake.sequence(:email)

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email", %{email: %{email: email}})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "A verification email has been sent"
    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    email = Enum.find(user.emails, &(&1.email == email))
    refute email.verified
    refute email.primary
    refute email.public
  end

  test "add email sends security notification to existing primary", c do
    new_email_addr = Fake.sequence(:email)

    build_conn()
    |> test_login(c.user)
    |> post("/dashboard/email", %{email: %{email: new_email_addr}})

    user = Hexpm.Repo.preload(c.user, :emails, force: true)
    new_email = Enum.find(user.emails, &(&1.email == new_email_addr))
    assert new_email, "expected new email #{new_email_addr} to exist after POST"

    assert_email_sent(Hexpm.Emails.email_added(user, new_email))
  end

  test "change primary email sends security notification to old address", c do
    new_email_addr = Fake.sequence(:email)
    user = add_email(c.user, new_email_addr)

    # Verify the new email so it can become primary
    email_record =
      Enum.find(Hexpm.Repo.preload(user, :emails).emails, &(&1.email == new_email_addr))

    Hexpm.Accounts.Email.verify(email_record) |> Hexpm.Repo.update!()

    user = Hexpm.Repo.preload(user, :emails, force: true)
    old_primary = Hexpm.Accounts.User.email(user, :primary)

    build_conn()
    |> test_login(user)
    |> post("/dashboard/email/primary", %{email: new_email_addr})

    assert_email_sent(Hexpm.Emails.primary_email_changed(user, old_primary, new_email_addr))
  end

  test "cannot add existing email", c do
    email = hd(c.user.emails).email

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email", %{email: %{email: email}})

    response(conn, 400)
    assert conn.resp_body =~ "Email Settings"
    assert conn.resp_body =~ "already in use"
  end

  test "can add existing email which is not verified", c do
    user2 = insert(:user, emails: [build(:email, verified: false)])
    email = hd(user2.emails).email

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email", %{email: %{email: email}})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "A verification email has been sent"
  end

  test "verified email logs appropriate user correctly", c do
    user2 = insert(:user, emails: [build(:email, verified: false)])
    user = add_email(c.user, hd(user2.emails).email)
    [dup_email] = tl(user.emails)
    key = email_verification_key()

    conn =
      build_conn()
      |> test_login(c.user)
      |> get("/email/verify", %{
        username: c.user.username,
        email: dup_email.email,
        key: key
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "has been verified"

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/primary", %{email: dup_email.email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "primary email was changed"

    conn = post(build_conn(), "/login", %{username: dup_email.email, password: "password"})
    assert redirected_to(conn) == "/users/#{c.user.username}"
    assert get_session(conn, "session_token")

    conn =
      build_conn()
      |> get("/email/verify", %{
        username: user2.username,
        email: dup_email.email,
        key: hd(user2.emails).verification_key
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "failed to verify."
  end

  test "remove email", c do
    email = Fake.sequence(:email)
    add_email(c.user, email)

    conn =
      build_conn()
      |> test_login(c.user)
      |> delete("/dashboard/email", %{email: email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Removed email"
    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    refute Enum.find(user.emails, &(&1.email == email))
  end

  test "cannot remove primary email", c do
    conn =
      build_conn()
      |> test_login(c.user)
      |> delete("/dashboard/email", %{email: c.email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Cannot remove primary email"
    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    assert Enum.find(user.emails, &(&1.email == c.email))
  end

  test "make email primary", c do
    new_email = Fake.sequence(:email)
    user = add_email(c.user, new_email)
    email = Enum.find(user.emails, &(&1.email == new_email))

    Ecto.Changeset.change(email, %{verified: true, verified_at: DateTime.utc_now()})
    |> Hexpm.Repo.update!()

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/primary", %{email: new_email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "primary email was changed"

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    assert Enum.find(user.emails, &(&1.email == new_email)).primary
    refute Enum.find(user.emails, &(&1.email == c.email)).primary
  end

  test "cannot make unverified email primary", c do
    email = Fake.sequence(:email)
    add_email(c.user, email)

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/primary", %{email: email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "not verified"

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    refute Enum.find(user.emails, &(&1.email == email)).primary
  end

  test "make email public", c do
    new_email = Fake.sequence(:email)
    user = add_email(c.user, new_email)
    email = Enum.find(user.emails, &(&1.email == new_email))

    Ecto.Changeset.change(email, %{verified: true, verified_at: DateTime.utc_now()})
    |> Hexpm.Repo.update!()

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/public", %{email: new_email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "public email was changed"

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    assert Enum.find(user.emails, &(&1.email == new_email)).public
    refute Enum.find(user.emails, &(&1.email == c.email)).public
  end

  test "make email private", c do
    user_email = Enum.find(c.user.emails, & &1.public)

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/public", %{email: "none"})

    assert redirected_to(conn) == "/dashboard/email"

    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
             "Your public email was changed to none."

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    refute Enum.find(user.emails, &(&1.email == user_email.email)).public
  end

  test "set email for gravatar", c do
    new_email = Fake.sequence(:email)
    user = add_email(c.user, new_email)
    email = Enum.find(user.emails, &(&1.email == new_email))

    Ecto.Changeset.change(email, %{verified: true, verified_at: DateTime.utc_now()})
    |> Hexpm.Repo.update!()

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/gravatar", %{email: new_email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "gravatar email was changed"

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    assert Enum.find(user.emails, &(&1.email == new_email)).gravatar
    refute Enum.find(user.emails, &(&1.email == c.email)).gravatar
  end

  test "unknown email cannot be gravatar email", c do
    unknown_email = Fake.sequence(:email)
    email = Enum.find(c.user.emails, &(&1.email == c.email))
    Hexpm.Accounts.Email.toggle_flag(email, :gravatar, true) |> Hexpm.Repo.update!()

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/gravatar", %{email: unknown_email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Unknown email"

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    assert Enum.find(user.emails, &(&1.email == c.email)).gravatar
    refute Enum.find(user.emails, &(&1.email == unknown_email))
  end

  test "unverified email cannot be gravatar email", c do
    unverified_email = Fake.sequence(:email)
    add_email(c.user, unverified_email)

    conn =
      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/email/gravatar", %{email: unverified_email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "not verified"

    user = Hexpm.Repo.get!(Hexpm.Accounts.User, c.user.id) |> Hexpm.Repo.preload(:emails)
    refute Enum.find(user.emails, &(&1.email == unverified_email)).gravatar
  end

  test "resend verify email", c do
    new_email = Fake.sequence(:email)
    user = add_email(c.user, new_email)
    added_key = email_verification_key()

    conn =
      build_conn()
      |> test_login(user)
      |> post("/dashboard/email/resend", %{email: new_email})

    assert redirected_to(conn) == "/dashboard/email"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "verification email has been sent"

    refute email_verification_key() == added_key
  end

  describe "an address whose domain lapsed" do
    setup do
      user =
        insert(:user,
          emails: [
            build(:email,
              email: "user@mail.lapsed.co.uk",
              verified_at: ~U[2020-01-01 00:00:00.000000Z]
            )
          ]
        )

      insert(:email_domain,
        host: "mail.lapsed.co.uk",
        lapsed_at: ~U[2026-01-01 00:00:00.000000Z]
      )

      %{user: user}
    end

    test "is marked", %{user: user} do
      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/email")

      assert response(conn, 200) =~
               "The domain lapsed.co.uk appears to have expired or been registered again."

      assert response(conn, 200) =~ "Resend verification"
    end

    test "is marked when the local part has an @" do
      user =
        insert(:user,
          emails: [
            build(:email,
              email: ~s("user@example.com"@mail.lapsed.co.uk),
              verified_at: ~U[2020-01-01 00:00:00.000000Z]
            )
          ]
        )

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/email")

      assert response(conn, 200) =~
               "The domain lapsed.co.uk appears to have expired or been registered again."
    end

    test "can be verified again", %{user: user} do
      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/email/resend", %{email: "user@mail.lapsed.co.uk"})

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "verification email has been sent"
      key = email_verification_key()

      assert :ok = Users.verify_email(user.username, "user@mail.lapsed.co.uk", key, user)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/email")

      refute response(conn, 200) =~ "expired or been registered again"
    end
  end

  test "doesn't mark other addresses", c do
    conn =
      build_conn()
      |> test_login(c.user)
      |> get("/dashboard/email")

    refute response(conn, 200) =~ "expired or been registered again"
    refute response(conn, 200) =~ "Resend verification"
  end
end
