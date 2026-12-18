defmodule HexpmWeb.PackageOwnerControllerTest do
  use HexpmWeb.ConnCase, async: true

  alias Hexpm.Repository.Owners
  alias Hexpm.WorkloadIdentities.TrustedRepository

  setup do
    full_owner = insert(:user)
    maintainer = insert(:user)
    non_owner = insert(:user)

    package =
      insert(:package,
        package_owners: [
          build(:package_owner, user: full_owner, level: "full"),
          build(:package_owner, user: maintainer, level: "maintainer")
        ]
      )

    package = Hexpm.Repo.preload(package, :repository)
    %{full_owner: full_owner, maintainer: maintainer, non_owner: non_owner, package: package}
  end

  defp organization_package do
    organization = insert(:organization)
    insert(:repository, organization: organization, name: organization.name)
    maintainer = insert(:user)

    package =
      insert(:package,
        repository_id: 1,
        package_owners: [
          build(:package_owner, user: organization.user, level: "full"),
          build(:package_owner, user: maintainer, level: "maintainer")
        ]
      )

    %{organization: organization, package: package, maintainer: maintainer}
  end

  defp controls(document) do
    %{
      add: document |> LazyHTML.query("#add-owner-form") |> Enum.count(),
      edit: document |> LazyHTML.query(~s(button[aria-label^="Edit role for"])) |> Enum.count(),
      remove: document |> LazyHTML.query(~s(form[id^="remove-form-"])) |> Enum.count()
    }
  end

  defp links(document, selector) do
    document
    |> LazyHTML.query(selector)
    |> Enum.map(fn link ->
      {
        link |> LazyHTML.text(separator: " ") |> String.replace(~r/\s+/, " ") |> String.trim(),
        link |> LazyHTML.attribute("href") |> List.first(),
        link |> LazyHTML.attribute("aria-current") |> List.first()
      }
    end)
  end

  describe "GET /packages/:name/owners" do
    test "full owner sees management page", %{full_owner: full_owner, package: package} do
      conn =
        build_conn()
        |> test_login(full_owner)
        |> get("/packages/#{package.name}/owners")

      body = html_response(conn, 200)
      assert body =~ "Current owners"
      refute body =~ "workload identities, so anyone who can run"
    end

    test "is a Settings section with a section nav in place of the sidebar", %{
      full_owner: full_owner,
      package: package
    } do
      insert(:release, package: package, meta: build(:release_metadata, app: package.name))

      document =
        build_conn()
        |> test_login(full_owner)
        |> get("/packages/#{package.name}/owners")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert links(document, "#package-tabs a") |> List.last() ==
               {"Settings", "/packages/#{package.name}/owners", nil}

      assert links(document, "#package-settings-nav a") == [
               {"Owners", "/packages/#{package.name}/owners", "page"},
               {"Staged publishing NEW", "/packages/#{package.name}/staged-publishing", nil},
               {"Workload identities NEW", "/packages/#{package.name}/workload-identities", nil}
             ]

      assert document |> LazyHTML.query("#checksum-snippet") |> Enum.empty?()

      assert links(document, ".package-tabs-mobile-menu a") |> Enum.take(-4) == [
               {"Settings", "/packages/#{package.name}/owners", nil},
               {"Owners", "/packages/#{package.name}/owners", nil},
               {"Staged publishing", "/packages/#{package.name}/staged-publishing", nil},
               {"Workload identities", "/packages/#{package.name}/workload-identities", nil}
             ]

      assert document
             |> LazyHTML.query(".package-tabs-mobile-trigger")
             |> LazyHTML.text(separator: " ") =~ "Owners"
    end

    test "the remove dialog says the package's workload identities stay", %{
      full_owner: full_owner,
      package: package
    } do
      insert(:workload_identity,
        package: package,
        repositories: [
          %TrustedRepository{name: "acme/widget", id: "22"},
          %TrustedRepository{name: "acme/gadget", id: "33"}
        ],
        workflow: "release.yml"
      )

      body =
        build_conn()
        |> test_login(full_owner)
        |> get("/packages/#{package.name}/owners")
        |> html_response(200)

      assert body =~
               ~s(Removing an owner doesn't change <strong class="font-semibold">#{package.name}</strong>'s workload identities)

      assert body =~ "acme/widget, acme/gadget (release.yml)"
      assert body =~ ~s(href="/packages/#{package.name}/workload-identities")
    end

    test "the remove dialog for an organization lists the workload identities that stop publishing",
         %{full_owner: full_owner, package: package} do
      organization = insert(:organization)
      insert(:package_owner, package: package, user: organization.user, level: "full")

      insert(:organization_workload_identity,
        organization: organization,
        role: "write",
        repositories: [%TrustedRepository{name: "acme/widget", id: "22"}],
        workflow: "release.yml",
        covers_public: true
      )

      insert(:organization_workload_identity,
        organization: organization,
        role: "write",
        repositories: [%TrustedRepository{name: "acme/gadget", id: "33"}],
        workflow: "other.yml",
        covers_public: true,
        public_packages: ["other_package"]
      )

      document =
        build_conn()
        |> test_login(full_owner)
        |> get("/packages/#{package.name}/owners")
        |> html_response(200)
        |> LazyHTML.from_document()

      organization_dialog =
        document
        |> LazyHTML.query("#remove-owner-#{organization.user.id}")
        |> LazyHTML.text(separator: " ")
        |> String.replace(~r/\s+/, " ")

      assert organization_dialog =~
               "These workload identities of #{organization.name} publish #{package.name}"

      assert organization_dialog =~ "acme/widget (release.yml)"
      refute organization_dialog =~ "acme/gadget"

      user_dialog =
        document
        |> LazyHTML.query("#remove-owner-#{full_owner.id}")
        |> LazyHTML.text(separator: " ")

      refute user_dialog =~ "acme/widget"
    end

    test "an organization admin who owns nothing directly manages the owners" do
      %{organization: organization, package: package} = organization_package()
      admin = insert(:user)
      insert(:organization_user, organization: organization, user: admin, role: "admin")

      document =
        build_conn()
        |> test_login(admin)
        |> get("/packages/#{package.name}/owners")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert controls(document) == %{add: 1, edit: 1, remove: 2}
      assert document |> LazyHTML.query("#edit-role-#{organization.user.id}") |> Enum.empty?()
      refute LazyHTML.text(document) =~ "Only full owners and organization admins"
    end

    test "members of an organization that owns the package see the owners without the controls" do
      %{organization: organization, package: package, maintainer: maintainer} =
        organization_package()

      for role <- ["read", "write"] do
        member = insert(:user)
        insert(:organization_user, organization: organization, user: member, role: role)

        document =
          build_conn()
          |> test_login(member)
          |> get("/packages/#{package.name}/owners")
          |> html_response(200)
          |> LazyHTML.from_document()

        assert LazyHTML.text(document) =~ maintainer.username
        assert controls(document) == %{add: 0, edit: 0, remove: 0}

        assert LazyHTML.text(document) =~
                 "Only full owners and organization admins can add, change and remove owners."
      end
    end

    test "a member of the public repository's organization is forbidden", %{package: package} do
      member = insert(:user)

      insert(:organization_user,
        organization: Hexpm.Repo.get!(Hexpm.Accounts.Organization, 1),
        user: member,
        role: "read"
      )

      conn =
        build_conn()
        |> test_login(member)
        |> get("/packages/#{package.name}/owners")

      assert conn.status == 403
    end

    test "uses selector-safe modal IDs for owners with dots in their usernames", %{
      full_owner: full_owner,
      package: package
    } do
      owner = insert(:user, username: "owner.with.dots")
      insert(:package_owner, package: package, user: owner, level: "maintainer")

      html =
        build_conn()
        |> test_login(full_owner)
        |> get("/packages/#{package.name}/owners")
        |> html_response(200)

      document = LazyHTML.from_document(html)
      edit_modal_id = "edit-role-#{owner.id}"
      remove_modal_id = "remove-owner-#{owner.id}"

      assert [_edit_modal] = LazyHTML.query(document, "##{edit_modal_id}") |> Enum.to_list()
      assert [_remove_modal] = LazyHTML.query(document, "##{remove_modal_id}") |> Enum.to_list()
      assert [_role_form] = LazyHTML.query(document, "#role-form-#{owner.id}") |> Enum.to_list()

      assert [_role_select] =
               LazyHTML.query(document, "#role-select-#{owner.id}") |> Enum.to_list()

      assert [_remove_form] =
               LazyHTML.query(document, "#remove-form-#{owner.id}") |> Enum.to_list()

      assert [edit_button] =
               LazyHTML.query(document, ~s(button[aria-label="Edit role for owner.with.dots"]))
               |> Enum.to_list()

      assert LazyHTML.attribute(edit_button, "phx-click")
             |> List.first()
             |> String.contains?("##{edit_modal_id}")

      assert [remove_button] =
               LazyHTML.query(document, ~s(button[aria-label="Remove owner.with.dots"]))
               |> Enum.to_list()

      assert LazyHTML.attribute(remove_button, "phx-click")
             |> List.first()
             |> String.contains?("##{remove_modal_id}")
    end

    test "redirects to /sudo when no sudo mode", %{full_owner: full_owner, package: package} do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: false)
        |> get("/packages/#{package.name}/owners")

      assert redirected_to(conn) =~ "/sudo"
    end

    test "shows a maintainer the owners without the controls", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      document =
        build_conn()
        |> test_login(maintainer)
        |> get("/packages/#{package.name}/owners")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert LazyHTML.text(document) =~ full_owner.username
      assert controls(document) == %{add: 0, edit: 0, remove: 0}

      assert LazyHTML.text(document) =~
               "Only full owners and organization admins can add, change and remove owners."
    end

    test "non-owner is forbidden", %{non_owner: non_owner, package: package} do
      conn =
        build_conn()
        |> test_login(non_owner)
        |> get("/packages/#{package.name}/owners")

      assert conn.status == 403
    end

    test "requires login", %{package: package} do
      conn = get(build_conn(), "/packages/#{package.name}/owners")
      assert redirected_to(conn) =~ "/login"
    end
  end

  test "an organization member who isn't an admin can't change the owners", %{
    non_owner: non_owner
  } do
    %{organization: organization, package: package, maintainer: maintainer} =
      organization_package()

    member = insert(:user)
    insert(:organization_user, organization: organization, user: member, role: "write")
    conn = test_login(build_conn(), member, sudo: true)

    added = post(conn, "/packages/#{package.name}/owners", %{"username" => non_owner.username})

    changed =
      put(conn, "/packages/#{package.name}/owners/#{maintainer.username}", %{"level" => "full"})

    removed = delete(conn, "/packages/#{package.name}/owners/#{maintainer.username}")

    assert added.status == 403
    assert changed.status == 403
    assert removed.status == 403
    refute Owners.get(package, non_owner)
    assert Owners.get(package, maintainer).level == "maintainer"
  end

  describe "POST /packages/:name/owners (direct add)" do
    test "full owner with sudo adds user by username", %{
      full_owner: full_owner,
      non_owner: non_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{"username" => non_owner.username})

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "added as owner"
      assert Owners.get(package, non_owner)
    end

    test "redirects to /sudo when no sudo mode", %{
      full_owner: full_owner,
      non_owner: non_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: false)
        |> post("/packages/#{package.name}/owners", %{"username" => non_owner.username})

      assert redirected_to(conn) =~ "/sudo"
    end

    test "shows error flash for unknown user", %{full_owner: full_owner, package: package} do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{"username" => "nobody_exists_here"})

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "not found"
    end

    test "shows error flash for user whose primary email is unverified", %{
      full_owner: full_owner,
      package: package
    } do
      unverified = insert(:user, emails: [build(:email, verified_at: nil)])

      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{"username" => unverified.username})

      assert redirected_to(conn) == "/packages/#{package.name}/owners"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "#{unverified.username} has not verified their primary email."

      refute Owners.get(package, unverified)
    end

    test "is forbidden for maintainer even with sudo", %{
      maintainer: maintainer,
      non_owner: non_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(maintainer, sudo: true)
        |> post("/packages/#{package.name}/owners", %{"username" => non_owner.username})

      assert conn.status == 403
    end

    test "shows error when re-adding the last full owner with lower level", %{
      full_owner: full_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{
          "username" => full_owner.username,
          "level" => "maintainer"
        })

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "last full owner"
      assert Owners.get(package, full_owner).level == "full"
    end
  end

  describe "POST /packages/:name/owners (transfer)" do
    test "transfers the package to the organization the form confirmed", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      organization = insert(:organization)

      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{
          "username" => organization.name,
          "transfer_to" => organization.name,
          "package_name" => package.name
        })

      assert redirected_to(conn) == "/packages/#{package.name}"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "#{package.name} transferred to #{organization.name}."

      assert [%{user_id: user_id, level: "full"}] = Owners.all(package)
      assert user_id == organization.user.id
      refute Owners.get(package, full_owner)
      refute Owners.get(package, maintainer)
      assert Hexpm.Repo.get_by(Hexpm.Accounts.AuditLog, action: "owner.transfer")
    end

    test "transfers the package to a user the form confirmed as a full owner", %{
      full_owner: full_owner,
      maintainer: maintainer,
      non_owner: non_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{
          "username" => non_owner.username,
          "level" => "maintainer",
          "transfer" => "true",
          "transfer_to" => non_owner.username,
          "package_name" => package.name
        })

      assert redirected_to(conn) == "/packages/#{package.name}"

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "#{package.name} transferred to #{non_owner.username}."

      assert [%{user_id: user_id, level: "full"}] = Owners.all(package)
      assert user_id == non_owner.id
      refute Owners.get(package, full_owner)
      refute Owners.get(package, maintainer)
    end

    test "transferring to yourself removes the other owners", %{
      full_owner: full_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{
          "username" => full_owner.username,
          "transfer" => "true",
          "transfer_to" => full_owner.username,
          "package_name" => package.name
        })

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert [%{user_id: user_id, level: "full"}] = Owners.all(package)
      assert user_id == full_owner.id
    end

    test "an admin of the organization stays on the owners page", %{package: package} do
      organization = insert(:organization)
      admin = insert(:user)
      insert(:package_owner, package: package, user: admin, level: "full")
      insert(:organization_user, organization: organization, user: admin, role: "admin")

      conn =
        build_conn()
        |> test_login(admin, sudo: true)
        |> post("/packages/#{package.name}/owners", %{
          "username" => organization.name,
          "transfer_to" => organization.name,
          "package_name" => package.name
        })

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert [%{user_id: user_id}] = Owners.all(package)
      assert user_id == organization.user.id
    end

    test "refuses an organization without the transfer confirmation", %{
      full_owner: full_owner,
      package: package
    } do
      organization = insert(:organization)

      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{package.name}/owners", %{"username" => organization.name})

      assert redirected_to(conn) == "/packages/#{package.name}/owners"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Adding the organization #{organization.name} transfers #{package.name} to it. " <>
                 "Confirm the transfer to add it."

      assert length(Owners.all(package)) == 2
      refute Owners.get(package, organization.user)
    end

    test "refuses a transfer without the package name typed", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      organization = insert(:organization)

      for params <- [%{}, %{"package_name" => "#{package.name}x"}] do
        conn =
          build_conn()
          |> test_login(full_owner, sudo: true)
          |> post(
            "/packages/#{package.name}/owners",
            Map.merge(params, %{
              "username" => organization.name,
              "transfer_to" => organization.name
            })
          )

        assert redirected_to(conn) == "/packages/#{package.name}/owners"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                 "Type #{package.name} to confirm the transfer."
      end

      assert Owners.get(package, full_owner).level == "full"
      assert Owners.get(package, maintainer).level == "maintainer"
      refute Owners.get(package, organization.user)
    end

    # Each request is what the form posts when it's submitted between an edit
    # and the form updating: the username changed after an organization's
    # transfer warning, Transfer ownership unticked, and Transfer ownership
    # ticked.
    test "refuses a form submitted before it caught up with an edit", %{
      full_owner: full_owner,
      maintainer: maintainer,
      non_owner: non_owner,
      package: package
    } do
      organization = insert(:organization)

      for params <- [
            %{"transfer_to" => organization.name},
            %{"transfer_to" => non_owner.username},
            %{"transfer" => "true", "level" => "maintainer"}
          ] do
        conn =
          build_conn()
          |> test_login(full_owner, sudo: true)
          |> post(
            "/packages/#{package.name}/owners",
            Map.put(params, "username", non_owner.username)
          )

        assert redirected_to(conn) == "/packages/#{package.name}/owners"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                 "The form was submitted before it finished updating. Check it and submit it again."
      end

      assert Owners.get(package, full_owner).level == "full"
      assert Owners.get(package, maintainer).level == "maintainer"
      refute Owners.get(package, non_owner)
      refute Hexpm.Repo.get_by(Hexpm.Accounts.AuditLog, action: "owner.transfer")
    end
  end

  describe "PUT /packages/:name/owners/:username (role change)" do
    test "full owner with sudo changes role", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> put("/packages/#{package.name}/owners/#{maintainer.username}", %{"level" => "full"})

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "full"
      updated_owner = Owners.get(package, maintainer)
      assert updated_owner.level == "full"
    end

    test "redirects to /sudo when no sudo mode", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: false)
        |> put("/packages/#{package.name}/owners/#{maintainer.username}", %{"level" => "full"})

      assert redirected_to(conn) =~ "/sudo"
    end

    test "cannot demote the last full owner", %{full_owner: full_owner, package: package} do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> put("/packages/#{package.name}/owners/#{full_owner.username}", %{
          "level" => "maintainer"
        })

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "last full owner"
      # Confirm full_owner is still full
      assert Owners.get(package, full_owner).level == "full"
    end

    test "can demote a full owner when another full owner exists", %{package: package} do
      second_full = insert(:user)

      insert(:package_owner, package: package, user: second_full, level: "full")

      full_owner = insert(:user)
      insert(:package_owner, package: package, user: full_owner, level: "full")

      conn =
        build_conn()
        |> test_login(second_full, sudo: true)
        |> put("/packages/#{package.name}/owners/#{full_owner.username}", %{
          "level" => "maintainer"
        })

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "maintainer"
      assert Owners.get(package, full_owner).level == "maintainer"
    end

    test "self-demote redirects to package page", %{package: package} do
      second_full = insert(:user)
      insert(:package_owner, package: package, user: second_full, level: "full")

      conn =
        build_conn()
        |> test_login(second_full, sudo: true)
        |> put("/packages/#{package.name}/owners/#{second_full.username}", %{
          "level" => "maintainer"
        })

      assert redirected_to(conn) == "/packages/#{package.name}"
      assert Owners.get(package, second_full).level == "maintainer"
    end

    test "is forbidden for maintainer even with sudo", %{
      maintainer: maintainer,
      full_owner: full_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(maintainer, sudo: true)
        |> put("/packages/#{package.name}/owners/#{full_owner.username}", %{
          "level" => "maintainer"
        })

      assert conn.status == 403
    end

    test "refuses to demote an organization", %{full_owner: full_owner, package: package} do
      organization = insert(:organization)
      insert(:package_owner, package: package, user: organization.user, level: "full")

      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> put("/packages/#{package.name}/owners/#{organization.name}", %{
          "level" => "maintainer"
        })

      assert redirected_to(conn) == "/packages/#{package.name}/owners"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Organizations can only be full owners."

      assert Owners.get(package, organization.user).level == "full"
    end
  end

  describe "DELETE /packages/:name/owners/:username" do
    test "full owner with sudo removes user", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> delete("/packages/#{package.name}/owners/#{maintainer.username}")

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "removed"
      assert is_nil(Owners.get(package, maintainer))
    end

    test "cannot remove the last owner", _context do
      sole_owner = insert(:user)

      sole_package =
        insert(:package, package_owners: [build(:package_owner, user: sole_owner, level: "full")])

      sole_package = Hexpm.Repo.preload(sole_package, :repository)

      conn =
        build_conn()
        |> test_login(sole_owner, sudo: true)
        |> delete("/packages/#{sole_package.name}/owners/#{sole_owner.username}")

      assert redirected_to(conn) == "/packages/#{sole_package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "last owner"
    end

    test "cannot remove the last full owner when only maintainers remain", %{
      full_owner: full_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> delete("/packages/#{package.name}/owners/#{full_owner.username}")

      assert redirected_to(conn) == "/packages/#{package.name}/owners"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "last full owner"
      assert Owners.get(package, full_owner)
    end

    test "self-removal redirects to package page", %{package: package} do
      second_full = insert(:user)
      insert(:package_owner, package: package, user: second_full, level: "full")

      conn =
        build_conn()
        |> test_login(second_full, sudo: true)
        |> delete("/packages/#{package.name}/owners/#{second_full.username}")

      assert redirected_to(conn) == "/packages/#{package.name}"
      assert is_nil(Owners.get(package, second_full))
    end

    test "redirects to /sudo when no sudo mode", %{
      full_owner: full_owner,
      maintainer: maintainer,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner, sudo: false)
        |> delete("/packages/#{package.name}/owners/#{maintainer.username}")

      assert redirected_to(conn) =~ "/sudo"
    end
  end

  describe "private repository routes" do
    setup do
      org_user = insert(:user)
      organization = insert(:organization, user: org_user)
      repository = insert(:repository, organization: organization)

      full_owner = insert(:user)
      insert(:organization_user, organization: organization, user: full_owner, role: "admin")

      package =
        insert(:package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: full_owner, level: "full")]
        )

      package = Hexpm.Repo.preload(package, :repository)

      %{
        organization: organization,
        repository: repository,
        full_owner: full_owner,
        package: package
      }
    end

    test "full owner can view management page on private repo", %{
      repository: repository,
      full_owner: full_owner,
      package: package
    } do
      conn =
        build_conn()
        |> test_login(full_owner)
        |> get("/packages/#{repository.name}/#{package.name}/owners")

      assert html_response(conn, 200) =~ "Current owners"
    end

    test "answers an outsider the same for a package that exists and one that does not", %{
      repository: repository,
      package: package
    } do
      outsider = insert(:user)

      existing =
        build_conn()
        |> test_login(outsider)
        |> get("/packages/#{repository.name}/#{package.name}/owners")

      missing =
        build_conn()
        |> test_login(outsider)
        |> get("/packages/#{repository.name}/no-such-package/owners")

      assert existing.status == 404
      assert missing.status == 404

      # Against the error text rather than the whole page: the search filter
      # cheatsheet in the nav names real packages, so a generated name that
      # happens to be one of them would fail a bare match on the full body for
      # a reason that has nothing to do with the response.
      refute error_message(response(existing, 404)) =~ package.name
    end

    test "answers an outsider the same for a repository that does not exist", %{package: package} do
      outsider = insert(:user)

      conn =
        build_conn()
        |> test_login(outsider)
        |> get("/packages/no-such-organization/#{package.name}/owners")

      assert conn.status == 404
    end

    test "can't be transferred, also to a member", %{
      organization: organization,
      repository: repository,
      full_owner: full_owner,
      package: package
    } do
      member = insert(:user)
      insert(:organization_user, organization: organization, user: member, role: "read")

      conn =
        build_conn()
        |> test_login(full_owner, sudo: true)
        |> post("/packages/#{repository.name}/#{package.name}/owners", %{
          "username" => member.username,
          "transfer" => "true",
          "transfer_to" => member.username,
          "package_name" => package.name
        })

      assert redirected_to(conn) == "/packages/#{repository.name}/#{package.name}/owners"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "#{package.name} is part of the #{repository.name} organization, " <>
                 "so it can't be transferred."

      assert [%{user_id: user_id}] = Owners.all(package)
      assert user_id == full_owner.id
    end

    test "an organization admin who owns nothing directly manages the owners", %{
      organization: organization,
      repository: repository,
      package: package
    } do
      admin = insert(:user)
      insert(:organization_user, organization: organization, user: admin, role: "admin")

      document =
        build_conn()
        |> test_login(admin)
        |> get("/packages/#{repository.name}/#{package.name}/owners")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert controls(document).add == 1
    end

    test "shows a member who is not an owner the owners without the controls", %{
      organization: organization,
      repository: repository,
      full_owner: full_owner,
      package: package
    } do
      member = insert(:user)
      insert(:organization_user, organization: organization, user: member, role: "read")

      document =
        build_conn()
        |> test_login(member)
        |> get("/packages/#{repository.name}/#{package.name}/owners")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert LazyHTML.text(document) =~ full_owner.username
      assert controls(document) == %{add: 0, edit: 0, remove: 0}

      assert LazyHTML.text(document) =~
               "Only full owners and organization admins can add, change and remove owners."
    end
  end

  defp error_message(body) do
    document = LazyHTML.from_document(body)
    document |> LazyHTML.query(".text-h4") |> LazyHTML.text()
  end
end
