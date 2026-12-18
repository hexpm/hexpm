defmodule Hexpm.AdminTasksTest do
  use Hexpm.DataCase, async: true
  use Oban.Testing, repo: Hexpm.RepoBase
  import Swoosh.TestAssertions

  alias Hexpm.AdminTasks
  alias Hexpm.Accounts.{Organization, Organizations, OrganizationUser, User}
  alias Hexpm.Emails.{OutboxEntry, OutboxWorker}
  alias Hexpm.PackageReports.Report
  alias Hexpm.Repository.{Package, PackageOwner, Release}

  describe "change_password/3" do
    test "changes password by username" do
      user = insert(:user, username: "testuser")

      assert :ok = AdminTasks.change_password(:username, "testuser", "new_password")

      updated_user = Repo.get!(User, user.id)
      assert Bcrypt.verify_pass("new_password", updated_user.password)
    end

    test "changes password by email" do
      email = Fake.sequence(:email)
      user = insert(:user, emails: [build(:email, email: email)])

      assert :ok = AdminTasks.change_password(:email, email, "new_password")

      updated_user = Repo.get!(User, user.id)
      assert Bcrypt.verify_pass("new_password", updated_user.password)
    end

    test "revokes the user's sessions, records the change and emails the user" do
      user = insert(:user)
      session = insert(:session, user_id: user.id)

      assert :ok = AdminTasks.change_password(:username, user.username, "new_password")

      assert Repo.get!(Hexpm.UserSession, session.id).revoked_at

      log = Repo.get_by!(Hexpm.Accounts.AuditLog, user_id: user.id, action: "password.update")
      assert log.user_agent == "ADMIN"

      assert_email_sent(fn email ->
        assert email.subject == "Hex.pm - Your password was changed"
        assert Enum.map(email.to, &elem(&1, 1)) == [User.email(user, :primary)]
      end)
    end

    test "deletes the user's pending account deletion requests" do
      user = insert(:user)

      Ecto.build_assoc(user, :account_deletion_requests)
      |> Hexpm.Accounts.AccountDeletionRequest.changeset(user)
      |> Repo.insert!()

      assert :ok = AdminTasks.change_password(:username, user.username, "new_password")

      refute Repo.exists?(Ecto.assoc(user, :account_deletion_requests))
    end

    test "refuses an organization" do
      organization = insert(:organization)

      assert {:error, :organization_user} =
               AdminTasks.change_password(:username, organization.name, "new_password")

      assert Repo.get!(User, organization.user.id).password == organization.user.password
      assert_no_email_sent()
    end

    test "keeps the sessions when the password is refused" do
      user = insert(:user)
      session = insert(:session, user_id: user.id)

      assert {:error, %Ecto.Changeset{}} =
               AdminTasks.change_password(:username, user.username, "short12")

      refute Repo.get!(Hexpm.UserSession, session.id).revoked_at
      refute Repo.get_by(Hexpm.Accounts.AuditLog, user_id: user.id, action: "password.update")
    end

    test "returns error for nonexistent username" do
      assert {:error, :user_not_found} =
               AdminTasks.change_password(:username, "nonexistent", "password")
    end

    test "returns error for nonexistent email" do
      assert {:error, :user_not_found} =
               AdminTasks.change_password(:email, "nonexistent@example.com", "password")
    end
  end

  describe "reset_tfa/1" do
    test "disables 2FA for user with 2FA enabled" do
      user = insert(:user_with_tfa)

      assert User.tfa_enabled?(user)
      assert :ok = AdminTasks.reset_tfa(user.username)

      updated_user = Repo.get!(User, user.id)
      refute User.tfa_enabled?(updated_user)
    end

    test "returns error when 2FA is not enabled" do
      user = insert(:user)

      assert {:error, :tfa_not_enabled} = AdminTasks.reset_tfa(user.username)
    end

    test "returns error for nonexistent user" do
      assert {:error, :user_not_found} = AdminTasks.reset_tfa("nonexistent")
    end

    test "finds user by email" do
      email = Fake.sequence(:email)
      user = insert(:user_with_tfa, emails: [build(:email, email: email)])

      assert :ok = AdminTasks.reset_tfa(email)

      updated_user = Repo.get!(User, user.id)
      refute User.tfa_enabled?(updated_user)
    end
  end

  describe "remove_user/1" do
    test "removes user" do
      user = insert(:user)
      user_id = user.id

      assert :ok = AdminTasks.remove_user(user.username)

      refute Repo.get(User, user_id)
    end

    test "returns error for nonexistent user" do
      assert {:error, :user_not_found} = AdminTasks.remove_user("nonexistent")
    end

    test "reserves the username and writes an audit log" do
      user = insert(:user)
      username = user.username

      assert :ok = AdminTasks.remove_user(user.username)

      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(username))

      delete_log = Repo.get_by(Hexpm.Accounts.AuditLog, action: "user.delete")
      assert delete_log
      assert delete_log.params["username"] == username
      assert delete_log.user_agent == "ADMIN"
    end

    test "does not send a notification email when removing a user" do
      user = insert(:user)

      assert :ok = AdminTasks.remove_user(user.username)

      refute_email_sent()
    end

    test "removes user with associated records" do
      user = insert(:user)
      user_id = user.id
      email_ids = Enum.map(user.emails, & &1.id)

      key = insert(:key, user: user)
      package = insert(:package)
      package_owner = insert(:package_owner, package: package, user: user)
      session = insert(:session, user_id: user.id)
      oauth_client = insert(:oauth_client)
      oauth_token = insert(:oauth_token, user: user, client_id: oauth_client.client_id)

      audit_log =
        insert(:audit_log,
          user: user,
          action: "test.action",
          user_data: %{"id" => user.id, "username" => user.username}
        )

      audit_log_with_key =
        insert(:audit_log,
          user: user,
          key: key,
          action: "test.key_action",
          user_data: %{"id" => user.id, "username" => user.username},
          key_data: %{"id" => key.id, "name" => key.name}
        )

      organization = insert(:organization)
      org_user = insert(:organization_user, user: user, organization: organization)

      password_reset =
        Repo.insert!(%Hexpm.Accounts.PasswordReset{
          key_hash: :crypto.hash(:sha256, "test_key"),
          email: "test@example.com",
          user_id: user.id
        })

      release = insert(:release, package: package, publisher: user)

      assert :ok = AdminTasks.remove_user(user.username)

      refute Repo.get(User, user_id)

      # CASCADE deletes
      for email_id <- email_ids do
        refute Repo.get(Hexpm.Accounts.Email, email_id)
      end

      refute Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.get(Hexpm.Repository.PackageOwner, package_owner.id)
      refute Repo.get(Hexpm.UserSession, session.id)
      refute Repo.get(Hexpm.OAuth.Token, oauth_token.id)
      refute Repo.get(Hexpm.Accounts.OrganizationUser, org_user.id)
      refute Repo.get(Hexpm.Accounts.PasswordReset, password_reset.id)

      # SET NULL preserves records, user_data and key_data survive deletion
      audit_log_reloaded = Repo.get(Hexpm.Accounts.AuditLog, audit_log.id)
      assert audit_log_reloaded.user_id == nil
      assert audit_log_reloaded.user_data["username"] == user.username

      audit_log_with_key_reloaded = Repo.get(Hexpm.Accounts.AuditLog, audit_log_with_key.id)
      assert audit_log_with_key_reloaded.user_id == nil
      assert audit_log_with_key_reloaded.key_id == nil
      assert audit_log_with_key_reloaded.user_data["username"] == user.username
      assert audit_log_with_key_reloaded.key_data["name"] == key.name
      assert Repo.get(Release, release.id).publisher_id == nil
    end
  end

  describe "remove_user/2 with delete_packages" do
    test "deletes sole-owned packages" do
      user = insert(:user)
      package = insert(:package)
      insert(:package_owner, package: package, user: user)
      package_id = package.id

      assert :ok = AdminTasks.remove_user(user.username, delete_packages: true)

      refute Repo.get(User, user.id)
      refute Repo.get(Package, package_id)
    end

    test "keeps the reports of the deleted packages and links them to the run" do
      user = insert(:user)
      package = insert(:package, name: "spammy")
      insert(:package_owner, package: package, user: user)
      report = insert(:package_report, package: package)
      shared = insert(:package)
      insert(:package_owner, package: shared, user: user)
      insert(:package_owner, package: shared, user: insert(:user))
      insert(:package_report, package: shared)

      assert :ok = AdminTasks.remove_user(user.username, delete_packages: true)

      kept = Repo.get!(Report, report.id)
      assert kept.package_id == nil
      assert kept.package_data == %{"name" => "spammy", "repository" => "hexpm"}

      assert [log] = AdminTasks.target_audit_logs(:package_report, report.id)
      assert log.action == "remove_user"
      assert log.params["reports"] == [report.id]
    end

    test "preserves packages with multiple owners" do
      user = insert(:user)
      other_user = insert(:user)
      package = insert(:package)
      insert(:package_owner, package: package, user: user)
      insert(:package_owner, package: package, user: other_user)
      package_id = package.id

      assert :ok = AdminTasks.remove_user(user.username, delete_packages: true)

      refute Repo.get(User, user.id)
      assert Repo.get(Package, package_id)
    end

    test "without option leaves packages intact" do
      user = insert(:user)
      package = insert(:package)
      insert(:package_owner, package: package, user: user)
      insert(:release, package: package, publisher: user)
      package_id = package.id

      assert :ok = AdminTasks.remove_user(user.username)

      refute Repo.get(User, user.id)
      assert Repo.get(Package, package_id)
    end
  end

  describe "remove_user/2 with reason" do
    test "emails the user why the account was removed" do
      user = insert(:user)
      address = User.email(user, :primary)

      assert :ok =
               AdminTasks.remove_user(user.username,
                 reason: "The account only published packages advertising an unrelated site."
               )

      assert_email_sent(fn email ->
        assert email.to == [{user.username, address}]
        assert email.subject == "Hex.pm - Your account was removed"
        assert email.text_body =~ user.username
        assert email.text_body =~ "advertising an unrelated site"
        assert email.html_body =~ "advertising an unrelated site"
      end)
    end

    test "escapes the reason in the html email" do
      user = insert(:user)

      assert :ok = AdminTasks.remove_user(user.username, reason: "<script>alert(1)</script>")

      assert_email_sent(fn email ->
        refute email.html_body =~ "<script>"
        assert email.html_body =~ "&lt;script&gt;"
      end)
    end

    test "sends one email when sole-owned packages are deleted too" do
      user = insert(:user)
      package = insert(:package)
      insert(:package_owner, package: package, user: user)
      package_id = package.id

      assert :ok =
               AdminTasks.remove_user(user.username,
                 delete_packages: true,
                 reason: "Bulk spam publishing."
               )

      refute Repo.get(Package, package_id)

      assert_email_sent(fn email ->
        assert email.subject == "Hex.pm - Your account was removed"
      end)

      refute_email_sent()
    end

    test "sends the canned text for a reason id" do
      user = insert(:user)

      assert :ok = AdminTasks.remove_user(user.username, reason: :spam_account)

      assert_email_sent(fn email ->
        assert email.text_body =~ AdminTasks.reasons(:user)[:spam_account]
      end)
    end

    test "rejects an unknown reason without deleting the user" do
      user = insert(:user)
      user_id = user.id

      assert {:error, {:unknown_reason, :empty}} =
               AdminTasks.remove_user(user.username, reason: :empty)

      assert Repo.get(User, user_id)
      refute_email_sent()
    end

    test "says the packages went too when delete_packages deleted them" do
      user = insert(:user)
      package = insert(:package)
      insert(:package_owner, package: package, user: user)

      assert :ok =
               AdminTasks.remove_user(user.username,
                 delete_packages: true,
                 reason: :spam_account
               )

      assert_email_sent(fn email ->
        assert email.text_body =~ "along with the packages it was the only owner of"
      end)
    end

    test "does not mention packages when none were deleted" do
      user = insert(:user)

      assert :ok = AdminTasks.remove_user(user.username, reason: :spam_account)

      assert_email_sent(fn email ->
        refute email.text_body =~ "along with the packages"
        assert email.text_body =~ "The username has been retired"
      end)
    end

    # An unverified address was never proved to belong to the account, and a
    # removal notice accuses whoever receives it.
    test "does not accuse an address the account never verified" do
      user = insert(:user, emails: [build(:email, verified_at: nil)])

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert :ok = AdminTasks.remove_user(user.username, reason: :malware)
        end)

      refute Repo.get(User, user.id)
      assert log =~ "found no address for user #{user.username}"
      refute_email_sent()
    end
  end

  describe "the removal emails themselves" do
    # The appeal line is the only actionable thing in these emails and nothing
    # asserted it, so replacing Common.questions_notice/1 or reason_heading/0
    # with a literal left the whole suite green.
    test "each one carries the reason, its heading, and how to appeal" do
      user = build(:user)

      emails = [
        Hexpm.Emails.package_removed([user], "pkg", "Because of a thing."),
        Hexpm.Emails.release_removed([user], "pkg", "1.0.0", 2, "Because of a thing."),
        Hexpm.Emails.account_removed(user, false, "Because of a thing.")
      ]

      for email <- emails do
        assert email.text_body =~ "Reason:"
        assert email.text_body =~ "Because of a thing."
        assert email.text_body =~ "contact support at support@hex.pm"
        assert email.text_body =~ "/policies/termsofservice"

        assert email.html_body =~ "Reason:"
        assert email.html_body =~ "Because of a thing."
        assert email.html_body =~ "mailto:support@hex.pm"
        assert email.html_body =~ "/policies/termsofservice"
      end
    end

    test "a multi-paragraph reason becomes separate paragraphs in the html" do
      email = Hexpm.Emails.account_removed(build(:user), false, "First one.\n\nSecond one.")

      assert email.text_body =~ "First one."
      assert email.text_body =~ "Second one."
      assert email.html_body =~ ~r/First one\..*<\/p>.*<p[^>]*>\s*Second one\./s
    end
  end

  describe "reasons/1" do
    test "lists only the reasons that fit the scope" do
      assert :name_squatting in Keyword.keys(AdminTasks.reasons(:package))
      refute :name_squatting in Keyword.keys(AdminTasks.reasons(:release))
      refute :name_squatting in Keyword.keys(AdminTasks.reasons(:user))

      assert :spam_account in Keyword.keys(AdminTasks.reasons(:user))
      refute :spam_account in Keyword.keys(AdminTasks.reasons(:package))
    end

    # A lint against future typos, not a check that the wording is any good.
    test "no reason text is a stub" do
      for scope <- [:package, :release, :user], {id, text} <- AdminTasks.reasons(scope) do
        assert String.length(text) > 20, "#{id} is too short to explain anything"
        assert String.ends_with?(text, "."), "#{id} does not end in a sentence"
      end
    end

    test "no reason text names the subject the email already named" do
      for scope <- [:package, :release, :user], {id, text} <- AdminTasks.reasons(scope) do
        refute text =~ ~r/\bthis account\b/i, "#{id} names the subject"
        refute text =~ ~r/\byour (account|package)\b/i, "#{id} names the subject"
      end
    end

    test "raises a readable error on an unknown scope" do
      assert_raise ArgumentError, ~r/unknown scope :packages/, fn ->
        AdminTasks.reasons(:packages)
      end
    end
  end

  describe "block_email_domain/2" do
    test "blocks new addresses on the domain and leaves existing ones" do
      user = insert(:user, emails: [build(:email, email: "old@farm.example")])

      assert :ok = AdminTasks.block_email_domain("farm.example", comment: "signup farm")

      assert [%{domain: "farm.example", comment: "signup farm"}] =
               AdminTasks.blocked_email_domains()

      assert {:error, changeset} =
               Hexpm.Accounts.Users.add_email(user, %{email: "new@farm.example"},
                 audit: audit_data(user)
               )

      assert errors_on(changeset)[:email] == "uses a blocked domain"

      assert Repo.get!(User, user.id) |> Repo.preload(:emails) |> Map.fetch!(:emails) |> length() ==
               1
    end

    test "rejects a domain that is already blocked or malformed" do
      assert :ok = AdminTasks.block_email_domain("farm.example")
      assert {:error, changeset} = AdminTasks.block_email_domain("FARM.example")
      assert errors_on(changeset)[:domain] == "has already been taken"

      assert {:error, changeset} = AdminTasks.block_email_domain("not a domain")
      assert errors_on(changeset)[:domain] == "has invalid format"
    end
  end

  describe "unblock_email_domain/1" do
    test "removes the block" do
      assert :ok = AdminTasks.block_email_domain("farm.example")
      assert :ok = AdminTasks.unblock_email_domain("farm.example")
      assert AdminTasks.blocked_email_domains() == []
      assert {:error, :not_found} = AdminTasks.unblock_email_domain("farm.example")
    end
  end

  describe "rename_user/2" do
    test "refuses a reserved name" do
      user = insert(:user)
      Repo.insert!(%Hexpm.Accounts.ReservedUsername{name: "graveyard"})

      assert {:error, :name_reserved} = AdminTasks.rename_user(user.username, "graveyard")
      assert Repo.get!(User, user.id).username == user.username
    end

    test "renames user" do
      user = insert(:user, username: "oldname")

      assert :ok = AdminTasks.rename_user("oldname", "newname")

      updated_user = Repo.get!(User, user.id)
      assert updated_user.username == "newname"
    end

    test "reserves the old name" do
      insert(:user, username: "oldname")

      assert :ok = AdminTasks.rename_user("oldname", "newname")

      assert Repo.get_by(Hexpm.Accounts.ReservedUsername, name: "oldname")
    end

    test "refuses a name that isn't a valid username" do
      user = insert(:user, username: "oldname")

      for name <- ["new name", "new@example.com", "new/name", "ab", "hexpm"] do
        assert {:error, %Ecto.Changeset{errors: [username: _error]}} =
                 AdminTasks.rename_user("oldname", name)
      end

      assert Repo.get!(User, user.id).username == "oldname"
      refute Repo.get_by(Hexpm.Accounts.ReservedUsername, name: "oldname")
    end

    test "refuses the name the user already has without reserving it" do
      insert(:user, username: "oldname")

      for name <- ["oldname", "OLDNAME"] do
        assert {:error, :same_name} = AdminTasks.rename_user("oldname", name)
      end

      refute Repo.get_by(Hexpm.Accounts.ReservedUsername, name: "oldname")
    end

    test "refuses a name another user has" do
      insert(:user, username: "oldname")
      insert(:user, username: "taken")

      assert {:error, %Ecto.Changeset{errors: [username: _error]}} =
               AdminTasks.rename_user("oldname", "taken")
    end

    test "refuses an organization" do
      organization = insert(:organization)

      assert {:error, :organization_user} =
               AdminTasks.rename_user(organization.name, "newname")

      assert Repo.get!(User, organization.user.id).username == organization.name
    end

    test "returns error for nonexistent user" do
      assert {:error, :user_not_found} = AdminTasks.rename_user("nonexistent", "newname")
    end
  end

  describe "organization recovery" do
    setup do
      organization = insert(:organization)
      insert(:organization_user, organization: organization, user: insert(:user), role: "admin")

      stub(Hexpm.Billing.Mock, :get, fn _organization, _opts ->
        %{"email" => "billing@example.com"}
      end)

      %{organization: organization, user: insert(:user)}
    end

    test "start_organization_recovery/3 records the moderator", c do
      moderator = insert(:user)
      audit = %{user: moderator, auth_credential: nil, user_agent: "TEST", remote_ip: nil}

      expect(Hexpm.Billing.Mock, :create_payment_verification, fn _name ->
        {:ok, %{"brand" => "visa", "last4" => "4242"}}
      end)

      assert {:ok, recovery} =
               AdminTasks.start_organization_recovery(c.organization.name, c.user.username,
                 audit: audit
               )

      assert recovery.started_by_user_id == moderator.id

      assert %{action: "start_organization_recovery", status: "ok"} =
               Repo.get_by!(Hexpm.AdminTasks.AuditLog, action: "start_organization_recovery")
    end

    test "cancel_organization_recovery/2 needs an open recovery", c do
      assert AdminTasks.cancel_organization_recovery(c.organization.name) ==
               {:error, :no_recovery}

      assert AdminTasks.complete_organization_recovery(c.organization.name) ==
               {:error, :no_recovery}
    end
  end

  describe "impersonate_user/3" do
    alias Hexpm.AdminTasks.AuditLog, as: AdminAuditLog

    setup do
      %{moderator: insert(:user, role: "mod")}
    end

    test "starts a session as the user for the moderator", c do
      user = insert(:user)

      assert {:ok, token} = AdminTasks.impersonate_user(user.username, c.moderator)

      session = Hexpm.UserSessions.get_impersonation_session(token, c.moderator)
      assert session.user_id == user.id

      assert [%{action: "impersonate_user", status: "ok", params: %{"user" => username}}] =
               Repo.all(AdminAuditLog)

      assert username == user.username
    end

    test "refuses the moderator, a deactivated user and an organization", c do
      deactivated = insert(:user, deactivated_at: DateTime.utc_now())
      organization = insert(:organization)

      assert {:error, :impersonator} =
               AdminTasks.impersonate_user(c.moderator.username, c.moderator)

      assert {:error, :deactivated} =
               AdminTasks.impersonate_user(deactivated.username, c.moderator)

      assert {:error, :organization_user} =
               AdminTasks.impersonate_user(organization.user.username, c.moderator)

      assert {:error, :user_not_found} = AdminTasks.impersonate_user("nonexistent", c.moderator)

      refute Repo.exists?(Hexpm.UserSession)
      assert Repo.aggregate(AdminAuditLog, :count) == 4
    end
  end

  describe "remove_organization_member/2" do
    test "removes an organization member and writes an admin audit log" do
      organization = insert(:organization)
      insert(:organization_user, organization: organization, user: insert(:user))
      user = insert(:user)
      organization_user = insert(:organization_user, organization: organization, user: user)

      assert :ok = AdminTasks.remove_organization_member(organization.name, user.username)

      refute Repo.get(OrganizationUser, organization_user.id)

      audit_log = Repo.get_by(Hexpm.Accounts.AuditLog, action: "organization.member.remove")
      assert audit_log.user_agent == "ADMIN"
      assert audit_log.params["organization"]["name"] == organization.name
      assert audit_log.params["user"]["username"] == user.username
    end

    test "finds a member by email" do
      organization = insert(:organization)
      insert(:organization_user, organization: organization, user: insert(:user))
      email = Fake.sequence(:email)
      user = insert(:user, emails: [build(:email, email: email)])
      organization_user = insert(:organization_user, organization: organization, user: user)

      assert :ok = AdminTasks.remove_organization_member(organization.name, email)

      refute Repo.get(OrganizationUser, organization_user.id)
    end

    test "does not remove the last member" do
      organization = insert(:organization)
      user = insert(:user)
      organization_user = insert(:organization_user, organization: organization, user: user)

      assert {:error, :last_member} =
               AdminTasks.remove_organization_member(organization.name, user.username)

      assert Repo.get(OrganizationUser, organization_user.id)
    end

    test "returns an error for a nonexistent organization" do
      user = insert(:user)

      assert {:error, :organization_not_found} =
               AdminTasks.remove_organization_member("nonexistent", user.username)
    end

    test "returns an error for a nonexistent user" do
      organization = insert(:organization)

      assert {:error, :user_not_found} =
               AdminTasks.remove_organization_member(organization.name, "nonexistent")
    end

    test "returns an error when the user is not a member" do
      organization = insert(:organization)
      user = insert(:user)

      assert {:error, :member_not_found} =
               AdminTasks.remove_organization_member(organization.name, user.username)
    end
  end

  describe "backfill_doc_files/0" do
    test "enqueues the backfill from the first release, once" do
      assert {:ok, _job} = AdminTasks.backfill_doc_files()
      assert {:ok, %Oban.Job{conflict?: true}} = AdminTasks.backfill_doc_files()

      assert [%Oban.Job{args: %{"after_id" => 0}}] =
               all_enqueued(worker: Hexpm.Preview.Workers.BackfillDocFiles)
    end
  end

  describe "backfill_doc_links/1" do
    test "queues one bounded batch, skips duplicates and resumes at its cursor" do
      [first, second] =
        for _ <- 1..2 do
          package = insert(:package)
          release = insert(:release, package: package, version: "1.0.0", has_docs: true)
          Hexpm.Repository.Releases.put_doc_files("hexpm", package.name, "1.0.0", ["README.md"])
          release.id
        end

      assert {:ok, %{enqueued: 1, after_id: ^first}} = AdminTasks.backfill_doc_links(limit: 1)
      assert {:ok, %{enqueued: 0, after_id: ^first}} = AdminTasks.backfill_doc_links(limit: 1)
      worker = Hexpm.Hexdocs.Workers.BackfillLinks
      assert_enqueued(worker: worker, args: %{release_id: first})
      refute_enqueued(worker: worker, args: %{release_id: second})

      assert {:ok, %{enqueued: 1, after_id: nil}} = AdminTasks.backfill_doc_links(after_id: first)
      assert_enqueued(worker: worker, args: %{release_id: second})
    end

    test "rejects an invalid batch size or cursor" do
      for opts <- [[after_id: -1], [limit: 0], [limit: 51]] do
        assert_raise ArgumentError, fn -> AdminTasks.backfill_doc_links(opts) end
      end
    end
  end

  describe "allow_republish/3" do
    test "resets inserted_at timestamp for release" do
      package = insert(:package)
      old_time = ~U[2020-01-01 00:00:00Z]
      release = insert(:release, package: package, version: "1.0.0", inserted_at: old_time)

      assert :ok = AdminTasks.allow_republish(package.name, "1.0.0")

      updated_release = Repo.get!(Release, release.id)
      assert DateTime.compare(updated_release.inserted_at, old_time) == :gt
    end

    test "works with organization option" do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)
      old_time = ~U[2020-01-01 00:00:00Z]
      release = insert(:release, package: package, version: "1.0.0", inserted_at: old_time)

      assert :ok =
               AdminTasks.allow_republish(package.name, "1.0.0", organization: repository.name)

      updated_release = Repo.get!(Release, release.id)
      assert DateTime.compare(updated_release.inserted_at, old_time) == :gt
    end

    test "returns error for nonexistent package" do
      assert {:error, :package_not_found} =
               AdminTasks.allow_republish("nonexistent", "1.0.0")
    end

    test "returns error for nonexistent release" do
      package = insert(:package)

      assert {:error, :release_not_found} =
               AdminTasks.allow_republish(package.name, "99.99.99")
    end
  end

  describe "remove_package/2" do
    test "removes package" do
      package = insert(:package)
      release = insert(:release, package: package)
      package_id = package.id
      release_id = release.id

      assert :ok = AdminTasks.remove_package("hexpm", package.name)

      refute Repo.get(Package, package_id)
      refute Repo.get(Release, release_id)
    end

    test "returns error for nonexistent repository" do
      assert {:error, :repository_not_found} =
               AdminTasks.remove_package("nonexistent_repo", "pkg")
    end

    test "returns error for nonexistent package" do
      assert {:error, :package_not_found} =
               AdminTasks.remove_package("hexpm", "nonexistent")
    end

    test "sends no email without a reason" do
      package = insert(:package)
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok = AdminTasks.remove_package("hexpm", package.name)

      refute_email_sent()
    end

    test "drops the package's cached diffs" do
      package = insert(:package)
      insert(:release, package: package)
      put_diff_objects(package.name)

      assert :ok = AdminTasks.remove_package("hexpm", package.name)
      run_diff_cache_jobs()

      assert Enum.to_list(Hexpm.Store.list(:diff_bucket, "")) == [
               "metadata/other-1.0.0-2.0.0-1.json"
             ]
    end

    test "drops the cached diffs of a package in an organization" do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package)
      put_diff_objects(package.name, "repos/#{repository.name}/")

      assert :ok = AdminTasks.remove_package(repository.name, package.name)
      run_diff_cache_jobs()

      assert Enum.to_list(Hexpm.Store.list(:diff_bucket, "repos/")) == [
               "repos/#{repository.name}/metadata/other-1.0.0-2.0.0-1.json"
             ]
    end

    test "keeps the package's reports and links them to the run" do
      package = insert(:package, name: "spammy")
      report = insert(:package_report, package: package)
      AdminTasks.triage_package_report(report.id, :in_progress)
      other = insert(:package_report)

      assert :ok = AdminTasks.remove_package("hexpm", "spammy")

      kept = Repo.get!(Report, report.id)
      assert kept.package_id == nil
      assert kept.package_data == %{"name" => "spammy", "repository" => "hexpm"}
      assert Repo.get!(Report, other.id).package_id

      assert [removal, triage] = AdminTasks.target_audit_logs(:package_report, report.id)
      assert triage.action == "triage_package_report"
      assert removal.action == "remove_package"
      assert removal.status == "ok"

      assert removal.params == %{
               "repository" => "hexpm",
               "package" => "spammy",
               "reason" => nil,
               "reports" => [report.id]
             }

      assert AdminTasks.target_audit_logs(:package_report, other.id) == []
    end
  end

  describe "remove_package/3 with reason" do
    test "emails every owner why the package was removed" do
      package = insert(:package)
      insert(:release, package: package)
      owner = insert(:user)
      other_owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      insert(:package_owner, package: package, user: other_owner)

      assert :ok =
               AdminTasks.remove_package("hexpm", package.name,
                 reason: "The package contains no usable code."
               )

      assert_email_sent(fn email ->
        assert Enum.sort(Enum.map(email.to, &elem(&1, 1))) ==
                 Enum.sort([User.email(owner, :primary), User.email(other_owner, :primary)])

        assert email.subject == "Hex.pm - Package #{package.name} was removed"
        assert email.text_body =~ package.name
        assert email.text_body =~ "no usable code"
        assert email.html_body =~ "no usable code"
      end)
    end

    @tag :capture_log
    test "sends no email when the package has no owners" do
      package = insert(:package)

      assert :ok = AdminTasks.remove_package("hexpm", package.name, reason: "Spam.")

      refute_email_sent()
    end

    test "sends the canned text for a reason id" do
      package = insert(:package)
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok = AdminTasks.remove_package("hexpm", package.name, reason: :seo_spam)

      assert_email_sent(fn email ->
        assert email.text_body =~ AdminTasks.reasons(:package)[:seo_spam]
      end)
    end

    test "rejects an unknown reason without deleting anything" do
      package = insert(:package)
      insert(:package_owner, package: package, user: insert(:user))
      package_id = package.id

      assert {:error, {:unknown_reason, :nonsense}} =
               AdminTasks.remove_package("hexpm", package.name, reason: :nonsense)

      assert Repo.get(Package, package_id)
      refute_email_sent()
    end

    test "rejects a reason that belongs to another scope" do
      package = insert(:package)
      package_id = package.id

      assert {:error, {:unknown_reason, :spam_account}} =
               AdminTasks.remove_package("hexpm", package.name, reason: :spam_account)

      assert Repo.get(Package, package_id)
    end

    # Every other argument here is a string, so quoting an id is the natural
    # slip, and it is the one the id lookup cannot catch.
    test "rejects a quoted reason id rather than sending it as the text" do
      package = insert(:package)
      insert(:package_owner, package: package, user: insert(:user))
      package_id = package.id

      assert {:error, {:quoted_reason_id, "seo_spam"}} =
               AdminTasks.remove_package("hexpm", package.name, reason: "seo_spam")

      assert Repo.get(Package, package_id)
      refute_email_sent()
    end

    test "rejects a blank reason" do
      package = insert(:package)
      package_id = package.id

      assert {:error, :blank_reason} =
               AdminTasks.remove_package("hexpm", package.name, reason: "   ")

      assert Repo.get(Package, package_id)
    end

    test "mails the organization when a private package has no owner rows" do
      organization = insert(:organization)
      admin = insert(:user)
      insert(:organization_user, organization: organization, user: admin, role: "admin")
      repository = insert(:repository, organization: organization)
      package = insert(:package, repository_id: repository.id, repository: repository)

      assert Repo.all(Ecto.assoc(package, :owners)) == []

      assert :ok =
               AdminTasks.remove_package(repository.name, package.name, reason: :malware)

      refute Repo.get(Package, package.id)

      assert_email_sent(fn email ->
        assert email.to == [{"", User.email(admin, :primary)}]
        assert email.text_body =~ AdminTasks.reasons(:package)[:malware]
      end)
    end

    # The admins-only filter had no fallback on this side, so an organization
    # with no admin member resolved to nobody and the mail was dropped.
    test "falls back to the members when the organization has no admin" do
      organization = insert(:organization)
      member = insert(:user)
      insert(:organization_user, organization: organization, user: member, role: "write")
      repository = insert(:repository, organization: organization)
      package = insert(:package, repository_id: repository.id, repository: repository)

      assert :ok = AdminTasks.remove_package(repository.name, package.name, reason: :malware)

      assert_email_sent(fn email ->
        assert email.to == [{"", User.email(member, :primary)}]
      end)
    end

    test "warns instead of returning a bare :ok when nobody is reachable" do
      package = insert(:package)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert :ok = AdminTasks.remove_package("hexpm", package.name, reason: :seo_spam)
        end)

      assert log =~ "found no address for owners of #{package.name}"
      refute_email_sent()
    end
  end

  describe "disable_search/2" do
    test "disables search for the package and leaves the index alone" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0", has_docs: true)
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok = AdminTasks.disable_search(package.name)

      assert Repo.get!(Package, package.id).search_disabled_at
      assert Hexpm.Repository.Packages.search_disabled?("hexpm", package.name)
      refute_enqueued(worker: Hexpm.Hexdocs.Workers.DeleteSearch)
      refute_email_sent()
    end

    test "removes every version with docs from the index with delete_index" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0", has_docs: true)
      insert(:release, package: package, version: "1.1.0", has_docs: true)
      insert(:release, package: package, version: "1.2.0", has_docs: false)

      assert :ok = AdminTasks.disable_search(package.name, delete_index: true)

      versions =
        all_enqueued(worker: Hexpm.Hexdocs.Workers.DeleteSearch)
        |> Enum.map(fn job ->
          assert job.args["package"] == package.name
          assert job.priority == 9
          job.args["version"]
        end)

      assert Enum.sort(versions) == ["1.0.0", "1.1.0"]
    end

    test "emails every owner that the package left search with notify" do
      package = insert(:package)
      owner = insert(:user)
      other_owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      insert(:package_owner, package: package, user: other_owner)

      assert :ok = AdminTasks.disable_search(package.name, delete_index: true, notify: true)

      assert_email_sent(fn email ->
        assert Enum.sort(Enum.map(email.to, &elem(&1, 1))) ==
                 Enum.sort([User.email(owner, :primary), User.email(other_owner, :primary)])

        assert email.subject == "Hex.pm - Package #{package.name} was removed from HexDocs search"
        assert email.text_body =~ "removed the documentation of #{package.name} from the search"
        assert email.text_body =~ "undue burden"
        assert email.text_body =~ "accounts publishing it may be banned"
        assert email.html_body =~ "accounts publishing it may be banned"
      end)
    end

    test "tells owners only new versions are left out without delete_index" do
      package = insert(:package)
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok = AdminTasks.disable_search(package.name, notify: true)

      assert_email_sent(fn email ->
        assert email.subject ==
                 "Hex.pm - New versions of package #{package.name} won't be added to HexDocs search"

        assert email.text_body =~ "Versions already in the search stay there"
      end)
    end

    test "logs instead of returning a bare :ok when nobody is reachable" do
      package = insert(:package)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert :ok = AdminTasks.disable_search(package.name, notify: true)
        end)

      assert log =~ "Disabled search but found no address for owners of #{package.name}"
      refute_email_sent()
    end

    test "returns an error for a package outside hexpm" do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)

      assert {:error, :package_not_found} = AdminTasks.disable_search(package.name)
      refute Repo.get!(Package, package.id).search_disabled_at
    end
  end

  describe "enable_search/2" do
    test "enables search for the package without reindexing" do
      package = insert(:package, search_disabled_at: DateTime.utc_now())
      insert(:release, package: package, version: "1.0.0", has_docs: true)

      assert :ok = AdminTasks.enable_search(package.name)

      refute Repo.get!(Package, package.id).search_disabled_at
      refute Hexpm.Repository.Packages.search_disabled?("hexpm", package.name)
      refute_enqueued(worker: Hexpm.Hexdocs.Workers.Search)
    end

    test "queues every version with docs for indexing with reindex" do
      package = insert(:package, search_disabled_at: DateTime.utc_now())
      insert(:release, package: package, version: "1.0.0", has_docs: true)
      insert(:release, package: package, version: "2.0.0", has_docs: true)
      insert(:release, package: package, version: "2.1.0", has_docs: false)

      assert :ok = AdminTasks.enable_search(package.name, reindex: true)

      keys =
        all_enqueued(worker: Hexpm.Hexdocs.Workers.Search)
        |> Enum.map(fn job ->
          assert job.priority == 9
          job.args["key"]
        end)

      assert Enum.sort(keys) == [
               "docs/#{package.name}-1.0.0.tar.gz",
               "docs/#{package.name}-2.0.0.tar.gz"
             ]
    end

    test "returns an error for a nonexistent package" do
      assert {:error, :package_not_found} = AdminTasks.enable_search("nonexistent")
    end
  end

  describe "lookup_user/1" do
    test "finds a user by email with the packages and organizations" do
      user = insert(:user)
      other = insert(:user)
      sole = insert(:package, name: "a_sole")
      shared = insert(:package, name: "b_shared")
      insert(:package_owner, package: sole, user: user)
      insert(:package_owner, package: shared, user: user, level: "maintainer")
      insert(:package_owner, package: shared, user: other)
      organization = insert(:organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      assert {:ok, lookup} = AdminTasks.lookup_user(hd(user.emails).email)
      assert lookup.user.id == user.id

      assert lookup.packages == [
               %{repository: "hexpm", name: "a_sole", level: "full", owner_count: 1},
               %{repository: "hexpm", name: "b_shared", level: "maintainer", owner_count: 2}
             ]

      assert lookup.organizations == [%{name: organization.name, role: "admin"}]
      assert AdminTasks.lookup_user("nonexistent") == {:error, :user_not_found}
    end
  end

  describe "lookup_package/2" do
    test "finds a package with its owners and releases newest first" do
      owner = insert(:user)
      package = insert(:package)
      insert(:package_owner, package: package, user: owner)
      insert(:release, package: package, version: "1.0.0", inserted_at: ~U[2026-01-01 00:00:00Z])

      insert(:release,
        package: package,
        version: "2.0.0",
        inserted_at: ~U[2026-02-01 00:00:00Z],
        retirement: %{reason: "security"}
      )

      assert {:ok, lookup} = AdminTasks.lookup_package("hexpm", package.name)
      assert lookup.owners == [%{username: owner.username, level: "full"}]

      assert [%{version: v2, retired: true}, %{version: v1, retired: false}] = lookup.releases
      assert {to_string(v2), to_string(v1)} == {"2.0.0", "1.0.0"}

      assert AdminTasks.lookup_package("hexpm", "nonexistent") == {:error, :package_not_found}

      assert AdminTasks.lookup_package("nonexistent", package.name) ==
               {:error, :repository_not_found}
    end
  end

  describe "lookup_organization/1" do
    test "finds an organization with members, packages and billing status" do
      repository = insert(:repository)
      organization = repository.organization
      package = insert(:package, repository_id: repository.id)
      member = insert(:user)
      insert(:organization_user, organization: organization, user: member, role: "write")

      expect(Hexpm.Billing.Mock, :get, fn _name, _opts ->
        %{"subscription" => %{"status" => "past_due"}}
      end)

      assert {:ok, lookup} = AdminTasks.lookup_organization(organization.name)
      assert lookup.repository == repository.name
      assert lookup.members == [%{username: member.username, role: "write"}]
      assert lookup.packages == [package.name]
      assert lookup.billing_status == "past_due"

      assert AdminTasks.lookup_organization("nonexistent") == {:error, :organization_not_found}
    end

    test "has no billing status without a customer" do
      organization = insert(:organization)
      expect(Hexpm.Billing.Mock, :get, fn _name, _opts -> nil end)

      assert {:ok, %{billing_status: nil, repository: nil, packages: []}} =
               AdminTasks.lookup_organization(organization.name)
    end

    test "has an unknown billing status while the billing service is down" do
      organization = insert(:organization)
      expect(Hexpm.Billing.Mock, :get, fn _name, _opts -> raise "billing service unavailable" end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:ok, %{billing_status: :unknown}} =
                   AdminTasks.lookup_organization(organization.name)
        end)

      assert log =~ "billing service unavailable"
    end
  end

  describe "target_audit_logs/2" do
    test "matches the runs on a user by username, email and rename" do
      user = insert(:user, username: "bob")
      email = hd(user.emails).email
      AdminTasks.reset_tfa(email)
      AdminTasks.rename_user("old_bob", "bob")
      AdminTasks.reset_tfa("jane")
      AdminTasks.rename_organization("bob", "acme")

      actions =
        AdminTasks.target_audit_logs(:user, ["bob", email])
        |> Enum.map(&{&1.action, &1.params})

      assert actions == [
               {"rename_user", %{"old_name" => "old_bob", "new_name" => "bob"}},
               {"reset_tfa", %{"user" => email}}
             ]
    end

    test "matches the runs on a package in its repository" do
      AdminTasks.disable_search("decimal")
      AdminTasks.remove_package("hexpm", "decimal")
      AdminTasks.remove_package("acme", "decimal")
      AdminTasks.allow_republish("decimal", "1.0.0", organization: "acme")
      AdminTasks.remove_package("hexpm", "jason")

      assert AdminTasks.target_audit_logs(:package, {"hexpm", "decimal"})
             |> Enum.map(& &1.action) == ["remove_package", "disable_search"]

      assert AdminTasks.target_audit_logs(:package, {"acme", "decimal"})
             |> Enum.map(& &1.action) == ["allow_republish", "remove_package"]
    end

    test "matches the runs on an organization by name and rename" do
      stub(Hexpm.Billing.Mock, :get, fn _organization, _opts -> nil end)
      AdminTasks.delete_organization_data("acme")
      AdminTasks.rename_organization("old_acme", "acme")
      AdminTasks.rename_user("acme", "someone")
      AdminTasks.delete_organization_data("other")

      assert AdminTasks.target_audit_logs(:organization, "acme")
             |> Enum.map(& &1.action) == ["rename_organization", "delete_organization_data"]
    end
  end

  describe "package_reports/3" do
    test "lists the reports in each filter, newest first" do
      open = insert(:package_report, inserted_at: ~U[2026-11-01 12:00:00.000000Z])
      in_progress = insert(:package_report, triage_status: :in_progress)
      resolved = insert(:package_report, triage_status: :resolved)
      dismissed = insert(:package_report, triage_status: :dismissed)

      vulnerability = insert(:vulnerability_report)

      ids = fn filter -> Enum.map(AdminTasks.package_reports(filter, 1, 50), & &1.id) end

      assert ids.(:active) == [in_progress.id, open.id]
      assert ids.(:resolved) == [resolved.id]
      assert ids.(:dismissed) == [dismissed.id]
      assert ids.(:vulnerability) == [vulnerability.id]
      assert AdminTasks.count_package_reports(:active) == 2
      assert AdminTasks.count_package_reports(:vulnerability) == 1
    end

    test "pages the reports" do
      insert_list(3, :package_report)

      assert length(AdminTasks.package_reports(:active, 1, 2)) == 2
      assert length(AdminTasks.package_reports(:active, 2, 2)) == 1
    end
  end

  describe "lookup_package_report/1" do
    test "looks up a report with its package and reporter" do
      report = insert(:package_report)

      assert {:ok, found} = AdminTasks.lookup_package_report(report.id)
      assert found.package.repository.name == "hexpm"
      assert [_email] = found.reporter.emails
    end

    test "fails for an unknown report" do
      assert AdminTasks.lookup_package_report(0) == {:error, :report_not_found}
    end
  end

  describe "triage_package_report/3" do
    test "sets the status and records the note" do
      report = insert(:package_report)

      assert {:ok, %Report{triage_status: :resolved}} =
               AdminTasks.triage_package_report(report.id, :resolved, note: "Removed it")

      assert Repo.get!(Report, report.id).triage_status == :resolved

      assert [log] = AdminTasks.target_audit_logs(:package_report, report.id)
      assert log.status == "ok"

      assert log.params == %{
               "report" => report.id,
               "status" => "resolved",
               "note" => "Removed it"
             }
    end

    test "takes the status as a string" do
      report = insert(:package_report)

      assert {:ok, _report} = AdminTasks.triage_package_report(report.id, "in_progress")
      assert Repo.get!(Report, report.id).triage_status == :in_progress
    end

    test "refuses an unknown status" do
      report = insert(:package_report)

      assert AdminTasks.triage_package_report(report.id, "closed") == {:error, :invalid_status}
      assert AdminTasks.triage_package_report(report.id, "") == {:error, :invalid_status}
      assert AdminTasks.triage_package_report(report.id, :closed) == {:error, :invalid_status}
      assert Repo.get!(Report, report.id).triage_status == :open
    end

    test "refuses a vulnerability report" do
      report = insert(:vulnerability_report)

      assert AdminTasks.triage_package_report(report.id, :resolved) ==
               {:error, :vulnerability_report}

      assert Repo.get!(Report, report.id).triage_status == nil
    end

    test "fails for an unknown report" do
      assert AdminTasks.triage_package_report(0, :resolved) == {:error, :report_not_found}
    end

    test "lists only the report's own history" do
      report = insert(:package_report)
      other = insert(:package_report)
      AdminTasks.triage_package_report(report.id, :in_progress)
      AdminTasks.triage_package_report(other.id, :dismissed)
      AdminTasks.triage_package_report(report.id, :resolved)

      assert AdminTasks.target_audit_logs(:package_report, report.id)
             |> Enum.map(& &1.params["status"]) == ["resolved", "in_progress"]
    end
  end

  describe "search_disabled_packages/0" do
    test "lists the hexpm packages with search disabled" do
      disabled_at = ~U[2026-10-13 12:00:00.000000Z]
      package = insert(:package, search_disabled_at: disabled_at)
      insert(:package)

      repository = insert(:repository)
      insert(:package, repository_id: repository.id, search_disabled_at: disabled_at)

      assert AdminTasks.search_disabled_packages() == [
               %{name: package.name, disabled_at: disabled_at}
             ]
    end
  end

  describe "remove_release/3 diff cache" do
    test "drops the package's cached diffs" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      insert(:release, package: package, version: "2.0.0")
      put_diff_objects(package.name)

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0")
      run_diff_cache_jobs()

      assert Enum.to_list(Hexpm.Store.list(:diff_bucket, "")) == [
               "metadata/other-1.0.0-2.0.0-1.json"
             ]
    end
  end

  describe "remove_release/3" do
    test "removes release" do
      package = insert(:package)
      release = insert(:release, package: package, version: "1.0.0")
      release_id = release.id

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0")

      refute Repo.get(Release, release_id)
    end

    test "removes the registry object when the last release is removed" do
      package = insert(:package) |> Repo.preload(:repository)
      insert(:release, package: package, version: "1.0.0")
      Hexpm.Repository.RegistryBuilder.package(package)
      assert Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0")
      assert %{success: 2, failure: 0} = Oban.drain_queue(queue: :registry)

      assert Repo.get(Package, package.id)
      refute Hexpm.Store.get(:repo_bucket, "packages/#{package.name}", [])
    end

    test "returns error for nonexistent repository" do
      assert {:error, :repository_not_found} =
               AdminTasks.remove_release("nonexistent_repo", "pkg", "1.0.0")
    end

    test "returns error for nonexistent package" do
      assert {:error, :package_not_found} =
               AdminTasks.remove_release("hexpm", "nonexistent", "1.0.0")
    end

    test "returns error for nonexistent release" do
      package = insert(:package)

      assert {:error, :release_not_found} =
               AdminTasks.remove_release("hexpm", package.name, "99.99.99")
    end

    test "sends no email without a reason" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0")

      refute_email_sent()
    end
  end

  describe "remove_release/4 with reason" do
    test "emails the owners why the release was removed" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)

      assert :ok =
               AdminTasks.remove_release("hexpm", package.name, "1.0.0",
                 reason: "The release bundles an undisclosed credential scanner."
               )

      assert_email_sent(fn email ->
        assert email.to == [{owner.username, User.email(owner, :primary)}]
        assert email.subject == "Hex.pm - Package #{package.name} v1.0.0 was removed"
        assert email.text_body =~ "1.0.0"
        assert email.text_body =~ "undisclosed credential scanner"
        assert email.html_body =~ "undisclosed credential scanner"
      end)
    end

    test "sends the canned text for a reason id" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok =
               AdminTasks.remove_release("hexpm", package.name, "1.0.0",
                 reason: :undisclosed_behaviour
               )

      assert_email_sent(fn email ->
        assert email.text_body =~ AdminTasks.reasons(:release)[:undisclosed_behaviour]
      end)
    end

    test "does not claim other versions survive when that was the only one" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0", reason: :malware)

      assert_email_sent(fn email ->
        refute email.text_body =~ "Other versions"
        assert email.text_body =~ "no longer has any releases"
      end)
    end

    test "says other versions are unaffected when some remain" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      insert(:release, package: package, version: "2.0.0")
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0", reason: :malware)

      assert_email_sent(fn email ->
        assert email.text_body =~ "Other versions of the package are unaffected"
      end)
    end

    test "mails every owner, not just the first" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      owner = insert(:user)
      other_owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      insert(:package_owner, package: package, user: other_owner)

      assert :ok = AdminTasks.remove_release("hexpm", package.name, "1.0.0", reason: :malware)

      assert_email_sent(fn email ->
        assert Enum.sort(Enum.map(email.to, &elem(&1, 1))) ==
                 Enum.sort([User.email(owner, :primary), User.email(other_owner, :primary)])
      end)

      refute_email_sent()
    end

    test "escapes the reason in the html email" do
      package = insert(:package)
      insert(:release, package: package, version: "1.0.0")
      insert(:package_owner, package: package, user: insert(:user))

      assert :ok =
               AdminTasks.remove_release("hexpm", package.name, "1.0.0",
                 reason: "<script>alert(1)</script>"
               )

      assert_email_sent(fn email ->
        refute email.html_body =~ "<script>"
        assert email.html_body =~ "&lt;script&gt;"
      end)
    end

    test "rejects an unknown reason without deleting the release" do
      package = insert(:package)
      release = insert(:release, package: package, version: "1.0.0")
      release_id = release.id

      assert {:error, {:unknown_reason, :name_squatting}} =
               AdminTasks.remove_release("hexpm", package.name, "1.0.0", reason: :name_squatting)

      assert Repo.get(Release, release_id)
    end
  end

  describe "add_owner/3" do
    test "adds owner to package" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      new_owner = insert(:user)

      assert {:ok, package_owner} = AdminTasks.add_owner(package.name, new_owner.username)

      assert package_owner.user_id == new_owner.id
      assert package_owner.package_id == package.id
    end

    test "adds owner with level option" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      new_owner = insert(:user)

      assert {:ok, package_owner} =
               AdminTasks.add_owner(package.name, new_owner.username, level: "maintainer")

      assert package_owner.level == "maintainer"
    end

    test "finds user by email" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      email = Fake.sequence(:email)
      new_owner = insert(:user, emails: [build(:email, email: email)])

      assert {:ok, package_owner} = AdminTasks.add_owner(package.name, email)

      assert package_owner.user_id == new_owner.id
    end

    test "returns not found for an unknown package or user" do
      package = insert(:package)
      user = insert(:user)

      assert {:error, :package_not_found} = AdminTasks.add_owner("nonexistent", user.username)
      assert {:error, :user_not_found} = AdminTasks.add_owner(package.name, "nonexistent")
    end

    test "refuses a user whose primary email is unverified" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      new_owner = insert(:user, emails: [build(:email, verified_at: nil)])

      assert {:error, :unverified_primary_email} =
               AdminTasks.add_owner(package.name, new_owner.username)

      refute Repo.get_by(PackageOwner, package_id: package.id, user_id: new_owner.id)
    end
  end

  describe "remove_owner/2" do
    test "removes owner from package" do
      package = insert(:package)
      owner1 = insert(:user)
      owner2 = insert(:user)
      insert(:package_owner, package: package, user: owner1)
      insert(:package_owner, package: package, user: owner2)

      assert :ok = AdminTasks.remove_owner(package.name, owner2.username)

      owners = Repo.all(Ecto.assoc(package, :package_owners))
      assert length(owners) == 1
      assert hd(owners).user_id == owner1.id
    end

    test "returns error when not an owner" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)
      non_owner = insert(:user)

      assert {:error, :not_owner} = AdminTasks.remove_owner(package.name, non_owner.username)
    end

    test "returns error when trying to remove last owner" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)

      assert {:error, :last_owner} = AdminTasks.remove_owner(package.name, owner.username)
    end

    test "returns not found for an unknown package or user" do
      package = insert(:package)
      owner = insert(:user)
      insert(:package_owner, package: package, user: owner)

      assert {:error, :package_not_found} = AdminTasks.remove_owner("nonexistent", owner.username)
      assert {:error, :user_not_found} = AdminTasks.remove_owner(package.name, "nonexistent")
    end
  end

  describe "rename_organization/2" do
    setup do
      stub(Hexpm.Billing.Mock, :get, fn _organization, _opts -> nil end)
      :ok
    end

    test "renames organization" do
      organization = insert(:organization, name: "old_org")

      assert :ok = AdminTasks.rename_organization("old_org", "new_org")

      updated_org = Repo.get!(Organization, organization.id)
      assert updated_org.name == "new_org"
    end

    test "updates organization user's username" do
      organization = insert(:organization, name: "old_org")

      assert :ok = AdminTasks.rename_organization("old_org", "new_org")

      updated_org = Repo.get!(Organization, organization.id) |> Repo.preload(:user)
      assert updated_org.user.username == "new_org"
    end

    test "returns error for nonexistent organization" do
      assert {:error, :organization_not_found} =
               AdminTasks.rename_organization("nonexistent", "new_name")
    end

    test "reserves the old name" do
      insert(:organization, name: "old_org")

      assert :ok = AdminTasks.rename_organization("old_org", "new_org")

      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name("old_org"))
    end

    test "refuses a name reserved by an earlier deletion" do
      deleted = insert(:organization)
      assert :ok = AdminTasks.delete_organization(deleted.name)
      other = insert(:organization)

      assert {:error, :name_reserved} =
               AdminTasks.rename_organization(other.name, deleted.name)

      assert Repo.get!(Organization, other.id).name == other.name
    end

    test "a renamed organization's objects cannot be deleted for another organization" do
      named_repository("org_one")
      second = named_repository("org_two")
      Hexpm.Store.put(:repo_bucket, "repos/org_one/tarballs/pkg-1.0.0.tar", "FIRST", [])

      assert :ok = AdminTasks.rename_organization("org_one", "org_one_renamed")
      assert {:error, :name_reserved} = AdminTasks.rename_organization("org_two", "org_one")

      assert :ok = AdminTasks.delete_organization(second.name, delete_data: true)
      run_organization_data_jobs()

      assert Hexpm.Store.get(:repo_bucket, "repos/org_one/tarballs/pkg-1.0.0.tar", []) == "FIRST"
    end
  end

  describe "delete_organization/2" do
    setup do
      stub(Hexpm.Billing.Mock, :get, fn _organization, _opts -> nil end)
      :ok
    end

    test "cancels the billing subscription before deleting" do
      organization = insert(:organization)
      name = organization.name
      parent = self()

      expect(Hexpm.Billing.Mock, :get, fn ^name, _opts -> %{"subscription" => %{}} end)

      expect(Hexpm.Billing.Mock, :cancel, fn ^name ->
        send(parent, {:cancelled, Repo.get(Organization, organization.id) != nil})
        %{}
      end)

      assert :ok = AdminTasks.delete_organization(name)

      assert_received {:cancelled, true}
      refute Repo.get(Organization, organization.id)
    end

    test "does not call cancel when there is no billing customer" do
      organization = insert(:organization)
      expect(Hexpm.Billing.Mock, :get, fn _name, _opts -> nil end)

      assert :ok = AdminTasks.delete_organization(organization.name)
      refute Repo.get(Organization, organization.id)
    end

    test "leaves the organization alone when billing cannot be cancelled" do
      organization = insert(:organization)
      expect(Hexpm.Billing.Mock, :get, fn _name, _opts -> %{"subscription" => %{}} end)
      expect(Hexpm.Billing.Mock, :cancel, fn _name -> raise "billing service unavailable" end)

      assert_raise RuntimeError, "billing service unavailable", fn ->
        AdminTasks.delete_organization(organization.name)
      end

      assert Repo.get(Organization, organization.id)
      refute Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(organization.name))
    end

    test "deletes the organization with its repository, packages and releases" do
      repository = insert(:repository)
      organization = Repo.preload(repository.organization, :user)
      package = insert(:package, repository_id: repository.id)
      release = insert(:release, package: package)
      member = insert(:user)
      organization_user = insert(:organization_user, organization: organization, user: member)
      key = insert(:key, organization: organization)

      report =
        Repo.insert!(%Hexpm.PackageReports.Report{
          package_id: package.id,
          package_data: %{"name" => package.name, "repository" => repository.name},
          reason: :malware,
          summary: "summary",
          description: "description",
          status: :pending
        })

      assert :ok = AdminTasks.delete_organization(organization.name)

      refute Repo.get(Organization, organization.id)
      refute Repo.get(Hexpm.Repository.Repository, repository.id)
      refute Repo.get(Package, package.id)
      refute Repo.get(Release, release.id)
      refute Repo.get(Hexpm.PackageReports.Report, report.id)
      refute Repo.get(OrganizationUser, organization_user.id)
      refute Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.get(User, organization.user.id)
      assert Repo.get(User, member.id)
    end

    test "deletes the organization's audit logs and writes one for the deletion" do
      organization = insert(:organization)

      audit_log =
        insert(:audit_log, organization: organization, action: "organization.member.add")

      assert :ok = AdminTasks.delete_organization(organization.name)

      refute Repo.get(Hexpm.Accounts.AuditLog, audit_log.id)

      deletion = Repo.get_by!(Hexpm.Accounts.AuditLog, action: "organization.delete")
      assert deletion.user_agent == "ADMIN"
      assert is_nil(deletion.organization_id)
      assert deletion.params["name"] == organization.name
    end

    test "deletes the audit log entries members made about its packages" do
      repository = insert(:repository)
      package = insert(:package, repository_id: repository.id)

      audit_log =
        insert(:audit_log,
          user: insert(:user),
          action: "release.publish",
          params: %{"package" => %{"id" => package.id, "name" => package.name}}
        )

      assert :ok = AdminTasks.delete_organization(repository.organization.name)

      refute Repo.get(Hexpm.Accounts.AuditLog, audit_log.id)
    end

    test "reserves the name so another organization cannot take it" do
      organization = insert(:organization)
      user = insert(:user)

      assert :ok = AdminTasks.delete_organization(organization.name)

      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(organization.name))

      assert {:error, changeset} =
               Hexpm.Accounts.Organizations.create(user, %{"name" => organization.name},
                 audit: audit_data(user)
               )

      assert %{name: "has already been taken"} = errors_on(changeset)
    end

    test "returns an error for a nonexistent organization" do
      assert {:error, :organization_not_found} = AdminTasks.delete_organization("nonexistent")
    end

    test "deletes an organization made out of an existing account with keys" do
      # Usernames may hold hyphens, organization names may not.
      user = insert(:user, username: "converted_#{System.unique_integer([:positive])}")
      key = insert(:key, user: user)
      insert(:audit_log, user: user, key: key, action: "key.generate")

      assert {:ok, %{organization: organization}} =
               Hexpm.Accounts.Organizations.create_from_user(user, insert(:user))

      assert :ok = AdminTasks.delete_organization(organization.name)

      refute Repo.get(Organization, organization.id)
      refute Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.get(User, user.id)
    end

    test "deletes an organization audited as itself" do
      organization = insert(:organization)

      assert :ok =
               Hexpm.Accounts.Organizations.delete(organization,
                 audit: Hexpm.Accounts.AuditLogs.system(organization)
               )

      refute Repo.get(Organization, organization.id)
      deletion = Repo.get_by!(Hexpm.Accounts.AuditLog, action: "organization.delete")
      assert is_nil(deletion.organization_id)
      assert is_nil(deletion.user_id)
    end

    test "leaves stored objects alone without delete_data" do
      repository = insert(:repository)
      name = repository.organization.name
      put_organization_objects(name)

      assert :ok = AdminTasks.delete_organization(name)

      assert Hexpm.Store.get(:repo_bucket, "repos/#{name}/tarballs/pkg-1.0.0.tar", [])
      assert Hexpm.Store.get(:preview_bucket, "repos/#{name}/files/pkg/1.0.0/README.md", [])
      assert Hexpm.Store.get(:diff_bucket, "repos/#{name}/diffs/pkg-1.0.0-2.0.0.json", [])
      assert Hexpm.Store.get(:docs_private_bucket, "#{name}/pkg/index.html", [])
      refute_enqueued(worker: Hexpm.CDN.PurgeWorker)
    end

    test "delete_data removes the organization's objects from every bucket" do
      repository = insert(:repository)
      name = repository.organization.name
      other = insert(:repository).organization.name
      put_organization_objects(name)
      put_organization_objects(other)
      Hexpm.Store.put(:repo_bucket, "tarballs/pkg-1.0.0.tar", "PUBLIC", [])

      assert :ok = AdminTasks.delete_organization(name, delete_data: true)
      run_organization_data_jobs()

      assert Hexpm.Store.list(:repo_bucket, "repos/#{name}/") |> Enum.to_list() == []

      assert Hexpm.Store.list(:repo_bucket, "debug/") |> Enum.sort() ==
               Enum.sort([
                 "debug/docs/#{other}-pkg-1.0.0-0a.tar.gz",
                 "debug/tarballs/#{other}-pkg-1.0.0-0a.tar.gz",
                 "debug/tarballs/hexpm-#{other}-1.0.0-0b.tar.gz",
                 "debug/tarballs/hexpm-#{name}-1.0.0-0b.tar.gz"
               ])

      assert Hexpm.Store.list(:preview_bucket, "repos/#{name}/") |> Enum.to_list() == []
      assert Hexpm.Store.list(:diff_bucket, "repos/#{name}/") |> Enum.to_list() == []
      assert Hexpm.Store.list(:docs_private_bucket, "#{name}/") |> Enum.to_list() == []

      assert Hexpm.Store.get(:repo_bucket, "tarballs/pkg-1.0.0.tar", []) == "PUBLIC"
      assert Hexpm.Store.get(:repo_bucket, "repos/#{other}/tarballs/pkg-1.0.0.tar", [])
      assert Hexpm.Store.get(:docs_private_bucket, "#{other}/pkg/index.html", [])
    end

    test "delete_data leaves the objects to a job inserted with the deletion" do
      repository = insert(:repository)
      name = repository.organization.name
      put_organization_objects(name)

      assert :ok = AdminTasks.delete_organization(name, delete_data: true)

      refute Organizations.get(name)
      assert [job] = all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker)
      assert job.args["names"] == [name]
      assert Hexpm.Store.get(:repo_bucket, "repos/#{name}/tarballs/pkg-1.0.0.tar", [])

      run_organization_data_jobs()
      assert Hexpm.Store.list(:repo_bucket, "repos/#{name}/") |> Enum.to_list() == []

      # A retry after a store failure runs the same job again.
      assert :ok = perform_job(Hexpm.Accounts.OrganizationDataWorker, job.args)
    end

    test "delete_data deletes a renamed organization's objects under its repository's name" do
      named_repository("org_before")
      Hexpm.Store.put(:repo_bucket, "repos/org_before/tarballs/pkg-1.0.0.tar", "DATA", [])
      Hexpm.Store.put(:docs_private_bucket, "org_before/pkg/index.html", "DOCS", [])
      assert :ok = AdminTasks.rename_organization("org_before", "org_after")

      assert :ok = AdminTasks.delete_organization("org_after", delete_data: true)
      run_organization_data_jobs()

      assert Hexpm.Store.list(:repo_bucket, "repos/org_before/") |> Enum.to_list() == []
      assert Hexpm.Store.list(:docs_private_bucket, "org_before/") |> Enum.to_list() == []
      assert Hexpm.Store.get(:deletions_bucket, "organizations/org_before", [])
      assert Hexpm.Store.get(:deletions_bucket, "organizations/org_after", [])
    end

    test "without delete_data no job is inserted" do
      organization = insert(:organization)
      assert :ok = AdminTasks.delete_organization(organization.name)
      assert all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker) == []
    end

    test "unless_billing_live refuses a live subscription without cancelling it" do
      organization = insert(:organization)
      name = organization.name

      expect(Hexpm.Billing.Mock, :get, fn ^name, _opts ->
        %{"subscription" => %{"status" => "past_due"}}
      end)

      expect(Hexpm.Billing.Mock, :cancel, 0, fn _name -> flunk("cancelled") end)

      assert {:error, {:billing_live, "past_due"}} =
               AdminTasks.delete_organization(name, delete_data: true, unless_billing_live: true)

      assert Organizations.get(name)
      assert all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker) == []
    end

    test "unless_billing_live cancels and deletes an organization whose subscription ended" do
      organization = insert(:organization)
      name = organization.name

      expect(Hexpm.Billing.Mock, :get, fn ^name, _opts ->
        %{"subscription" => %{"status" => "canceled"}}
      end)

      expect(Hexpm.Billing.Mock, :cancel, fn ^name -> %{} end)

      assert :ok = AdminTasks.delete_organization(name, unless_billing_live: true)
      refute Organizations.get(name)
    end

    test "reserves a renamed organization's old repository name too" do
      named_repository("name_before")
      assert :ok = AdminTasks.rename_organization("name_before", "name_after")
      Repo.delete_all(from(r in Hexpm.Accounts.ReservedUsername, where: r.name == "name_before"))

      assert :ok = AdminTasks.delete_organization("name_after", delete_data: true)

      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name("name_before"))
      assert Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name("name_after"))
    end

    test "delete_data records the deletion for the backup" do
      repository = insert(:repository)
      name = repository.organization.name

      assert :ok = AdminTasks.delete_organization(name, delete_data: true)
      run_organization_data_jobs()

      assert %{"name" => ^name, "deleted_at" => deleted_at} =
               Hexpm.Store.get(:deletions_bucket, "organizations/#{name}", []) |> JSON.decode!()

      assert {:ok, _, _} = DateTime.from_iso8601(deleted_at)
    end

    test "without delete_data nothing is recorded for the backup" do
      repository = insert(:repository)
      name = repository.organization.name

      assert :ok = AdminTasks.delete_organization(name)

      refute Hexpm.Store.get(:deletions_bucket, "organizations/#{name}", [])
    end

    test "delete_data purges the CDN keys the deleted objects were served under" do
      repository = insert(:repository)
      organization = repository.organization
      name = organization.name
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "1.0.0")

      Repo.insert!(%Hexpm.Repository.Policy{
        organization_id: organization.id,
        name: "strict",
        visibility: "private",
        repositories: []
      })

      assert :ok = AdminTasks.delete_organization(name, delete_data: true)
      run_organization_data_jobs()

      keys =
        all_enqueued(worker: Hexpm.CDN.PurgeWorker)
        |> Enum.flat_map(& &1.args["keys"])

      assert "registry/#{name}" in keys
      assert "policy/#{name}/strict" in keys
      assert "tarballs/#{name}-#{package.name}-1.0.0" in keys
      assert "docs/#{name}-#{package.name}-1.0.0" in keys
      assert "preview/package/#{name}-#{package.name}" in keys
      assert "preview/package/#{name}-#{package.name}/version/1.0.0" in keys
      assert "docspage/#{name}-#{package.name}" in keys
      assert "docspage/#{name}-#{package.name}/docs_config.js" in keys
      assert "docspage/#{name}-#{package.name}/1.0.0" in keys
    end
  end

  describe "delete_organization_data/1" do
    setup do
      stub(Hexpm.Billing.Mock, :get, fn _organization, _opts -> nil end)
      :ok
    end

    test "deletes the packages, releases, policies and objects and keeps the organization" do
      repository = insert(:repository)
      organization = repository.organization
      name = organization.name
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package)
      member = insert(:user)
      insert(:organization_user, organization: organization, user: member)
      key = insert(:key, organization: organization)

      Repo.insert!(%Hexpm.Repository.Policy{
        name: "internal",
        visibility: "private",
        organization_id: organization.id
      })

      Repo.update_all(from(o in Organization, where: o.id == ^organization.id),
        set: [deletion_scheduled_at: DateTime.utc_now(), deletion_notices: ["scheduled"]]
      )

      Hexpm.Store.Memory.written_at(~U[2026-01-01 00:00:00Z])
      Hexpm.Store.put(:repo_bucket, "repos/#{name}/tarballs/#{package.name}-1.0.0.tar", "T", [])

      assert :ok = AdminTasks.delete_organization_data(name)

      organization = Repo.get!(Organization, organization.id)
      refute organization.deletion_scheduled_at
      assert organization.deletion_notices == []
      assert Repo.get(Hexpm.Repository.Repository, repository.id)
      refute Repo.get(Package, package.id)
      refute Repo.exists?(from(r in Release, where: r.package_id == ^package.id))

      refute Repo.exists?(
               from(p in Hexpm.Repository.Policy, where: p.organization_id == ^organization.id)
             )

      assert Repo.get_by(Hexpm.Accounts.OrganizationUser, user_id: member.id)
      assert Repo.get(Hexpm.Accounts.Key, key.id)
      refute Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(name))

      assert [job] = all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker)
      assert {:ok, written_before, 0} = DateTime.from_iso8601(job.args["written_before"])
      assert DateTime.diff(DateTime.utc_now(), written_before) in 0..5
      assert :ok = perform_job(Hexpm.Accounts.OrganizationDataWorker, job.args)
      assert Hexpm.Store.list(:repo_bucket, "repos/#{name}/") |> Enum.to_list() == []
      assert Hexpm.Store.get(:deletions_bucket, "organizations/#{name}", [])
    end

    test "deletes the audit log entries about the packages and policies and keeps the rest" do
      repository = insert(:repository)
      organization = repository.organization
      package = insert(:package, repository_id: repository.id)
      public_package = insert(:package)
      member = insert(:user)

      package_log =
        insert(:audit_log,
          user: member,
          action: "release.publish",
          params: %{"package" => %{"id" => package.id, "name" => package.name}}
        )

      key_package_log =
        insert(:audit_log,
          organization: organization,
          action: "docs.publish",
          params: %{"package" => %{"id" => package.id, "name" => package.name}}
        )

      policy_log =
        insert(:audit_log,
          organization: organization,
          action: "policy.create",
          params: %{"name" => "internal"}
        )

      public_package_log =
        insert(:audit_log,
          organization: organization,
          action: "release.publish",
          params: %{"package" => %{"id" => public_package.id, "name" => public_package.name}}
        )

      member_log =
        insert(:audit_log, organization: organization, action: "organization.member.add")

      assert :ok = AdminTasks.delete_organization_data(organization.name)

      refute Repo.get(Hexpm.Accounts.AuditLog, package_log.id)
      refute Repo.get(Hexpm.Accounts.AuditLog, key_package_log.id)
      refute Repo.get(Hexpm.Accounts.AuditLog, policy_log.id)
      assert Repo.get(Hexpm.Accounts.AuditLog, public_package_log.id)
      assert Repo.get(Hexpm.Accounts.AuditLog, member_log.id)

      assert Repo.get_by(Hexpm.Accounts.AuditLog,
               action: "organization.delete_data",
               organization_id: organization.id
             )
    end

    test "refuses while the subscription is live and leaves billing alone" do
      repository = insert(:repository)
      name = repository.organization.name
      package = insert(:package, repository_id: repository.id)

      expect(Hexpm.Billing.Mock, :get, fn ^name, _opts ->
        %{"subscription" => %{"status" => "past_due"}}
      end)

      expect(Hexpm.Billing.Mock, :cancel, 0, fn _name -> flunk("cancelled billing") end)

      assert {:error, {:billing_live, "past_due"}} = AdminTasks.delete_organization_data(name)
      assert Repo.get(Package, package.id)
      assert all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker) == []
    end

    test "does not touch a subscription that has ended" do
      repository = insert(:repository)
      name = repository.organization.name

      expect(Hexpm.Billing.Mock, :get, fn ^name, _opts ->
        %{"subscription" => %{"status" => "canceled"}}
      end)

      expect(Hexpm.Billing.Mock, :cancel, 0, fn _name -> flunk("cancelled billing") end)

      assert :ok = AdminTasks.delete_organization_data(name)
    end

    test "refuses the public organization and an unknown name" do
      assert {:error, :public_organization} = AdminTasks.delete_organization_data("hexpm")
      assert {:error, :organization_not_found} = AdminTasks.delete_organization_data("nope")
    end
  end

  describe "add_install/2" do
    test "adds new install record" do
      initial_count = Repo.aggregate(Hexpm.Repository.Install, :count)

      assert :ok = AdminTasks.add_install("2.0.0", ["1.14.0", "1.15.0"])

      new_count = Repo.aggregate(Hexpm.Repository.Install, :count)
      assert new_count == initial_count + 1

      install = Repo.one(from i in Hexpm.Repository.Install, order_by: [desc: i.id], limit: 1)
      assert install.hex == "2.0.0"
      assert install.elixirs == ["1.14.0", "1.15.0"]
    end

    test "works with nil hex_version (just uploads)" do
      assert :ok = AdminTasks.add_install(nil, [])
    end
  end

  describe "security_password_reset/2" do
    test "sends password reset email" do
      user = insert(:user)

      assert :ok = AdminTasks.security_password_reset(user.username)

      # Verify password reset record was created
      user = Repo.preload(user, :password_resets, force: true)
      assert length(user.password_resets) == 1
    end

    test "finds user by email" do
      email = Fake.sequence(:email)
      user = insert(:user, emails: [build(:email, email: email)])

      assert :ok = AdminTasks.security_password_reset(email)

      user = Repo.preload(user, :password_resets, force: true)
      assert length(user.password_resets) == 1
    end

    test "returns error for nonexistent user" do
      assert {:error, :user_not_found} = AdminTasks.security_password_reset("nonexistent")
    end

    test "returns an error and changes nothing when no address can receive the reset" do
      user = insert(:user, emails: [build(:email, email: "user@lapsed.com")])

      insert(:email_domain,
        host: "lapsed.com",
        lapsed_at: DateTime.add(DateTime.utc_now(), 60)
      )

      assert {:error, :no_reset_address} =
               AdminTasks.security_password_reset(user.username, disable_password: true)

      assert Repo.get!(User, user.id).password
      assert Repo.preload(user, :password_resets, force: true).password_resets == []
    end

    test "returns error for organization user" do
      organization = insert(:organization)

      assert {:error, :organization_user} =
               AdminTasks.security_password_reset(organization.user.username)
    end

    test "disable_password option sets password to nil" do
      user = insert(:user)
      assert user.password != nil

      assert :ok = AdminTasks.security_password_reset(user.username, disable_password: true)

      updated_user = Repo.get!(User, user.id)
      assert updated_user.password == nil
    end

    test "revoke_all_access option revokes keys and sessions" do
      user = insert(:user)
      key = insert(:key, user: user)
      session = insert(:session, user_id: user.id)

      assert :ok = AdminTasks.security_password_reset(user.username, revoke_all_access: true)

      # Verify key was revoked
      updated_key = Repo.get!(Hexpm.Accounts.Key, key.id)
      assert updated_key.revoke_at != nil

      # Verify session was revoked
      updated_session = Repo.get!(Hexpm.UserSession, session.id)
      assert updated_session.revoked_at != nil
    end

    test "combines both options" do
      user = insert(:user)
      key = insert(:key, user: user)

      assert :ok =
               AdminTasks.security_password_reset(user.username,
                 disable_password: true,
                 revoke_all_access: true
               )

      updated_user = Repo.get!(User, user.id)
      assert updated_user.password == nil

      updated_key = Repo.get!(Hexpm.Accounts.Key, key.id)
      assert updated_key.revoke_at != nil
    end
  end

  describe "rebuild_registry/1" do
    test "enqueues a full build of every repository and a build of every policy" do
      repository = insert(:repository)
      organization = repository.organization
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package, version: "1.0.0")

      {:ok, %{policy: policy}} =
        Hexpm.Repository.Policies.create(
          organization,
          %{"name" => "strict", "visibility" => "private"},
          audit: audit_data(insert(:user))
        )

      Repo.delete_all(Oban.Job)

      repository_ids = Repo.all(from(r in Hexpm.Repository.Repository, select: r.id))
      policies = Repo.aggregate(Hexpm.Repository.Policy, :count)

      assert {:ok, %{repositories: repositories, policies: ^policies}} =
               AdminTasks.rebuild_registry()

      assert repositories == length(repository_ids)

      for id <- repository_ids do
        assert_enqueued(
          worker: Hexpm.Repository.RegistryWorker,
          queue: :registry,
          priority: 2,
          args: %{"type" => "full", "repository_id" => id}
        )
      end

      assert_enqueued(
        worker: Hexpm.Repository.PolicyWorker,
        queue: :registry,
        priority: 2,
        args: %{"organization_id" => organization.id, "name" => policy.name}
      )

      assert [%{action: "rebuild_registry", status: "ok"}] = AdminTasks.audit_logs(1, 1)
    end
  end

  describe "retry_oban_jobs/1" do
    alias Hexpm.Hexdocs.Workers

    test "retries discarded jobs at priority 8" do
      discarded = insert_discarded_job(Workers.Upload, %{key: "docs/retried-1.0.0.tar.gz"})
      {:ok, available} = Oban.insert(Workers.Upload.new(%{key: "docs/untouched-1.0.0.tar.gz"}))

      assert {:ok, 1} = AdminTasks.retry_oban_jobs()

      retried = Repo.get!(Oban.Job, discarded.id)
      assert retried.state == "available"
      assert retried.priority == 8

      # A job that was never discarded is left alone.
      assert Repo.get!(Oban.Job, available.id).state == "available"
    end

    test "with uniq: true retries one job per worker and args" do
      insert_discarded_job(Workers.Upload, %{key: "docs/dup-1.0.0.tar.gz"})
      insert_discarded_job(Workers.Upload, %{key: "docs/dup-1.0.0.tar.gz"})

      assert {:ok, 1} = AdminTasks.retry_oban_jobs(uniq: true)

      assert Repo.aggregate(available_uploads(), :count) == 1
      assert Repo.aggregate(discarded_uploads(), :count) == 1
    end

    test "without uniq retries every discarded job" do
      insert_discarded_job(Workers.Upload, %{key: "docs/dup-1.0.0.tar.gz"})
      insert_discarded_job(Workers.Upload, %{key: "docs/dup-1.0.0.tar.gz"})

      assert {:ok, 2} = AdminTasks.retry_oban_jobs()

      assert Repo.aggregate(available_uploads(), :count) == 2
    end

    test "retries only the given worker" do
      insert_discarded_job(Workers.Upload, %{key: "docs/filtered-1.0.0.tar.gz"})
      search = insert_discarded_job(Workers.Search, %{key: "docs/filtered-1.0.0.tar.gz"})

      assert {:ok, 1} = AdminTasks.retry_oban_jobs(worker: "Hexpm.Hexdocs.Workers.Upload")

      assert Repo.aggregate(available_uploads(), :count) == 1
      assert Repo.get!(Oban.Job, search.id).state == "discarded"
    end

    defp insert_discarded_job(worker, args) do
      {:ok, job} = Oban.insert(worker.new(args))

      {1, _} =
        from(j in Oban.Job, where: j.id == ^job.id)
        |> Repo.update_all(
          set: [
            state: "discarded",
            attempt: job.max_attempts,
            discarded_at: DateTime.utc_now()
          ]
        )

      job
    end

    defp available_uploads do
      from(j in Oban.Job,
        where: j.worker == "Hexpm.Hexdocs.Workers.Upload" and j.state == "available"
      )
    end

    defp discarded_uploads do
      from(j in Oban.Job,
        where: j.worker == "Hexpm.Hexdocs.Workers.Upload" and j.state == "discarded"
      )
    end
  end

  describe "send_email/3" do
    test "queues a separate email for each recipient" do
      assert {:ok, 2} =
               AdminTasks.send_email(
                 ["bob@example.com", "jane@example.com"],
                 "Hex.pm - Service update",
                 "First paragraph.\n\nSecond paragraph."
               )

      assert Enum.map(Repo.all(OutboxEntry), & &1.category) == [
               "admin.announcement",
               "admin.announcement"
             ]

      deliver_queued_emails()

      assert_email_sent(fn email ->
        assert email.to == [{"", "bob@example.com"}]
        assert email.subject == "Hex.pm - Service update"
        assert email.text_body =~ "First paragraph."
        assert email.text_body =~ "Second paragraph."
        assert email.html_body =~ "Service update"
        assert email.html_body =~ "<p"
      end)

      assert_email_sent(fn email -> assert email.to == [{"", "jane@example.com"}] end)
    end

    test "queues announcements behind transactional mail" do
      assert {:ok, 1} =
               AdminTasks.send_email(["bob@example.com"], "Hex.pm - Service update", "Body")

      assert [entry] = Repo.all(OutboxEntry)
      assert entry.priority == 3
      assert entry.type == "announcement"
      assert entry.group_key == "admin.announcement:Hex.pm - Service update"

      assert [%Oban.Job{priority: 3}] =
               Repo.all(
                 from(job in Oban.Job,
                   where: job.worker == "Hexpm.Emails.OutboxWorker",
                   where: job.args == ^%{"outbox_entry_id" => entry.id}
                 )
               )
    end

    test "skips recipients that already have this announcement queued or delivered" do
      assert {:ok, 2} =
               AdminTasks.send_email(
                 ["bob@example.com", "jane@example.com"],
                 "Hex.pm - Service update",
                 "Body"
               )

      [first | _] = Repo.all(OutboxEntry)
      assert :ok = perform_job(OutboxWorker, %{outbox_entry_id: first.id})

      assert {:ok, 1} =
               AdminTasks.send_email(
                 ["bob@example.com", "jane@example.com", "joe@example.com"],
                 "Hex.pm - Service update",
                 "Body"
               )

      assert Enum.sort(Enum.flat_map(Repo.all(OutboxEntry), & &1.recipients)) == [
               "bob@example.com",
               "jane@example.com",
               "joe@example.com"
             ]

      assert {:ok, 2} =
               AdminTasks.send_email(
                 ["bob@example.com", "jane@example.com"],
                 "Hex.pm - Another update",
                 "Body"
               )
    end

    test "a queued announcement can be cancelled by its group key" do
      assert {:ok, 2} =
               AdminTasks.send_email(
                 ["bob@example.com", "jane@example.com"],
                 "Hex.pm - Service update",
                 "Body"
               )

      assert Hexpm.Emails.Outbox.cancel!(
               group_key: "admin.announcement:Hex.pm - Service update",
               categories: ["admin.announcement"]
             ) == 2

      assert Repo.all(OutboxEntry) == []
    end

    test "only queues once for duplicate recipients" do
      assert {:ok, 1} =
               AdminTasks.send_email(
                 ["bob@example.com", "bob@example.com"],
                 "Hex.pm - Service update",
                 "Body"
               )

      assert length(Repo.all(OutboxEntry)) == 1
    end

    test "escapes the body in the html email" do
      assert {:ok, 1} =
               AdminTasks.send_email(["bob@example.com"], "Subject", "<script>alert(1)</script>")

      deliver_queued_emails()

      assert_email_sent(fn email ->
        refute email.html_body =~ "<script>"
        assert email.html_body =~ "&lt;script&gt;"
      end)
    end

    test "links bare urls in the html email and leaves the text body alone" do
      assert {:ok, 1} =
               AdminTasks.send_email(
                 ["bob@example.com"],
                 "Subject",
                 "Read https://hex.pm/policies/termsofservice."
               )

      deliver_queued_emails()

      assert_email_sent(fn email ->
        assert email.html_body =~
                 ~s(<a href="https://hex.pm/policies/termsofservice" style="color: #0f59d8; text-decoration: none;">https://hex.pm/policies/termsofservice</a>.)

        assert email.text_body =~ "Read https://hex.pm/policies/termsofservice."
      end)
    end

    test "keeps single newlines as line breaks in the html email" do
      assert {:ok, 1} =
               AdminTasks.send_email(
                 ["bob@example.com"],
                 "Subject",
                 "Read them here:\n\nhttps://hex.pm/policies/termsofservice\nhttps://hex.pm/policies/privacy"
               )

      deliver_queued_emails()

      assert_email_sent(fn email ->
        assert email.html_body =~
                 ~r{termsofservice</a><br>\s*<a href="https://hex.pm/policies/privacy"}

        assert email.html_body =~ ~r{Read them here:\s*</p>}

        assert email.text_body =~
                 "https://hex.pm/policies/termsofservice\nhttps://hex.pm/policies/privacy"
      end)
    end

    test "renders a line starting with ## as a heading" do
      assert {:ok, 1} =
               AdminTasks.send_email(
                 ["bob@example.com"],
                 "Subject",
                 "Intro.\n\n## What <you> should do\n\nChange your password.\n\n## Not a heading\nSecond line."
               )

      deliver_queued_emails()

      assert_email_sent(fn email ->
        assert email.html_body =~ ~r{<h2[^>]*>\s*What &lt;you&gt; should do\s*</h2>}
        assert email.html_body =~ ~r{<p[^>]*>\s*## Not a heading<br>\s*Second line\.\s*</p>}

        assert email.text_body =~
                 "Intro.\n\nWhat <you> should do\n\nChange your password.\n\n## Not a heading\nSecond line."
      end)
    end
  end

  describe "audit log" do
    alias Hexpm.AdminTasks.AuditLog, as: AdminAuditLog

    test "records the moderator, the arguments and the outcome" do
      moderator = insert(:user, role: "mod")
      user = insert(:user)
      audit = audit_data(moderator, request_id: "request-1")

      assert :ok = AdminTasks.rename_user(user.username, "renamed", audit: audit)

      assert [log] = Repo.all(AdminAuditLog)
      assert log.user_id == moderator.id
      assert log.user_data == %{"id" => moderator.id, "username" => moderator.username}
      assert log.action == "rename_user"
      assert log.params == %{"old_name" => user.username, "new_name" => "renamed"}
      assert log.status == "ok"
      assert log.result == nil
      assert log.user_agent == "TEST"
      assert log.remote_ip == "127.0.0.1"
      assert log.request_id == "request-1"
    end

    test "records a run from the console without a user" do
      assert {:error, :user_not_found} = AdminTasks.reset_tfa("nonexistent")

      assert [log] = Repo.all(AdminAuditLog)
      assert log.user_id == nil
      assert log.user_data == nil
      assert log.user_agent == "CONSOLE"
      assert log.action == "reset_tfa"
      assert log.params == %{"user" => "nonexistent"}
      assert log.status == "error"
      assert log.result == ":user_not_found"
    end

    test "records a changeset error" do
      assert :ok = AdminTasks.block_email_domain("example.com")
      assert {:error, %Ecto.Changeset{}} = AdminTasks.block_email_domain("example.com")

      assert [%{status: "error", result: result}, %{status: "ok"}] = AdminTasks.audit_logs(1, 10)
      assert result =~ "domain"
    end

    test "records a task that raised and raises again" do
      organization = insert(:organization)
      expect(Hexpm.Billing.Mock, :get, fn _name, _opts -> %{"subscription" => %{}} end)
      expect(Hexpm.Billing.Mock, :cancel, fn _name -> raise "billing service unavailable" end)

      assert_raise RuntimeError, "billing service unavailable", fn ->
        AdminTasks.delete_organization(organization.name, delete_data: true)
      end

      assert [log] = Repo.all(AdminAuditLog)
      assert log.action == "delete_organization"
      assert log.status == "raised"
      assert log.result =~ "billing service unavailable"

      assert log.params == %{
               "organization" => organization.name,
               "delete_data" => true,
               "unless_billing_live" => false
             }
    end

    test "leaves a rejected password out of the result" do
      user = insert(:user)

      assert {:error, %Ecto.Changeset{}} =
               AdminTasks.change_password(:username, user.username, "short12")

      assert [log] = Repo.all(AdminAuditLog)
      assert log.status == "error"
      assert log.result =~ "should be at least %{count} character(s)"
      refute log.result =~ "short12"
    end

    test "leaves the password out" do
      user = insert(:user)

      assert :ok = AdminTasks.change_password(:username, user.username, "secret-password")

      assert [log] = Repo.all(AdminAuditLog)
      assert log.params == %{"type" => "username", "user" => user.username}
      refute inspect(log) =~ "secret-password"
    end

    test "records the number of recipients and not the addresses" do
      recipients = ["bob@example.com", "jane@example.com", "bob@example.com"]
      assert {:ok, 2} = AdminTasks.send_email(recipients, "Hex.pm - Update", "Body")

      assert [log] = Repo.all(AdminAuditLog)
      assert log.params == %{"recipients" => 2, "subject" => "Hex.pm - Update", "body" => "Body"}
      assert log.result == "2"
    end

    test "records the job a task queued" do
      assert {:ok, job} = AdminTasks.backfill_doc_files()
      assert [%{action: "backfill_doc_files", result: result}] = Repo.all(AdminAuditLog)
      assert result == "job #{job.id}"
    end

    test "records the options and the report of delete_orphaned_objects" do
      insert(:package, repository_id: 1)

      AdminTasks.delete_orphaned_objects(buckets: [:diff_bucket], older_than: 0)

      assert [log] = Repo.all(AdminAuditLog)
      assert log.params == %{"buckets" => ["diff_bucket"], "older_than" => 0}
      assert log.status == "ok"
      assert log.result =~ "diff_bucket"
    end

    test "does not record the read-only tasks" do
      insert(:package, repository_id: 1)

      AdminTasks.blocked_email_domains()
      AdminTasks.search_disabled_packages()
      AdminTasks.reasons(:package)
      AdminTasks.orphaned_objects(buckets: [:diff_bucket])

      refute Repo.exists?(AdminAuditLog)
    end

    test "writes the entry before the task runs" do
      organization = insert(:organization)
      parent = self()

      expect(Hexpm.Billing.Mock, :get, fn _name, _opts ->
        send(parent, {:during, Repo.all(AdminAuditLog)})
        nil
      end)

      assert :ok = AdminTasks.delete_organization(organization.name)

      assert_received {:during, [%{action: "delete_organization", status: "started"}]}
      assert [%{status: "ok"}] = Repo.all(AdminAuditLog)
    end

    test "records a moderator removing their own account" do
      moderator = insert(:user, role: "mod")

      assert :ok = AdminTasks.remove_user(moderator.username, audit: audit_data(moderator))

      refute Repo.get(User, moderator.id)
      assert [log] = Repo.all(AdminAuditLog)
      assert log.action == "remove_user"
      assert log.status == "ok"
      assert log.user_id == nil
      assert log.user_data == %{"id" => moderator.id, "username" => moderator.username}
    end

    test "keeps the moderator's username after their account is deleted" do
      moderator = insert(:user, role: "mod")

      AdminTasks.unblock_email_domain("example.com", audit: audit_data(moderator))

      assert :ok =
               Hexpm.Accounts.Users.delete(moderator, audit: audit_data(moderator), notify: false)

      assert [log] = Repo.all(AdminAuditLog)
      assert log.user_id == nil
      assert log.user_data == %{"id" => moderator.id, "username" => moderator.username}
    end

    test "audit_logs/2 lists newest first and count_audit_logs/0 counts every entry" do
      AdminTasks.unblock_email_domain("first.example")
      AdminTasks.unblock_email_domain("second.example")

      assert [
               %{params: %{"domain" => "second.example"}},
               %{params: %{"domain" => "first.example"}}
             ] =
               AdminTasks.audit_logs(1, 10)

      assert [%{params: %{"domain" => "first.example"}}] = AdminTasks.audit_logs(2, 1)
      assert AdminTasks.count_audit_logs() == 2
    end
  end

  defp deliver_queued_emails() do
    for entry <- Repo.all(OutboxEntry) do
      assert :ok = perform_job(OutboxWorker, %{outbox_entry_id: entry.id})
    end
  end

  defp named_repository(name) do
    insert(:repository,
      name: name,
      organization: build(:organization, name: name, user: build(:user, username: name))
    )
  end

  defp put_diff_objects(package, prefix \\ "") do
    Hexpm.Store.put(:diff_bucket, "#{prefix}metadata/#{package}-1.0.0-2.0.0-1.json", "{}", [])
    Hexpm.Store.put(:diff_bucket, "#{prefix}diffs/#{package}-1.0.0-2.0.0-1-diff-0.json", "{}", [])
    Hexpm.Store.put(:diff_bucket, "#{prefix}metadata/other-1.0.0-2.0.0-1.json", "{}", [])
  end

  defp run_organization_data_jobs() do
    for job <- all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker) do
      assert :ok = perform_job(Hexpm.Accounts.OrganizationDataWorker, job.args)
    end
  end

  defp put_organization_objects(name) do
    Hexpm.Store.put(:repo_bucket, "repos/#{name}/tarballs/pkg-1.0.0.tar", "TARBALL", [])
    Hexpm.Store.put(:repo_bucket, "debug/tarballs/#{name}-pkg-1.0.0-0a.tar.gz", "UPLOAD", [])
    Hexpm.Store.put(:repo_bucket, "debug/docs/#{name}-pkg-1.0.0-0a.tar.gz", "UPLOAD", [])
    Hexpm.Store.put(:repo_bucket, "debug/tarballs/hexpm-#{name}-1.0.0-0b.tar.gz", "PUBLIC", [])
    Hexpm.Store.put(:preview_bucket, "repos/#{name}/files/pkg/1.0.0/README.md", "README", [])
    Hexpm.Store.put(:diff_bucket, "repos/#{name}/diffs/pkg-1.0.0-2.0.0.json", "DIFF", [])
    Hexpm.Store.put(:docs_private_bucket, "#{name}/pkg/index.html", "DOCS", [])
  end
end
