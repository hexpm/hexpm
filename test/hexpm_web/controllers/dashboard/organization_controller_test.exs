defmodule HexpmWeb.Dashboard.OrganizationControllerTest do
  use HexpmWeb.ConnCase, async: true
  import Swoosh.TestAssertions

  alias Hexpm.Accounts.{
    AuditLogs,
    Key,
    Organization,
    OrganizationInvitations,
    Organizations,
    Users
  }

  defp mock_customer(organization) do
    stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
      assert organization.name == token

      %{
        "checkout_html" => "",
        "invoices" => []
      }
    end)
  end

  defp active_org_tab(html) do
    document = LazyHTML.from_document(html)

    [active_tab] =
      LazyHTML.query(document, ~s(#org-nav [data-active="true"])) |> Enum.to_list()

    active_tab
    |> LazyHTML.text(separator: " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  setup do
    repository = insert(:repository)

    %{
      user: insert(:user_with_tfa),
      organization: repository.organization,
      repository: repository
    }
  end

  describe "GET /dashboard/orgs" do
    test "requires login" do
      conn = get(build_conn(), "/dashboard/orgs")
      assert redirected_to(conn) == "/login?return=%2Fdashboard%2Forgs"
    end

    test "show organization sign up page", %{user: user} do
      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs")

      assert response(conn, 200) =~ "Create new organization"
    end
  end

  describe "organization sidebar" do
    defp org_nav(html) do
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#org-nav a")
      |> Enum.map(fn link ->
        link |> LazyHTML.text(separator: " ") |> String.replace(~r/\s+/, " ") |> String.trim()
      end)
    end

    test "groups the sections an admin can reach", %{user: user, organization: organization} do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")
        |> html_response(200)

      assert org_nav(html) == [
               "Profile",
               "Members",
               "Billing",
               "Activity",
               "Keys",
               "Workload identities NEW",
               "Packages",
               "Policies NEW",
               "Staged publishing NEW",
               "Danger Zone"
             ]

      assert active_org_tab(html) == "Keys"
      assert html =~ "Back to settings"
      refute html =~ "Switch organization"
    end

    test "leaves out the admin sections for other members", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "write")

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")
        |> html_response(200)

      refute "Billing" in org_nav(html)
    end

    test "switches to the user's other organizations", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "write")
      other = insert(:repository).organization
      insert(:organization_user, organization: other, user: user, role: "read")

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")
        |> html_response(200)

      document = LazyHTML.from_document(html)

      assert [_link] =
               document
               |> LazyHTML.query(
                 ~s(#organization-switcher a[href="/dashboard/orgs/#{other.name}"])
               )
               |> Enum.to_list()
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org" do
    test "show organization", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user)

      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}")

      assert response(conn, 200) =~ "Members"
    end

    test "show organization without associated user", %{user: user} do
      repository = insert(:repository, organization: build(:organization, user: nil))
      insert(:organization_user, organization: repository.organization, user: user)

      mock_customer(repository.organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{repository.organization.name}")

      assert response(conn, 200) =~ "Members"
    end

    test "show organization authenticates", %{user: user, organization: organization} do
      build_conn()
      |> test_login(user)
      |> get("/dashboard/orgs/#{organization.name}")
      |> response(404)
    end

    test "show for admins", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}")

      assert response(conn, 200) =~ "Public profile"
      assert response(conn, 200) =~ "Billing"
    end

    test "show profile tab for non-admins", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "read")

      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}")

      assert response(conn, 200) =~ "Public profile"
      refute response(conn, 200) =~ "Billing"
    end

    test "profile form submits under profile key", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}")

      body = response(conn, 200)
      assert body =~ ~s(name="profile[full_name]")
      refute body =~ ~s(name="user[full_name]")
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/members" do
    test "shows members tab", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user)
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")

      assert response(conn, 200) =~ "Members"
    end

    test "uses selector-safe modal IDs for members with dots in their usernames", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      member = insert(:user, username: "member.with.dots")
      insert(:organization_user, organization: organization, user: member)
      mock_customer(organization)

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")
        |> html_response(200)

      document = LazyHTML.from_document(html)
      modal_id = "remove-member-#{member.id}"

      assert [_role_form] =
               LazyHTML.query(document, "#change-role-form-#{member.id}") |> Enum.to_list()

      assert [_role_select] = LazyHTML.query(document, "#role-#{member.id}") |> Enum.to_list()
      assert [_modal] = LazyHTML.query(document, "##{modal_id}") |> Enum.to_list()

      assert [remove_button] =
               LazyHTML.query(document, ~s(button[aria-label="Remove member"])) |> Enum.to_list()

      assert LazyHTML.attribute(remove_button, "phx-click")
             |> List.first()
             |> String.contains?("##{modal_id}")

      assert ["member.with.dots"] =
               document
               |> LazyHTML.query(~s(##{modal_id} input[name="organization_user[username]"]))
               |> LazyHTML.attribute("value")
    end

    test "returns 404 for non-members", %{user: user, organization: organization} do
      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")

      assert response(conn, 404)
    end

    test "sorts members by username", %{organization: organization} do
      zulu = insert(:user, username: "zulu_member")
      alpha = insert(:user, username: "alpha_member")
      insert(:organization_user, organization: organization, user: zulu, role: "admin")
      insert(:organization_user, organization: organization, user: alpha)
      mock_customer(organization)

      document =
        build_conn()
        |> test_login(zulu)
        |> get("/dashboard/orgs/#{organization.name}/members")
        |> html_response(200)
        |> LazyHTML.from_document()

      usernames =
        document
        |> LazyHTML.query(
          ~s(form[id^="change-role-form-"] input[name="organization_user[username]"])
        )
        |> Enum.map(&(LazyHTML.attribute(&1, "value") |> List.first()))

      assert usernames == ["alpha_member", "zulu_member"]
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/keys" do
    test "shows keys tab for write members", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "write")
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")

      assert response(conn, 200) =~ "Keys"
    end

    test "shows read-only members the keys without revoking", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "read")
      insert(:key, organization: organization, name: "ci")
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")

      body = response(conn, 200)
      assert body =~ "ci"
      refute body =~ "Revoke key"
      assert body =~ "Requires admin"
    end

    test "shows generated key name after key creation", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "write")
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/keys", %{
          key: %{name: "mykey", expires_in: "30"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/keys"

      conn =
        conn
        |> recycle()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")

      assert response(conn, 200) =~ "mykey"
    end

    test "shows keys with docs permissions", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "write")
      mock_customer(organization)

      insert(:key,
        organization: organization,
        name: "hexdocs",
        permissions: [
          build(:key_permission, domain: "repository", resource: organization.name),
          build(:key_permission, domain: "docs", resource: organization.name)
        ]
      )

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/keys")
        |> html_response(200)

      assert html =~ "REPO:#{organization.name}"
      assert html =~ "DOCS:#{organization.name}"
    end

    test "sorts package permissions by package name", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "write")
      insert(:package, name: "zulu_package", repository_id: c.repository.id)
      insert(:package, name: "alpha_package", repository_id: c.repository.id)
      mock_customer(c.organization)

      package_inputs =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/orgs/#{c.organization.name}/keys")
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query(~s(#generate-key-modal input[name^="key[permissions][package]"]))
        |> Enum.map(&(LazyHTML.attribute(&1, "name") |> List.first()))

      assert package_inputs == [
               "key[permissions][package][#{c.organization.name}/alpha_package]",
               "key[permissions][package][#{c.organization.name}/zulu_package]"
             ]
    end

    test "shows incomplete subscription status", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token

        %{
          "checkout_html" => "",
          "invoices" => [],
          "subscription" => %{
            "status" => "incomplete",
            "current_period_end" => "2017-12-12T00:00:00Z",
            "cancel_at_period_end" => false
          },
          "plan_id" => "organization-monthly",
          "amount_with_tax" => 700,
          "quantity" => 1,
          "proration_amount" => 0
        }
      end)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")

      assert response(conn, 200) =~ "Incomplete"
    end

    test "shows incomplete_expired subscription status", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token

        %{
          "checkout_html" => "",
          "invoices" => [],
          "subscription" => %{
            "status" => "incomplete_expired",
            "current_period_end" => "2017-12-12T00:00:00Z",
            "cancel_at_period_end" => false
          },
          "plan_id" => "organization-monthly",
          "amount_with_tax" => 700,
          "quantity" => 1,
          "proration_amount" => 0
        }
      end)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")

      assert response(conn, 200) =~ "Expired"
    end

    test "offers to enable private packages before billing is set up", %{user: user} do
      for trial_end <- [nil, ~U[2020-01-01 00:00:00Z]] do
        organization = insert(:organization, billing_active: false, trial_end: trial_end)
        insert(:organization_user, organization: organization, user: user, role: "admin")
        stub(Hexpm.Billing.Mock, :get, fn _token, _opts -> nil end)

        conn =
          build_conn()
          |> test_login(user)
          |> get("/dashboard/orgs/#{organization.name}/billing")

        html = response(conn, 200)
        assert html =~ "Saving your billing information below enables private packages"
        assert html =~ ~r/<button[^>]*type="submit"[^>]*>\s*Enable private packages\s*</
        refute html =~ "current trial ends on"
      end
    end

    test "shows the end of a running trial before billing is set up", %{user: user} do
      trial_end = DateTime.add(DateTime.utc_now(), 5, :day)
      organization = insert(:organization, billing_active: false, trial_end: trial_end)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      stub(Hexpm.Billing.Mock, :get, fn _token, _opts -> nil end)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")

      assert response(conn, 200) =~
               "current trial ends on #{HexpmWeb.ViewHelpers.pretty_date(trial_end)}"
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/audit-logs" do
    test "show audit log", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user)

      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/audit-logs")

      assert response(conn, 200) =~ "Recent Activities"
    end

    test "shows the deletion of the organization's data", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user)
      mock_customer(organization)
      stub(Hexpm.Billing.Mock, :get, fn _name, _opts -> nil end)

      assert :ok = Hexpm.AdminTasks.delete_organization_data(organization.name)

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/audit-logs")

      assert response(conn, 200) =~
               "Deleted the packages and policies of organization #{organization.name}"
    end

    test "queries audit_logs only on the audit logs tab", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user)
      mock_customer(organization)

      audit_logs_tab =
        capture_queries(fn ->
          build_conn()
          |> test_login(user)
          |> get("/dashboard/orgs/#{organization.name}/audit-logs")
        end)

      profile_tab =
        capture_queries(fn ->
          build_conn()
          |> test_login(user)
          |> get("/dashboard/orgs/#{organization.name}")
        end)

      assert Enum.any?(audit_logs_tab, &(&1 =~ ~s(FROM "audit_logs")))
      refute Enum.any?(profile_tab, &(&1 =~ ~s(FROM "audit_logs")))
    end

    test "queries keys only on the keys tab", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      mock_customer(organization)

      keys_tab =
        capture_queries(fn ->
          build_conn() |> test_login(user) |> get("/dashboard/orgs/#{organization.name}/keys")
        end)

      profile_tab =
        capture_queries(fn ->
          build_conn() |> test_login(user) |> get("/dashboard/orgs/#{organization.name}")
        end)

      assert Enum.any?(keys_tab, &(&1 =~ ~s(FROM "keys")))
      refute Enum.any?(profile_tab, &(&1 =~ ~s(FROM "keys")))
    end

    test "calls the billing service only on tabs that show billing data", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      # No stub: Mox raises if the profile tab reaches the billing service.
      conn = build_conn() |> test_login(user) |> get("/dashboard/orgs/#{organization.name}")
      assert response(conn, 200)

      mock_customer(organization)

      conn =
        build_conn() |> test_login(user) |> get("/dashboard/orgs/#{organization.name}/billing")

      assert response(conn, 200)
    end
  end

  describe "members tab visibility" do
    test "marks listed members and has no switch for anyone's listing", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      shown = insert(:user)
      insert(:organization_user, organization: organization, user: shown, public: true)

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")
        |> html_response(200)

      document = LazyHTML.from_document(html)

      assert document
             |> LazyHTML.query(~s(input[name="organization_user[public]"]))
             |> Enum.to_list() ==
               []

      assert html =~ ~s(href="/dashboard/profile")
      assert html =~ ~r{>\s*Public\s*<}
    end

    test "doesn't mark a deactivated member the profile leaves out", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      deactivated = insert(:user, deactivated_at: DateTime.utc_now())
      insert(:organization_user, organization: organization, user: deactivated, public: true)

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")
        |> html_response(200)

      assert html =~ deactivated.username
      refute html =~ ~r{>\s*Public\s*<}
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org" do
    test "inviting a user by username sends an invitation instead of adding them", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => %{"username" => new_user.username, "role" => "write"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "#{new_user.username} has been invited. They join the organization once they accept."

      refute Repo.get_by(assoc(organization, :organization_users), user_id: new_user.id)

      assert [invitation] = OrganizationInvitations.all_pending(organization)
      assert invitation.user_id == new_user.id
      assert invitation.role == "write"
      assert invitation.email == nil

      primary_email = Repo.preload(new_user, :emails).emails |> hd() |> Map.fetch!(:email)

      assert %Hexpm.Emails.OutboxEntry{category: "organization.invitation", email: email} =
               Repo.get_by!(Hexpm.Emails.OutboxEntry,
                 group_key: "organization-invitation:#{invitation.id}"
               )

      assert email["to"] == [%{"name" => new_user.username, "address" => primary_email}]

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")

      assert html_response(conn, 200) =~ new_user.username
      refute html_response(conn, 200) =~ primary_email
    end

    test "inviting a user whose primary email is unverified is refused", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      unverified = insert(:user, emails: [build(:email, verified_at: nil)])

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => %{"username" => unverified.username, "role" => "write"}
        })

      html = html_response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "#{unverified.username} has not verified their primary email."

      assert active_org_tab(html) == "Members"
      assert OrganizationInvitations.all_pending(organization) == []
    end

    test "inviting a user who opted out of invitation mail invites without mailing", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)

      {:ok, new_user} =
        Users.update_optional_emails(
          new_user,
          %{
            "organization_invite" => "false",
            "owner_added_to_package" => "true",
            "owner_removed_from_package" => "true",
            "package_published" => "true"
          },
          audit: audit_data(new_user)
        )

      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => %{"username" => new_user.username, "role" => "write"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"
      assert [invitation] = OrganizationInvitations.all_pending_for_user(new_user)
      assert invitation.organization_id == organization.id
      assert Repo.all(Hexpm.Emails.OutboxEntry) == []
    end

    test "inviting a user who is already invited shows the error on the form", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)
      params = %{"username" => new_user.username, "role" => "read"}

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => params
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => params
        })

      assert html_response(conn, 429) =~ "once every 24 hours"
      assert [_invitation] = OrganizationInvitations.all_pending(organization)
    end

    test "inviting a user who blocked the organization is refused", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)

      {:ok, invitation} =
        OrganizationInvitations.invite_user(organization, new_user, %{"role" => "read"}, user,
          audit: audit_data(user)
        )

      {:ok, _blocked} =
        OrganizationInvitations.block(
          Repo.preload(invitation, :organization),
          new_user,
          audit: audit_data(new_user)
        )

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => %{"username" => new_user.username, "role" => "read"}
        })

      assert html_response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "#{new_user.username} has blocked invitations from this organization."

      assert [%{declined_at: %DateTime{}}] = OrganizationInvitations.all_pending(organization)
    end

    test "inviting a blocked account's address answers like any address", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      invitee = insert(:user)

      {:ok, invitation} =
        OrganizationInvitations.invite_user(organization, invitee, %{"role" => "read"}, user,
          audit: audit_data(user)
        )

      {:ok, _blocked} =
        OrganizationInvitations.block(invitation, invitee, audit: audit_data(invitee))

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_member",
          "organization_invitation" => %{"email" => hd(invitee.emails).email, "role" => "read"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "An invitation has been sent to #{hd(invitee.emails).email}."

      assert [emailed] =
               Enum.filter(OrganizationInvitations.all_pending(organization), & &1.email)

      refute Repo.get_by(Hexpm.Emails.OutboxEntry,
               group_key: "organization-invitation:#{emailed.id}"
             )
    end

    test "inviting an organization is refused", %{user: user, organization: organization} do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      other = insert(:organization)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_user",
          "organization_user" => %{"username" => other.user.username, "role" => "read"}
        })

      assert html_response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "An organization can't be a member of an organization."
    end

    test "invite by email", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_member",
          "organization_invitation" => %{"email" => "newcomer@example.com", "role" => "write"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"

      assert [invitation] = OrganizationInvitations.all_pending(organization)
      assert invitation.email == "newcomer@example.com"
      assert invitation.role == "write"

      assert %{email: %{"to" => [%{"address" => "newcomer@example.com"}]}} =
               Repo.get_by!(Hexpm.Emails.OutboxEntry,
                 group_key: "organization-invitation:#{invitation.id}"
               )
    end

    test "inviting an address that already belongs to a member is refused", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      email = Repo.preload(user, :emails).emails |> hd() |> Map.fetch!(:email)
      mock_customer(organization)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_member",
          "organization_invitation" => %{"email" => email, "role" => "read"}
        })

      assert html_response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "That address already belongs to a member of this organization."

      assert OrganizationInvitations.all_pending(organization) == []
    end

    test "inviting an address invited too often recently is refused", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      mock_customer(organization)

      for _ <- 1..5 do
        {:ok, _invitation} =
          OrganizationInvitations.invite(
            insert(:organization),
            %{"email" => "newcomer@example.com", "role" => "read"},
            user,
            audit: audit_data(user)
          )
      end

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "invite_member",
          "organization_invitation" => %{"email" => "newcomer@example.com", "role" => "read"}
        })

      assert html_response(conn, 429)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
               "Too many invitations have been sent"

      assert OrganizationInvitations.all_pending(organization) == []
    end

    test "revoke a pending invitation", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      mock_customer(organization)

      {:ok, invitation} =
        OrganizationInvitations.invite(
          organization,
          %{"email" => "newcomer@example.com", "role" => "read"},
          user,
          audit: audit_data(user)
        )

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "revoke_invitation",
          "organization_invitation" => %{"id" => to_string(invitation.id)}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"
      assert OrganizationInvitations.all_pending(organization) == []
      refute OrganizationInvitations.get_pending_by_token(invitation.raw_token)
    end

    test "revoking an invitation by username names the account", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      mock_customer(organization)
      invitee = insert(:user)

      {:ok, invitation} =
        OrganizationInvitations.invite_user(organization, invitee, %{"role" => "read"}, user,
          audit: audit_data(user)
        )

      {:ok, _declined} =
        OrganizationInvitations.decline(
          Repo.preload(invitation, :organization),
          invitee,
          audit: audit_data(invitee)
        )

      html =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/members")
        |> html_response(200)

      assert html =~ "Declined"

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "revoke_invitation",
          "organization_invitation" => %{"id" => to_string(invitation.id)}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "The invitation for #{invitee.username} has been revoked."

      assert OrganizationInvitations.all_pending(organization) == []
    end

    test "cannot touch an invitation belonging to another organization", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      other = insert(:organization)
      insert(:organization_user, organization: other, user: user, role: "admin")
      mock_customer(organization)

      {:ok, invitation} =
        OrganizationInvitations.invite(
          other,
          %{"email" => "newcomer@example.com", "role" => "read"},
          user,
          audit: audit_data(user)
        )

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "revoke_invitation",
          "organization_invitation" => %{"id" => to_string(invitation.id)}
        })

      assert html_response(conn, 400)
      assert [_invitation] = OrganizationInvitations.all_pending(other)
    end

    test "remove member from organization", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)
      insert(:organization_user, organization: organization, user: new_user)
      params = %{"username" => new_user.username}

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "remove_member",
          "organization_user" => params
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"
      refute Repo.get_by(assoc(organization, :organization_users), user_id: new_user.id)
    end

    test "change role of member in organization", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)
      insert(:organization_user, organization: organization, user: new_user, role: "write")
      params = %{"username" => new_user.username, "role" => "read"}

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}", %{
          "action" => "change_role",
          "organization_user" => params
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/members"

      assert repo_user =
               Repo.get_by(assoc(organization, :organization_users), user_id: new_user.id)

      assert repo_user.role == "read"
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/danger-zone" do
    test "shows danger zone for member", %{user: user, organization: organization} do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "read")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/danger-zone")

      assert response(conn, 200) =~ "Danger Zone"
      assert response(conn, 200) =~ "Leave organization"
    end

    test "returns 404 for users not in the organization", %{
      user: user,
      organization: organization
    } do
      build_conn()
      |> test_login(user)
      |> get("/dashboard/orgs/#{organization.name}/danger-zone")
      |> response(404)
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/leave" do
    test "leave organization", %{user: user, organization: organization} do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      new_user = insert(:user)
      insert(:organization_user, organization: organization, user: new_user, role: "admin")
      params = %{"organization_name" => organization.name}

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/leave", params)

      assert redirected_to(conn) == "/dashboard/profile"
      refute Repo.get_by(assoc(organization, :organization_users), user_id: user.id)
    end

    test "rejects wrong organization name and stays on danger zone", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/leave", %{
          "organization_name" => "wrong-name"
        })

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid organization name."
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/billing" do
    test "shows billing tab for admin", %{user: user, organization: organization} do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")

      assert response(conn, 200) =~ "Billing"
    end

    test "shows the effective legacy price and upcoming price change", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token

        %{
          "checkout_html" => "",
          "invoices" => [],
          "subscription" => %{
            "status" => "active",
            "current_period_end" => "2026-09-30T00:00:00Z",
            "cancel_at_period_end" => false
          },
          "plan_id" => "organization-monthly",
          "plan_unit_amount" => 700,
          "pending_plan_unit_amount" => 900,
          "plan_price_change_at" => "2026-09-30T00:00:00Z",
          "amount_with_tax" => 1_400,
          "quantity" => 2,
          "max_period_quantity" => 2,
          "proration_amount" => 0,
          "proration_days" => 0,
          "tax_rate" => 0
        }
      end)

      body =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")
        |> response(200)

      text =
        body
        |> LazyHTML.from_document()
        |> LazyHTML.text(separator: " ")
        |> String.replace(~r/\s+/, " ")

      assert text =~ "Organization, monthly billed ($7.00 per user / month)"
      assert text =~ "$7.00 x 2 user(s)"
      assert text =~ "Your price will change to $9.00 per user / month on September 30, 2026."
      assert text =~ "Switch to the annual plan and save with $90.00 per user / year"
    end

    test "uses the legacy rate when an older billing instance omits the additive amount field", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      stub(Hexpm.Billing.Mock, :get, fn _token, _opts ->
        %{
          "checkout_html" => "",
          "invoices" => [],
          "subscription" => %{
            "status" => "active",
            "current_period_end" => "2026-09-30T00:00:00Z",
            "cancel_at_period_end" => false
          },
          "plan_id" => "organization-monthly",
          "amount_with_tax" => 1_400,
          "quantity" => 2,
          "max_period_quantity" => 2,
          "proration_amount" => 0,
          "proration_days" => 0,
          "tax_rate" => 0
        }
      end)

      text =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")
        |> response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.text(separator: " ")
        |> String.replace(~r/\s+/, " ")

      assert text =~ "Organization, monthly billed ($7.00 per user / month)"
      assert text =~ "$7.00 x 2 user(s)"
    end

    test "shows an annual effective rate and annual upcoming-price notice", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      stub(Hexpm.Billing.Mock, :get, fn _token, _opts ->
        %{
          "checkout_html" => "",
          "invoices" => [],
          "subscription" => %{
            "status" => "active",
            "current_period_end" => "2027-01-15T00:00:00Z",
            "cancel_at_period_end" => false
          },
          "plan_id" => "organization-annually",
          "plan_unit_amount" => 7_000,
          "pending_plan_unit_amount" => 9_000,
          "plan_price_change_at" => "2027-01-15T00:00:00Z",
          "amount_with_tax" => 14_000,
          "quantity" => 2,
          "max_period_quantity" => 2,
          "proration_amount" => 0,
          "proration_days" => 0,
          "tax_rate" => 0
        }
      end)

      text =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")
        |> response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.text(separator: " ")
        |> String.replace(~r/\s+/, " ")

      assert text =~ "Organization, annually billed ($70.00 per user / year)"
      assert text =~ "$70.00 x 2 user(s)"
      assert text =~ "Your price will change to $90.00 per user / year on January 15, 2027."
    end

    test "shows bank details and due dates for bank transfer customers", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")
      due_date = DateTime.utc_now() |> DateTime.add(10, :day)
      no_card = %{"brand" => nil, "last4" => nil, "exp_month" => nil, "exp_year" => nil}

      stub(Hexpm.Billing.Mock, :get, fn _token, _opts ->
        %{
          "checkout_html" => "",
          "bank_transfer" => true,
          "funding_instructions" => %{
            "bank_transfer" => %{
              "financial_addresses" => [
                %{
                  "type" => "aba",
                  "aba" => %{
                    "account_holder_name" => "Hex",
                    "account_number" => "11119934683455685",
                    "bank_name" => "US Test Bank",
                    "routing_number" => "999999999"
                  }
                }
              ]
            }
          },
          "subscription" => %{
            "status" => "active",
            "current_period_end" => "2027-01-15T00:00:00Z",
            "cancel_at_period_end" => true
          },
          "plan_id" => "organization-monthly",
          "plan_unit_amount" => 900,
          "amount_with_tax" => 1_800,
          "quantity" => 2,
          "max_period_quantity" => 2,
          "proration_amount" => 0,
          "proration_days" => 0,
          "tax_rate" => 0,
          "invoices" => [
            %{
              "id" => 1,
              "created" => "2026-08-01T00:00:00Z",
              "amount_due" => 1_800,
              "status" => "open",
              "paid" => false,
              "attempted" => false,
              "refund" => false,
              "bank_transfer" => true,
              "due_date" => "2026-08-31T00:00:00.000000Z",
              "payment_reference" => "92VS4TU9-0001",
              "card" => no_card
            },
            %{
              "id" => 2,
              "created" => "2026-09-01T00:00:00Z",
              "amount_due" => 1_800,
              "status" => "open",
              "paid" => false,
              "attempted" => false,
              "refund" => false,
              "bank_transfer" => true,
              "due_date" => DateTime.to_iso8601(due_date),
              "payment_reference" => "92VS4TU9-0002",
              "card" => no_card
            }
          ]
        }
      end)

      body =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")
        |> response(200)

      text =
        body
        |> LazyHTML.from_document()
        |> LazyHTML.text(separator: " ")
        |> String.replace(~r/\s+/, " ")

      assert text =~ "Bank transfer, invoices are due in 30 days"
      assert text =~ "US domestic transfer (ACH or wire)"
      assert text =~ "Routing number 999999999"
      assert text =~ "Account number 11119934683455685"
      assert text =~ "Contact support@hex.pm to change payment method."
      assert text =~ "Resume subscription"
      refute text =~ "Update payment method"
      refute body =~ "payment-method-modal"

      assert text =~ "Overdue"

      assert text =~
               "Due #{due_date |> DateTime.to_naive() |> HexpmWeb.ViewHelpers.pretty_date()}"

      refute text =~ "Pay now"
    end

    test "returns 400 for non-admin member", %{user: user, organization: organization} do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "read")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/billing")

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "permission"
    end

    test "returns 404 for users not in the organization", %{
      user: user,
      organization: organization
    } do
      build_conn()
      |> test_login(user)
      |> get("/dashboard/orgs/#{organization.name}/billing")
      |> response(404)
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/billing-token" do
    test "calls Hexpm.Billing.checkout/2 when user is admin", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      expect(Hexpm.Billing.Mock, :checkout, fn organization_name, params ->
        assert organization_name == organization.name
        assert params == %{payment_source: "Test Token"}
        {:ok, :whatever}
      end)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/billing-token", %{"token" => "Test Token"})

      assert json_response(conn, :ok) == %{}
    end

    test "create audit_log with action billing.checkout", %{
      user: user,
      organization: organization
    } do
      insert(:organization_user, organization: organization, user: user, role: "admin")

      expect(Hexpm.Billing.Mock, :checkout, fn _, _ -> {:ok, :whatever} end)

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/billing-token", %{"token" => "Test Token"})

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.checkout"))
      assert audit_log.action == "billing.checkout"
      assert audit_log.params["organization"]["name"] == organization.name
      assert audit_log.params["payment_source"] == "Test Token"
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/cancel-billing" do
    test "with subscription", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :cancel, fn token ->
        assert organization.name == token

        %{
          "subscription" => %{
            "cancel_at_period_end" => true,
            "current_period_end" => "2017-12-12T00:00:00Z"
          }
        }
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/cancel-billing")

      message =
        "Your subscription is cancelled, you will have access to the organization until " <>
          "the end of your billing period at December 12, 2017"

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == message
    end

    # This can happen when the subscription is cancelled before the trial is over
    test "without subscription", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :cancel, fn token ->
        assert organization.name == token
        %{}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/cancel-billing")

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Your subscription is cancelled"
    end

    test "create audit_log with action billing.cancel", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :cancel, fn token ->
        assert organization.name == token

        %{
          "subscription" => %{
            "cancel_at_period_end" => true,
            "current_period_end" => "2017-12-12T00:00:00Z"
          }
        }
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/cancel-billing")

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.cancel"))
      assert audit_log.action == "billing.cancel"
      assert audit_log.params["organization"]["name"] == organization.name
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/resume-billing" do
    test "resumes cancelled subscription", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :resume, fn token ->
        assert organization.name == token

        {:ok,
         %{
           "subscription" => %{
             "cancel_at_period_end" => false,
             "current_period_end" => "2017-12-12T00:00:00Z"
           }
         }}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/resume-billing")

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Your subscription has been resumed."
    end

    test "fails when resume returns error", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :resume, fn token ->
        assert organization.name == token
        {:error, %{"errors" => "No active subscription to resume"}}
      end)

      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token
        %{"checkout_html" => "", "invoices" => []}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/resume-billing")

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "No active subscription to resume"
    end

    test "create audit_log with action billing.resume", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :resume, fn token ->
        assert organization.name == token

        {:ok,
         %{
           "subscription" => %{
             "cancel_at_period_end" => false,
             "current_period_end" => "2017-12-12T00:00:00Z"
           }
         }}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/resume-billing")

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.resume"))
      assert audit_log.action == "billing.resume"
      assert audit_log.params["organization"]["name"] == organization.name
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/invoices/:id" do
    test "show invoice", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token
        %{"invoices" => [%{"id" => 123}]}
      end)

      stub(Hexpm.Billing.Mock, :invoice, fn id, _opts ->
        assert id == 123
        {:ok, "Invoice"}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/invoices/123")

      assert response(conn, 200) == "Invoice"
    end

    test "renders an error when the billing service fails", %{
      user: user,
      organization: organization
    } do
      stub(Hexpm.Billing.Mock, :get, fn _token, _opts ->
        %{"invoices" => [%{"id" => 123}]}
      end)

      stub(Hexpm.Billing.Mock, :invoice, fn _id, _opts -> {:error, %{}} end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/invoices/123")

      assert response(conn, 500)
    end

    test "returns 404 for non-integer invoice ID", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :get, fn _token, _opts ->
        %{"invoices" => [%{"id" => 123}]}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> get("/dashboard/orgs/#{organization.name}/invoices/invalid")

      assert response(conn, 404)
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/invoices/:id/pay" do
    test "pay invoice succeed", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token

        invoice = %{
          "id" => 123,
          "date" => "2020-01-01T00:00:00Z",
          "amount_due" => 700,
          "paid" => true
        }

        %{"invoices" => [invoice]}
      end)

      stub(Hexpm.Billing.Mock, :pay_invoice, fn id ->
        assert id == 123
        :ok
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/invoices/123/pay")

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Invoice paid."
    end

    test "pay invoice failed", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :get, fn token, _opts ->
        assert organization.name == token

        invoice = %{
          "id" => 123,
          "date" => "2020-01-01T00:00:00Z",
          "amount_due" => 700,
          "paid" => true
        }

        %{"invoices" => [invoice], "checkout_html" => ""}
      end)

      stub(Hexpm.Billing.Mock, :pay_invoice, fn id ->
        assert id == 123
        {:error, %{"errors" => "Card failure"}}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/invoices/123/pay")

      assert response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Failed to pay invoice: Card failure."
    end

    test "create audit_log with action billing.pay_invoice", %{
      user: user,
      organization: organization
    } do
      stub(Hexpm.Billing.Mock, :get, fn _token, _opts -> %{"invoices" => [%{"id" => 123}]} end)
      stub(Hexpm.Billing.Mock, :pay_invoice, fn _id -> :ok end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/invoices/123/pay")

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.pay_invoice"))
      assert audit_log.action == "billing.pay_invoice"
      assert audit_log.params["invoice_id"] == 123
      assert audit_log.params["organization"]["name"] == organization.name
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/update-billing" do
    test "update billing email", %{user: user, organization: organization} do
      mock_customer(organization)

      stub(Hexpm.Billing.Mock, :update, fn token, params ->
        assert organization.name == token
        assert %{"email" => "billing@example.com", "person" => %{"country" => "SE"}} = params
        {:ok, %{}}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
          "email" => "billing@example.com",
          "person" => %{"country" => "SE"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Updated your billing information."
    end

    test "rejects billing without person or company", %{user: user, organization: organization} do
      mock_customer(organization)

      stub(Hexpm.Billing.Mock, :update, fn _, _ ->
        {:error,
         %{"errors" => %{"person" => ["can't be blank"], "company" => ["can't be blank"]}}}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      for person <- [nil, "SE", ["SE"]] do
        params = %{"email" => "billing@example.com"}
        params = if person, do: Map.put(params, "person", person), else: params

        conn =
          build_conn()
          |> test_login(user)
          |> post("/dashboard/orgs/#{organization.name}/update-billing", params)

        assert html_response(conn, 400) =~ "can&#39;t be blank"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "required fields"
      end
    end

    test "create audit_log with action billing.update", %{user: user, organization: organization} do
      mock_customer(organization)
      stub(Hexpm.Billing.Mock, :update, fn _, _ -> {:ok, %{}} end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
        "email" => "billing@example.com",
        "person" => %{"country" => "SE"}
      })

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.update"))
      assert audit_log.action == "billing.update"
      assert audit_log.params["organization"]["name"] == organization.name
      refute Map.has_key?(audit_log.params, "email")
    end
  end

  describe "POST billing validation (update-billing)" do
    test "rejects missing email with 400 and inline error", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
          "person" => %{"country" => "US"}
        })

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "required fields"
    end

    test "rejects person billing with missing country", %{user: user, organization: organization} do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
          "email" => "billing@example.com",
          "person" => %{"country" => ""}
        })

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "required fields"
    end

    test "rejects company billing with missing required fields", %{
      user: user,
      organization: organization
    } do
      mock_customer(organization)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
          "email" => "billing@example.com",
          "company" => %{"name" => "", "address_country" => "US"}
        })

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "required fields"
    end

    test "accepts valid person billing", %{user: user, organization: organization} do
      mock_customer(organization)
      stub(Hexpm.Billing.Mock, :update, fn _, _ -> {:ok, %{}} end)
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
          "email" => "billing@example.com",
          "person" => %{"country" => "PT"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
    end

    test "shows billing's error message", %{user: user, organization: organization} do
      mock_customer(organization)

      stub(Hexpm.Billing.Mock, :update, fn _, _ ->
        {:error,
         %{
           "errors" =>
             "Only companies can pay by bank transfer. Contact support@hex.pm to bill a person instead."
         }}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/update-billing", %{
          "email" => "billing@example.com",
          "person" => %{"country" => "US"}
        })

      assert response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
               "Only companies can pay by bank transfer."
    end
  end

  test "create organization", %{user: user} do
    stub(Hexpm.Billing.Mock, :create, fn params ->
      assert params == %{
               "person" => %{"country" => "SE"},
               "token" => "createrepo",
               "company" => nil,
               "email" => "eric@mail.com",
               "quantity" => 1
             }

      {:ok, %{}}
    end)

    params = %{
      "organization" => %{"name" => "createrepo"},
      "person" => %{"country" => "SE"},
      "email" => "eric@mail.com"
    }

    conn =
      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs", params)

    response(conn, 302)
    assert get_resp_header(conn, "location") == ["/dashboard/orgs/createrepo"]

    assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
             "Organization created. Enable private packages with a one month free trial on the billing tab."

    assert organization = Organizations.get("createrepo", [:repository])
    assert organization.repository.name == "createrepo"
    assert organization.trial_end == nil
  end

  test "create organization validates name", %{user: user} do
    insert(:organization, name: "createrepovalidates")

    params = %{
      "organization" => %{"name" => "createrepovalidates"},
      "person" => %{"country" => "SE"},
      "email" => "eric@mail.com"
    }

    conn =
      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs", params)

    assert response(conn, 400) =~ "Oops, something went wrong"
    assert response(conn, 400) =~ "has already been taken"
  end

  describe "POST /dashboard/orgs/:dashboard_org/create-billing" do
    test "create billing customer after organization", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :create, fn params ->
        {trial_end, params} = Map.pop(params, "trial_end")

        assert params == %{
                 "person" => %{"country" => "SE"},
                 "token" => organization.name,
                 "company" => nil,
                 "email" => "eric@mail.com",
                 "quantity" => 1
               }

        assert {:ok, _trial_end, 0} = DateTime.from_iso8601(trial_end)

        {:ok, %{}}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      params = %{
        "organization" => %{"name" => organization.name},
        "person" => %{"country" => "SE"},
        "email" => "eric@mail.com"
      }

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/create-billing", params)

      response(conn, 302)
      assert get_resp_header(conn, "location") == ["/dashboard/orgs/#{organization.name}/billing"]

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Private packages enabled with a one month free trial."

      trial_end = Repo.get!(Organization, organization.id).trial_end
      assert DateTime.diff(trial_end, DateTime.utc_now(), :day) in 29..31
    end

    test "starts the trial", %{user: user} do
      organization = insert(:organization, billing_active: false, trial_end: nil)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      test_pid = self()

      stub(Hexpm.Billing.Mock, :create, fn params ->
        send(test_pid, {:trial_end, params["trial_end"]})
        {:ok, %{}}
      end)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/create-billing", %{
          "person" => %{"country" => "SE"},
          "email" => "eric@mail.com"
        })

      response(conn, 302)
      assert_received {:trial_end, sent_trial_end}
      {:ok, sent_trial_end, 0} = DateTime.from_iso8601(sent_trial_end)

      organization = Repo.get!(Organization, organization.id)
      assert DateTime.compare(organization.trial_end, sent_trial_end) == :eq
      assert DateTime.diff(organization.trial_end, DateTime.utc_now(), :day) in 29..31
      assert Organization.trialing?(organization)
    end

    test "rejects billing without person or company", %{user: user} do
      organization = insert(:organization, billing_active: false, trial_end: nil)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      stub(Hexpm.Billing.Mock, :get, fn _, _opts -> nil end)

      stub(Hexpm.Billing.Mock, :create, fn _params ->
        {:error,
         %{"errors" => %{"person" => ["can't be blank"], "company" => ["can't be blank"]}}}
      end)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/create-billing", %{
          "email" => "eric@mail.com"
        })

      assert html_response(conn, 400) =~ "can&#39;t be blank"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "required fields"
      assert Repo.get!(Organization, organization.id).trial_end == nil
    end

    test "rejects billing with person details that are not a map", %{user: user} do
      organization = insert(:organization, billing_active: false, trial_end: nil)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      stub(Hexpm.Billing.Mock, :get, fn _, _opts -> nil end)

      stub(Hexpm.Billing.Mock, :create, fn _params ->
        {:error, %{"errors" => %{"person" => ["is invalid"]}}}
      end)

      for person <- ["SE", ["SE"]] do
        conn =
          build_conn()
          |> test_login(user)
          |> post("/dashboard/orgs/#{organization.name}/create-billing", %{
            "email" => "eric@mail.com",
            "person" => person
          })

        assert html_response(conn, 400) =~ "can&#39;t be blank"
      end

      assert Repo.get!(Organization, organization.id).trial_end == nil
    end

    test "does not start the trial when billing fails", %{user: user} do
      organization = insert(:organization, billing_active: false, trial_end: nil)
      insert(:organization_user, organization: organization, user: user, role: "admin")
      stub(Hexpm.Billing.Mock, :create, fn _params -> {:error, %{"errors" => %{}}} end)
      stub(Hexpm.Billing.Mock, :get, fn _, _opts -> nil end)

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/create-billing", %{
          "person" => %{"country" => "SE"},
          "email" => "eric@mail.com"
        })

      response(conn, 400)
      assert Repo.get!(Organization, organization.id).trial_end == nil
    end

    test "create audit_log with action billing.create", %{user: user, organization: organization} do
      stub(Hexpm.Billing.Mock, :create, fn _ -> {:ok, %{}} end)
      stub(Hexpm.Billing.Mock, :get, fn _, _opts -> nil end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      params = %{
        "email" => "billing@example.com",
        "person" => %{"country" => "US"},
        "company" => nil
      }

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/create-billing", params)

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.create"))
      assert audit_log.params["organization"]["name"] == organization.name

      refute Map.has_key?(audit_log.params, "email")
      refute Map.has_key?(audit_log.params, "person")
      refute Map.has_key?(audit_log.params, "company")
      refute Map.has_key?(audit_log.params, "token")
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/add-seats" do
    test "increase number of seats", %{organization: organization, user: user} do
      stub(Hexpm.Billing.Mock, :update, fn organization_name, map ->
        assert organization_name == organization.name
        assert map["quantity"] == 3
        {:ok, %{}}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/add-seats", %{
          "current-seats" => "1",
          "add-seats" => "2"
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "The number of open seats have been increased."
    end

    test "seats cannot be less than number of members", %{organization: organization, user: user} do
      mock_customer(organization)

      insert(:organization_user, organization: organization, user: user, role: "admin")
      insert(:organization_user, organization: organization, user: build(:user))
      insert(:organization_user, organization: organization, user: build(:user))

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/add-seats", %{
          "current-seats" => "1",
          "add-seats" => "1"
        })

      assert response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "The number of open seats cannot be less than the number of organization members."
    end

    test "returns error for non-integer seats params", %{organization: organization, user: user} do
      mock_customer(organization)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/add-seats", %{
          "current-seats" => "invalid",
          "add-seats" => "2"
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid seat numbers."
    end

    test "create audit_log with action billing.update", %{organization: organization, user: user} do
      stub(Hexpm.Billing.Mock, :update, fn _organization_name, _map -> {:ok, %{}} end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/add-seats", %{
        "current-seats" => "1",
        "add-seats" => "1"
      })

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.update"))
      assert audit_log.action == "billing.update"
      assert audit_log.params["quantity"] == 2
      assert audit_log.params["organization"]["name"] == organization.name
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/remove-seats" do
    test "increase number of seats", %{organization: organization, user: user} do
      stub(Hexpm.Billing.Mock, :update, fn organization_name, map ->
        assert organization_name == organization.name
        assert map == %{"quantity" => 3}
        {:ok, %{}}
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/remove-seats", %{
          "seats" => "3"
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "The number of open seats have been reduced."
    end

    test "seats cannot be less than number of members", %{organization: organization, user: user} do
      mock_customer(organization)

      insert(:organization_user, organization: organization, user: build(:user))
      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/remove-seats", %{
          "seats" => "1"
        })

      assert response(conn, 400)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "The number of open seats cannot be less than the number of organization members."
    end

    test "returns error for non-integer seats param", %{organization: organization, user: user} do
      mock_customer(organization)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/remove-seats", %{
          "seats" => "invalid"
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid seat number."
    end

    test "create audit_log with action billing.update", %{organization: organization, user: user} do
      stub(Hexpm.Billing.Mock, :update, fn _organization_name, _map -> {:ok, %{}} end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/remove-seats", %{
        "seats" => "4"
      })

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.update"))
      assert audit_log.action == "billing.update"
      assert audit_log.params["quantity"] == 4
      assert audit_log.params["organization"]["name"] == organization.name
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/change-plan" do
    test "change plan", %{organization: organization, user: user} do
      stub(Hexpm.Billing.Mock, :change_plan, fn organization_name, map ->
        assert organization_name == organization.name
        assert map == %{"plan_id" => "organization-annually"}
        :ok
      end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      conn =
        build_conn()
        |> test_login(user)
        |> post("/dashboard/orgs/#{organization.name}/change-plan", %{
          "plan_id" => "organization-annually"
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{organization.name}/billing"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "You have switched to the annual organization plan."
    end

    test "create audit_log with action billing.change_plan", %{
      organization: organization,
      user: user
    } do
      stub(Hexpm.Billing.Mock, :change_plan, fn _organization_name, _map -> :ok end)

      insert(:organization_user, organization: organization, user: user, role: "admin")

      build_conn()
      |> test_login(user)
      |> post("/dashboard/orgs/#{organization.name}/change-plan", %{
        "plan_id" => "organization-annually"
      })

      audit_logs = AuditLogs.all_by(user)
      assert audit_log = Enum.find(audit_logs, &(&1.action == "billing.change_plan"))
      assert audit_log.action == "billing.change_plan"
      assert audit_log.params["organization"]["name"] == organization.name
      assert audit_log.params["plan_id"] == "organization-annually"
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/keys" do
    test "generate a new key", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/orgs/#{c.organization.name}/keys", %{
          key: %{name: "computer", expires_in: "30"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{c.organization.name}/keys"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
               "The key computer was successfully generated"
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/keys with expiry" do
    test "create org key with expires_in sets revoke_at", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")

      earliest_revoke_at =
        DateTime.utc_now() |> DateTime.add(30, :day) |> DateTime.truncate(:second)

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/orgs/#{c.organization.name}/keys", %{
          key: %{name: "org-temp", expires_in: "30"}
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{c.organization.name}/keys"

      key = Hexpm.Repo.one!(Hexpm.Accounts.Key.get(c.organization, "org-temp"))
      assert key.revoke_at != nil

      latest_revoke_at =
        DateTime.utc_now() |> DateTime.add(30, :day) |> DateTime.truncate(:second)

      assert DateTime.compare(key.revoke_at, earliest_revoke_at) in [:eq, :gt]
      assert DateTime.compare(key.revoke_at, latest_revoke_at) in [:eq, :lt]
    end

    test "create org key with custom expiry date sets revoke_at", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")
      future_date = Date.utc_today() |> Date.add(45)

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/orgs/#{c.organization.name}/keys", %{
          key: %{
            name: "org-custom",
            expires_in: "custom",
            custom_expiry_date: Date.to_iso8601(future_date)
          }
        })

      assert redirected_to(conn) == "/dashboard/orgs/#{c.organization.name}/keys"

      key = Hexpm.Repo.one!(Hexpm.Accounts.Key.get(c.organization, "org-custom"))
      assert DateTime.to_date(key.revoke_at) == future_date
    end
  end

  describe "DELETE /dashboard/orgs/:dashboard_org/keys" do
    test "revoke key", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")
      insert(:key, organization: c.organization, name: "computer")

      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> delete("/dashboard/orgs/#{c.organization.name}/keys", %{name: "computer"})

      assert redirected_to(conn) == "/dashboard/orgs/#{c.organization.name}/keys"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~
               "The key computer was revoked successfully"
    end

    test "revoking an already revoked key throws an error", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")

      insert(
        :key,
        organization: c.organization,
        name: "computer",
        revoke_at: ~N"2017-01-01 00:00:00"
      )

      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> delete("/dashboard/orgs/#{c.organization.name}/keys", %{name: "computer"})

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "The key computer was not found."
    end
  end

  describe "DELETE /dashboard/orgs/:dashboard_org/keys/all" do
    test "revokes all of the organization's keys", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "write")
      key_a = insert(:key, organization: c.organization, name: "ci")
      key_b = insert(:key, organization: c.organization, name: "deploy")
      user_key = insert(:key, user: c.user, name: "computer")
      other_organization_key = insert(:key, organization: insert(:organization), name: "ci")

      conn =
        build_conn()
        |> test_login(c.user)
        |> delete("/dashboard/orgs/#{c.organization.name}/keys/all")

      assert redirected_to(conn) == "/dashboard/orgs/#{c.organization.name}/keys"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "All keys were revoked successfully."

      assert Key.revoked?(Repo.get!(Key, key_a.id))
      assert Key.revoked?(Repo.get!(Key, key_b.id))
      refute Key.revoked?(Repo.get!(Key, user_key.id))
      refute Key.revoked?(Repo.get!(Key, other_organization_key.id))

      organization = Repo.preload(c.organization, organization_users: [user: :emails])
      assert_email_sent(Hexpm.Emails.api_keys_all_revoked(organization))
    end

    test "requires write access", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "read")
      key = insert(:key, organization: c.organization, name: "ci")

      conn =
        build_conn()
        |> test_login(c.user)
        |> delete("/dashboard/orgs/#{c.organization.name}/keys/all")

      assert response(conn, 400) =~ "You do not have permission for this action."
      refute Key.revoked?(Repo.get!(Key, key.id))
    end

    test "redirects to sudo when not in sudo mode", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")
      key = insert(:key, organization: c.organization, name: "ci")

      conn =
        build_conn()
        |> test_login(c.user, sudo: false)
        |> delete("/dashboard/orgs/#{c.organization.name}/keys/all")

      assert redirected_to(conn) == "/sudo"
      refute Key.revoked?(Repo.get!(Key, key.id))
    end

    test "returns 404 for non-members", c do
      key = insert(:key, organization: c.organization, name: "ci")

      conn =
        build_conn()
        |> test_login(c.user)
        |> delete("/dashboard/orgs/#{c.organization.name}/keys/all")

      assert response(conn, 404)
      refute Key.revoked?(Repo.get!(Key, key.id))
    end
  end

  describe "GET /dashboard/orgs/:dashboard_org/packages" do
    test "renders packages tab for members", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "read")
      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/orgs/#{c.organization.name}/packages")

      assert response(conn, 200) =~ "Packages"
    end

    test "shows the download total for each package", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "read")
      mock_customer(c.organization)

      package = insert(:package, repository_id: c.repository.id)
      release = insert(:release, package: package, version: "1.0.0")

      insert(:download,
        package: package,
        release: release,
        downloads: 4321,
        day: Date.utc_today()
      )

      Repo.refresh_view(Hexpm.Repository.PackageDownload)

      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/orgs/#{c.organization.name}/packages")

      assert response(conn, 200) =~ "4 321"
    end

    test "sorts packages by name", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "read")
      insert(:package, name: "zulu_package", repository_id: c.repository.id)
      insert(:package, name: "alpha_package", repository_id: c.repository.id)
      mock_customer(c.organization)

      package_names =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/orgs/#{c.organization.name}/packages")
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("table tbody tr td:first-child span.font-medium")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

      assert package_names == ["alpha_package", "zulu_package"]
    end

    test "returns 404 for non-members", c do
      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/orgs/#{c.organization.name}/packages")

      assert response(conn, 404)
    end

    test "requires login" do
      conn = get(build_conn(), "/dashboard/orgs/test-org/packages")
      assert redirected_to(conn) =~ "/login"
    end
  end

  describe "POST /dashboard/orgs/:dashboard_org/profile" do
    test "requires admin role", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "write")
      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/orgs/#{c.organization.name}/profile", %{profile: %{}})

      assert response(conn, 400) =~ "You do not have permission for this action."
    end

    test "when update succeeds", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")
      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/orgs/#{c.organization.name}/profile", %{profile: %{}})

      assert redirected_to(conn) == "/dashboard/orgs/#{c.organization.name}"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Profile updated successfully."
    end

    test "saves and re-renders public_email and gravatar_email", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")
      mock_customer(c.organization)

      build_conn()
      |> test_login(c.user)
      |> post("/dashboard/orgs/#{c.organization.name}/profile", %{
        profile: %{
          public_email: "public@example.com",
          gravatar_email: "gravatar@example.com"
        }
      })

      conn =
        build_conn()
        |> test_login(c.user)
        |> get("/dashboard/orgs/#{c.organization.name}")

      body = response(conn, 200)
      assert body =~ ~s(name="profile[public_email]" value="public@example.com")
      assert body =~ ~s(name="profile[gravatar_email]" value="gravatar@example.com")
    end

    test "when update fails", c do
      insert(:organization_user, organization: c.organization, user: c.user, role: "admin")
      mock_customer(c.organization)

      conn =
        build_conn()
        |> test_login(c.user)
        |> post("/dashboard/orgs/#{c.organization.name}/profile", %{
          profile: %{public_email: "invalid_email"}
        })

      assert response(conn, 400)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Oops, something went wrong!"
    end
  end
end
