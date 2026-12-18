defmodule Hexpm.Accounts.SSOTest do
  use Hexpm.DataCase

  alias Hexpm.Accounts.{AuditLogs, Organizations, SSO, Users}
  alias Hexpm.Accounts.SSO.{Connection, Features, Identity, OIDC}
  alias Hexpm.Emails.OutboxEntry

  # The tasks below report in only after a few queries on a shared sandbox
  # connection, which the 100ms default does not cover on a loaded machine.
  @receive_timeout 10_000

  setup :verify_on_exit!

  setup do
    organization = insert(:organization)
    admin = insert(:user)
    insert(:organization_user, organization: organization, user: admin, role: "admin")

    put_feature_flag(:organization_sso, mode: :beta, beta_organizations: [organization.name])

    %{organization: organization, admin: admin}
  end

  describe "feature gating" do
    test "requires both beta mode and the organization allowlist", %{organization: organization} do
      assert Features.enabled?(organization)
      assert SSO.available?()

      put_feature_flag(:organization_sso, beta_organizations: [])

      refute Features.enabled?(organization)
      refute SSO.available?()

      put_feature_flag(:organization_sso, mode: :off, beta_organizations: [organization.name])

      refute Features.enabled?(organization)
      refute SSO.available?()
    end

    test "enabled mode is limited to paid organizations", %{organization: organization} do
      put_feature_flag(:organization_sso, mode: :enabled)

      assert Features.enabled?(organization)

      refute Features.enabled?(%{
               organization
               | billing_active: false,
                 trial_end: ~U[2020-01-01 00:00:00Z]
             })
    end

    test "enabled mode can be available to all organizations", %{organization: organization} do
      put_feature_flag(:organization_sso, mode: :enabled)
      config = Application.fetch_env!(:hexpm, :organization_sso)
      app_env(:hexpm, :organization_sso, Keyword.put(config, :all_organizations, true))

      assert Features.enabled?(%{
               organization
               | billing_active: false,
                 trial_end: ~U[2020-01-01 00:00:00Z]
             })
    end
  end

  describe "connection lifecycle" do
    test "configures a provider-neutral connection and redacts secrets", context do
      stub_discovery()

      assert {:ok, connection} = configure_connection(context)
      assert connection.issuer == "https://identity.example.com/oauth2/default"
      assert connection.client_id == "client-id"
      assert connection.client_secret == "client-secret"
      refute inspect(connection) =~ "client-secret"

      assert [audit_log] = AuditLogs.all_by(context.organization)
      assert audit_log.action == "sso.connection.configure"
      refute inspect(audit_log.params) =~ "client-secret"
    end

    test "does not apply Okta domain restrictions", context do
      stub_discovery()

      assert {:ok, connection} =
               SSO.configure(
                 context.organization,
                 %{
                   issuer: "https://identity.example.com/oauth2/default",
                   client_id: "client-id",
                   client_secret: "client-secret"
                 },
                 audit: audit_data(context.admin)
               )

      assert connection.issuer == "https://identity.example.com/oauth2/default"
    end

    test "rejects query and fragment components at the configuration boundary", context do
      assert {:error, %SSO.Error{stage: :url_validation, code: :query_not_allowed}} =
               SSO.configure(
                 context.organization,
                 %{
                   issuer: "https://identity.example.com/tenant?configuration=other",
                   client_id: "client-id",
                   client_secret: "client-secret"
                 },
                 audit: audit_data(context.admin)
               )

      assert {:error, %SSO.Error{stage: :url_validation, code: :fragment_not_allowed}} =
               SSO.configure(
                 context.organization,
                 %{
                   issuer: "https://identity.example.com/tenant#other",
                   client_id: "client-id",
                   client_secret: "client-secret"
                 },
                 audit: audit_data(context.admin)
               )

      refute SSO.get_connection(context.organization)
    end

    test "rechecks administrator access after provider discovery", context do
      second_admin = insert(:user)

      insert(:organization_user,
        organization: context.organization,
        user: second_admin,
        role: "admin"
      )

      parent = self()

      expect(OIDC.Mock, :discover, fn issuer ->
        send(parent, {:discovery_started, self()})

        receive do
          :continue -> {:ok, discovery_metadata(issuer)}
        end
      end)

      task = Task.async(fn -> configure_connection(context) end)
      assert_receive {:discovery_started, task_pid}, @receive_timeout

      assert {:ok, _membership} =
               Organizations.change_role(
                 context.organization,
                 context.admin,
                 %{"role" => "read"},
                 audit: audit_data(second_admin)
               )

      send(task_pid, :continue)
      assert Task.await(task, 5_000) == {:error, :admin_required}
      refute SSO.get_connection(context.organization)
    end

    test "resolves a blank secret from the locked connection after discovery", context do
      insert(:organization_sso_connection,
        organization: context.organization,
        client_secret: "old-secret",
        enabled_at: nil
      )

      parent = self()

      stub(OIDC.Mock, :discover, fn issuer ->
        if issuer == "https://slow.example.com" do
          send(parent, {:slow_discovery_started, self()})

          receive do
            :continue -> :ok
          end
        end

        {:ok, discovery_metadata(issuer)}
      end)

      task =
        Task.async(fn ->
          receive do
            :go -> :ok
          end

          SSO.configure(
            context.organization,
            %{
              issuer: "https://slow.example.com",
              client_id: "slow-client",
              client_secret: ""
            },
            audit: audit_data(context.admin)
          )
        end)

      Mox.allow(OIDC.Mock, self(), task.pid)
      send(task.pid, :go)
      assert_receive {:slow_discovery_started, task_pid}, @receive_timeout

      assert {:ok, updated} =
               SSO.configure(
                 context.organization,
                 %{
                   issuer: "https://fast.example.com",
                   client_id: "fast-client",
                   client_secret: "new-secret"
                 },
                 audit: audit_data(context.admin)
               )

      assert updated.client_secret == "new-secret"
      send(task_pid, :continue)

      assert {:ok, configured} = Task.await(task, 5_000)
      assert configured.issuer == "https://slow.example.com"
      assert configured.client_secret == "new-secret"
    end

    test "clears an unfinished rotation when a disabled connection is reconfigured", context do
      connection = configured_and_tested_connection(context)

      assert {:ok, pending} =
               SSO.begin_rotation(context.organization, "replacement-secret",
                 audit: audit_data(context.admin)
               )

      assert pending.pending_client_secret == "replacement-secret"
      stub_discovery()

      assert {:ok, reconfigured} = configure_connection(context)
      assert reconfigured.pending_client_secret == nil
      assert reconfigured.pending_client_secret_tested_at == nil
      assert reconfigured.tested_at == nil
      assert reconfigured.enabled_at == nil
      assert reconfigured.id == connection.id
    end

    test "requires old identities to be unlinked before changing issuer or client ID", context do
      connection = configured_and_tested_connection(context)

      insert(:organization_sso_identity,
        connection: connection,
        organization: context.organization,
        user: context.admin
      )

      assert {:error, :connection_has_identities} =
               SSO.configure(
                 context.organization,
                 %{
                   issuer: "https://other-identity.example.com",
                   client_id: "other-client",
                   client_secret: "other-secret"
                 },
                 audit: audit_data(context.admin)
               )

      assert {:error, :connection_has_identities} =
               SSO.configure(
                 context.organization,
                 %{
                   issuer: connection.issuer,
                   client_id: "replacement-client-id",
                   client_secret: "other-secret"
                 },
                 audit: audit_data(context.admin)
               )
    end

    test "requires an administrator", %{organization: organization} do
      member = insert(:user)
      insert(:organization_user, organization: organization, user: member, role: "read")

      assert {:error, :admin_required} =
               SSO.configure(
                 organization,
                 %{
                   issuer: "https://identity.example.com",
                   client_id: "id",
                   client_secret: "secret"
                 },
                 audit: audit_data(member)
               )
    end

    test "requires a successful test before enablement", context do
      stub_discovery()
      assert {:ok, _connection} = configure_connection(context)

      assert {:error, :connection_not_tested} =
               SSO.enable(context.organization, audit: audit_data(context.admin))

      stub_authorization_uri()

      assert {:ok, transaction, uri} =
               SSO.start_test(
                 context.organization,
                 context.admin,
                 :active,
                 "https://hex.pm/sso/callback"
               )

      assert uri == "https://identity.example.com/authorize"
      transaction = SSO.get_transaction_by_state(transaction.raw_state)

      assert {:ok, :test} =
               SSO.complete_callback(
                 transaction,
                 valid_claims(),
                 context.admin,
                 nil,
                 audit_data(context.admin)
               )

      assert {:ok, connection} =
               SSO.enable(context.organization, audit: audit_data(context.admin))

      assert Connection.enabled?(connection)

      assert {:ok, disabled} = SSO.disable(context.organization, audit: audit_data(context.admin))
      refute Connection.enabled?(disabled)

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.connection.configure" in actions
      assert "sso.connection.test" in actions
      assert "sso.connection.enable" in actions
      assert "sso.connection.disable" in actions
    end

    test "deleting a disabled connection removes everything reaching it", context do
      stub_discovery()
      assert {:ok, connection} = configure_connection(context)

      member = insert(:user)
      insert(:organization_user, organization: context.organization, user: member)

      identity =
        insert(:organization_sso_identity,
          connection: connection,
          organization: context.organization,
          user: member
        )

      {:ok, user_session, _token} =
        Hexpm.UserSessions.create_browser_session(member, audit: audit_data(member))

      org_session = SSO.establish_org_session!(identity, user_session.id)
      assert {:ok, failure} = SSO.record_failure(connection, :login, :not_member, member)

      assert {:ok, _deleted} =
               SSO.delete_connection(context.organization, audit: audit_data(context.admin))

      refute Repo.get(Connection, connection.id)
      refute Repo.get(Identity, identity.id)
      refute Repo.get(SSO.OrgSession, org_session.id)
      refute Repo.get(SSO.Failure, failure.id)

      # The people keep their accounts and their membership.
      assert Repo.get(Hexpm.Accounts.User, member.id)

      assert Repo.exists?(
               from(ou in Hexpm.Accounts.OrganizationUser, where: ou.user_id == ^member.id)
             )

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.connection.delete" in actions
    end

    test "an enabled connection cannot be deleted", context do
      stub_discovery()
      assert {:ok, _connection} = configure_connection(context)
      stub_authorization_uri()

      assert {:ok, transaction, _uri} =
               SSO.start_test(
                 context.organization,
                 context.admin,
                 :active,
                 "https://hex.pm/sso/callback"
               )

      transaction = SSO.get_transaction_by_state(transaction.raw_state)

      assert {:ok, :test} =
               SSO.complete_callback(
                 transaction,
                 valid_claims(),
                 context.admin,
                 nil,
                 audit_data(context.admin)
               )

      assert {:ok, _enabled} = SSO.enable(context.organization, audit: audit_data(context.admin))

      assert {:error, :connection_enabled} =
               SSO.delete_connection(context.organization, audit: audit_data(context.admin))

      assert Repo.exists?(Connection)
    end

    test "a non-administrator cannot delete the connection", context do
      stub_discovery()
      assert {:ok, _connection} = configure_connection(context)

      member = insert(:user)

      insert(:organization_user,
        organization: context.organization,
        user: member,
        role: "write"
      )

      assert {:error, :admin_required} =
               SSO.delete_connection(context.organization, audit: audit_data(member))

      assert Repo.exists?(Connection)
    end

    test "binds an active connection test to the configuring administrator", context do
      stub_discovery()
      assert {:ok, connection} = configure_connection(context)
      assert connection.configured_by_user_id == context.admin.id

      second_admin = insert(:user)

      insert(:organization_user,
        organization: context.organization,
        user: second_admin,
        role: "admin"
      )

      assert {:error, :configuration_admin_required} =
               SSO.start_test(
                 context.organization,
                 second_admin,
                 :active,
                 "https://hex.pm/sso/callback"
               )

      stub_authorization_uri()

      assert {:ok, transaction, _uri} =
               SSO.start_test(
                 context.organization,
                 context.admin,
                 :active,
                 "https://hex.pm/sso/callback"
               )

      transaction = SSO.get_transaction_by_state(transaction.raw_state)

      assert {:error, :test_user_mismatch} =
               SSO.complete_callback(
                 transaction,
                 valid_claims(),
                 second_admin,
                 nil,
                 audit_data(second_admin)
               )

      refute SSO.get_connection(context.organization).tested_at
      refute Repo.get!(SSO.Transaction, transaction.id).consumed_at
    end

    test "tests a pending secret before completing an overlap rotation", context do
      connection = configured_and_tested_connection(context)

      assert {:ok, _connection} =
               SSO.enable(context.organization, audit: audit_data(context.admin))

      assert {:ok, pending} =
               SSO.begin_rotation(context.organization, "next-secret",
                 audit: audit_data(context.admin)
               )

      assert pending.client_secret == "client-secret"
      assert pending.pending_client_secret == "next-secret"

      assert {:error, :rotation_not_ready} =
               SSO.promote_rotation(context.organization, audit: audit_data(context.admin))

      stub_authorization_uri(fn received_connection, _transaction, _redirect_uri, secret ->
        assert received_connection.id == connection.id
        assert secret == "next-secret"
      end)

      assert {:ok, transaction, _uri} =
               SSO.start_test(
                 context.organization,
                 context.admin,
                 :pending,
                 "https://hex.pm/sso/callback"
               )

      transaction = SSO.get_transaction_by_state(transaction.raw_state)

      assert {:ok, :test} =
               SSO.complete_callback(
                 transaction,
                 valid_claims(),
                 context.admin,
                 nil,
                 audit_data(context.admin)
               )

      assert {:ok, rotated} =
               SSO.promote_rotation(context.organization, audit: audit_data(context.admin))

      assert rotated.client_secret == "next-secret"
      assert rotated.pending_client_secret == nil
      assert Connection.enabled?(rotated)

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.connection.rotation.start" in actions
      assert "sso.connection.rotation.complete" in actions
    end
  end

  describe "identity linking and login" do
    setup context do
      configured_and_tested_connection(context)

      assert {:ok, _connection} =
               SSO.enable(context.organization, audit: audit_data(context.admin))

      member = insert(:user)
      insert(:organization_user, organization: context.organization, user: member)

      Map.merge(context, %{connection: SSO.get_connection(context.organization), member: member})
    end

    test "binds code exchange to the callback URL stored with the transaction", context do
      transaction = start_transaction(context, context.admin)

      assert transaction.redirect_uri == "https://hex.pm/sso/callback"

      assert {:error, %SSO.Error{stage: :callback, code: :redirect_uri_mismatch}} =
               SSO.exchange_code(transaction, "code", "https://evil.example/callback")
    end

    test "requires an account session to start", context do
      outsider = insert(:user)
      stub_authorization_uri()

      assert {:error, :not_member} =
               SSO.start_login(
                 context.organization,
                 outsider,
                 nil,
                 "https://hex.pm/sso/callback"
               )

      refute Repo.exists?(SSO.Transaction)
    end

    test "an unlinked subject hands a member to the link consent step", context do
      transaction = start_transaction(context, context.member)

      assert {:ok, {:link, transaction_id, link_token}} =
               complete(transaction, valid_claims(), context.member)

      assert transaction_id == transaction.id
      refute Repo.exists?(Identity)
      refute Repo.exists?(SSO.OrgSession)

      user = Repo.preload(context.member, :emails)
      user_session = browser_session(context.member)

      assert {:ok, {identity, org_session}} =
               SSO.complete_link(
                 transaction_id,
                 link_token,
                 user,
                 user_session.id,
                 audit_data(user)
               )

      assert identity.user_id == context.member.id
      assert identity.issuer == "https://identity.example.com/oauth2/default"
      assert identity.subject == "00u123"

      # Consent completes an authentication, so it unlocks the organization.
      assert org_session.identity_id == identity.id

      assert SSO.current_org_session(user_session.id, context.organization.id).id ==
               org_session.id

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.identity.link" in actions
      assert "sso.login" in actions
    end

    test "a subject or email Postgres can't store is refused before any lookup", context do
      for {claims, reason} <- [
            {%{valid_claims() | subject: "00u\0123"}, :subject_invalid},
            {valid_claims("admin\0@example.com"), :provider_email_invalid}
          ] do
        transaction = start_transaction(context, context.member)
        assert {:error, ^reason} = complete(transaction, claims, context.member)
      end

      refute Repo.exists?(Identity)
    end

    test "an email claim that isn't an address is refused before any lookup", context do
      for email <- ["admin@example.com\nVisit https://example.net", "not an address", ""] do
        transaction = start_transaction(context, context.member)

        assert {:error, :provider_email_invalid} =
                 complete(transaction, valid_claims(email), context.member)
      end

      refute Repo.exists?(Identity)
    end

    test "an unlinked subject refuses a nonmember and creates nothing", context do
      outsider = insert(:user)

      organization_user =
        insert(:organization_user, organization: context.organization, user: outsider)

      transaction = start_transaction(context, outsider)
      Repo.delete!(organization_user)

      assert {:error, :not_member} = complete(transaction, valid_claims(), outsider)

      refute Repo.exists?(Identity)
      refute Repo.exists?(SSO.OrgSession)
      assert [%{stage: "login", code: "not_member"}] = SSO.failures(context.connection)
    end

    test "disabling revokes the organization access it already granted", context do
      identity = link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      assert {:ok, {:login, _user, org_session, _return_path}} =
               complete(transaction, valid_claims(), context.member, user_session.id)

      assert org_session.identity_id == identity.id
      assert SSO.current_org_session(user_session.id, context.organization.id)

      assert {:ok, _disabled} =
               SSO.disable(context.organization, audit: audit_data(context.admin))

      refute SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "purging a linked identity whose owner left is audited as an unlink", context do
      former = insert(:user)

      organization_user =
        insert(:organization_user, organization: context.organization, user: former)

      link_identity(context, former)
      transaction = start_transaction(context, former)
      Repo.delete!(organization_user)

      assert {:error, :not_member} = complete(transaction, valid_claims(), former)

      refute Repo.exists?(Identity)

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.identity.unlink" in actions
    end

    test "a linked subject owned by the signed-in account establishes org access", context do
      identity = link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      assert {:ok, {:login, user, org_session, _return_path}} =
               complete(transaction, valid_claims(), context.member, user_session.id)

      assert user.id == context.member.id
      assert org_session.user_id == context.member.id
      assert org_session.organization_id == context.organization.id
      assert org_session.identity_id == identity.id
      assert org_session.user_session_id == user_session.id
      assert org_session.revoked_at == nil

      assert DateTime.diff(org_session.expires_at, org_session.authenticated_at) ==
               24 * 60 * 60

      assert SSO.current_org_session(user_session.id, context.organization.id).id ==
               org_session.id

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.login" in actions
    end

    test "re-authenticating in the same browser session refreshes the same row", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, first, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      # Backdate the row so the refresh is observable. Without this both
      # authentications land in the same instant and dropping authenticated_at
      # and expires_at from the reuse path would go unnoticed, leaving a member
      # who re-authenticates locked out when the original window lapses.
      Repo.update_all(
        from(session in SSO.OrgSession, where: session.id == ^first.id),
        set: [
          authenticated_at: DateTime.add(first.authenticated_at, -3600, :second),
          expires_at: DateTime.add(first.expires_at, -3600, :second)
        ]
      )

      backdated = Repo.get!(SSO.OrgSession, first.id)

      assert {:ok, {:login, _user, second, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert second.id == first.id
      assert DateTime.compare(second.authenticated_at, backdated.authenticated_at) == :gt
      assert DateTime.compare(second.expires_at, backdated.expires_at) == :gt
      assert Repo.aggregate(SSO.OrgSession, :count) == 1
    end

    test "a subject owned by another account refuses", context do
      other = insert(:user)
      insert(:organization_user, organization: context.organization, user: other)
      identity = link_identity(context, other)
      transaction = start_transaction(context, context.member)

      assert {:error, :session_user_mismatch} =
               complete(transaction, valid_claims(), context.member)

      assert [%Identity{} = unchanged] = Repo.all(Identity)
      assert unchanged.id == identity.id
      assert unchanged.user_id == other.id
      refute Repo.exists?(SSO.OrgSession)
      assert Repo.get!(SSO.Transaction, transaction.id).consumed_at
    end

    test "the signed-in account already holding a different subject refuses", context do
      link_identity(context, context.member, subject: "00u-original")
      transaction = start_transaction(context, context.member)

      assert {:error, :identity_conflict} =
               complete(transaction, %{valid_claims() | subject: "00u-different"}, context.member)

      assert [%Identity{subject: "00u-original"}] = Repo.all(Identity)
      refute Repo.exists?(SSO.OrgSession)
    end

    test "a transaction started by a different account refuses", context do
      other = insert(:user)
      insert(:organization_user, organization: context.organization, user: other)
      link_identity(context, other)
      transaction = start_transaction(context, context.member)

      assert {:error, :session_user_mismatch} = complete(transaction, valid_claims(), other)
      refute Repo.exists?(SSO.OrgSession)
    end

    test "a linked identity belonging to a nonmember is deleted and refused", context do
      link_identity(context, context.member)
      transaction = start_transaction(context, context.member)

      Repo.delete_all(
        from(organization_user in Hexpm.Accounts.OrganizationUser,
          where: organization_user.user_id == ^context.member.id,
          where: organization_user.organization_id == ^context.organization.id
        )
      )

      assert {:error, :not_member} = complete(transaction, valid_claims(), context.member)

      refute Repo.exists?(Identity)
      refute Repo.exists?(SSO.OrgSession)
      assert [%{stage: "login", code: "not_member"}] = SSO.failures(context.connection)
    end

    # Ecto's sandbox hands both tasks one connection, so this asserts that a
    # second callback on a consumed transaction fails rather than that the locks
    # work. Real concurrency is a controlled-harness row in the runbook.
    test "a second callback on the same transaction cannot also succeed", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)
      parent = self()

      tasks =
        for _attempt <- 1..2 do
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.allow(Hexpm.RepoBase, parent, self())
            send(parent, {:ready, self()})

            receive do
              :go ->
                SSO.complete_callback(
                  transaction,
                  valid_claims(),
                  context.member,
                  user_session.id,
                  audit_data(context.member)
                )
            end
          end)
        end

      for task <- tasks do
        assert_receive {:ready, pid}, @receive_timeout
        send(pid, :go)
        _ = task
      end

      results = Enum.map(tasks, &Task.await/1)

      assert Enum.count(results, &match?({:ok, {:login, _user, _session, _return}}, &1)) == 1
      assert Enum.count(results, &match?({:error, :transaction_already_used}, &1)) == 1
      assert Repo.aggregate(SSO.OrgSession, :count) == 1
    end

    test "turning the gate off mid-flow refuses the callback", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      put_feature_flag(:organization_sso, mode: :off)

      assert {:error, :feature_disabled} =
               complete(transaction, valid_claims(), context.member, user_session.id)

      refute Repo.exists?(SSO.OrgSession)
      assert [%{stage: "callback", code: "feature_disabled"}] = SSO.failures(context.connection)
    end

    test "disabling the connection mid-flow refuses the callback", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      assert {:ok, _connection} =
               SSO.disable(context.organization, audit: audit_data(context.admin))

      assert {:error, :connection_disabled} =
               complete(transaction, valid_claims(), context.member, user_session.id)

      refute Repo.exists?(SSO.OrgSession)

      assert [%{stage: "callback", code: "connection_disabled"}] =
               SSO.failures(context.connection)
    end

    test "reconfiguring the connection mid-flow refuses the callback", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      Repo.update!(
        Ecto.Changeset.change(context.connection, version: context.connection.version + 1)
      )

      assert {:error, :connection_configuration_changed} =
               complete(transaction, valid_claims(), context.member, user_session.id)

      refute Repo.exists?(SSO.OrgSession)

      assert [%{stage: "callback", code: "connection_configuration_changed"}] =
               SSO.failures(context.connection)
    end

    test "replacing the pending secret mid-flow refuses the test callback", context do
      assert {:ok, _connection} =
               SSO.begin_rotation(context.organization, "first-replacement",
                 audit: audit_data(context.admin)
               )

      stub_authorization_uri()

      assert {:ok, transaction, _uri} =
               SSO.start_test(
                 context.organization,
                 context.admin,
                 "pending",
                 "https://hex.pm/sso/callback"
               )

      assert {:ok, _connection} =
               SSO.begin_rotation(context.organization, "second-replacement",
                 audit: audit_data(context.admin)
               )

      assert {:error, :connection_credentials_changed} =
               complete(transaction, valid_claims(), context.admin)

      assert [%{stage: "callback", code: "connection_credentials_changed"}] =
               SSO.failures(context.connection)
    end

    test "cancelling a pending link purges the copied identity data and the token", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      assert {:ok, _transaction} = SSO.cancel_link(transaction_id, link_token)

      transaction = Repo.get!(SSO.Transaction, transaction_id)
      assert transaction.cancelled_at
      refute transaction.link_token_hash
      refute transaction.issuer
      refute transaction.subject
      refute transaction.provider_email

      refute SSO.get_pending_link(transaction_id, link_token)
    end

    test "a cancelled link cannot be completed afterwards", context do
      {transaction_id, link_token} = pending_link(context, context.member)
      assert {:ok, _transaction} = SSO.cancel_link(transaction_id, link_token)

      assert {:error, :link_cancelled} =
               complete_pending_link(context, transaction_id, link_token)

      refute Repo.exists?(Identity)
      refute Repo.exists?(SSO.OrgSession)
    end

    test "a link token is single use", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      assert {:ok, {%Identity{}, _org_session}} =
               complete_pending_link(context, transaction_id, link_token)

      assert {:error, :link_already_used} =
               complete_pending_link(context, transaction_id, link_token)

      assert Repo.aggregate(Identity, :count) == 1
    end

    test "a link token that does not match the stored hash is refused", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      assert {:error, :invalid_link} =
               complete_pending_link(context, transaction_id, link_token <> "x")

      refute Repo.exists?(Identity)
      # The real token still works, so the refusal was the comparison and not
      # some other part of the flow having already failed.
      assert {:ok, {%Identity{}, _org_session}} =
               complete_pending_link(context, transaction_id, link_token)
    end

    test "an expired link cannot be completed", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      Repo.update_all(
        from(transaction in SSO.Transaction, where: transaction.id == ^transaction_id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
      )

      assert {:error, :link_expired} = complete_pending_link(context, transaction_id, link_token)
      refute Repo.exists?(Identity)
    end

    test "disabling the connection mid-consent refuses the link", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      assert {:ok, _connection} =
               SSO.disable(context.organization, audit: audit_data(context.admin))

      assert {:error, :connection_disabled} =
               complete_pending_link(context, transaction_id, link_token)

      refute Repo.exists?(Identity)
      refute Repo.exists?(SSO.OrgSession)
    end

    test "turning the feature off mid-consent refuses the link", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      put_feature_flag(:organization_sso, mode: :off)

      assert {:error, :feature_disabled} =
               complete_pending_link(context, transaction_id, link_token)

      refute Repo.exists?(Identity)
    end

    test "reconfiguring the connection mid-consent refuses the link", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      Repo.update_all(
        from(connection in Connection, where: connection.id == ^context.connection.id),
        inc: [version: 1]
      )

      assert {:error, :connection_configuration_changed} =
               complete_pending_link(context, transaction_id, link_token)

      refute Repo.exists?(Identity)
    end

    test "losing membership mid-consent refuses the link", context do
      {transaction_id, link_token} = pending_link(context, context.member)

      Repo.delete_all(
        from(organization_user in Hexpm.Accounts.OrganizationUser,
          where: organization_user.user_id == ^context.member.id
        )
      )

      assert {:error, :not_member} = complete_pending_link(context, transaction_id, link_token)
      refute Repo.exists?(Identity)
    end

    test "an expired state cannot be loaded for the callback", context do
      stub_authorization_uri()

      assert {:ok, transaction, _uri} =
               SSO.start_login(
                 context.organization,
                 context.member,
                 nil,
                 "https://hex.pm/sso/callback"
               )

      assert SSO.get_transaction_by_state(transaction.raw_state)

      Repo.update_all(
        from(row in SSO.Transaction, where: row.id == ^transaction.id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
      )

      # The nightly purge is a separate mechanism on a separate schedule; the
      # lookup has to refuse a lapsed state on its own.
      refute SSO.get_transaction_by_state(transaction.raw_state)
    end

    test "refreshing metadata leaves a login that is already in flight alone", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      stub_discovery()
      assert {:ok, refreshed} = SSO.refresh_metadata(context.connection)

      # Bumping the version here would refuse every in-flight login on every
      # discovery cache expiry.
      assert refreshed.version == context.connection.version

      assert {:ok, {:login, _user, _org_session, _return}} =
               complete(transaction, valid_claims(), context.member, user_session.id)
    end

    test "refreshing metadata is refused when the configuration moved underneath it", context do
      stale = context.connection

      Repo.update_all(
        from(connection in Connection, where: connection.id == ^stale.id),
        inc: [version: 1]
      )

      stub_discovery()

      assert {:error, :connection_configuration_changed} = SSO.refresh_metadata(stale)
    end

    test "a callback that refreshed the JWKS persists it and its cache expiry", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)
      transaction = start_transaction(context, context.member)

      refreshed = %{"keys" => [%{"kty" => "RSA", "kid" => "rotated-key"}]}

      jwks_expires_at = DateTime.add(DateTime.utc_now(), 120, :second)

      claims =
        Map.merge(valid_claims(), %{
          jwks_document: refreshed,
          jwks_expires_at: jwks_expires_at
        })

      assert {:ok, {:login, _user, _org_session, _return}} =
               complete(transaction, claims, context.member, user_session.id)

      connection = Repo.get!(Connection, context.connection.id)
      assert connection.jwks_document == refreshed
      assert DateTime.compare(connection.jwks_expires_at, jwks_expires_at) == :eq

      # The metadata cache is the earlier of the two, so a JWKS expiring sooner
      # than discovery has to pull the whole refresh forward.
      assert DateTime.compare(connection.metadata_expires_at, jwks_expires_at) == :eq
    end

    test "abandoning a login consumes the transaction and records the failure", context do
      transaction = start_transaction(context, context.member)

      assert :ok = SSO.abandon_login(transaction, :callback, :account_session_required)

      assert Repo.get!(SSO.Transaction, transaction.id).consumed_at

      assert [%{stage: "callback", code: "account_session_required"}] =
               SSO.failures(context.connection)
    end

    test "the last authentication outlives the session that produced it", context do
      identity = link_identity(context, context.member)
      refute identity.last_authenticated_at

      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert authenticated_at = Repo.get!(Identity, identity.id).last_authenticated_at

      # Logging out revokes the browser session, and the nightly purge then
      # deletes it and cascades to the organization access session. The
      # administrator's linked-accounts view has to survive that.
      Hexpm.UserSessions.revoke(user_session, nil, audit: audit_data(context.member))
      Hexpm.PurgeExpiredRecords.run()

      refute Repo.exists?(SSO.OrgSession)
      assert Repo.get!(Identity, identity.id).last_authenticated_at == authenticated_at
    end

    test "an organization access session dies with its browser session", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert SSO.current_org_session(user_session.id, context.organization.id)

      Hexpm.UserSessions.revoke(user_session, nil, audit: audit_data(context.member))

      refute SSO.current_org_session(user_session.id, context.organization.id)
      assert Repo.get!(SSO.OrgSession, org_session.id).revoked_at
    end

    test "an organization access session dies when the parent is revoked in bulk", context do
      # The path a password reset takes.
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert SSO.current_org_session(user_session.id, context.organization.id)

      {sessions, tokens, org_sessions} = Hexpm.UserSessions.revoke_all(context.member)
      Repo.update_all(sessions, [])
      Repo.update_all(tokens, [])
      Repo.update_all(org_sessions, [])

      refute SSO.current_org_session(user_session.id, context.organization.id)
      assert Repo.get!(SSO.OrgSession, org_session.id).revoked_at
    end

    test "a password reset takes the organization access with it", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      :ok = Users.password_reset_init(context.member.username, audit: audit_data(context.member))
      reset_key = password_reset_key()

      :ok =
        Users.password_reset_finish(
          context.member.username,
          reset_key,
          %{
            "username" => context.member.username,
            "password" => "new_password_123",
            "password_confirmation" => "new_password_123"
          },
          false,
          audit: audit_data(context.member)
        )

      assert Repo.get!(SSO.OrgSession, org_session.id).revoked_at
      refute SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "a password change takes the other sessions' organization access with it", context do
      link_identity(context, context.member)
      current_session = browser_session(context.member)
      other_session = browser_session(context.member)

      for user_session <- [current_session, other_session] do
        assert {:ok, {:login, _user, _org_session, _return}} =
                 context
                 |> start_transaction(context.member)
                 |> complete(valid_claims(), context.member, user_session.id)
      end

      {:ok, _user} =
        Users.update_password(
          context.member,
          current_session,
          %{
            "password_current" => "password",
            "password" => "new_password_123",
            "password_confirmation" => "new_password_123"
          },
          false,
          audit: audit_data(context.member)
        )

      assert SSO.current_org_session(current_session.id, context.organization.id)
      refute SSO.current_org_session(other_session.id, context.organization.id)
    end

    test "evicting a session takes its organization access with it", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      # The least recently used session is the one the limit evicts, and it is
      # the one carrying the organization access.
      Repo.update_all(
        from(session in Hexpm.UserSession, where: session.id == ^user_session.id),
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -3600, :second)]
      )

      for _index <- 1..Hexpm.UserSessions.max_user_sessions(), do: browser_session(context.member)

      assert Repo.get!(Hexpm.UserSession, user_session.id).revoked_at
      assert Repo.get!(SSO.OrgSession, org_session.id).revoked_at
      refute SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "a revoked session hands on no organization access", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      target = browser_session(context.member)

      Repo.update_all(
        from(session in Hexpm.UserSession, where: session.id == ^user_session.id),
        set: [revoked_at: DateTime.utc_now()]
      )

      # An authorization code minted before the revocation still redeems inside
      # its ten minutes, and the session it mints must not inherit access from a
      # session that has been revoked since.
      assert SSO.grant_org_sessions!(user_session.id, target.id, context.member.id) == []
      refute SSO.current_org_session(target.id, context.organization.id)
    end

    test "an organization access session dies when the parent expires", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      Repo.update_all(
        from(session in Hexpm.UserSession, where: session.id == ^user_session.id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
      )

      refute SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "re-authenticating restores access after the session was revoked", context do
      # establish_org_session!/2 clears revoked_at on the row it reuses. That is
      # intended: a revoked organization access session means "authenticate
      # again", and doing so must grant access again. Pinned so the enforcement
      # phase does not "fix" it into a permanent block, which is what unlinking
      # and member removal are for.
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      Repo.update_all(
        from(session in SSO.OrgSession, where: session.id == ^org_session.id),
        set: [revoked_at: DateTime.utc_now()]
      )

      refute SSO.current_org_session(user_session.id, context.organization.id)

      assert {:ok, {:login, _user, restored, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert restored.id == org_session.id
      assert restored.revoked_at == nil
      assert SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "re-authenticating clears the session the access was copied from", context do
      # A CLI session gets its access as a copy carrying the browser session it
      # came from, and OrgSession.live/2 discards a copy whose source is gone.
      # Re-authorizing through the provider has to stand on its own, or the
      # member cannot restore CLI access until the nightly purge.
      identity = link_identity(context, context.member)
      browser = browser_session(context.member)
      cli = browser_session(context.member)

      SSO.establish_org_session!(identity, browser.id)
      SSO.grant_org_sessions!(browser.id, cli.id, context.member.id)

      assert SSO.current_org_session(cli.id, context.organization.id)

      Hexpm.UserSessions.revoke(browser, nil, audit: audit_data(context.member))
      refute SSO.current_org_session(cli.id, context.organization.id)

      SSO.establish_org_session!(identity, cli.id)
      assert SSO.current_org_session(cli.id, context.organization.id)
    end

    test "an organization access session is scoped to its own organization", context do
      other_organization = insert(:organization)
      insert(:organization_user, organization: other_organization, user: context.member)

      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert SSO.current_org_session(user_session.id, context.organization.id)
      refute SSO.current_org_session(user_session.id, other_organization.id)
    end

    test "a second browser session does not inherit the first one's access", context do
      link_identity(context, context.member)
      first = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, first.id)

      second = browser_session(context.member)

      assert SSO.current_org_session(first.id, context.organization.id)
      refute SSO.current_org_session(second.id, context.organization.id)
    end

    test "deleting an identity row cascades its organization access sessions", context do
      # The application deletes these explicitly, but the foreign key is what
      # actually guarantees it. Assert the constraint, not the caller.
      identity = link_identity(context, context.member)
      user_session = browser_session(context.member)
      SSO.establish_org_session!(identity, user_session.id)

      assert Repo.exists?(SSO.OrgSession)
      Repo.delete_all(from(candidate in Identity, where: candidate.id == ^identity.id))
      refute Repo.exists?(SSO.OrgSession)
    end

    test "an expired organization access session is no longer current", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      Repo.update_all(
        from(session in SSO.OrgSession, where: session.id == ^org_session.id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
      )

      refute SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "unlinking an identity ends the organization access it granted", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert {:ok, %Identity{}} =
               SSO.unlink_identity(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      refute Repo.exists?(SSO.OrgSession)
      refute SSO.current_org_session(user_session.id, context.organization.id)
    end

    test "a notification that cannot be built does not roll back the unlink", context do
      link_identity(context, context.member)

      # An account with no verified primary address cannot produce a recipient,
      # which is the shape that used to raise out of the envelope and take the
      # surrounding transaction with it.
      # Left primary on purpose. An address that is neither primary nor
      # verified cannot distinguish the two halves of the recipient filter;
      # an unverified address that is still primary fails this test if the
      # `verified` half is dropped.
      Repo.update_all(
        from(email in Hexpm.Accounts.Email, where: email.user_id == ^context.member.id),
        set: [verified: false, verified_at: nil]
      )

      assert {:ok, %Identity{}} =
               SSO.unlink_identity(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      refute Repo.exists?(Identity)

      # Dropping the `verified` half of the recipient filter would mail this
      # unverified address rather than sending nothing at all.
      refute Repo.exists?(OutboxEntry)

      actions = context.organization |> AuditLogs.all_by() |> Enum.map(& &1.action)
      assert "sso.identity.unlink" in actions
    end

    test "removing a member ends the organization access it granted", context do
      link_identity(context, context.member)
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims(), context.member, user_session.id)

      assert :ok =
               Organizations.remove_member(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      refute Repo.exists?(SSO.OrgSession)
      refute Repo.exists?(Identity)
    end

    test "removing or leaving sends no unlink notice", context do
      leaver = insert(:user)
      insert(:organization_user, organization: context.organization, user: leaver)
      link_identity(context, context.member)
      link_identity(context, leaver, subject: "leaver")

      assert :ok =
               Organizations.remove_member(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      assert :ok =
               Organizations.remove_member(context.organization, leaver,
                 audit: audit_data(leaver)
               )

      refute Repo.exists?(Identity)

      refute Repo.exists?(
               from(entry in OutboxEntry, where: entry.category == "sso.identity_unlinked")
             )
    end

    test "an administrator unlink tells a governed member they are locked out", context do
      link_identity(context, context.admin, subject: "admin")
      link_identity(context, context.member)

      assert {:ok, _connection} =
               SSO.configure_enforcement(
                 context.organization,
                 %{"enforcement_mode" => "required", "personal_keys" => "allow"},
                 audit: audit_data(context.admin)
               )

      assert {:ok, %Identity{}} =
               SSO.unlink_identity(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      body = unlinked_notice().email["text_body"]

      assert body =~
               "#{context.admin.username}, an administrator of the " <>
                 "#{context.organization.name} organization, disconnected your Hex.pm account"

      assert body =~ "you can't reach it until you connect your account again"
      assert body =~ "/sso/org/#{context.organization.name}"
      refute body =~ "contact support"
    end

    test "an administrator unlink tells an ungoverned member nothing else changed", context do
      link_identity(context, context.member)

      assert {:ok, %Identity{}} =
               SSO.unlink_identity(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      body = unlinked_notice().email["text_body"]

      assert body =~ "your access to it hasn't changed"
      assert body =~ "/sso/org/#{context.organization.name}"
      refute body =~ "can't reach it"
    end

    test "a provider email change notifies the member without changing their addresses",
         context do
      link_identity(context, context.member, provider_email: "old@example.com")
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims("new@example.com"), context.member, user_session.id)

      assert Repo.one!(Identity).provider_email == "new@example.com"

      emails =
        context.member.id
        |> Users.get_by_id([:emails])
        |> Map.fetch!(:emails)
        |> Enum.map(& &1.email)

      refute "new@example.com" in emails

      assert Repo.exists?(
               from(entry in OutboxEntry, where: entry.category == "sso.email_mismatch")
             )
    end

    test "a provider email that only changes case is not a new address", context do
      link_identity(context, context.member, provider_email: "Person@IdP.example")
      user_session = browser_session(context.member)

      assert {:ok, {:login, _user, _org_session, _return}} =
               context
               |> start_transaction(context.member)
               |> complete(valid_claims("person@idp.example"), context.member, user_session.id)

      assert Repo.one!(Identity).provider_email == "person@idp.example"

      refute Repo.exists?(
               from(entry in OutboxEntry, where: entry.category == "sso.email_mismatch")
             )
    end

    test "notifications reach the verified primary address and nothing else", context do
      # Verified but not primary. An address that is neither verified nor
      # primary cannot tell the two halves of `primary and verified` apart;
      # this one fails the test if the `primary` half is dropped. The
      # `verified` half is covered by the unverified-primary test above.
      insert(:email,
        user: context.member,
        email: "second@example.com",
        primary: false,
        verified: true,
        public: false,
        gravatar: false
      )

      link_identity(context, context.member)

      assert {:ok, %Identity{}} =
               SSO.unlink_identity(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      entry =
        Repo.one!(from(entry in OutboxEntry, where: entry.category == "sso.identity_unlinked"))

      primary =
        context.member.id
        |> Users.get_by_id([:emails])
        |> Hexpm.Accounts.User.email(:primary)

      assert Enum.map(entry.email["to"], & &1["address"]) == [primary]
    end

    test "notifications are queued under the member's group key", context do
      link_identity(context, context.member)

      assert {:ok, %Identity{}} =
               SSO.unlink_identity(context.organization, context.member,
                 audit: audit_data(context.admin)
               )

      group_key = sso_group_key(context.connection, context.member)

      assert Repo.exists?(
               from(entry in OutboxEntry,
                 where: entry.group_key == ^group_key,
                 where: entry.category == "sso.identity_unlinked"
               )
             )
    end
  end

  defp start_transaction(context, user) do
    stub_authorization_uri()

    assert {:ok, transaction, _uri} =
             SSO.start_login(context.organization, user, nil, "https://hex.pm/sso/callback")

    SSO.get_transaction_by_state(transaction.raw_state)
  end

  defp complete(transaction, claims, user, user_session_id \\ nil) do
    SSO.complete_callback(transaction, claims, user, user_session_id, audit_data(user))
  end

  defp link_identity(context, user, attrs \\ []) do
    insert(
      :organization_sso_identity,
      Keyword.merge(
        [
          connection: context.connection,
          organization: context.organization,
          user: user
        ],
        attrs
      )
    )
  end

  defp unlinked_notice do
    Repo.one!(from(entry in OutboxEntry, where: entry.category == "sso.identity_unlinked"))
  end

  defp browser_session(user) do
    {:ok, session, _token} =
      Hexpm.UserSessions.create_browser_session(user, audit: audit_data(user))

    session
  end

  defp pending_link(context, user) do
    transaction = start_transaction(context, user)

    assert {:ok, {:link, transaction_id, link_token}} =
             complete(transaction, valid_claims(), user)

    {transaction_id, link_token}
  end

  defp complete_pending_link(context, transaction_id, link_token) do
    user = Repo.preload(context.member, :emails)

    SSO.complete_link(
      transaction_id,
      link_token,
      user,
      browser_session(user).id,
      audit_data(user)
    )
  end

  defp sso_group_key(connection, user), do: "sso:#{connection.id}:#{user.id}"

  describe "return paths" do
    test "allows any path on this site", context do
      base = "/dashboard/orgs/#{context.organization.name}"

      for path <- [
            base,
            base <> "/packages?sort=name",
            "/packages/#{context.organization.name}/ecto",
            "/packages/#{context.organization.name}/ecto/1.0.0/files",
            "/diff/#{context.organization.name}/ecto/1.0.0..2.0.0",
            "/preview/#{context.organization.name}/ecto/1.0.0?path=mix.exs",
            "/oauth/authorize?client_id=abc&state=xyz",
            "/dashboard/profile"
          ] do
        assert SSO.allowed_return_path(path) == path
      end
    end

    test "allows nothing that could leave it" do
      for path <- [
            "https://evil.example/packages",
            "//evil.example",
            "/\\evil.example",
            "/%2f%2fevil.example",
            "/packages/../../evil",
            "/packages/%2e%2e/evil",
            "/packages/%5cevil",
            "/diff/foo\r\nSet-Cookie:%20a=b",
            "/packages/foo#fragment",
            "packages/foo",
            ""
          ] do
        assert SSO.allowed_return_path(path) == nil
      end
    end
  end

  test "does not emit sensitive SSO values in Ecto query logs", context do
    client_secret = "query-log-client-secret"
    provider_subject = "query-log-provider-subject"
    provider_email = "query-log-provider@example.com"

    log =
      capture_debug_log(fn ->
        stub_discovery()

        assert {:ok, connection} =
                 SSO.configure(
                   context.organization,
                   %{
                     issuer: "https://identity.example.com/oauth2/default",
                     client_id: "client-id",
                     client_secret: client_secret
                   },
                   audit: audit_data(context.admin)
                 )

        connection =
          Repo.update!(Ecto.Changeset.change(connection, tested_at: DateTime.utc_now()))

        assert {:ok, _connection} =
                 SSO.enable(context.organization, audit: audit_data(context.admin))

        stub_authorization_uri()

        assert {:ok, transaction, _uri} =
                 SSO.start_login(
                   context.organization,
                   context.admin,
                   nil,
                   "https://hex.pm/sso/callback"
                 )

        send(
          self(),
          {:sensitive_transaction_values, transaction.raw_state, transaction.nonce,
           transaction.code_verifier}
        )

        transaction = SSO.get_transaction_by_state(transaction.raw_state)

        claims = %{
          valid_claims(provider_email)
          | subject: provider_subject
        }

        assert {:ok, {:link, _transaction_id, link_token}} =
                 SSO.complete_callback(
                   transaction,
                   claims,
                   context.admin,
                   nil,
                   audit_data(context.admin)
                 )

        send(self(), {:sensitive_link_token, link_token})
        assert connection.client_secret == client_secret
      end)

    assert_receive {:sensitive_transaction_values, state, nonce, verifier}
    assert_receive {:sensitive_link_token, link_token}

    # The queries have to have been logged at all, or the refutes below are
    # asserting about an empty string.
    assert log =~ "organization_sso_connections"

    for value <- [
          client_secret,
          provider_subject,
          provider_email,
          state,
          nonce,
          verifier,
          link_token
        ] do
      refute log =~ value
    end
  end

  describe "failure diagnostics" do
    test "records the failing user only for codes that identify one", context do
      connection = configured_and_tested_connection(context)
      member = insert(:user)

      assert {:ok, not_member} = SSO.record_failure(connection, :link, :not_member, member)
      assert not_member.user_id == member.id

      assert SSO.failure_message(not_member) ==
               "The Hexpm account is not a member of the organization"

      assert {:ok, conflict} =
               SSO.record_failure(
                 connection,
                 :link,
                 {:identity_conflict, %Ecto.Changeset{}},
                 member
               )

      assert conflict.user_id == member.id

      assert SSO.failure_message(conflict) ==
               "The SSO identity or Hexpm account is already linked"

      assert {:ok, redacted} = SSO.record_failure(connection, :callback, :issuer_mismatch, member)
      assert is_nil(redacted.user_id)
    end

    test "exposes the linked user on user-bearing failures", context do
      connection = configured_and_tested_connection(context)
      member = insert(:user)

      assert {:ok, _failure} = SSO.record_failure(connection, :link, :not_member, member)

      assert [%{code: "not_member", user: %{username: username}}] = SSO.failures(connection)
      assert username == member.username
    end
  end

  describe "request_authorization/3" do
    setup context do
      configured_and_tested_connection(context)

      assert {:ok, _connection} =
               SSO.enable(context.organization, audit: audit_data(context.admin))

      member = insert(:user)
      insert(:organization_user, organization: context.organization, user: member)
      connection = SSO.get_connection(context.organization)

      insert(:organization_sso_identity,
        connection: connection,
        organization: context.organization,
        user: context.admin
      )

      assert {:ok, connection} =
               SSO.configure_enforcement(
                 context.organization,
                 %{"enforcement_mode" => "required"},
                 audit: audit_data(context.admin)
               )

      Map.merge(context, %{connection: connection, member: member})
    end

    test "covers the organizations that are still governed", context do
      session =
        insert(:oauth_session, user: context.member, client_id: insert(:oauth_client).client_id)

      assert {:ok, authorization} =
               SSO.request_authorization(context.member, session.id, [context.organization.name])

      assert authorization.organization_ids == [context.organization.id]
    end

    test "skips a name that is no longer governed and keeps the rest", context do
      exempted = insert(:organization)
      insert(:organization_user, organization: exempted, user: context.member)

      session =
        insert(:oauth_session, user: context.member, client_id: insert(:oauth_client).client_id)

      # The client posts the list it last heard about, which is as old as its
      # access token, so one name that has since stopped being governed cannot
      # cost the others their re-authorization.
      assert {:ok, authorization} =
               SSO.request_authorization(context.member, session.id, [
                 context.organization.name,
                 exempted.name
               ])

      assert authorization.organization_ids == [context.organization.id]
    end

    test "refuses when nothing named is governed", context do
      session =
        insert(:oauth_session, user: context.member, client_id: insert(:oauth_client).client_id)

      assert {:error, :not_governed} =
               SSO.request_authorization(context.member, session.id, ["no-such-organization"])

      refute Repo.exists?(SSO.Authorization)
    end
  end

  defp configure_connection(context) do
    SSO.configure(
      context.organization,
      %{
        issuer: "https://identity.example.com/oauth2/default",
        client_id: "client-id",
        client_secret: "client-secret"
      },
      audit: audit_data(context.admin)
    )
  end

  defp configured_and_tested_connection(context) do
    stub_discovery()
    assert {:ok, connection} = configure_connection(context)
    Repo.update!(Ecto.Changeset.change(connection, tested_at: DateTime.utc_now()))
  end

  defp stub_discovery do
    Mox.stub(OIDC.Mock, :discover, fn issuer ->
      assert issuer == "https://identity.example.com/oauth2/default"
      {:ok, discovery_metadata(issuer)}
    end)
  end

  defp discovery_metadata(issuer) do
    expires_at = DateTime.add(DateTime.utc_now(), 3_600, :second)

    %{
      discovery_document: %{
        "issuer" => issuer,
        "authorization_endpoint" => "https://identity.example.com/authorize",
        "token_endpoint" => "https://identity.example.com/token",
        "jwks_uri" => "https://identity.example.com/keys"
      },
      jwks_document: %{"keys" => [%{"kty" => "RSA", "kid" => "key-1"}]},
      discovery_expires_at: expires_at,
      jwks_expires_at: expires_at,
      metadata_expires_at: expires_at
    }
  end

  defp stub_authorization_uri(
         assertion \\ fn _connection, _transaction, _redirect_uri, _secret -> :ok end
       ) do
    Mox.stub(OIDC.Mock, :authorization_uri, fn connection, transaction, redirect_uri, secret ->
      assertion.(connection, transaction, redirect_uri, secret)
      assert transaction.raw_state
      assert transaction.nonce
      assert transaction.code_verifier
      assert redirect_uri == "https://hex.pm/sso/callback"
      {:ok, "https://identity.example.com/authorize"}
    end)
  end

  defp valid_claims(email \\ "admin@example.com") do
    %{
      issuer: "https://identity.example.com/oauth2/default",
      subject: "00u123",
      email: email,
      jwks_document: nil
    }
  end
end
