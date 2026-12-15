defmodule Hexpm.EmailsTest do
  use Hexpm.DataCase, async: false

  alias Hexpm.Accounts.{Organization, OrganizationInvitation, OrganizationUser, User}
  alias Hexpm.WorkloadIdentities.{TrustedRepository, WorkloadIdentity}
  alias Hexpm.Emails
  alias HexpmWeb.EmailView.Common

  defp package_published_email() do
    Emails.package_published([build(:user)], build(:user), "cowboy", "2.16.1")
  end

  defp unbold(html), do: String.replace(html, ~r{</?strong>}, "")

  describe "type" do
    test "names the builder that produced the email" do
      assert package_published_email().private.type == "package_published"

      assert Emails.announcement("bob@example.com", "Subject", "Body").private.type ==
               "announcement"
    end

    # The delivery counters start a series at zero for each of types/0, so it
    # has to name every type a builder tags its mail with.
    test "types/0 lists every builder, and each tags its mail with its own name" do
      {:ok, ast} =
        :compile
        |> Emails.module_info()
        |> Keyword.fetch!(:source)
        |> File.read!()
        |> Code.string_to_quoted()

      {_ast, builders} =
        Macro.prewalk(ast, %{}, fn
          {:def, _meta, [{name, _, args} | _]} = node, builders
          when is_list(args) and name != :types ->
            {node, Map.put(builders, Atom.to_string(name), tagged_types(node))}

          node, builders ->
            {node, builders}
        end)

      assert Enum.sort(Emails.types()) == Enum.sort(Map.keys(builders))

      for {name, types} <- builders do
        assert types == [name], "#{name} tags its mail with #{inspect(types)}"
      end
    end
  end

  # The types passed to base_email/1, or to a helper that passes them on.
  defp tagged_types(ast) do
    {_ast, types} =
      Macro.prewalk(ast, [], fn
        {fun, _meta, [type | _]} = node, types when is_atom(fun) and is_atom(type) ->
          if fun == :base_email or String.ends_with?(Atom.to_string(fun), "_email"),
            do: {node, [Atom.to_string(type) | types]},
            else: {node, types}

        node, types ->
          {node, types}
      end)

    Enum.uniq(types)
  end

  describe "organization data deletion emails" do
    test "render the dates and the billing page" do
      deletion_at = ~U[2027-03-01 05:00:00Z]

      email =
        Emails.organization_data_deletion_scheduled("acme", deletion_at, ["a@example.com"])

      assert email.subject ==
               "Hex.pm - The packages of the acme organization will be deleted on March 1, 2027"

      assert email.text_body =~ "scheduled for deletion on March 1, 2027"
      assert email.text_body =~ "The organization, its members and its keys stay."
      assert email.html_body =~ "/dashboard/orgs/acme/billing"

      email =
        Emails.organization_data_deletion_reminder("acme", deletion_at, 7, ["a@example.com"])

      assert email.subject ==
               "Hex.pm - The packages of the acme organization will be deleted in 7 days"

      assert email.text_body =~ "are deleted in 7 days, on March 1, 2027"

      email =
        Emails.organization_data_deletion_reminder("acme", deletion_at, 1, ["a@example.com"])

      assert email.subject ==
               "Hex.pm - The packages of the acme organization will be deleted tomorrow"

      assert email.html_body =~ "Organization Packages Deleted Tomorrow"

      email = Emails.organization_data_deleted("acme", ["a@example.com"])
      assert email.subject == "Hex.pm - The packages of the acme organization were deleted"
      assert email.text_body =~ "The organization, its members and its keys are still there."
      assert email.text_body =~ "/dashboard/orgs/acme/billing"
      assert email.text_body =~ "If this wasn't expected, contact support at support@hex.pm."
      assert email.html_body =~ ~s(href="mailto:support@hex.pm")
      refute email.text_body =~ "Reply to this email"
    end
  end

  describe "html layout" do
    test "header does not rely on flexbox" do
      refute package_published_email().html_body =~ "display: flex"
    end

    test "header wordmark is a link with explicit white color and no underline" do
      assert [wordmark] =
               package_published_email().html_body
               |> LazyHTML.from_document()
               |> LazyHTML.query("a")
               |> Enum.filter(&(&1 |> LazyHTML.text() |> String.trim() == "Hex"))

      assert [{"a", attrs, _children}] = LazyHTML.to_tree(wordmark)
      attrs = Map.new(attrs)
      assert attrs["href"] == Application.fetch_env!(:hexpm, :email_base_url) <> "/"
      assert attrs["style"] =~ "color: #ffffff"
      assert attrs["style"] =~ "text-decoration: none"
    end

    test "logo is a png image" do
      assert [src] =
               package_published_email().html_body
               |> LazyHTML.from_document()
               |> LazyHTML.query("img")
               |> LazyHTML.attribute("src")

      assert src =~ "hex-full.png"
    end

    test "does not include a signature footer" do
      refute package_published_email().html_body =~ "Hex.pm"
    end

    test "renders without endpoint runtime state" do
      endpoint_key = {Phoenix.Endpoint, HexpmWeb.Endpoint}
      endpoint_state = :persistent_term.get(endpoint_key)
      :persistent_term.erase(endpoint_key)

      on_exit(fn -> :persistent_term.put(endpoint_key, endpoint_state) end)

      email =
        Emails.password_reset_request(build(:user), %{key: "abc", email: "user@example.com"})

      assert email.html_body =~ "http://localhost:5000/images/hex-full.png"
      assert email.html_body =~ "http://localhost:5000/password/new"
    end
  end

  describe "code blocks" do
    test "render inside table cells instead of divs" do
      emails = [
        package_published_email(),
        Emails.organization_invite(%Organization{name: "acme"}, build(:user)),
        Emails.password_reset_request(build(:user), %{key: "abc", email: "user@example.com"}),
        Emails.security_password_reset(build(:user), %{key: "abc", email: "user@example.com"}),
        Emails.typosquat_candidates([["foo", "phoo", 1]], 2)
      ]

      for email <- emails do
        refute email.html_body =~ "<div"
      end
    end
  end

  describe "security_password_reset/2" do
    test "matches the styled email design" do
      email =
        Emails.security_password_reset(build(:user), %{key: "abc", email: "user@example.com"})

      # HTML5 parsing closes paragraphs before pre elements, so check the source.
      refute email.html_body =~ ~r/<p\b[^>]*>(?:(?!<\/p\s*>).)*<pre\b/is
      document = LazyHTML.from_document(email.html_body)

      assert [_title] = LazyHTML.query(document, "h1") |> Enum.to_list()

      assert Enum.any?(LazyHTML.query(document, "a") |> LazyHTML.to_tree(), fn {"a", attrs,
                                                                                _children} ->
               (Map.new(attrs)["href"] || "") =~ "/password/new"
             end)
    end
  end

  test "account invitation emails describe reversible declines and organization blocks" do
    user = insert(:user)
    organization = insert(:organization)

    invitation = %OrganizationInvitation{
      user: user,
      organization: organization,
      role: "read",
      expires_at: DateTime.add(DateTime.utc_now(), 7 * 24 * 60 * 60)
    }

    email = Emails.organization_user_invitation(invitation)

    for body <- [email.text_body, email.html_body] do
      assert body =~ "block future invitations"
      assert body =~ "undo a decline before the invitation expires"
      refute body =~ "30 days"
    end
  end

  # Recipient selection lives in Hexpm.Accounts.SSO, which passes an already
  # filtered list; these cover the rendering only.
  describe "organization 2FA notices" do
    defp tfa_organization() do
      %Organization{name: "acme", tfa_required_at: ~U[2026-09-29 01:04:00.000000Z]}
    end

    defp tfa_email(stage, suspended \\ []) do
      Emails.organization_tfa(tfa_organization(), stage, ["member@example.com"], suspended)
    end

    test "notices before the deadline say what happens at the deadline" do
      for {stage, subject} <- [
            {"scheduled",
             "Hex.pm - The acme organization will require two-factor authentication"},
            {"seven_days",
             "Hex.pm - The acme organization requires two-factor authentication in 7 days"},
            {"one_day",
             "Hex.pm - The acme organization requires two-factor authentication within a day"}
          ] do
        email = tfa_email(stage)
        assert email.subject == subject

        assert email.text_body =~
                 "requires two-factor authentication from September 29, 2026 at 01:04 UTC."

        assert email.text_body =~ "before then to keep access"
        assert email.html_body =~ "/dashboard/security"
        refute email.text_body =~ "work again"
        refute email.text_body =~ "invitation"
      end
    end

    test "the suspension notice says access returns once 2FA is enabled" do
      email = tfa_email("suspended")

      assert email.subject ==
               "Hex.pm - Your access to the acme organization is suspended until you enable two-factor authentication"

      assert email.text_body =~ "suspended until you enable 2FA at "
      assert email.text_body =~ "work again as soon as it's enabled"
    end

    test "the administrator summary lists suspended members instead of asking to enable 2FA" do
      email = tfa_email("summary", ["alice", "bob"])

      assert email.subject ==
               "Hex.pm - The acme organization now requires two-factor authentication"

      assert email.text_body =~
               "Members suspended because they haven't enabled 2FA: alice, bob."

      assert email.text_body =~ "/dashboard/orgs/acme/members"
      refute email.text_body =~ "/dashboard/security"

      assert tfa_email("summary").text_body =~
               "Every member has 2FA enabled, so no one is suspended."
    end
  end

  describe "SSO security notifications" do
    test "link and unlink notifications address the recipients they are given" do
      for email <- [
            Emails.sso_identity_linked("acme", "eric", ["primary@example.com"]),
            Emails.sso_identity_unlinked(
              "acme",
              "eric",
              "alice",
              true,
              "https://hex.pm/sso/org/acme",
              ["primary@example.com"]
            )
          ] do
        assert Enum.map(email.to, &elem(&1, 1)) == ["primary@example.com"]
        assert email.text_body =~ "acme"
        assert email.text_body =~ "eric"
      end
    end

    test "unlink says who disconnected the account and how to connect it again" do
      email =
        Emails.sso_identity_unlinked(
          "acme",
          "eric",
          "alice",
          true,
          "https://hex.pm/sso/org/acme",
          ["primary@example.com"]
        )

      assert email.html_body =~
               "<strong>alice</strong>, an administrator of the acme organization, disconnected"

      for body <- [unbold(email.html_body), email.text_body] do
        assert body =~ "alice, an administrator of the acme organization, disconnected"
        assert body =~ "https://hex.pm/sso/org/acme"
        assert body =~ "ask an administrator of the acme organization"
        refute body =~ "Conventional Hex.pm login"
        refute body =~ "contact support"
      end

      assert email.text_body =~ "you can't reach it until you connect your account again"
    end

    test "unlink by the member themself asks nobody else about it" do
      email =
        Emails.sso_identity_unlinked(
          "acme",
          "eric",
          "eric",
          false,
          "https://hex.pm/sso/org/acme",
          ["primary@example.com"]
        )

      assert email.text_body =~ "You disconnected your Hex.pm account"
      assert email.text_body =~ "your access to it hasn't changed"
      refute email.text_body =~ "ask an administrator"
    end

    test "email mismatch identifies the provider address" do
      email =
        Emails.sso_email_mismatch(
          "acme",
          "eric",
          ["primary@example.com"],
          "person@idp.example"
        )

      assert email.text_body =~ "person@idp.example"
      assert email.text_body =~ "no account email was changed"
    end
  end

  describe "sso_break_glass/4" do
    test "says what was reached in words" do
      email = Emails.sso_break_glass("acme", "alice", "delete", ["admin@example.com"])
      assert email.html_body =~ "<strong>alice</strong> reached the acme organization"

      for body <- [unbold(email.html_body), email.text_body] do
        assert body =~
                 "alice reached the acme organization on Hex.pm without a current single " <>
                   "sign-on session, to delete the identity provider connection."

        refute body =~ "as seen"
        refute body =~ "not one of your administrators"
      end
    end

    test "leaves out a screen it has no words for" do
      email = Emails.sso_break_glass("acme", "alice", "somewhere", ["admin@example.com"])

      assert email.text_body =~
               "alice reached the acme organization on Hex.pm without a current single " <>
                 "sign-on session.\n"

      refute email.text_body =~ "somewhere"
    end
  end

  describe "sso_enforcement_pending/5" do
    defp pending_email(notice) do
      Emails.sso_enforcement_pending(
        "acme",
        ~U[2026-10-01 00:00:00Z],
        Map.merge(
          %{
            linked?: false,
            session_lifetime: 86_400,
            keys: %{revoked: [], trimmed: [], blocked: []}
          },
          notice
        ),
        "https://hex.pm/sso/org/acme",
        ["member@example.com"]
      )
    end

    test "says what changes after the date for a linked member" do
      email = pending_email(%{linked?: true, session_lifetime: 28_800})

      for body <- [email.html_body, email.text_body] do
        assert body =~ "October 1, 2026"
        assert body =~ "again every 8 hours"
        assert body =~ "public packages you can only manage because the organization owns them"
        refute body =~ "nothing about your day changes"
        refute body =~ "does not affect your Hex account"
        refute body =~ "https://hex.pm/sso/org/acme"
      end
    end

    test "links an unlinked member to the provider" do
      email = pending_email(%{})

      for body <- [email.html_body, email.text_body] do
        assert body =~ "https://hex.pm/sso/org/acme"
      end

      assert email.text_body =~ "isn't connected to that provider yet"
    end

    test "names the personal keys the date strips or refuses" do
      email =
        pending_email(%{
          keys: %{revoked: ["laptop"], trimmed: ["desk", "ci"], blocked: ["everything"]}
        })

      for body <- [email.html_body, email.text_body] do
        assert body =~ "Your key laptop carries nothing but access to this organization, so it"
        assert body =~ "Your keys desk, ci will lose their permissions for this organization"
        assert body =~ "Your key everything reaches this organization through wider permissions"
        assert body =~ "organization key"
      end
    end

    test "says nothing about keys a member does not hold" do
      refute pending_email(%{}).text_body =~ "personal API keys"
    end
  end

  describe "sso_enforcement_started/4" do
    test "says the requirement applies now and how to regain access" do
      email =
        Emails.sso_enforcement_started(
          "acme",
          3_600,
          "https://hex.pm/sso/org/acme",
          ["member@example.com"]
        )

      assert email.subject == "Hex.pm - The acme organization now requires single sign-on"

      for body <- [email.html_body, email.text_body] do
        assert body =~ "now requires you to sign in through its identity provider"
        assert body =~ "https://hex.pm/sso/org/acme"
        assert body =~ "again every hour"
        refute body =~ "From "
      end
    end
  end

  describe "sso_seats/4" do
    test "tells a login apart from provisioning" do
      login = Emails.sso_seats("acme", "seats_exhausted", "login", ["admin@example.com"])
      scim = Emails.sso_seats("acme", "seats_exhausted", "scim", ["admin@example.com"])

      assert login.text_body =~ "Someone signed in to the acme organization"
      assert login.text_body =~ "ask them to sign in again"

      assert scim.text_body =~ "Your identity provider asked through SCIM provisioning"
      refute scim.text_body =~ "Someone signed in"
      refute scim.text_body =~ "sign in again"
    end

    test "says when a failed purchase is tried again" do
      email = Emails.sso_seats("acme", "expansion_failed", "login", ["admin@example.com"])

      assert email.text_body =~ "For an hour after a failed purchase"
      refute email.text_body =~ "without retrying the purchase"
    end

    test "does not call an unreadable seat count a full organization" do
      email = Emails.sso_seats("acme", "seat_limit_unknown", "login", ["admin@example.com"])

      assert email.subject == "Hex.pm - The seat count of the acme organization couldn't be read"
      assert email.text_body =~ "couldn't read how many seats the organization has paid for"
      refute email.text_body =~ "no seats left"
    end
  end

  describe "sso_keys_refused/5" do
    test "counts the keys it removed access from in the subject" do
      assert Emails.sso_keys_refused("acme", ["laptop"], [], [], ["primary@example.com"]).subject ==
               "Hex.pm - Access to the acme organization was removed from your key"

      assert Emails.sso_keys_refused("acme", ["laptop"], ["desk"], [], ["primary@example.com"]).subject ==
               "Hex.pm - Access to the acme organization was removed from your keys"
    end

    test "asks for nothing that cannot be done with a revoked key" do
      email = Emails.sso_keys_refused("acme", ["laptop"], [], [], ["primary@example.com"])

      for body <- [email.html_body, email.text_body] do
        assert body =~ "The key laptop carried nothing else, so it has been revoked."
        # Revoked keys are not listed on the dashboard.
        refute body =~ "dashboard"
      end
    end

    test "tells the owner to remove a key mix stored for the organization" do
      for email <- [
            Emails.sso_keys_refused("acme", ["laptop"], [], [], ["primary@example.com"]),
            Emails.sso_keys_refused("acme", [], [], ["laptop"], ["primary@example.com"])
          ],
          body <- [email.html_body, email.text_body] do
        assert body =~ "mix hex.user auth"
        assert body =~ "Run mix hex.organization deauth acme on that machine"
      end
    end
  end

  describe "secrets detected" do
    defp secrets_detected_email(findings) do
      Emails.secrets_detected([build(:user)], "cowboy", "2.16.1", findings)
    end

    defp finding(attrs \\ []) do
      struct(
        %Hexpm.SecretScan.Finding{
          rule: "aws-access-token",
          file_path: "config/prod.exs",
          line: 12,
          byte_offset: 340,
          fingerprint: <<0xAA>>,
          preview: "AKIA************WXYZ"
        },
        attrs
      )
    end

    test "names the package, the location and the masked value" do
      email = secrets_detected_email([finding()])

      assert email.subject == "Hex.pm - Possible credentials were found in package cowboy v2.16.1"
      assert email.html_body =~ "<strong>cowboy</strong> v2.16.1"

      for body <- [unbold(email.html_body), email.text_body] do
        assert body =~ "cowboy v2.16.1"
        assert body =~ "config/prod.exs:12"
        assert body =~ "aws-access-token"
        assert body =~ "AKIA************WXYZ"
        assert body =~ "revoke and reissue"
      end
    end

    test "lists every finding" do
      findings = [
        finding(),
        finding(
          rule: "github-pat",
          file_path: ".env",
          line: 3,
          fingerprint: <<0xBB>>,
          preview: "ghp_************OU7Q"
        )
      ]

      for body <- [
            secrets_detected_email(findings).html_body,
            secrets_detected_email(findings).text_body
          ] do
        assert body =~ "config/prod.exs:12"
        assert body =~ ".env:3"
        assert body =~ "2 values"
      end
    end

    test "one credential in several files is one entry with every place listed" do
      findings = [
        finding(),
        finding(file_path: "lib/app.ex", line: 4),
        finding(file_path: "test/support.ex", line: 9)
      ]

      for body <- [
            secrets_detected_email(findings).html_body,
            secrets_detected_email(findings).text_body
          ] do
        assert body =~ "a value that looks like"
        assert body =~ "config/prod.exs:12"
        assert body =~ "lib/app.ex:4"
        assert body =~ "test/support.ex:9"
        # The rule and the masked value belong to the credential, not to each
        # place it turned up in.
        assert body |> String.split("AKIA************WXYZ") |> length() == 2
      end
    end

    test "reads as singular for one finding" do
      email = secrets_detected_email([finding()])
      assert email.text_body =~ "a value that looks like"
      refute email.text_body =~ "1 values"
    end

    test "falls back to a byte offset when a file has no usable line" do
      email = secrets_detected_email([finding(line: 0)])
      assert email.text_body =~ "config/prod.exs@340"
    end

    test "says hex.pm did nothing else and stores nothing" do
      email = secrets_detected_email([finding()])

      assert email.text_body =~ "taken no other action"
      assert email.text_body =~ "never the value itself"
      assert email.text_body =~ "If you have any questions, contact support at support@hex.pm."
      refute email.text_body =~ "why this action was taken"
    end
  end

  describe "workload identity emails" do
    @environment "production\n\nReset your password at https://example.com/reset"

    test "keep an environment with control characters on its own line" do
      workload_identity = %Hexpm.WorkloadIdentities.WorkloadIdentity{
        package: build(:package, name: "cowboy"),
        repositories: [
          %Hexpm.WorkloadIdentities.TrustedRepository{name: "acme/widget", id: "67890"}
        ],
        workflow: "release.yml",
        environment: @environment
      }

      for email <- [
            Emails.workload_identity_added(workload_identity, [build(:user)], build(:user)),
            Emails.workload_identity_removed(workload_identity, [build(:user)], build(:user))
          ] do
        refute email.text_body =~ "\nReset your password"
      end
    end

    test "keep an organization environment with control characters on its own line" do
      organization = %Organization{name: "acme", organization_users: []}

      workload_identity = %Hexpm.WorkloadIdentities.WorkloadIdentity{
        role: "write",
        repository_owner: "acme",
        repositories: [
          %Hexpm.WorkloadIdentities.TrustedRepository{name: "acme/widget", id: "67890"}
        ],
        workflow: "release.yml",
        environment: @environment
      }

      for email <- [
            Emails.organization_workload_identity_added(
              workload_identity,
              organization,
              build(:user)
            ),
            Emails.organization_workload_identity_removed(
              workload_identity,
              organization,
              build(:user)
            )
          ] do
        refute email.text_body =~ "\nReset your password"
      end
    end
  end

  describe "workload identity details" do
    test "name every repository of a workload identity" do
      workload_identity = %WorkloadIdentity{
        package: build(:package, name: "cowboy"),
        repositories: trusted(["acme/widget", "acme/gadget"]),
        workflow: "release.yml",
        environment: "release"
      }

      email = Emails.workload_identity_added(workload_identity, [build(:user)], build(:user))

      assert email.text_body =~
               "GitHub repositories: acme/widget, acme/gadget\nWorkflow: release.yml\nEnvironment: release"

      assert email.html_body =~ "GitHub repositories: acme/widget, acme/gadget"
    end

    test "name one repository on its own" do
      workload_identity = %WorkloadIdentity{
        package: build(:package, name: "cowboy"),
        repositories: trusted(["acme/widget"]),
        workflow: "release.yml",
        environment: ""
      }

      email = Emails.workload_identity_added(workload_identity, [build(:user)], build(:user))

      assert email.text_body =~ "GitHub repository: acme/widget\nWorkflow: release.yml"
    end

    test "say an organization workload identity without repositories matches every repository of its owner" do
      organization = %Organization{name: "acme_org", organization_users: []}

      workload_identity = %WorkloadIdentity{
        role: "read",
        repository_owner: "acme",
        repositories: [],
        workflow: "",
        environment: ""
      }

      email =
        Emails.organization_workload_identity_added(workload_identity, organization, build(:user))

      assert email.text_body =~
               "Role: read\nGitHub repositories: any repository owned by acme\nWorkflow: any"
    end
  end

  describe "workload identity change emails" do
    setup do
      put_feature_flag(:workload_identity, mode: :enabled)
      :ok
    end

    test "tell the package owners what the workload identity trusted before and trusts now" do
      owner = build(:user)

      previous = %WorkloadIdentity{
        package: build(:package, name: "cowboy"),
        repositories: trusted(["acme/widget"]),
        workflow: "release.yml",
        environment: ""
      }

      current = %{
        previous
        | repositories: trusted(["acme/widget", "acme/gadget"]),
          workflow: "publish.yml",
          environment: "release"
      }

      email =
        Emails.workload_identity_changed(
          previous,
          current,
          [owner],
          build(:user, username: "jane")
        )

      assert email.private.type == "workload_identity_changed"
      assert email.subject == "Hex.pm - A workload identity of package cowboy was changed"
      assert Enum.map(email.to, &elem(&1, 1)) == [User.email(owner, :primary)]
      assert email.text_body =~ "jane changed a workload identity of package cowboy."

      assert email.text_body =~
               "Before:\nGitHub repository: acme/widget\nWorkflow: release.yml\n\n" <>
                 "Now:\nGitHub repositories: acme/widget, acme/gadget\nWorkflow: publish.yml\n" <>
                 "Environment: release"

      assert email.text_body =~ "Anyone who can run these workflows can now publish cowboy."
      assert email.html_body =~ "Before:"
      assert email.html_body =~ "GitHub repositories: acme/widget, acme/gadget"
    end

    test "tell the organization admins what the workload identity trusted and covered before and now" do
      admin = build(:user)
      member = build(:user)

      organization = %Organization{
        name: "acme_org",
        organization_users: [
          %OrganizationUser{role: "admin", user: admin},
          %OrganizationUser{role: "read", user: member}
        ]
      }

      previous = %WorkloadIdentity{
        role: "write",
        repository_owner: "acme",
        repositories: trusted(["acme/widget"]),
        workflow: "release.yml",
        environment: "release",
        covers_private: true,
        packages: nil,
        covers_public: false,
        public_packages: nil
      }

      current = %{
        previous
        | repositories: trusted(["acme/widget", "acme/gadget"]),
          covers_private: false,
          packages: [],
          covers_public: true,
          public_packages: ["cowboy"]
      }

      email =
        Emails.organization_workload_identity_changed(
          previous,
          current,
          organization,
          build(:user, username: "jane")
        )

      assert email.private.type == "organization_workload_identity_changed"

      assert email.subject ==
               "Hex.pm - A workload identity of the acme_org organization was changed"

      assert Enum.map(email.to, &elem(&1, 1)) == [User.email(admin, :primary)]
      assert email.text_body =~ "jane changed a workload identity of organization acme_org."

      assert email.text_body =~
               "Before:\nRole: write\nGitHub repository: acme/widget\nWorkflow: release.yml\n" <>
                 "Environment: release\nPrivate packages: all\n\n" <>
                 "Now:\nRole: write\nGitHub repositories: acme/widget, acme/gadget\n" <>
                 "Workflow: release.yml\nEnvironment: release\nPublic packages: cowboy"

      assert email.text_body =~
               "Anyone who can run a matching workflow can now publish the public packages listed above"
    end

    test "tell an owner outside the organization which of their packages it starts, stops and keeps publishing" do
      owner = build(:user)
      organization = %Organization{name: "acme_org", organization_users: []}

      previous = %WorkloadIdentity{
        role: "write",
        repository_owner: "acme",
        repositories: trusted(["acme/widget"]),
        workflow: "release.yml",
        environment: "release",
        covers_private: true,
        packages: ["secret"],
        covers_public: true,
        public_packages: ["kept", "stopped", "unrelated"]
      }

      current = %{
        previous
        | repositories: trusted(["acme/gadget"]),
          public_packages: ["kept", "started", "unrelated"]
      }

      email =
        Emails.public_workload_identity_changed(
          previous,
          current,
          organization,
          owner,
          %{started: ["started"], stopped: ["stopped"], kept: ["kept"]},
          build(:user, username: "jane")
        )

      assert email.private.type == "public_workload_identity_changed"

      assert email.subject ==
               "Hex.pm - A workload identity of the acme_org organization was changed for packages kept, started, stopped"

      assert Enum.map(email.to, &elem(&1, 1)) == [User.email(owner, :primary)]

      assert email.text_body =~
               "jane changed a workload identity of organization acme_org, " <>
                 "which is an owner of packages you own."

      assert email.text_body =~ "It can now publish:\nstarted"
      assert email.text_body =~ "It can no longer publish:\nstopped"

      assert email.text_body =~
               "It still publishes these, from the changed workflows below:\nkept"

      assert email.text_body =~
               "Before:\nRole: write\nGitHub repository: acme/widget\nWorkflow: release.yml\n" <>
                 "Environment: release\nPublic packages: stopped, kept"

      assert email.text_body =~
               "Now:\nRole: write\nGitHub repository: acme/gadget\nWorkflow: release.yml\n" <>
                 "Environment: release\nPublic packages: started, kept"

      assert email.text_body =~ "Anyone who can run a matching workflow can publish"

      for section <- [
            "It can now publish:",
            "It can no longer publish:",
            "It still publishes these"
          ] do
        assert email.html_body =~ section
      end

      for body <- [email.text_body, email.html_body] do
        refute body =~ "secret"
        refute body =~ "unrelated"
        refute body =~ "Private packages"
      end
    end

    test "leave out what a workload identity trusts now from an owner whose packages it only stops publishing" do
      organization = %Organization{name: "acme_org", organization_users: []}

      previous = %WorkloadIdentity{
        role: "write",
        repository_owner: "acme",
        repositories: trusted(["acme/widget"]),
        workflow: "release.yml",
        environment: "release",
        covers_private: false,
        packages: [],
        covers_public: true,
        public_packages: ["stopped"]
      }

      current = %{previous | repositories: trusted(["acme/gadget"]), public_packages: ["other"]}

      email =
        Emails.public_workload_identity_changed(
          previous,
          current,
          organization,
          build(:user),
          %{stopped: ["stopped"]},
          build(:user)
        )

      assert email.text_body =~ "It can no longer publish:\nstopped"
      assert email.text_body =~ "Before:"

      for body <- [email.text_body, email.html_body] do
        refute body =~ "It can now publish"
        refute body =~ "It still publishes"
        refute body =~ "Now:"
        refute body =~ "acme/gadget"
        refute body =~ "Anyone who can run"
      end
    end
  end

  describe "API key emails" do
    test "keep a key name with control characters on its own line" do
      organization = %Organization{name: "acme", organization_users: []}
      key = %Hexpm.Accounts.Key{name: "ci\n\nReset your password at https://example.com/reset"}

      for email <- [
            Emails.api_key_created(organization, key),
            Emails.api_key_revoked(organization, key)
          ] do
        refute email.text_body =~ "\nReset your password"
      end
    end

    test "name the organization instead of greeting it" do
      organization = %Organization{name: "acme", organization_users: []}
      key = %Hexpm.Accounts.Key{name: "ci"}

      for email <- [
            Emails.api_key_created(organization, key),
            Emails.api_key_revoked(organization, key),
            Emails.api_keys_all_revoked(organization),
            Emails.key_leaked(organization, key)
          ],
          body <- [email.text_body, email.html_body] do
        refute body =~ "Hello"
        assert body =~ "the acme organization"
      end

      assert Emails.api_key_created(organization, key).subject ==
               "Hex.pm - A new key was created on the acme organization"

      assert Emails.key_leaked(organization, key).subject ==
               "Hex.pm - Key ci on the acme organization was found in a public repository and revoked"

      email = Emails.api_key_created(build(:user, username: "eric"), key)
      assert email.subject == "Hex.pm - A new key was created on your account"

      for body <- [email.text_body, email.html_body] do
        assert body =~ "Hello eric,"
        assert body =~ "has been created on your Hex.pm account."
      end
    end

    test "key leaked mail styles its links and names the place it was found" do
      email =
        Emails.key_leaked(build(:user), %Hexpm.Accounts.Key{name: "ci"}, "https://github.com/a/b")

      document = LazyHTML.from_document(email.html_body)

      for {"a", attrs, _children} <- LazyHTML.to_tree(LazyHTML.query(document, "p a")) do
        assert Map.new(attrs)["style"] =~ "color: #0f59d8"
      end

      assert email.text_body =~ "Key Found in a Public Repository\n\nHello "
      assert email.text_body =~ "It was found at https://github.com/a/b."
      assert email.text_body =~ "If you have any questions, contact support at support@hex.pm."
      assert unbold(email.html_body) =~ ~s(the Hex.pm key ci in a public repository)
    end
  end

  describe "account notices" do
    test "say two-factor authentication and put the heading before the greeting" do
      user = build(:user, username: "eric")

      for email <- [
            Emails.tfa_enabled(user),
            Emails.tfa_disabled(user),
            Emails.tfa_rotate_recovery_codes(user),
            Emails.password_changed(user)
          ] do
        refute email.subject =~ "TFA"
        refute email.text_body =~ "TFA"
        assert email.text_body =~ ~r/\A[A-Z][A-Za-z -]+\n\nHello eric,\n\n/
      end

      assert Emails.tfa_enabled(user).subject ==
               "Hex.pm - Two-factor authentication was enabled on your account"
    end

    test "the recovery completed notice doesn't assume the reader made the change" do
      recovery = %{
        organization: %Organization{name: "acme"},
        user: build(:user, username: "eric"),
        old_admin: nil
      }

      email = Emails.organization_recovery_completed(recovery, ["admin@example.com"])

      refute email.text_body =~ "perform this change"

      assert email.text_body =~
               "If you didn't expect this, contact support immediately at support@hex.pm."
    end

    test "password reset mails link with the same instruction as other mails" do
      user = build(:user)

      assert Emails.password_reset_request(user, %{key: "abc", email: "user@example.com"}).text_body =~
               "You can choose a new password by following this link:\n\nhttp"

      email = Emails.security_password_reset(user, %{key: "abc", email: "user@example.com"})
      assert email.text_body =~ "Please set a new password by following this link:\n\nhttp"
      assert email.text_body =~ "reset by the Hex.pm team"
    end
  end

  test "text parts start with the heading" do
    user = build(:user)

    for email <- [
          Emails.verification(user, build(:email, verification_key: "abc")),
          Emails.password_reset_request(user, %{key: "abc", email: "user@example.com"}),
          Emails.security_password_reset(user, %{key: "abc", email: "user@example.com"}),
          Emails.account_deletion_request(user, %{key: "abc"}),
          Emails.password_changed(user),
          Emails.email_domain_lapsed(user, [build(:email)], [%{build(:email) | user: user}]),
          package_published_email()
        ] do
      assert email.text_body =~ ~r/\A[A-Z]/
    end
  end

  describe "organization membership mails" do
    test "an added member is told they were added, with links inline" do
      email = Emails.organization_invite(%Organization{name: "acme"}, build(:user))

      assert email.text_body =~ "Added to Organization\n\n"
      assert email.html_body =~ "Added to Organization"
      refute email.html_body =~ "Organization Invitation"
      refute email.html_body =~ "<strong>acme</strong>"
      refute email.text_body =~ "[0]"
      assert email.text_body =~ "Go check out the organization at http"
    end

    test "an invitation by email names the Hex.pm account" do
      invitation = %OrganizationInvitation{
        email: "invitee@example.com",
        role: "read",
        raw_token: "abc",
        expires_at: ~U[2026-10-01 00:00:00.000000Z],
        organization: %Organization{name: "acme"}
      }

      assert Emails.organization_invitation(invitation).text_body =~
               "Organization Invitation\n\n"

      assert Emails.organization_invitation(invitation).text_body =~
               "the Hex.pm account you are signed in as"
    end

    test "SSO seat notices link the support address" do
      email = Emails.sso_seats("acme", "seat_limit_unknown", "login", ["admin@example.com"])
      assert email.html_body =~ ~s(href="mailto:support@hex.pm")
    end

    test "SSO notices leave the organization name plain" do
      email = Emails.sso_identity_linked("acme", "eric", ["primary@example.com"])
      refute email.html_body =~ "<strong>acme</strong>"
      assert email.text_body =~ "Hello eric,"
    end
  end

  describe "links" do
    test "Common.link emits anchors with explicit styles" do
      html = Common.link("https://example.com", "click", :html)

      assert html =~ ~s(href="https://example.com")
      assert html =~ "color: #0f59d8"
      assert html =~ "text-decoration: none"
    end

    test "helpers returning html render as html instead of escaped text" do
      emails = [
        Emails.password_reset_request(build(:user), %{key: "abc", email: "user@example.com"}),
        Emails.security_password_reset(build(:user), %{key: "abc", email: "user@example.com"})
      ]

      for email <- emails do
        refute email.html_body =~ "&lt;a"
      end
    end

    test "action urls are shown once" do
      user = build(:user)

      invitation = %OrganizationInvitation{
        email: "invitee@example.com",
        role: "read",
        raw_token: "abc",
        expires_at: ~U[2026-10-01 00:00:00.000000Z],
        organization: %Organization{name: "acme"}
      }

      emails = [
        {Emails.verification(user, build(:email, verification_key: "abc")), "/email/verify?"},
        {Emails.organization_invitation(invitation), "/invites?"},
        {Emails.password_reset_request(user, %{key: "abc", email: "user@example.com"}),
         "/password/new?"},
        {Emails.security_password_reset(user, %{key: "abc", email: "user@example.com"}),
         "/password/new?"}
      ]

      for {email, path} <- emails do
        text = email.html_body |> LazyHTML.from_document() |> LazyHTML.text()
        assert text |> String.split(path) |> length() == 2
      end
    end
  end

  describe "staged publishing emails" do
    test "the staged release email emphasizes the package name" do
      staged = %Hexpm.Repository.StagedRelease{
        name: "decimal",
        version: "2.0.0",
        kind: "release",
        repository: %Hexpm.Repository.Repository{name: "hexpm"},
        credential_name: "release-ci",
        expires_at: ~U[2026-11-06 11:37:00.000000Z]
      }

      email = Emails.staged_release([build(:user)], staged, :staged)

      assert email.html_body =~ "Release Staged for Approval"
      assert email.html_body =~ "<strong>decimal</strong> v2.0.0 (release) was staged."
      assert email.text_body =~ "decimal v2.0.0 (release) was staged."
      assert email.text_body =~ "Expires November 6, 2026 at 11:37 UTC."
    end

    test "the staged release email links to the review page for its kind" do
      for {kind, suffix} <- [{"release", ""}, {"docs", "/docs"}] do
        staged = %Hexpm.Repository.StagedRelease{
          name: "decimal",
          version: "2.0.0",
          kind: kind,
          repository: %Hexpm.Repository.Repository{name: "acme"},
          credential_name: "release-ci",
          expires_at: ~U[2026-11-06 11:37:00.000000Z]
        }

        url =
          HexpmWeb.EmailView.email_url("/dashboard/staged-releases/acme/decimal/2.0.0#{suffix}")

        email = Emails.staged_release([build(:user)], staged, :staged)

        assert email.subject ==
                 "Hex.pm - #{if kind == "docs", do: "Documentation of package", else: "Package"} " <>
                   "acme / decimal v2.0.0 was staged for approval"

        assert email.text_body =~ "Review staged release: #{url}\n"
        assert email.html_body =~ ~s(href="#{url}")
        assert email.html_body =~ ~s(>#{url}</a>)
      end
    end

    test "the staged release email builds without endpoint runtime state" do
      endpoint_key = {Phoenix.Endpoint, HexpmWeb.Endpoint}
      endpoint_state = :persistent_term.get(endpoint_key)
      :persistent_term.erase(endpoint_key)

      on_exit(fn -> :persistent_term.put(endpoint_key, endpoint_state) end)

      for {kind, suffix} <- [{"release", ""}, {"docs", "/docs"}] do
        staged = %Hexpm.Repository.StagedRelease{
          name: "decimal",
          version: "2.0.0",
          kind: kind,
          repository: %Hexpm.Repository.Repository{name: "acme"},
          credential_name: "release-ci",
          expires_at: ~U[2026-11-06 11:37:00.000000Z]
        }

        email = Emails.staged_release([build(:user)], staged, :expired)

        assert email.text_body =~
                 "http://localhost:5000/dashboard/staged-releases/acme/decimal/2.0.0#{suffix}\n"
      end
    end

    test "the disabled approval email emphasizes the package name" do
      package =
        build(:package, name: "decimal", repository: %Hexpm.Repository.Repository{name: "hexpm"})

      email = Emails.staged_publishing_disabled([build(:user)], package)

      assert email.html_body =~ "disabled for package <strong>decimal</strong>."
      assert email.text_body =~ "disabled for package decimal."
    end
  end

  defp trusted(names), do: Enum.map(names, &%TrustedRepository{name: &1, id: "67890"})
end
