defmodule Hexpm.Accounts.UsersTest do
  use Hexpm.DataCase, async: true

  import Swoosh.TestAssertions

  alias Hexpm.Accounts.{AuditLog, Email, OptionalEmails, User, Users, UserProviders}
  alias Hexpm.Emails.OutboxEntry
  alias Hexpm.OAuth.{Token, Tokens}
  alias Hexpm.{UserSession, UserSessions}

  describe "all_notifiable_emails/0" do
    test "returns the verified primary address of each individual account" do
      user = insert(:user)

      assert Users.all_notifiable_emails() == [hd(user.emails).email]
    end

    test "skips unverified and non-primary addresses" do
      insert(:user, emails: [build(:email, verified: false)])
      insert(:user, emails: [build(:email, primary: false)])

      assert Users.all_notifiable_emails() == []
    end

    test "skips organization, service and deactivated accounts" do
      insert(:organization)
      insert(:user, service: true)
      insert(:user, deactivated_at: DateTime.utc_now())

      assert Users.all_notifiable_emails() == []
    end
  end

  describe "all_organizations/1" do
    test "keeps the public organization first and sorts the rest by name" do
      user =
        build(:user,
          organizations: [
            build(:organization, name: "zulu_org"),
            build(:organization, name: "alpha_org")
          ]
        )

      assert Enum.map(Users.all_organizations(user), & &1.name) == [
               "hexpm",
               "alpha_org",
               "zulu_org"
             ]
    end
  end

  describe "add_from_oauth_with_provider/6" do
    test "creates user and provider atomically" do
      username = Hexpm.Fake.sequence(:username)
      name = Hexpm.Fake.sequence(:full_name)
      email = Hexpm.Fake.sequence(:email)

      {:ok, user} =
        Users.add_from_oauth_with_provider(
          username,
          name,
          email,
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil},
          confirmed?: true
        )

      assert user.username == username
      assert user.full_name == name
      refute user.password

      assert [user_email] = user.emails
      assert user_email.email == email
      assert user_email.verified
      assert user_email.primary
      assert user_email.public
      assert user.optional_emails == OptionalEmails.default_preferences()

      user_provider = UserProviders.get_by_provider("github", "12345")
      assert user_provider
      assert user_provider.user_id == user.id
      assert user_provider.provider_email == email
    end

    test "creates all audit logs" do
      username = Hexpm.Fake.sequence(:username)
      name = Hexpm.Fake.sequence(:full_name)
      email = Hexpm.Fake.sequence(:email)

      {:ok, user} =
        Users.add_from_oauth_with_provider(
          username,
          name,
          email,
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
        )

      audit_logs = Hexpm.Accounts.AuditLogs.all_by(user)
      actions = Enum.map(audit_logs, & &1.action)

      assert "user.create" in actions
      assert "email.add" in actions
      assert "email.primary" in actions
      assert "email.public" in actions
      assert "user_provider.create" in actions
    end

    test "returns error when username is invalid" do
      name = Hexpm.Fake.sequence(:full_name)
      email = Hexpm.Fake.sequence(:email)

      {:error, changeset} =
        Users.add_from_oauth_with_provider(
          "ab",
          name,
          email,
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
        )

      assert %{username: _} = errors_on(changeset)
    end

    test "returns error when username is taken" do
      username = Hexpm.Fake.sequence(:username)
      insert(:user, username: username)
      name = Hexpm.Fake.sequence(:full_name)
      email = Hexpm.Fake.sequence(:email)

      {:error, changeset} =
        Users.add_from_oauth_with_provider(
          username,
          name,
          email,
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
        )

      assert %{username: _} = errors_on(changeset)
    end

    test "rolls back user creation when provider creation fails" do
      other_user = insert(:user)
      insert(:user_provider, user: other_user, provider: "github", provider_uid: "12345")
      username = Hexpm.Fake.sequence(:username)
      name = Hexpm.Fake.sequence(:full_name)
      email = Hexpm.Fake.sequence(:email)

      {:error, _changeset} =
        Users.add_from_oauth_with_provider(
          username,
          name,
          email,
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
        )

      refute Users.get(username)
    end

    test "does not create any audit logs on failure" do
      other_user = insert(:user)
      insert(:user_provider, user: other_user, provider: "github", provider_uid: "12345")
      username = Hexpm.Fake.sequence(:username)
      name = Hexpm.Fake.sequence(:full_name)
      email = Hexpm.Fake.sequence(:email)

      {:error, _changeset} =
        Users.add_from_oauth_with_provider(
          username,
          name,
          email,
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
        )

      refute Users.get(username)
    end

    test "counts the new account" do
      ref = :telemetry_test.attach_event_handlers(self(), [[:hexpm, :accounts, :user_created]])

      {:ok, _user} =
        Users.add_from_oauth_with_provider(
          Hexpm.Fake.sequence(:username),
          Hexpm.Fake.sequence(:full_name),
          Hexpm.Fake.sequence(:email),
          "github",
          "12345",
          audit: %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
        )

      assert_received {[:hexpm, :accounts, :user_created], ^ref, %{count: 1}, %{}}

      :telemetry.detach(ref)
    end
  end

  test "new users default to optional email preferences" do
    username = Hexpm.Fake.sequence(:username)
    email = Hexpm.Fake.sequence(:email)

    params = %{
      "username" => username,
      "emails" => [%{"email" => email}]
    }

    audit = %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}

    {:ok, user} = Users.add(params, audit: audit)

    assert user.optional_emails == OptionalEmails.default_preferences()
  end

  test "rejects invalid optional email values" do
    user = insert(:user)

    changeset =
      User.optional_emails_changeset(user, %{"organization_invite" => "yes"})

    assert %{optional_emails: _} = errors_on(changeset)
  end

  test "rejects unknown optional email keys" do
    user = insert(:user)

    changeset =
      User.optional_emails_changeset(user, %{"unknown_pref" => true})

    assert %{optional_emails: _} = errors_on(changeset)
  end

  describe "tfa_add_app/5" do
    test "creates recovery codes when the user has no authenticator apps" do
      user = insert(:user, tfa: %Hexpm.Accounts.TFA{apps: [], recovery_codes: []})
      secret = Hexpm.Accounts.TFA.generate_secret()
      code = Hexpm.Accounts.TFA.time_based_token(secret)

      audit = %{user: user, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
      assert {:ok, user} = Users.tfa_add_app(user, "Phone", secret, code, audit: audit)

      assert [%{name: "Phone", secret: ^secret}] = user.tfa.apps
      assert length(user.tfa.recovery_codes) == 10
    end

    test "refuses a secret that is already one of the user's apps" do
      user = insert(:user_with_tfa)
      secret = Hexpm.Accounts.TFA.generate_secret()
      code = Hexpm.Accounts.TFA.time_based_token(secret)
      audit = %{user: user, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}

      assert {:ok, added} = Users.tfa_add_app(user, "Phone", secret, code, audit: audit)

      assert {:error, :already_added} =
               Users.tfa_add_app(user, "Phone", secret, code, audit: audit)

      assert Repo.get!(User, user.id).tfa.apps == added.tfa.apps
      assert length(added.tfa.apps) == 2
    end
  end

  test "signup ignores authenticator apps in the params" do
    params = %{
      "username" => Hexpm.Fake.sequence(:username),
      "password" => "hunter42hunter42",
      "emails" => [%{"email" => Hexpm.Fake.sequence(:email)}],
      "tfa" => %{"apps" => [%{"name" => "Phone", "secret" => "OZIH4PZP53MCYZ6Z"}]}
    }

    audit = %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}

    assert {:ok, user} = Users.add(params, audit: audit)
    refute User.tfa_enabled?(Repo.get!(User, user.id))
  end

  describe "add/2 with reserved username" do
    test "rejects a username in reserved_usernames" do
      Repo.insert!(%Hexpm.Accounts.ReservedUsername{name: "graveyard"})

      params = %{
        "username" => "graveyard",
        "emails" => [%{"email" => Hexpm.Fake.sequence(:email)}]
      }

      audit = %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}

      assert {:error, changeset} = Users.add(params, audit: audit)
      assert %{username: "has already been taken"} = errors_on(changeset)
    end

    test "comparison is case-insensitive" do
      Repo.insert!(%Hexpm.Accounts.ReservedUsername{name: "GraveYard"})

      params = %{
        "username" => "graveyard",
        "emails" => [%{"email" => Hexpm.Fake.sequence(:email)}]
      }

      audit = %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}

      assert {:error, changeset} = Users.add(params, audit: audit)
      assert %{username: "has already been taken"} = errors_on(changeset)
    end
  end

  describe "get/2 and public_get/2" do
    test "looks up by username" do
      user = insert(:user)

      assert Users.get(user.username).id == user.id
      assert Users.public_get(user.username).id == user.id
    end

    test "username lookup is case-insensitive" do
      user = insert(:user)

      assert Users.get(String.upcase(user.username)).id == user.id
      assert Users.public_get(String.upcase(user.username)).id == user.id
    end

    test "looks up by verified email" do
      user = insert(:user, emails: [build(:email, verified: true, public: true)])
      [email] = user.emails

      assert Users.get(email.email).id == user.id
      assert Users.public_get(email.email).id == user.id
    end

    test "email lookup is case-insensitive" do
      user = insert(:user, emails: [build(:email, verified: true, public: true)])
      [email] = user.emails

      assert Users.get(String.upcase(email.email)).id == user.id
      assert Users.public_get(String.upcase(email.email)).id == user.id
    end

    test "ignores unverified emails" do
      user = insert(:user, emails: [build(:email, verified: false, public: true)])
      [email] = user.emails

      refute Users.get(email.email)
      refute Users.public_get(email.email)
    end

    test "public_get/2 ignores non-public emails, get/2 does not" do
      user = insert(:user, emails: [build(:email, verified: true, public: false)])
      [email] = user.emails

      assert Users.get(email.email).id == user.id
      refute Users.public_get(email.email)
    end

    test "returns nil for an unknown username or email" do
      refute Users.get("nosuchuser")
      refute Users.public_get("nosuchuser")
      refute Users.get("nosuch@example.com")
      refute Users.public_get("nosuch@example.com")
    end

    test "preloads are applied for both lookup paths" do
      user = insert(:user, emails: [build(:email, verified: true, public: true)])
      [email] = user.emails

      assert %Ecto.Association.NotLoaded{} = Users.get(user.username).emails
      assert [_] = Users.get(user.username, [:emails]).emails
      assert [_] = Users.get(email.email, [:emails]).emails
    end
  end

  describe "delete/2" do
    test "purges every SSO notification scoped to the deleted account" do
      user = insert(:user)
      scope_key = "sso:user:#{user.id}"

      entries =
        for category <- [
              "sso.identity_linked",
              "sso.email_mismatch",
              "sso.identity_unlinked"
            ] do
          insert(:email_outbox_entry, category: category, scope_key: scope_key)
        end

      unrelated =
        insert(:email_outbox_entry,
          category: "account.deleted",
          scope_key: "account:#{user.id}"
        )

      assert :ok = Users.delete(user, audit: audit_data(user), notify: false)

      Enum.each(entries, &refute(Repo.get(OutboxEntry, &1.id)))
      assert Repo.get(OutboxEntry, unrelated.id)
    end

    test "deletes the user, preserves packages/releases/audit logs, reserves the username" do
      user = insert(:user)
      other_owner = insert(:user)

      sole_package = insert(:package, package_owners: [build(:package_owner, user: user)])

      co_package =
        insert(:package,
          package_owners: [
            build(:package_owner, user: user),
            build(:package_owner, user: other_owner)
          ]
        )

      release = insert(:release, package: sole_package, publisher: user)
      key = insert(:key, user: user)
      session = insert(:session, user_id: user.id)

      organization = insert(:organization)
      org_user = insert(:organization_user, user: user, organization: organization)

      old_log =
        insert(:audit_log, user: user, action: "user.update", user_data: %{"id" => user.id})

      email_ids = Enum.map(user.emails, & &1.id)
      username = user.username
      primary_email = User.email(user, :primary)

      assert :ok = Users.delete(user, audit: audit_data(user))

      # user row gone
      refute Repo.get(User, user.id)

      # packages and releases preserved, publisher nulled
      assert Repo.get(Hexpm.Repository.Package, sole_package.id)
      assert Repo.get(Hexpm.Repository.Package, co_package.id)
      assert Repo.get(Hexpm.Repository.Release, release.id).publisher_id == nil

      # ownership rows gone; the co-owned package keeps its other owner
      sole_reloaded = Repo.get(Hexpm.Repository.Package, sole_package.id)
      co_reloaded = Repo.get(Hexpm.Repository.Package, co_package.id)
      assert Repo.all(Ecto.assoc(sole_reloaded, :package_owners)) == []
      assert [%{user_id: other_id}] = Repo.all(Ecto.assoc(co_reloaded, :package_owners))
      assert other_id == other_owner.id

      # credentials and memberships gone
      refute Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.get(Hexpm.UserSession, session.id)
      refute Repo.get(Hexpm.Accounts.OrganizationUser, org_user.id)
      for email_id <- email_ids, do: refute(Repo.get(Hexpm.Accounts.Email, email_id))

      # audit logs preserved with snapshot; a user.delete log was written
      assert Repo.get(AuditLog, old_log.id).user_id == nil

      delete_log = Repo.get_by(AuditLog, action: "user.delete")
      assert delete_log
      assert delete_log.user_id == nil
      assert delete_log.user_data["username"] == username
      assert delete_log.params["username"] == username

      # username reserved
      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(username))

      # notice sent to the former primary email
      assert_email_sent(fn email ->
        email.subject == "Hex.pm - Your account was deleted" and
          Enum.any?(email.to, fn {_name, address} -> address == primary_email end)
      end)
    end

    test "removes the user's email addresses from the audit log" do
      user =
        insert(:user,
          handles: build(:user_handles, github: "deleted-gh"),
          emails: [
            build(:email, email: "primary@example.com"),
            build(:email, email: "hidden@example.com", primary: false, public: false)
          ]
        )

      user_data = %{
        "id" => user.id,
        "username" => user.username,
        "handles" => %{"github" => "deleted-gh"},
        "emails" => [%{"email" => "primary@example.com"}, %{"email" => "hidden@example.com"}]
      }

      update_log =
        insert(:audit_log,
          user: user,
          action: "user.update",
          user_data: user_data,
          params: %{"id" => user.id, "username" => user.username},
          remote_ip: "192.0.2.1",
          user_agent: "hex/2.3"
        )

      email_log =
        insert(:audit_log,
          user: user,
          action: "email.primary",
          user_data: user_data,
          params: %{
            "old_email" => %{"email" => "old@example.com", "primary" => true},
            "new_email" => %{"email" => "primary@example.com", "primary" => true}
          }
        )

      organization_email_log =
        insert(:audit_log,
          user: user,
          action: "email.add",
          user_data: user_data,
          params: %{"organization" => %{"id" => 1}, "email" => "billing@example.com"}
        )

      provider_log =
        insert(:audit_log,
          user: user,
          action: "user_provider.create",
          user_data: user_data,
          params: %{
            "provider" => "github",
            "provider_uid" => "1",
            "provider_email" => "gh@example.com"
          }
        )

      invitation_log =
        insert(:audit_log,
          user: user,
          action: "organization.invitation.accept",
          user_data: user_data,
          params: %{
            "organization" => %{"id" => 1, "name" => "acme"},
            "invitation" => %{"id" => 7, "email" => "invitee@example.com", "role" => "write"}
          }
        )

      other_log =
        insert(:audit_log,
          action: "owner.add",
          user_data: %{
            "id" => 0,
            "username" => "other",
            "emails" => [%{"email" => "o@example.com"}]
          },
          params: %{"user" => %{"id" => user.id, "username" => user.username}}
        )

      assert :ok = Users.delete(user, audit: audit_data(user))

      update_log = Repo.get(AuditLog, update_log.id)
      assert update_log.user_data == %{"id" => user.id, "username" => user.username}
      assert update_log.params == %{"id" => user.id, "username" => user.username}
      assert update_log.remote_ip == "192.0.2.1"
      assert update_log.user_agent == "hex/2.3"

      assert Repo.get(AuditLog, email_log.id).params == %{
               "old_email" => %{"primary" => true},
               "new_email" => %{"primary" => true}
             }

      assert Repo.get(AuditLog, organization_email_log.id).params["email"] ==
               "billing@example.com"

      assert Repo.get(AuditLog, provider_log.id).params == %{
               "provider" => "github",
               "provider_uid" => "1"
             }

      assert Repo.get(AuditLog, invitation_log.id).params == %{
               "organization" => %{"id" => 1, "name" => "acme"},
               "invitation" => %{"id" => 7, "role" => "write"}
             }

      assert Repo.get(AuditLog, other_log.id).user_data == other_log.user_data

      delete_log = Repo.get_by(AuditLog, action: "user.delete")
      assert delete_log.user_data == %{"id" => user.id, "username" => user.username}
      assert delete_log.params == %{"id" => user.id, "username" => user.username}
    end

    test "tells Varsel when the CNA holds the user's data" do
      user = insert(:user)
      Hexpm.PackageReports.record_disclosure([user])

      assert :ok = Users.delete(user, audit: audit_data(user))

      assert [%Oban.Job{args: args, scheduled_at: scheduled_at}] =
               Oban.Testing.all_enqueued(Hexpm.RepoBase,
                 worker: Hexpm.PackageReports.ErasureWorker
               )

      assert args == %{"username" => user.username, "email" => User.email(user, :primary)}
      assert DateTime.diff(scheduled_at, DateTime.utc_now()) in 590..600
    end

    test "sends Varsel nothing when the CNA never received the user's data" do
      user = insert(:user)

      assert :ok = Users.delete(user, audit: audit_data(user))

      assert Oban.Testing.all_enqueued(Hexpm.RepoBase,
               worker: Hexpm.PackageReports.ErasureWorker
             ) == []
    end

    test "archives the user's keys, OAuth tokens and sessions before deleting them" do
      user = insert(:user)
      other = insert(:user)
      key = insert(:key, user: user)
      revoked_key = insert(:key, user: user, revoke_at: DateTime.utc_now())
      other_key = insert(:key, user: other)
      client = insert(:oauth_client)

      token =
        Repo.insert!(%Hexpm.OAuth.Token{
          jti: "deleted-user-jti",
          token_type: "bearer",
          scopes: ["api"],
          granted_scopes: ["api"],
          expires_at:
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
          grant_type: "authorization_code",
          user_id: user.id,
          client_id: client.client_id
        })

      session =
        Repo.insert!(%Hexpm.UserSession{
          type: "browser",
          name: "laptop",
          session_token: :crypto.strong_rand_bytes(32),
          expires_at: DateTime.add(DateTime.utc_now(), 3600, :second),
          user_id: user.id,
          last_use: %Hexpm.UserSession.Use{
            used_at: DateTime.utc_now(),
            user_agent: "Mozilla/5.0",
            ip: "203.0.113.9"
          }
        })

      assert :ok = Users.delete(user, audit: audit_data(user), notify: false)

      refute Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.get(Hexpm.OAuth.Token, token.id)
      refute Repo.get(Hexpm.UserSession, session.id)
      assert Repo.get(Hexpm.Accounts.Key, other_key.id)

      keys = archived_rows("keys")
      assert Enum.sort(Enum.map(keys, & &1["source_id"])) == Enum.sort([key.id, revoked_key.id])

      for %{"row" => row} <- keys do
        assert row["user_id"] == user.id
        refute Map.has_key?(row, "secret_first")
        refute Map.has_key?(row, "secret_second")
      end

      assert [%{"source_id" => token_id, "row" => token_row}] = archived_rows("oauth_tokens")
      assert token_id == token.id
      assert token_row["jti"] == "deleted-user-jti"
      refute Map.has_key?(token_row, "refresh_token_hash")

      assert [%{"source_id" => session_id, "row" => session_row}] = archived_rows("user_sessions")
      assert session_id == session.id
      assert session_row["last_use"]["ip"] == "203.0.113.9"
      refute Map.has_key?(session_row, "session_token")
    end

    test "deletes a user without a primary email and sends no email" do
      user = insert(:user, emails: [])

      assert :ok = Users.delete(user, audit: audit_data(user))

      refute Repo.get(User, user.id)
      refute_email_sent()
    end

    test "audit logs referencing the user's key and token do not block deletion" do
      user = insert(:user)
      key = insert(:key, user: user)
      client = insert(:oauth_client)
      token = insert(:oauth_token, user: user, client_id: client.client_id)

      key_log =
        insert(:audit_log,
          user: user,
          key: key,
          action: "key.generate",
          user_data: %{"id" => user.id, "username" => user.username},
          key_data: %{"id" => key.id, "name" => key.name}
        )

      token_log =
        insert(:audit_log,
          user: user,
          oauth_token: token,
          action: "key.generate",
          user_data: %{"id" => user.id, "username" => user.username}
        )

      assert :ok = Users.delete(user, audit: audit_data(user))

      refute Repo.get(User, user.id)
      refute Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.get(Hexpm.OAuth.Token, token.id)

      # the references are ON DELETE SET NULL, so the audit logs survive with
      # their snapshots and the foreign keys nulled
      key_log_reloaded = Repo.get(AuditLog, key_log.id)
      assert key_log_reloaded.key_id == nil
      assert key_log_reloaded.key_data["name"] == key.name

      token_log_reloaded = Repo.get(AuditLog, token_log.id)
      assert token_log_reloaded.oauth_token_id == nil
    end

    test "re-registering a deleted username fails" do
      user = insert(:user)
      username = user.username
      assert :ok = Users.delete(user, audit: audit_data(user))

      params = %{
        "username" => username,
        "emails" => [%{"email" => Hexpm.Fake.sequence(:email)}]
      }

      audit = %{user: nil, user_agent: "TEST", remote_ip: "127.0.0.1", auth_credential: nil}
      assert {:error, changeset} = Users.add(params, audit: audit)
      assert %{username: "has already been taken"} = errors_on(changeset)
    end
  end

  describe "delete_eligibility/1" do
    test "ok with no warnings for a plain user" do
      user = insert(:user)
      assert {:ok, %{sole_owned_packages: []}} = Users.delete_eligibility(user)
    end

    test "warns about packages where the user is the sole owner" do
      user = insert(:user)
      other = insert(:user)

      sole = insert(:package, package_owners: [build(:package_owner, user: user)])

      _co =
        insert(:package,
          package_owners: [
            build(:package_owner, user: user),
            build(:package_owner, user: other)
          ]
        )

      assert {:ok, %{sole_owned_packages: [package]}} = Users.delete_eligibility(user)
      assert package.id == sole.id
    end

    test "blocks the last member of an organization" do
      user = insert(:user)
      organization = insert(:organization)
      insert(:organization_user, user: user, organization: organization, role: "admin")

      assert {:error, {:organizations, [blocked]}} = Users.delete_eligibility(user)
      assert blocked.id == organization.id
    end

    test "blocks the last admin even when other members exist" do
      user = insert(:user)
      other = insert(:user)
      organization = insert(:organization)
      insert(:organization_user, user: user, organization: organization, role: "admin")
      insert(:organization_user, user: other, organization: organization, role: "write")

      assert {:error, {:organizations, [blocked]}} = Users.delete_eligibility(user)
      assert blocked.id == organization.id
    end

    test "allows a non-last admin" do
      user = insert(:user)
      other = insert(:user)
      organization = insert(:organization)
      insert(:organization_user, user: user, organization: organization, role: "admin")
      insert(:organization_user, user: other, organization: organization, role: "admin")

      assert {:ok, _} = Users.delete_eligibility(user)
    end

    test "blocks organization service accounts" do
      organization = insert(:organization)
      assert {:error, :organization_account} = Users.delete_eligibility(organization.user)
    end

    test "does not warn about private repository packages" do
      user = insert(:user)
      repository = insert(:repository)

      insert(:package,
        repository_id: repository.id,
        package_owners: [build(:package_owner, user: user)]
      )

      assert {:ok, %{sole_owned_packages: []}} = Users.delete_eligibility(user)
    end
  end

  describe "delete_request/2 and delete_confirm/3" do
    test "creates a request, emails the confirmation link, and confirm deletes the account" do
      user = insert(:user)
      username = user.username

      assert :ok = Users.delete_request(user, audit: audit_data(user))

      request = Repo.get_by!(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)
      user = Repo.preload(user, :emails)
      key = account_deletion_key()

      request_log = Repo.get_by(Hexpm.Accounts.AuditLog, action: "user.delete.request")
      assert request_log.user_id == user.id

      assert :ok = Users.delete_confirm(user, key, audit: audit_data(user))
      refute Repo.get(User, user.id)
      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(username))
      refute Repo.get(Hexpm.Accounts.AccountDeletionRequest, request.id)
    end

    test "stores a hash of the mailed key, never the key" do
      user = insert(:user)
      :ok = Users.delete_request(user, audit: audit_data(user))
      key = account_deletion_key()

      request = Repo.get_by!(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)
      assert request.key_hash == :crypto.hash(:sha256, key)
      assert request.key == nil
    end

    test "a new request replaces the previous one" do
      user = insert(:user)

      assert :ok = Users.delete_request(user, audit: audit_data(user))
      first = Repo.get_by!(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)
      first_key = account_deletion_key()

      assert :ok = Users.delete_request(user, audit: audit_data(user))
      second = Repo.get_by!(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)

      assert first.id != second.id

      assert {:error, :invalid_request} =
               Users.delete_confirm(user, first_key, audit: audit_data(user))

      assert Repo.get(User, user.id)
    end

    test "confirm rejects a wrong, expired, or foreign key" do
      user = insert(:user)
      attacker = insert(:user)

      assert :ok = Users.delete_request(user, audit: audit_data(user))
      key = account_deletion_key()

      # wrong key
      assert {:error, :invalid_request} =
               Users.delete_confirm(user, "deadbeef", audit: audit_data(user))

      # foreign key: attacker's own request used against user's account
      assert :ok = Users.delete_request(attacker, audit: audit_data(attacker))
      attacker_key = account_deletion_key()

      assert {:error, :invalid_request} =
               Users.delete_confirm(user, attacker_key, audit: audit_data(user))

      # expired key
      Repo.update_all(Hexpm.Accounts.AccountDeletionRequest,
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -2, :day)]
      )

      assert {:error, :invalid_request} =
               Users.delete_confirm(user, key, audit: audit_data(user))

      assert Repo.get(User, user.id)
    end

    test "request is blocked for users failing eligibility" do
      user = insert(:user)
      organization = insert(:organization)
      insert(:organization_user, user: user, organization: organization, role: "admin")

      assert {:error, {:organizations, _}} = Users.delete_request(user, audit: audit_data(user))
    end

    test "request is rejected for users without a primary email" do
      user = insert(:user, emails: [])

      assert {:error, :no_primary_email} = Users.delete_request(user, audit: audit_data(user))
      refute Repo.get_by(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)
    end

    test "changing the password deletes pending requests" do
      user = insert(:user)
      assert :ok = Users.delete_request(user, audit: audit_data(user))

      {:ok, session, _token} =
        UserSessions.create_browser_session(user, audit: audit_data(user))

      {:ok, _} =
        Users.update_password(
          user,
          session,
          %{
            "password_current" => "password",
            "password" => "new_password_123",
            "password_confirmation" => "new_password_123"
          },
          false,
          audit: audit_data(user)
        )

      refute Repo.get_by(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)
    end

    test "changing the primary email deletes the pending request" do
      user = insert(:user)
      assert :ok = Users.delete_request(user, audit: audit_data(user))
      key = account_deletion_key()

      {:ok, user} = Users.add_email(user, %{email: "new@example.com"}, audit: audit_data(user))
      new_email = Enum.find(user.emails, &(&1.email == "new@example.com"))

      Repo.update!(
        Ecto.Changeset.change(new_email, verified: true, verified_at: DateTime.utc_now())
      )

      user = Users.get_by_id(user.id, [:emails])
      :ok = Users.primary_email(user, %{"email" => "new@example.com"}, audit: audit_data(user))

      refute Repo.get_by(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)

      user = Users.get_by_id(user.id, [:emails])

      assert {:error, :invalid_request} =
               Users.delete_confirm(user, key, audit: audit_data(user))
    end

    test "password reset deletes pending requests" do
      user = insert(:user)
      assert :ok = Users.delete_request(user, audit: audit_data(user))

      :ok = Users.password_reset_init(user.username, audit: audit_data(user))
      user = Users.get_by_id(user.id, [:emails, :password_resets])
      reset_key = password_reset_key()

      :ok =
        Users.password_reset_finish(
          user.username,
          reset_key,
          %{
            "username" => user.username,
            "password" => "new_password_123",
            "password_confirmation" => "new_password_123"
          },
          false,
          audit: audit_data(user)
        )

      refute Repo.get_by(Hexpm.Accounts.AccountDeletionRequest, user_id: user.id)
    end

    test "confirm is blocked when eligibility changed after the request" do
      user = insert(:user)
      assert :ok = Users.delete_request(user, audit: audit_data(user))
      key = account_deletion_key()

      organization = insert(:organization)
      insert(:organization_user, user: user, organization: organization, role: "admin")

      assert {:error, {:organizations, _}} =
               Users.delete_confirm(user, key, audit: audit_data(user))

      assert Repo.get(User, user.id)
    end

    test "confirm rejects a nil key" do
      user = insert(:user)
      assert :ok = Users.delete_request(user, audit: audit_data(user))

      assert {:error, :invalid_request} = Users.delete_confirm(user, nil, audit: audit_data(user))
      assert Repo.get(User, user.id)
    end
  end

  describe "password resets when a domain lapsed" do
    setup do
      user =
        insert(:user,
          emails: [
            build(:email, email: "user@lapsed.com", verified_at: ~U[2020-01-01 00:00:00.000000Z]),
            build(:email,
              email: "user@other.com",
              primary: false,
              public: false,
              gravatar: false
            )
          ]
        )

      insert(:email_domain, host: "lapsed.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      %{user: user}
    end

    test "go to the other verified addresses instead of the primary", %{user: user} do
      :ok = Users.password_reset_init(user.username, audit: audit_data(user))

      assert reset_recipients() == [[{user.username, "user@other.com"}]]
      assert [%{email: "user@other.com"}] = Repo.preload(user, :password_resets).password_resets

      audit = Repo.get_by!(AuditLog, action: "password.reset.init")
      assert audit.params == %{"emails" => ["user@other.com"]}
    end

    test "skip unverified and blocked addresses", %{user: user} do
      Repo.update_all(from(e in Email, where: e.email == "user@other.com"),
        set: [verified: false, verified_at: nil]
      )

      insert(:email,
        user: user,
        email: "user@sub.lapsed.com",
        primary: false,
        public: false,
        gravatar: false
      )

      insert(:email_domain, host: "sub.lapsed.com", registered_at: DateTime.utc_now())

      :ok = Users.password_reset_init(user.username, audit: audit_data(user))

      assert reset_recipients() == []
      assert Repo.preload(user, :password_resets).password_resets == []

      audit = Repo.get_by!(AuditLog, action: "password.reset.init")
      assert audit.params == %{"emails" => []}
    end

    test "reset the password with the key sent to the other address", %{user: user} do
      :ok = Users.password_reset_init(user.username, audit: audit_data(user))
      key = password_reset_key()

      assert :ok = finish_reset(user, key)
    end

    test "stop working when the domain lapses after the reset was sent" do
      user = insert(:user, emails: [build(:email, email: "user@later.com")])
      :ok = Users.password_reset_init(user.username, audit: audit_data(user))
      key = password_reset_key()

      insert(:email_domain, host: "later.com", lapsed_at: DateTime.add(DateTime.utc_now(), 60))

      refute Users.can_reset_password?(user, key)
      assert :error = finish_reset(user, key)
    end

    test "go to the primary again after it is verified again", %{user: user} do
      primary = Enum.find(user.emails, & &1.primary)
      Repo.update!(Email.verify(primary))

      :ok = Users.password_reset_init(user.username, audit: audit_data(user))

      assert reset_recipients() == [[{user.username, "user@lapsed.com"}]]
    end

    test "the blocked address can be verified again", %{user: user} do
      assert :ok = Users.resend_verify_email(user, %{"email" => "user@lapsed.com"})
      key = email_verification_key()

      assert :ok = Users.verify_email(user.username, "user@lapsed.com", key, user)
      user = Users.get_by_id(user.id, [:emails])
      assert [%{email: "user@lapsed.com"}] = Users.password_reset_emails(user)
    end

    test "the blocked address can't be verified again without logging in", %{user: user} do
      assert :ok = Users.resend_verify_email(user, %{"email" => "user@lapsed.com"})
      key = email_verification_key()

      assert {:error, :login_required} =
               Users.verify_email(user.username, "user@lapsed.com", key, nil)

      other = insert(:user)

      assert {:error, :login_required} =
               Users.verify_email(user.username, "user@lapsed.com", key, other)

      user = Users.get_by_id(user.id, [:emails])
      assert [%{email: "user@other.com"}] = Users.password_reset_emails(user)
    end

    test "an address that isn't blocked can't be verified again", %{user: user} do
      assert {:error, :already_verified} =
               Users.resend_verify_email(user, %{"email" => "user@other.com"})
    end

    test "security resets from an administrator go to the other addresses too", %{user: user} do
      assert :ok = Hexpm.AdminTasks.security_password_reset(user.username)

      assert_received {:email, %Swoosh.Email{private: %{type: "security_password_reset"}} = email}
      assert email.to == [{user.username, "user@other.com"}]
    end
  end

  defp reset_recipients() do
    receive do
      {:email, %Swoosh.Email{private: %{type: "password_reset_request"}} = email} ->
        [email.to | reset_recipients()]
    after
      0 -> []
    end
  end

  defp finish_reset(user, key) do
    Users.password_reset_finish(
      user.username,
      key,
      %{"password" => "new_password_123", "password_confirmation" => "new_password_123"},
      false,
      audit: audit_data(user)
    )
  end

  describe "update_password/4" do
    test "revokes the other sessions and the OAuth tokens" do
      user = insert(:user)
      {:ok, current, _token} = UserSessions.create_browser_session(user, audit: audit_data(user))
      {:ok, other, _token} = UserSessions.create_browser_session(user, audit: audit_data(user))

      client = insert(:oauth_client)
      oauth_session = insert(:oauth_session, user: user, client_id: client.client_id)

      {:ok, token} =
        Tokens.create_and_insert_for_user(
          user,
          client.client_id,
          ["api:read"],
          "authorization_code",
          "test",
          user_session_id: oauth_session.id
        )

      {:ok, _user} =
        Users.update_password(
          user,
          current,
          %{
            "password_current" => "password",
            "password" => "new_password_123",
            "password_confirmation" => "new_password_123"
          },
          false,
          audit: audit_data(user)
        )

      refute Repo.get!(UserSession, current.id).revoked_at
      assert Repo.get!(UserSession, other.id).revoked_at
      assert Repo.get!(UserSession, oauth_session.id).revoked_at
      assert Repo.get!(Token, token.id).revoked_at
    end

    test "revokes the keys only when asked to" do
      for revoke_keys? <- [false, true] do
        user = insert(:user)
        key = insert(:key, user: user)

        {:ok, session, _token} =
          UserSessions.create_browser_session(user, audit: audit_data(user))

        {:ok, _user} =
          Users.update_password(
            user,
            session,
            %{
              "password_current" => "password",
              "password" => "new_password_123",
              "password_confirmation" => "new_password_123"
            },
            revoke_keys?,
            audit: audit_data(user)
          )

        assert Hexpm.Accounts.Key.revoked?(Repo.get!(Hexpm.Accounts.Key, key.id)) == revoke_keys?
      end
    end

    test "revokes nothing when the current password is wrong" do
      user = insert(:user)
      {:ok, current, _token} = UserSessions.create_browser_session(user, audit: audit_data(user))
      {:ok, other, _token} = UserSessions.create_browser_session(user, audit: audit_data(user))

      {:error, _changeset} =
        Users.update_password(
          user,
          current,
          %{
            "password_current" => "wrong_password",
            "password" => "new_password_123",
            "password_confirmation" => "new_password_123"
          },
          false,
          audit: audit_data(user)
        )

      refute Repo.get!(UserSession, other.id).revoked_at
    end
  end

  describe "email verification keys" do
    test "stores a hash of the mailed key, never the key" do
      user = insert(:user)
      {:ok, user} = Users.add_email(user, %{email: "new@example.com"}, audit: audit_data(user))
      key = email_verification_key()

      email = Repo.get_by!(Hexpm.Accounts.Email, email: "new@example.com")
      assert email.verification_key_hash == :crypto.hash(:sha256, key)
      assert email.verification_key == nil

      assert :ok = Users.verify_email(user.username, "new@example.com", key, user)
      refute Repo.get_by!(Hexpm.Accounts.Email, email: "new@example.com").verification_key_hash
    end

    test "resending mails a new key and the old one stops working" do
      user = insert(:user)
      {:ok, user} = Users.add_email(user, %{email: "new@example.com"}, audit: audit_data(user))
      old_key = email_verification_key()

      assert :ok = Users.resend_verify_email(user, %{"email" => "new@example.com"})
      new_key = email_verification_key()

      refute new_key == old_key
      assert :error = Users.verify_email(user.username, "new@example.com", old_key, user)
      assert :ok = Users.verify_email(user.username, "new@example.com", new_key, user)
    end
  end

  describe "update_profile/3 when user is an organization" do
    test "updates full_name" do
      organization = insert(:organization, user: build(:user, full_name: "Old Full Name"))

      {:ok, updated_user} =
        Users.update_profile(
          organization.user,
          %{"full_name" => "New Full Name"},
          audit: audit_data(build(:user))
        )

      assert %{full_name: "New Full Name"} = updated_user
    end

    test "updates handles" do
      organization = insert(:organization, user: build(:user))

      {:ok, updated_user} =
        Users.update_profile(
          organization.user,
          %{
            "handles" => %{
              "twitter" => "twitter",
              "bluesky" => "bluesky",
              "github" => "github",
              "elixirforum" => "elixirforum",
              "freenode" => "freenode",
              "slack" => "slack",
              "url" => "https://example.com"
            }
          },
          audit: audit_data(build(:user))
        )

      assert %{
               twitter: "twitter",
               bluesky: "bluesky",
               github: "github",
               elixirforum: "elixirforum",
               freenode: "freenode",
               slack: "slack",
               url: "https://example.com"
             } = updated_user.handles
    end

    test "audits user.update action" do
      organization =
        insert(:organization, user: build(:user, username: "organization.user", emails: []))

      current_user = insert(:user)

      {:ok, _} =
        Users.update_profile(
          organization.user,
          %{},
          audit: audit_data(current_user)
        )

      assert [%{action: "user.update", params: %{"username" => "organization.user"}}] =
               Hexpm.Accounts.AuditLogs.all_by(current_user)
    end

    test "inserts public email if it doesn't exist yet" do
      organization = insert(:organization, user: build(:user, emails: []))
      current_user = insert(:user)
      email = Hexpm.Fake.sequence(:email)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"public_email" => email},
          audit: audit_data(current_user)
        )

      assert user_email = Users.get_maybe_unverified_email(email)
      assert user_email.user_id == organization.user.id
      assert user_email.public
    end

    test "updates public email if it exists" do
      old_email = Hexpm.Fake.sequence(:email)
      new_email = Hexpm.Fake.sequence(:email)

      organization =
        insert(:organization,
          user: build(:user, emails: [build(:email, email: old_email, public: true)])
        )

      current_user = insert(:user)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"public_email" => new_email},
          audit: audit_data(current_user)
        )

      refute Users.get_maybe_unverified_email(old_email)
      assert email = Users.get_maybe_unverified_email(new_email)
      assert email.user_id == organization.user.id
      assert email.public
    end

    test "inserts gravatar email if it doesn't exist yet" do
      organization = insert(:organization, user: build(:user, emails: []))
      current_user = insert(:user)
      email = Hexpm.Fake.sequence(:email)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"gravatar_email" => email},
          audit: audit_data(current_user)
        )

      assert user_email = Users.get_maybe_unverified_email(email)
      assert user_email.user_id == organization.user.id
      assert user_email.gravatar
    end

    test "updates gravatar email if it exists" do
      old_email = Hexpm.Fake.sequence(:email)
      new_email = Hexpm.Fake.sequence(:email)

      organization =
        insert(:organization,
          user: build(:user, emails: [build(:email, email: old_email, gravatar: true)])
        )

      current_user = insert(:user)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"gravatar_email" => new_email},
          audit: audit_data(current_user)
        )

      refute Users.get_maybe_unverified_email(old_email)
      assert email = Users.get_maybe_unverified_email(new_email)
      assert email.user_id == organization.user.id
      assert email.gravatar
    end

    test "inserts same public and gravatar email" do
      organization = insert(:organization, user: build(:user, emails: []))
      current_user = insert(:user)
      email = Hexpm.Fake.sequence(:email)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"public_email" => email, "gravatar_email" => email},
          audit: audit_data(current_user)
        )

      assert user_email = Users.get_maybe_unverified_email(email)
      assert user_email.user_id == organization.user.id
      assert user_email.public
      assert user_email.gravatar
    end

    test "returns {:error, changeset} when public_email is invalid" do
      organization = insert(:organization, user: build(:user, emails: []))

      assert {:error, _changeset} =
               Users.update_profile(
                 organization.user,
                 %{"public_email" => "public"},
                 audit: audit_data(build(:user))
               )
    end

    test "returns {:error, changeset} when gravatar_email is invalid" do
      organization = insert(:organization, user: build(:user, emails: []))

      assert {:error, _changeset} =
               Users.update_profile(
                 organization.user,
                 %{"gravatar_email" => "gravatar"},
                 audit: audit_data(build(:user))
               )
    end

    test "removes public email when public_email is empty" do
      old_email = Hexpm.Fake.sequence(:email)

      organization =
        insert(:organization,
          user: build(:user, emails: [build(:email, email: old_email, public: true)])
        )

      current_user = insert(:user)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"public_email" => ""},
          audit: audit_data(current_user)
        )

      refute Users.get_maybe_unverified_email(old_email)
    end

    test "does nothing to emails when public_email is empty" do
      organization = insert(:organization, user: build(:user, emails: []))

      assert {:ok, _updated_user} =
               Users.update_profile(
                 organization.user,
                 %{"public_email" => ""},
                 audit: audit_data(build(:user))
               )
    end

    test "removes gravatar email when gravatar_email is empty" do
      old_email = Hexpm.Fake.sequence(:email)

      organization =
        insert(:organization,
          user: build(:user, emails: [build(:email, email: old_email, gravatar: true)])
        )

      current_user = insert(:user)

      {:ok, _updated_user} =
        Users.update_profile(
          organization.user,
          %{"gravatar_email" => ""},
          audit: audit_data(current_user)
        )

      refute Users.get_maybe_unverified_email(old_email)
    end

    test "does nothing to emails when gravatar_email is empty" do
      organization = insert(:organization, user: build(:user, emails: []))

      assert {:ok, _updated_user} =
               Users.update_profile(
                 organization.user,
                 %{"gravatar_email" => ""},
                 audit: audit_data(build(:user))
               )
    end

    test "update two emails" do
      organization = insert(:organization, user: build(:user, emails: []))
      first_email = Hexpm.Fake.sequence(:email)
      second_email = Hexpm.Fake.sequence(:email)

      assert {:ok, _updated_user} =
               Users.update_profile(
                 organization.user,
                 %{
                   "public_email" => first_email,
                   "gravatar_email" => second_email
                 },
                 audit: audit_data(build(:user))
               )
    end
  end

  defp archived_rows(table) do
    :audit_bucket
    |> Hexpm.Store.list("#{table}-")
    |> Enum.sort()
    |> Enum.flat_map(fn key ->
      :audit_bucket
      |> Hexpm.Store.get(key)
      |> :zlib.gunzip()
      |> String.split("\n", trim: true)
      |> Enum.map(&JSON.decode!/1)
    end)
  end
end
