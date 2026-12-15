defmodule HexpmWeb.Dashboard.OrganizationSSOControllerTest do
  use HexpmWeb.ConnCase
  use Oban.Testing, repo: Hexpm.RepoBase

  alias Hexpm.Accounts.{AuditLogs, OrganizationDomain, OrganizationDomains, SSO}
  alias Hexpm.Accounts.SSO.{Connection, Error, OIDC}
  alias Hexpm.Emails.{OutboxEntry, OutboxWorker}

  defmodule EmptyResolver do
    def lookup(_domain), do: []
  end

  setup :verify_on_exit!

  setup do
    organization = insert(:organization)
    admin = insert(:user)
    member = insert(:user_with_tfa)
    insert(:organization_user, organization: organization, user: admin, role: "admin")
    insert(:organization_user, organization: organization, user: member, role: "read")
    enable_beta_for(organization)
    stub(Hexpm.Billing.Mock, :get, fn _organization, _opts -> nil end)

    %{admin: admin, member: member, organization: organization}
  end

  test "shows the admin-only SSO tab without rendering stored secrets", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      client_secret: "stored-client-secret"
    )

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    assert html =~ "Single sign-on"
    assert html =~ "Redirect URI"
    assert html =~ "Okta and Microsoft Entra are the documented"
    assert html =~ "If your issuer is on a custom domain, contact"
    assert html =~ "mailto:support@hex.pm"
    assert html =~ "Required scopes"
    assert html =~ "openid email"
    refute html =~ "stored-client-secret"

    document = LazyHTML.from_document(html)

    assert [_link] =
             LazyHTML.query(document, ~s(a[href="/docs/organization-sso"])) |> Enum.to_list()

    for path <- [
          "/dashboard/orgs/#{context.organization.name}/policies",
          "/dashboard/orgs/#{context.organization.name}/sso"
        ] do
      assert [tab] =
               LazyHTML.query(document, ~s(#org-nav a[href="#{path}"])) |> Enum.to_list()

      assert LazyHTML.text(tab) =~ "NEW"
    end

    conn =
      build_conn()
      |> test_login(context.member)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")

    assert response(conn, 400)
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "permission"
  end

  test "shows the connection test and enabled status in the provider configuration header",
       context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        configured_by_user_id: context.admin.id,
        tested_at: nil,
        enabled_at: nil
      )

    status = connection_status(context)

    assert LazyHTML.text(status) |> String.trim() == "Not tested"

    connection =
      connection
      |> Ecto.Changeset.change(tested_at: DateTime.utc_now())
      |> Repo.update!()

    status = connection_status(context)

    assert LazyHTML.text(status) |> String.trim() == "Tested, disabled"

    connection
    |> Ecto.Changeset.change(enabled_at: DateTime.utc_now())
    |> Repo.update!()

    status = connection_status(context)

    assert LazyHTML.text(status) |> String.trim() == "Enabled"
  end

  test "links linked accounts to user profiles", context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        enabled_at: DateTime.utc_now()
      )

    insert(:organization_sso_identity,
      connection: connection,
      organization: context.organization,
      user: context.member
    )

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    document = LazyHTML.from_document(html)

    assert [_link] =
             LazyHTML.query(
               document,
               ~s(#sso-linked-accounts a[href="/users/#{context.member.username}"])
             )
             |> Enum.to_list()
  end

  test "the runtime gate hides setup and action routes", context do
    put_feature_flag(:organization_sso, mode: :off)

    build_conn()
    |> test_login(context.admin)
    |> get("/dashboard/orgs/#{context.organization.name}/sso")
    |> response(404)

    build_conn()
    |> test_login(context.admin)
    |> post("/dashboard/orgs/#{context.organization.name}/sso", %{
      sso: %{issuer: "https://identity.example.com", client_id: "id", client_secret: "secret"}
    })
    |> response(404)
  end

  test "an empty beta allowlist keeps every organization SSO surface hidden", context do
    put_feature_flag(:organization_sso, mode: :beta, beta_organizations: [])

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}")
      |> html_response(200)

    document = LazyHTML.from_document(html)

    assert LazyHTML.query(
             document,
             ~s(#org-nav a[href="/dashboard/orgs/#{context.organization.name}/sso"])
           )
           |> Enum.to_list() == []

    build_conn()
    |> test_login(context.admin)
    |> get("/dashboard/orgs/#{context.organization.name}/sso")
    |> response(404)

    build_conn()
    |> get("/sso/#{context.organization.name}")
    |> response(404)

    build_conn()
    |> get("/docs/organization-sso")
    |> response(404)
  end

  test "configures a provider-neutral connection", context do
    expect(OIDC.Mock, :discover, fn issuer ->
      assert issuer == "https://identity.example.com/oauth2/default"
      {:ok, metadata(issuer)}
    end)

    conn =
      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso", %{
        sso: %{
          issuer: "https://identity.example.com/oauth2/default",
          client_id: "client-id",
          client_secret: "client-secret"
        }
      })

    assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "saved"

    connection = Repo.get_by!(Connection, organization_id: context.organization.id)
    assert connection.issuer == "https://identity.example.com/oauth2/default"
    refute inspect(connection) =~ "client-secret"
  end

  test "does not log connection secrets from SSO routes", context do
    client_secret = "router-log-client-secret"

    expect(OIDC.Mock, :discover, fn issuer -> {:ok, metadata(issuer)} end)

    log =
      capture_debug_log(fn ->
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso", %{
          sso: %{
            issuer: "https://identity.example.com/oauth2/default",
            client_id: "router-log-client-id",
            client_secret: client_secret
          }
        })
        |> response(302)
      end)

    # Something has to have been logged, or the refute below is asserting about
    # an empty string.
    assert log =~ "organization_sso_connections"
    refute log =~ client_secret
  end

  test "the settings page allows the provider origin in form-action", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      configured_by_user_id: context.admin.id,
      tested_at: nil,
      enabled_at: nil
    )

    conn =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")

    assert html_response(conn, 200)

    [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "form-action 'self' https://identity.example.com"
  end

  test "the settings page keeps form-action closed without a connection", context do
    conn =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")

    assert html_response(conn, 200)

    [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "form-action 'self';"
  end

  test "tests, enables, and immediately disables a connection", context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        configured_by_user_id: context.admin.id,
        tested_at: nil,
        enabled_at: nil
      )

    expect(OIDC.Mock, :authorization_uri, fn received_connection,
                                             transaction,
                                             redirect_uri,
                                             client_secret ->
      assert received_connection.id == connection.id
      assert client_secret == connection.client_secret
      send(self(), {:test_state, transaction.raw_state, redirect_uri})
      {:ok, "https://identity.example.com/authorize"}
    end)

    conn =
      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/test", %{
        secret_slot: "active"
      })

    assert redirected_to(conn) == "https://identity.example.com/authorize"
    assert_receive {:test_state, state, redirect_uri}

    expect(OIDC.Mock, :exchange_code, fn _connection,
                                         transaction,
                                         "code",
                                         received_redirect_uri,
                                         _secret ->
      assert transaction.state_hash == :crypto.hash(:sha256, state)
      assert received_redirect_uri == redirect_uri

      {:ok,
       %{
         issuer: connection.issuer,
         subject: "00u-admin",
         email: List.first(context.admin.emails).email,
         jwks_document: nil
       }}
    end)

    conn =
      conn
      |> recycle()
      |> get("/sso/callback/#{context.organization.name}", %{state: state, code: "code"})

    assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"
    assert Repo.get!(Connection, connection.id).tested_at

    conn =
      conn
      |> recycle()
      |> post("/dashboard/orgs/#{context.organization.name}/sso/enable")

    assert Repo.get!(Connection, connection.id).enabled_at

    conn =
      conn
      |> recycle()
      |> post("/dashboard/orgs/#{context.organization.name}/sso/disable")

    refute Repo.get!(Connection, connection.id).enabled_at
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "disabled immediately"
  end

  test "only the configuring administrator can start the active connection test", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      configured_by_user_id: context.admin.id,
      tested_at: nil,
      enabled_at: nil
    )

    second_admin = insert(:user)

    insert(:organization_user,
      organization: context.organization,
      user: second_admin,
      role: "admin"
    )

    conn =
      build_conn()
      |> test_login(second_admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/test", %{
        secret_slot: "active"
      })

    assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"

    assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
             "#{context.admin.username} saved the configuration and must complete its connection test. If #{context.admin.username} is unavailable, disable SSO if needed and have a current administrator save the configuration again."

    refute Repo.one(SSO.Transaction)
  end

  test "the connection test refusal reads without the configuring administrator", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      configured_by_user_id: nil,
      tested_at: nil,
      enabled_at: nil
    )

    conn =
      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/test", %{
        secret_slot: "active"
      })

    assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
             "The administrator who saved the configuration must complete its connection test. If that administrator is unavailable, disable SSO if needed and have a current administrator save the configuration again."
  end

  test "an administrator can unlink an identity and notify the member", context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        enabled_at: DateTime.utc_now()
      )

    identity =
      insert(:organization_sso_identity,
        connection: connection,
        organization: context.organization,
        user: context.member
      )

    linked_notification =
      insert(:email_outbox_entry,
        group_key: sso_group_key(connection, context.member),
        category: "sso.identity_linked"
      )

    mismatch_notification =
      insert(:email_outbox_entry,
        group_key: sso_group_key(connection, context.member),
        category: "sso.email_mismatch"
      )

    conn =
      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/unlink", %{
        user_id: to_string(context.member.id)
      })

    refute Repo.get(Hexpm.Accounts.SSO.Identity, identity.id)
    refute Repo.get(OutboxEntry, linked_notification.id)
    refute Repo.get(OutboxEntry, mismatch_notification.id)
    assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"
    assert_enqueued(worker: OutboxWorker)

    assert %OutboxEntry{
             category: "sso.identity_unlinked",
             group_key: group_key
           } = Repo.one!(OutboxEntry)

    assert group_key == sso_group_key(connection, context.member)

    unlink_log =
      Enum.find(AuditLogs.all_by(context.organization), &(&1.action == "sso.identity.unlink"))

    assert unlink_log.user_id == context.admin.id
    assert unlink_log.params["user_id"] == context.member.id
  end

  test "an unlink request without an organization identity does not notify another user",
       context do
    insert(:organization_sso_connection,
      organization: context.organization,
      enabled_at: DateTime.utc_now()
    )

    conn =
      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/unlink", %{
        user_id: to_string(context.member.id)
      })

    assert response(conn, 404)
    refute_enqueued(worker: OutboxWorker)
  end

  defp sso_group_key(connection, user), do: "sso:#{connection.id}:#{user.id}"

  test "diagnostics are capped and stable", context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        enabled_at: DateTime.utc_now()
      )

    for _attempt <- 1..25 do
      assert {:ok, _failure} =
               SSO.record_failure(connection, %Error{stage: :claims, code: :issuer_mismatch})
    end

    assert length(SSO.failures(connection)) == 20

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    assert html =~ "claims"
    assert html =~ "issuer_mismatch"
  end

  test "lets the browser follow the form through to the authorization endpoint", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      issuer: "https://issuer.example",
      discovery_document: %{
        "issuer" => "https://issuer.example",
        "authorization_endpoint" => "https://login.example/oauth2/authorize"
      }
    )

    conn =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")

    assert html_response(conn, 200)

    [csp] = get_resp_header(conn, "content-security-policy")

    # The POST redirect goes to the authorization endpoint, which nothing
    # requires to share an origin with the issuer.
    assert csp =~ "form-action 'self' https://login.example"
    refute csp =~ "https://issuer.example"
  end

  test "lists the personal keys that reach the organization on the SSO tab", context do
    insert(:organization_sso_connection, organization: context.organization)

    insert(:key,
      user: context.member,
      name: "laptop",
      permissions: [
        build(:key_permission, domain: "repository", resource: context.organization.name)
      ]
    )

    insert(:key,
      user: context.member,
      name: "everything",
      permissions: [build(:key_permission, domain: "repositories")]
    )

    # `api:write` plus membership publishes and changes owners, so this key
    # reaches the organization without naming it anywhere.
    Hexpm.Accounts.Keys.create(
      context.member,
      %{name: "ci", permissions: [%{"domain" => "api", "resource" => "write"}]},
      audit: audit_data(context.member)
    )

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    assert html =~ "Personal keys that reach this organization"

    assert html =~
             "records when it was last used but not what it was used for"

    document = LazyHTML.from_document(html)

    rows =
      document
      |> LazyHTML.query("#sso-enforcement table tbody tr")
      |> Enum.map(fn row ->
        row |> LazyHTML.query("td") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
      end)

    assert rows == [
             [context.member.username, "ci", "Through the key's API access", "Never"],
             [context.member.username, "everything", "Through every repository", "Never"],
             [context.member.username, "laptop", "Named in the key", "Never"]
           ]
  end

  test "shows the exemption list and the residual bypasses during the grace period", context do
    required_at = DateTime.add(DateTime.utc_now(), 9 * 24 * 60 * 60, :second)

    insert(:organization_sso_connection,
      organization: context.organization,
      tested_at: DateTime.utc_now(),
      enabled_at: DateTime.utc_now(),
      enforcement_mode: "required",
      required_at: required_at
    )

    {:ok, _member} =
      SSO.set_member_enforcement(context.organization, context.member, "exempt",
        audit: audit_data(context.admin)
      )

    conn = build_conn() |> test_login(context.admin)

    # The activation checklist says review the exemptions and then set the date.
    # Doing it the other way round leaves the mode in force reading as pilot.
    members = conn |> get("/dashboard/orgs/#{context.organization.name}/members")
    members_html = html_response(members, 200)

    assert members_html =~ "1 member reaches this organization"
    assert members_html =~ context.member.username

    document = LazyHTML.from_document(members_html)

    # The toggles read the same as in a pilot, so the date is what says that
    # the members with it off need SSO too once it passes.
    assert [notice] = document |> LazyHTML.query("#sso-required-date") |> Enum.to_list()

    assert LazyHTML.text(notice) =~
             ~r/SSO becomes required on\s+#{HexpmWeb.ViewHelpers.pretty_date(required_at)}\s+for every member who isn't exempt/

    assert member_row(document, context.member) |> LazyHTML.text() =~ "SSO exempt"

    assert [_toggle] =
             document |> LazyHTML.query("#sso-enforcement-#{context.member.id}") |> Enum.to_list()

    sso_html =
      conn
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    assert sso_html =~ "Exempt members."
    refute sso_html =~ "Exempt members ("
    assert sso_html =~ "Billing and this page"
    assert sso_html =~ "Organization keys"
  end

  describe "per-member SSO controls on the members tab" do
    test "a required organization badges exemptions and has no per-member toggle", context do
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "required"
      )

      {:ok, _member} =
        SSO.set_member_enforcement(context.organization, context.admin, "exempt",
          audit: audit_data(context.admin)
        )

      document = members_document(context.admin, context)

      refute LazyHTML.text(document) =~ "Require SSO"
      assert LazyHTML.query(document, "#sso-required-date") |> Enum.to_list() == []
      assert member_row(document, context.admin) |> LazyHTML.text() =~ "SSO exempt"
      refute member_row(document, context.member) |> LazyHTML.text() =~ "SSO exempt"

      assert document
             |> LazyHTML.query("#sso-exempt-user option[value]:not([value=''])")
             |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim())) == [context.member.username]

      assert [_remove] =
               document
               |> LazyHTML.query("#sso-unexempt-form-#{context.admin.id}")
               |> Enum.to_list()
    end

    test "exempting and un-exempting a member lands back on the members tab", context do
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "required"
      )

      {:ok, _member} =
        SSO.set_member_enforcement(context.organization, context.admin, "exempt",
          audit: audit_data(context.admin)
        )

      conn = build_conn() |> test_login(context.admin)
      path = "/dashboard/orgs/#{context.organization.name}/sso/enforcement/member"

      exempted =
        post(conn, path, %{"user_id" => context.member.id, "sso_enforcement" => "exempt"})

      assert redirected_to(exempted) == "/dashboard/orgs/#{context.organization.name}/members"

      assert Phoenix.Flash.get(exempted.assigns.flash, :info) =~
               "#{context.member.username} is exempt from SSO"

      assert member_enforcement(context, context.member) == "exempt"

      removed = post(conn, path, %{"user_id" => context.member.id, "sso_enforcement" => ""})

      assert redirected_to(removed) == "/dashboard/orgs/#{context.organization.name}/members"

      assert Phoenix.Flash.get(removed.assigns.flash, :info) ==
               "#{context.member.username} now needs SSO."

      assert member_enforcement(context, context.member) == nil
    end

    test "a pilot has a Require SSO toggle on every row", context do
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "pilot"
      )

      {:ok, _member} =
        SSO.set_member_enforcement(context.organization, context.member, "enforced",
          audit: audit_data(context.admin)
        )

      {:ok, _member} =
        SSO.set_member_enforcement(context.organization, context.admin, "exempt",
          audit: audit_data(context.admin)
        )

      document = members_document(context.admin, context)

      assert [member_toggle] =
               document
               |> LazyHTML.query("#sso-enforcement-#{context.member.id}")
               |> Enum.to_list()

      assert LazyHTML.attribute(member_toggle, "checked") != []

      assert [admin_toggle] =
               document
               |> LazyHTML.query("#sso-enforcement-#{context.admin.id}")
               |> Enum.to_list()

      assert LazyHTML.attribute(admin_toggle, "checked") == []

      assert member_row(document, context.admin) |> LazyHTML.text() =~ "SSO exempt"
      refute member_row(document, context.member) |> LazyHTML.text() =~ "SSO exempt"

      assert LazyHTML.text(document) =~
               "1 member will keep reaching this organization's private packages on a Hexpm password alone once SSO is required."

      assert LazyHTML.query(document, "#sso-required-date") |> Enum.to_list() == []

      reader = insert(:user)
      insert(:organization_user, organization: context.organization, user: reader, role: "read")

      refute members_document(reader, context) |> LazyHTML.text() =~ "SSO exempt"
    end

    test "the toggle posts the value its checkbox carries", context do
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "pilot"
      )

      conn =
        build_conn()
        |> test_login(context.admin)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")

      path = "/dashboard/orgs/#{context.organization.name}/sso/enforcement/member"

      on =
        post(conn, path, "user_id=#{context.member.id}&sso_enforcement=&sso_enforcement=enforced")

      assert Phoenix.Flash.get(on.assigns.flash, :info) ==
               "#{context.member.username} now needs SSO."

      assert member_enforcement(context, context.member) == "enforced"

      off = post(conn, path, "user_id=#{context.member.id}&sso_enforcement=")

      assert Phoenix.Flash.get(off.assigns.flash, :info) ==
               "#{context.member.username} doesn't need SSO."

      assert member_enforcement(context, context.member) == nil
    end

    test "turning the toggle off during the grace period names the date", context do
      required_at = DateTime.add(DateTime.utc_now(), 9 * 24 * 60 * 60, :second)

      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "required",
        required_at: required_at
      )

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/enforcement/member", %{
          "user_id" => context.member.id,
          "sso_enforcement" => ""
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "#{context.member.username} needs SSO from #{HexpmWeb.ViewHelpers.pretty_date(required_at)}."
    end

    test "an optional organization shows no per-member SSO controls", context do
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "optional"
      )

      Repo.update_all(
        from(member in Hexpm.Accounts.OrganizationUser,
          where: member.organization_id == ^context.organization.id
        ),
        set: [sso_enforcement: "exempt"]
      )

      text = members_document(context.admin, context) |> LazyHTML.text()

      refute text =~ "Require SSO"
      refute text =~ "SSO exempt"
      refute text =~ "Exempt from SSO"
    end
  end

  test "does not claim every member goes through the provider when nobody is exempt", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      tested_at: DateTime.utc_now(),
      enabled_at: DateTime.utc_now(),
      enforcement_mode: "required",
      required_at: DateTime.add(DateTime.utc_now(), 9 * 24 * 60 * 60, :second)
    )

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/members")
      |> html_response(200)

    assert html =~ "Nobody is exempt."
    assert html =~ "Organization keys and, unless you block them, personal keys"
  end

  # A member who is not an administrator is told no. Someone outside the
  # organization is told nothing: 403 against 404 reports whether the
  # organization has SSO configured and whether it is paying.
  test "an outsider cannot tell an SSO organization from any other", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      tested_at: DateTime.utc_now(),
      enabled_at: DateTime.utc_now()
    )

    outsider = insert(:user)

    conn =
      build_conn()
      |> test_login(outsider)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/disable")

    assert response(conn, 404)

    assert build_conn()
           |> test_login(context.member)
           |> post("/dashboard/orgs/#{context.organization.name}/sso/disable")
           |> response(403)
  end

  test "takes a fresh password before enforcement is turned down", context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "required",
        required_at: DateTime.utc_now()
      )

    conn =
      build_conn()
      |> test_login(context.admin,
        sudo_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -5, :minute)
      )
      |> post("/dashboard/orgs/#{context.organization.name}/sso/enforcement", %{
        "enforcement" => %{"enforcement_mode" => "optional", "personal_keys" => "allow"}
      })

    assert redirected_to(conn) == "/sudo"
    assert Repo.get!(Connection, connection.id).enforcement_mode == "required"
  end

  test "turns enforcement down for an administrator who just authenticated", context do
    connection =
      insert(:organization_sso_connection,
        organization: context.organization,
        tested_at: DateTime.utc_now(),
        enabled_at: DateTime.utc_now(),
        enforcement_mode: "required",
        required_at: DateTime.utc_now()
      )

    conn =
      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/enforcement", %{
        "enforcement" => %{"enforcement_mode" => "optional", "personal_keys" => "allow"}
      })

    assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"
    assert Repo.get!(Connection, connection.id).enforcement_mode == "optional"
  end

  describe "SCIM provisioning" do
    setup context do
      connection = insert(:organization_sso_connection, organization: context.organization)
      Map.put(context, :connection, connection)
    end

    test "generating a token shows it exactly once", context do
      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/generate", %{
          "scim" => %{"scim_seat_policy" => "block", "scim_role" => "read"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"

      html =
        conn
        |> recycle()
        |> get("/dashboard/orgs/#{context.organization.name}/sso")
        |> html_response(200)

      assert html =~ "Copy the token now"
      assert [token] = Regex.run(~r/<code[^>]*>\s*([0-9a-f]{32})\s*<\/code>/, html) |> tl()
      assert {:ok, _connection} = SSO.scim_auth(token)

      html =
        build_conn()
        |> test_login(context.admin)
        |> get("/dashboard/orgs/#{context.organization.name}/sso")
        |> html_response(200)

      refute html =~ "Copy the token now"
      refute html =~ token
    end

    test "the one-time token never renders on another organization", context do
      other = insert(:organization)
      insert(:organization_user, organization: other, user: context.admin, role: "admin")
      insert(:organization_sso_connection, organization: other)

      put_feature_flag(:organization_sso,
        mode: :beta,
        beta_organizations: [context.organization.name, other.name]
      )

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/generate", %{
          "scim" => %{"scim_seat_policy" => "block", "scim_role" => "read"}
        })

      html =
        conn
        |> recycle()
        |> get("/dashboard/orgs/#{other.name}/sso")
        |> html_response(200)

      refute html =~ "Copy the token now"
    end

    test "generating without the seat policy is refused", context do
      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/generate", %{
          "scim" => %{"scim_role" => "read"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
               "Choose what happens when the seats run out"

      refute Connection.scim_enabled?(Repo.get!(Connection, context.connection.id))
    end

    test "settings save and token delete work while provisioning is on", context do
      {:ok, _connection} =
        SSO.generate_scim_token(
          context.organization,
          %{"scim_seat_policy" => "block", "scim_role" => "read"},
          audit: audit_data(context.admin)
        )

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim", %{
          "scim" => %{"scim_seat_policy" => "expand", "scim_role" => "write"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Provisioning settings saved"
      stored = Repo.get!(Connection, context.connection.id)
      assert stored.scim_seat_policy == "expand"
      assert stored.scim_role == "write"

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/delete")

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Provisioning is off"
      refute Connection.scim_enabled?(Repo.get!(Connection, context.connection.id))
    end

    test "members cannot touch provisioning", context do
      conn =
        build_conn()
        |> test_login(context.member)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/generate", %{
          "scim" => %{"scim_seat_policy" => "block", "scim_role" => "read"}
        })

      assert response(conn, 403)
    end

    test "the page carrying the token is not stored by anything in between", context do
      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/generate", %{
          "scim" => %{"scim_seat_policy" => "block", "scim_role" => "read"}
        })

      conn =
        conn
        |> recycle()
        |> get("/dashboard/orgs/#{context.organization.name}/sso")

      assert html_response(conn, 200) =~ "Copy the token now"
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "pragma") == ["no-cache"]

      conn =
        build_conn()
        |> test_login(context.admin)
        |> get("/dashboard/orgs/#{context.organization.name}/sso")

      refute html_response(conn, 200) =~ "Copy the token now"
      refute get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "the card names who generated the token and when it was last used", context do
      {:ok, connection} =
        SSO.generate_scim_token(
          context.organization,
          %{"scim_seat_policy" => "block", "scim_role" => "read"},
          audit: audit_data(context.admin)
        )

      {:ok, authenticated} = SSO.scim_auth(connection.scim_token)
      :ok = SSO.record_scim_token_use(authenticated, "198.51.100.7")

      html =
        build_conn()
        |> test_login(context.admin)
        |> get("/dashboard/orgs/#{context.organization.name}/sso")
        |> html_response(200)

      assert html =~ "Token generated"
      assert html =~ context.admin.username
      assert html =~ "Token last used"
      assert html =~ "198.51.100.7"
    end

    test "setting provisioning up needs an organization access session, revoking it does not",
         context do
      insert(:organization_sso_identity,
        connection: context.connection,
        organization: context.organization,
        user: context.admin
      )

      Repo.update!(
        Ecto.Changeset.change(context.connection,
          tested_at: DateTime.utc_now(),
          enabled_at: DateTime.utc_now()
        )
      )

      {:ok, _connection} =
        SSO.configure_enforcement(
          context.organization,
          %{"enforcement_mode" => "required", "personal_keys" => "block"},
          audit: audit_data(context.admin)
        )

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/generate", %{
          "scim" => %{"scim_seat_policy" => "block", "scim_role" => "read"}
        })

      assert redirected_to(conn) =~ "/organizations/#{context.organization.name}/authenticate"
      refute Connection.scim_enabled?(Repo.get!(Connection, context.connection.id))

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim", %{
          "scim" => %{"scim_seat_policy" => "expand", "scim_role" => "admin"}
        })

      assert redirected_to(conn) =~ "/organizations/#{context.organization.name}/authenticate"
      assert Repo.get!(Connection, context.connection.id).scim_role == "read"

      # Revoking the credential is the emergency direction, so it stays on the
      # break-glass path.
      {:ok, _connection} =
        SSO.generate_scim_token(
          context.organization,
          %{"scim_seat_policy" => "block", "scim_role" => "read"},
          audit: audit_data(context.admin)
        )

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/scim/delete")

      assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"
      refute Connection.scim_enabled?(Repo.get!(Connection, context.connection.id))
    end
  end

  defp members_document(user, context) do
    build_conn()
    |> test_login(user)
    |> get("/dashboard/orgs/#{context.organization.name}/members")
    |> html_response(200)
    |> LazyHTML.from_document()
  end

  # The member list row, which links to the profile. The exemption list names
  # members without a link, so this never matches a row there.
  defp member_row(document, user) do
    document
    |> LazyHTML.query("li")
    |> Enum.filter(&(LazyHTML.query(&1, ~s(a[href="/users/#{user.username}"])) |> Enum.any?()))
    |> then(fn [row] -> row end)
  end

  defp member_enforcement(context, user) do
    Repo.get_by!(Hexpm.Accounts.OrganizationUser,
      organization_id: context.organization.id,
      user_id: user.id
    ).sso_enforcement
  end

  defp enable_beta_for(organization) do
    put_feature_flag(:organization_sso, mode: :beta, beta_organizations: [organization.name])
  end

  defp connection_status(context) do
    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    document = LazyHTML.from_document(html)

    [status] =
      LazyHTML.query(document, "section > div:first-child > #sso-connection-status")
      |> Enum.to_list()

    status
  end

  describe "verified domains" do
    test "adds a domain and shows the record to publish", context do
      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/domains", %{
          "domain" => %{"domain" => "Example.com"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"

      assert [domain] = OrganizationDomains.all(context.organization)
      assert domain.domain == "example.com"

      html =
        build_conn()
        |> test_login(context.admin)
        |> get("/dashboard/orgs/#{context.organization.name}/sso")
        |> html_response(200)

      assert html =~ "example.com"
      assert html =~ OrganizationDomain.record_value(domain)
    end

    test "rejects a domain that is not one", context do
      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/domains", %{
          "domain" => %{"domain" => "not a domain"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "is not a valid domain name"
      assert OrganizationDomains.all(context.organization) == []
    end

    test "says what to do when the record is not published yet", context do
      # Stubbed rather than left to real DNS: another test file swaps this
      # resolver globally, and the answer has to be "the resolver said no",
      # not "the resolver did not answer".
      app_env(:hexpm, :domain_dns_resolver, EmptyResolver)
      {:ok, domain} = add_domain(context, "example.com")

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/domains/verify", %{
          "domain_id" => to_string(domain.id)
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "No matching TXT record"
      refute OrganizationDomain.verified?(Hexpm.Repo.get!(OrganizationDomain, domain.id))
    end

    test "removes a domain", context do
      {:ok, domain} = add_domain(context, "example.com")

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/domains/remove", %{
          "domain_id" => to_string(domain.id)
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/sso"
      assert OrganizationDomains.all(context.organization) == []
    end

    test "will not touch another organization's domain", context do
      other = insert(:organization)
      insert(:organization_user, organization: other, user: context.admin, role: "admin")

      {:ok, domain} =
        OrganizationDomains.add(other, %{"domain" => "example.com"}, context.admin,
          audit: audit_data(context.admin)
        )

      build_conn()
      |> test_login(context.admin)
      |> post("/dashboard/orgs/#{context.organization.name}/sso/domains/remove", %{
        "domain_id" => to_string(domain.id)
      })
      |> response(404)

      assert [_domain] = OrganizationDomains.all(other)
    end

    test "a read member cannot add a domain", context do
      conn =
        build_conn()
        |> test_login(context.member)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/domains", %{
          "domain" => %{"domain" => "example.com"}
        })

      assert response(conn, 403)
      assert OrganizationDomains.all(context.organization) == []
    end
  end

  test "names every way into a required organization that skips the provider", context do
    insert(:organization_sso_connection,
      organization: context.organization,
      enforcement_mode: "required",
      personal_keys: "block"
    )

    html =
      build_conn()
      |> test_login(context.admin)
      |> get("/dashboard/orgs/#{context.organization.name}/sso")
      |> html_response(200)

    assert html =~ "What enforcement does not cover"
    assert html =~ "Readme URLs"
    assert html =~ "That is permanent"
  end

  describe "settings posted in a shape the form never produces" do
    test "answers rather than raising", context do
      insert(:organization_sso_connection, organization: context.organization)
      base = "/dashboard/orgs/#{context.organization.name}/sso"

      for {path, params} <- [
            {"#{base}/jit", %{"jit" => "block"}},
            {"#{base}/scim", %{"scim" => ["expand"]}},
            {"#{base}/scim/generate", %{"scim" => "read"}},
            {"#{base}/enforcement", %{"enforcement" => "required"}},
            {"#{base}/test", %{"secret_slot" => %{"a" => "b"}}}
          ] do
        conn = build_conn() |> test_login(context.admin) |> post(path, params)

        assert conn.status == 302, "#{path} answered #{conn.status}"
      end
    end

    test "refuses a domain that is not a map", context do
      insert(:organization_sso_connection, organization: context.organization)

      assert_error_sent(400, fn ->
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/domains", %{
          "domain" => "example.com"
        })
      end)
    end

    test "refuses an enforcement setting that is not a string", context do
      insert(:organization_sso_connection, organization: context.organization)

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/enforcement/member", %{
          "user_id" => to_string(context.member.id),
          "sso_enforcement" => %{"x" => "y"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{context.organization.name}/members"

      assert Repo.get_by!(Hexpm.Accounts.OrganizationUser, user_id: context.member.id).sso_enforcement ==
               nil
    end
  end

  describe "just-in-time membership" do
    test "will not turn on without a verified domain", context do
      insert(:organization_sso_connection, organization: context.organization)

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/jit", %{
          "jit" => %{"jit_seat_policy" => "block", "jit_role" => "read"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Verify a domain"
      refute Connection.jit_enabled?(SSO.get_connection(context.organization))
    end

    test "turns on once a domain is verified and says what it will do", context do
      insert(:organization_sso_connection, organization: context.organization)
      verify_domain(context)

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/jit", %{
          "jit" => %{"jit_seat_policy" => "expand", "jit_role" => "write"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "grows by a seat"

      connection = SSO.get_connection(context.organization)
      assert connection.jit_seat_policy == "expand"
      assert connection.jit_role == "write"
    end

    # Admission and the domains it keys on decide who joins and at what role, so
    # a stolen cookie inside the rolling sudo window must not reach them.
    test "takes a fresh password", context do
      insert(:organization_sso_connection, organization: context.organization)
      verify_domain(context)

      stale = fn ->
        build_conn()
        |> test_login(context.admin,
          sudo_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -5, :minute)
        )
      end

      conn =
        stale.()
        |> post("/dashboard/orgs/#{context.organization.name}/sso/jit", %{
          "jit" => %{"jit_seat_policy" => "expand", "jit_role" => "write"}
        })

      assert redirected_to(conn) == "/sudo"
      refute Connection.jit_enabled?(SSO.get_connection(context.organization))

      for path <- ["domains", "domains/verify", "domains/remove"] do
        conn =
          stale.()
          |> post("/dashboard/orgs/#{context.organization.name}/sso/#{path}", %{
            "domain" => %{"domain" => "attacker.example"},
            "id" => "1"
          })

        assert redirected_to(conn) == "/sudo"
      end

      assert OrganizationDomains.all(context.organization) |> Enum.map(& &1.domain) ==
               ["example.com"]
    end

    # The provider decides who arrives. Who administers the organization is the
    # administrators' to decide, and they can elevate a member afterwards.
    test "will not admit people as administrators", context do
      insert(:organization_sso_connection, organization: context.organization)
      verify_domain(context)

      conn =
        build_conn()
        |> test_login(context.admin)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/jit", %{
          "jit" => %{"jit_seat_policy" => "block", "jit_role" => "admin"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error)
      connection = SSO.get_connection(context.organization)
      refute Connection.jit_enabled?(connection)
      assert connection.jit_role == "read"
    end

    test "a read member cannot change it", context do
      insert(:organization_sso_connection, organization: context.organization)
      verify_domain(context)

      conn =
        build_conn()
        |> test_login(context.member)
        |> post("/dashboard/orgs/#{context.organization.name}/sso/jit", %{
          "jit" => %{"jit_seat_policy" => "block", "jit_role" => "read"}
        })

      assert response(conn, 403)
      refute Connection.jit_enabled?(SSO.get_connection(context.organization))
    end
  end

  defp verify_domain(context) do
    {:ok, domain} =
      OrganizationDomains.add(context.organization, %{"domain" => "example.com"}, context.admin,
        audit: audit_data(context.admin)
      )

    domain
    |> Ecto.Changeset.change(verified_at: DateTime.utc_now())
    |> Hexpm.Repo.update!()
  end

  defp add_domain(context, domain) do
    OrganizationDomains.add(context.organization, %{"domain" => domain}, context.admin,
      audit: audit_data(context.admin)
    )
  end

  defp metadata(issuer) do
    %{
      discovery_document: %{
        "issuer" => issuer,
        "authorization_endpoint" => "https://identity.example.com/authorize",
        "token_endpoint" => "https://identity.example.com/token",
        "jwks_uri" => "https://identity.example.com/keys"
      },
      jwks_document: %{"keys" => [%{"kty" => "RSA", "kid" => "key-1"}]},
      discovery_expires_at: DateTime.add(DateTime.utc_now(), 3_600, :second),
      jwks_expires_at: DateTime.add(DateTime.utc_now(), 3_600, :second),
      metadata_expires_at: DateTime.add(DateTime.utc_now(), 3_600, :second)
    }
  end
end
