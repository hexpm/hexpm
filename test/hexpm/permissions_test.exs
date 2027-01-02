defmodule Hexpm.PermissionsTest do
  use Hexpm.DataCase, async: true

  alias Hexpm.Permissions
  alias Hexpm.OAuth.Token
  alias Hexpm.Repository.Package

  describe "validate_scopes/1" do
    test "accepts valid simple scopes" do
      assert :ok = Permissions.validate_scopes(["api"])
      assert :ok = Permissions.validate_scopes(["api:read"])
      assert :ok = Permissions.validate_scopes(["api:write"])
      assert :ok = Permissions.validate_scopes(["repositories"])
    end

    test "accepts valid resource-specific scopes" do
      assert :ok = Permissions.validate_scopes(["package:hexpm/decimal"])
      assert :ok = Permissions.validate_scopes(["repository:acme"])
      assert :ok = Permissions.validate_scopes(["package:myorg/mypackage"])
      assert :ok = Permissions.validate_scopes(["docs:hexpm"])
    end

    test "rejects invalid scopes" do
      assert {:error, _} = Permissions.validate_scopes(["invalid"])
      assert {:error, _} = Permissions.validate_scopes(["api:invalid"])
      assert {:error, _} = Permissions.validate_scopes(["unknown:resource"])

      # package, repository, and docs require resources
      assert {:error, _} = Permissions.validate_scopes(["package"])
      assert {:error, _} = Permissions.validate_scopes(["repository"])
      assert {:error, _} = Permissions.validate_scopes(["docs"])
    end

    test "rejects a resource that is not the shape its scope takes" do
      # A package scope names one package in one organization, and everything
      # else names an organization.
      for scope <- ["package:decimal", "package:hexpm/decimal/1.0.0", "package:hexpm/"] do
        assert {:error, _} = Permissions.validate_scopes([scope])
      end

      for scope <- ["package:", "repository:", "docs:"] do
        assert {:error, _} = Permissions.validate_scopes([scope])
      end
    end

    test "rejects a scope containing whitespace" do
      for whitespace <- [
            "\t",
            "\n",
            "\r",
            "\v",
            "\f",
            " ",
            "\u0085",
            "\u00A0",
            "\u2028",
            "\u3000"
          ] do
        assert {:error, _} =
                 Permissions.validate_scopes(["package:acme/x#{whitespace}repository:victim"])

        assert {:error, _} = Permissions.validate_scopes(["repository:acme#{whitespace}"])
        assert {:error, _} = Permissions.validate_scopes(["api#{whitespace}"])
      end
    end

    test "accepts mixed valid scopes" do
      assert :ok =
               Permissions.validate_scopes([
                 "api:read",
                 "package:hexpm/decimal",
                 "repository:acme",
                 "repositories"
               ])
    end
  end

  describe "expand_api_scope/1" do
    test "expands full api scope into read and write scopes" do
      assert Permissions.expand_api_scope(["api", "repositories"]) == [
               "api:read",
               "api:write",
               "repositories"
             ]
    end

    test "keeps explicit api scopes without duplicates" do
      assert Permissions.expand_api_scope(["api:read", "api"]) == ["api:read", "api:write"]
    end
  end

  describe "resource-specific package scopes" do
    setup do
      repository = %{name: "hexpm"}
      package = %Package{name: "decimal", repository: repository}
      {:ok, package: package}
    end

    test "package:hexpm/decimal scope only allows access to specific package", %{package: package} do
      token = %Token{scopes: ["package:hexpm/decimal"]}

      # Should allow access to the specific package
      assert Permissions.verify_access?(token, "package", package)

      # Should not allow access to other packages
      other_package = %Package{name: "poison", repository: %{name: "hexpm"}}
      refute Permissions.verify_access?(token, "package", other_package)

      # Should not allow access to packages in other orgs
      org_package = %Package{name: "decimal", repository: %{name: "myorg"}}
      refute Permissions.verify_access?(token, "package", org_package)

      # Should not grant API access
      refute Permissions.verify_access?(token, "api", "read")
      refute Permissions.verify_access?(token, "api", "write")
    end

    test "a package scope of another shape reaches nothing", %{package: package} do
      for scope <- ["package:decimal", "package:hexpm/decimal/1.0.0"] do
        refute Permissions.verify_access?(%Token{scopes: [scope]}, "package", package)
      end
    end

    test "multiple package scopes grant access to multiple packages", %{package: package} do
      token = %Token{scopes: ["package:hexpm/decimal", "package:hexpm/poison"]}

      # Should allow access to both specified packages
      assert Permissions.verify_access?(token, "package", package)

      poison_package = %Package{name: "poison", repository: %{name: "hexpm"}}
      assert Permissions.verify_access?(token, "package", poison_package)

      # Should not allow access to other packages
      other_package = %Package{name: "phoenix", repository: %{name: "hexpm"}}
      refute Permissions.verify_access?(token, "package", other_package)
    end
  end

  describe "resource-specific repository scopes" do
    test "repository:acme scope only allows access to specific repository" do
      token = %Token{scopes: ["repository:acme"]}

      # Should allow access to the specific repository
      assert Permissions.verify_access?(token, "repository", "acme")

      # Should not allow access to other repositories
      refute Permissions.verify_access?(token, "repository", "other")

      # Should not grant repositories access
      refute Permissions.verify_access?(token, "repositories", nil)
    end

    test "repositories scope allows access to all repositories" do
      token = %Token{scopes: ["repositories"]}

      # Should allow access to any repository
      assert Permissions.verify_access?(token, "repository", "acme")
      assert Permissions.verify_access?(token, "repository", "other")
      assert Permissions.verify_access?(token, "repositories", nil)
    end

    test "multiple repository scopes grant access to multiple repositories" do
      token = %Token{scopes: ["repository:acme", "repository:beta"]}

      # Should allow access to both specified repositories
      assert Permissions.verify_access?(token, "repository", "acme")
      assert Permissions.verify_access?(token, "repository", "beta")

      # Should not allow access to other repositories
      refute Permissions.verify_access?(token, "repository", "gamma")
    end
  end

  describe "scope_to_permission and permission_to_scope conversions" do
    test "correctly converts resource-specific package scopes" do
      scope = "package:hexpm/decimal"
      perm = Permissions.scope_to_permission(scope)

      assert perm == %{domain: "package", resource: "hexpm/decimal"}
      assert Permissions.permission_to_scope(perm) == scope
    end

    test "correctly converts resource-specific repository scopes" do
      scope = "repository:acme"
      perm = Permissions.scope_to_permission(scope)

      assert perm == %{domain: "repository", resource: "acme"}
      assert Permissions.permission_to_scope(perm) == scope
    end

    test "correctly converts simple scopes" do
      assert Permissions.scope_to_permission("api") == %{domain: "api", resource: nil}

      assert Permissions.scope_to_permission("repositories") == %{
               domain: "repositories",
               resource: nil
             }
    end

    test "round-trip conversion preserves scope" do
      scopes = [
        "api",
        "api:read",
        "api:write",
        "package:hexpm/decimal",
        "repository:acme",
        "repositories"
      ]

      for scope <- scopes do
        perm = Permissions.scope_to_permission(scope)
        assert Permissions.permission_to_scope(perm) == scope
      end
    end
  end

  describe "permission_to_scopes/1" do
    test "full api permission grants all api scopes" do
      assert Permissions.permission_to_scopes(%{domain: "api", resource: nil}) ==
               ["api", "api:read", "api:write" | Permissions.capability_domains()]
    end

    test "api write permission grants write and read scopes" do
      assert Permissions.permission_to_scopes(%{domain: "api", resource: "write"}) ==
               ["api:write", "api:read" | Permissions.capability_domains()]
    end

    test "api read permission grants only read scope" do
      assert Permissions.permission_to_scopes(%{domain: "api", resource: "read"}) ==
               ["api:read"]
    end

    test "repository permission grants specific repository scope" do
      assert Permissions.permission_to_scopes(%{domain: "repository", resource: "acme"}) ==
               ["repository:acme"]
    end

    test "repositories permission grants all_repositories marker" do
      assert Permissions.permission_to_scopes(%{domain: "repositories", resource: nil}) ==
               [:all_repositories]
    end

    test "unknown permission grants no scopes" do
      assert Permissions.permission_to_scopes(%{domain: "package", resource: nil}) == []
    end
  end

  describe "verify_access? with KeyPermissions" do
    test "verifies repository permissions" do
      key = build(:key, permissions: [build(:key_permission, domain: "repositories")])
      refute Permissions.verify_access?(key, "api", "read")
      refute Permissions.verify_access?(key, "api", "write")
      assert Permissions.verify_access?(key, "repository", "foo")
      assert Permissions.verify_access?(key, "repositories", nil)

      key =
        build(:key, permissions: [build(:key_permission, domain: "repository", resource: "foo")])

      refute Permissions.verify_access?(key, "api", "read")
      refute Permissions.verify_access?(key, "api", "write")
      assert Permissions.verify_access?(key, "repository", "foo")
      refute Permissions.verify_access?(key, "repository", "bar")
      refute Permissions.verify_access?(key, "repositories", nil)
    end

    test "denies repository access for user-owned keys" do
      user = insert(:user)

      key =
        insert(:key, user: user, permissions: [build(:key_permission, domain: "repositories")])

      refute Permissions.verify_access?(key, "repository", "foo")
      refute Permissions.verify_access?(key, "repositories", nil)

      key =
        insert(:key,
          user: user,
          permissions: [
            build(:key_permission, domain: "api"),
            build(:key_permission, domain: "repository", resource: "foo")
          ]
        )

      refute Permissions.verify_access?(key, "repository", "foo")
      assert Permissions.verify_access?(key, "api", "read")

      organization = insert(:organization)

      key =
        insert(:key,
          organization: organization,
          permissions: [
            build(:key_permission, domain: "repository", resource: organization.name)
          ]
        )

      assert Permissions.verify_access?(key, "repository", organization.name)
    end

    test "verifies docs permissions" do
      key = build(:key, permissions: [build(:key_permission, domain: "docs", resource: "foo")])
      refute Permissions.verify_access?(key, "api", "read")
      refute Permissions.verify_access?(key, "api", "write")
      assert Permissions.verify_access?(key, "docs", "foo")
      refute Permissions.verify_access?(key, "docs", "bar")
      refute Permissions.verify_access?(key, "repositories", nil)
    end

    test "verifies OAuth docs scope permissions" do
      token = %Token{scopes: ["docs:myorg"]}

      # Should allow access to the specific organization's docs
      assert Permissions.verify_access?(token, "docs", "myorg")

      # Should not allow access to other organizations
      refute Permissions.verify_access?(token, "docs", "other-org")

      # Should not grant other permissions
      refute Permissions.verify_access?(token, "api", "read")
      refute Permissions.verify_access?(token, "api", "write")
      refute Permissions.verify_access?(token, "repositories", nil)
    end

    test "verifies multiple OAuth docs scopes" do
      token = %Token{scopes: ["docs:org1", "docs:org2"]}

      assert Permissions.verify_access?(token, "docs", "org1")
      assert Permissions.verify_access?(token, "docs", "org2")
      refute Permissions.verify_access?(token, "docs", "org3")
    end

    test "verifies api permissions" do
      key = build(:key, permissions: [build(:key_permission, domain: "api")])
      assert Permissions.verify_access?(key, "api", "read")
      assert Permissions.verify_access?(key, "api", "write")
      refute Permissions.verify_access?(key, "repository", "foo")
      refute Permissions.verify_access?(key, "repositories", nil)

      key = build(:key, permissions: [build(:key_permission, domain: "api", resource: "read")])
      assert Permissions.verify_access?(key, "api", "read")
      refute Permissions.verify_access?(key, "api", "write")
      refute Permissions.verify_access?(key, "repository", "foo")
      refute Permissions.verify_access?(key, "repositories", nil)

      key = build(:key, permissions: [build(:key_permission, domain: "api", resource: "write")])
      assert Permissions.verify_access?(key, "api", "read")
      assert Permissions.verify_access?(key, "api", "write")
      refute Permissions.verify_access?(key, "repository", "foo")
      refute Permissions.verify_access?(key, "repositories", nil)
    end
  end

  describe "expand_and_filter_organization_scopes/4" do
    test "expands repositories into the organizations the account belongs to" do
      user = insert(:user)
      organization = insert(:organization)
      insert(:organization_user, organization: organization, user: user)

      assert {scopes, []} =
               Permissions.expand_and_filter_organization_scopes(
                 user,
                 ["api:read", "repositories"],
                 nil
               )

      assert Enum.sort(scopes) ==
               Enum.sort(["api:read", "repository:hexpm", "repository:#{organization.name}"])
    end

    test "drops an organization scope the account is no longer a member of" do
      user = insert(:user)
      organization = insert(:organization)

      scopes = ["api:read", "repository:#{organization.name}", "docs:#{organization.name}"]

      # Granted while they were a member, and verified at the edge from the
      # token rather than from the database, so this is where it goes.
      assert Permissions.expand_and_filter_organization_scopes(user, scopes, nil) ==
               {["api:read"], []}
    end

    test "keeps an organization scope while the membership stands" do
      user = insert(:user)
      organization = insert(:organization)
      insert(:organization_user, organization: organization, user: user)

      scopes = ["api:read", "repository:#{organization.name}", "docs:#{organization.name}"]

      assert Permissions.expand_and_filter_organization_scopes(user, scopes, nil) == {scopes, []}
    end

    test "leaves an organization principal's own scopes alone" do
      organization = insert(:organization)
      scopes = ["repository:#{organization.name}", "docs:#{organization.name}"]

      assert Permissions.expand_and_filter_organization_scopes(organization, scopes, nil) ==
               {scopes, []}
    end
  end

  describe "scope_description/1" do
    test "provides descriptions for all basic scopes" do
      assert Permissions.scope_description("api") =~ "Complete access"
      assert Permissions.scope_description("api:read") =~ "Read-only access"
      assert Permissions.scope_description("api:write") =~ "Write access"
      assert Permissions.scope_description("repositories") =~ "private repositories"
      # package and docs are no longer simple scopes - they require resources
    end

    test "provides descriptions for resource-specific scopes" do
      assert Permissions.scope_description("package:hexpm/decimal") ==
               "Manage the hexpm/decimal package"

      assert Permissions.scope_description("repository:acme") ==
               "Access to the acme private repository"

      assert Permissions.scope_description("docs:hexpm/decimal") ==
               "Fetch documentation for the hexpm/decimal organization"
    end

    test "raises error for unknown scopes" do
      assert_raise ArgumentError, ~r/Unknown scope: invalid/, fn ->
        Permissions.scope_description("invalid")
      end

      assert_raise ArgumentError, ~r/Unknown scope: unknown:resource/, fn ->
        Permissions.scope_description("unknown:resource")
      end
    end

    test "handles edge cases" do
      # Complex package names
      assert Permissions.scope_description("package:myorg/my_complex-package.name") ==
               "Manage the myorg/my_complex-package.name package"

      # Test that simple package/repository/docs scopes are rejected
      assert_raise ArgumentError, ~r/Unknown scope: package/, fn ->
        Permissions.scope_description("package")
      end

      assert_raise ArgumentError, ~r/Unknown scope: repository/, fn ->
        Permissions.scope_description("repository")
      end

      assert_raise ArgumentError, ~r/Unknown scope: docs/, fn ->
        Permissions.scope_description("docs")
      end
    end
  end

  describe "capabilities" do
    setup do
      repository = %Hexpm.Repository.Repository{name: "acme"}
      %{package: %Package{name: "foo", repository: repository}}
    end

    defp key(scopes) do
      %Hexpm.Accounts.Key{
        permissions:
          Enum.map(
            scopes,
            &struct(Hexpm.Accounts.KeyPermission, Permissions.scope_to_permission(&1))
          )
      }
    end

    test "each write action is satisfied by its capability or the full API", %{package: package} do
      for domain <- ~w(keys members administration) do
        assert Permissions.verify_access?(key([domain]), domain, nil)
        assert Permissions.verify_access?(key(["api:write"]), domain, nil)
        assert Permissions.verify_access?(key(["api"]), domain, nil)
        assert Permissions.verify_access?(%Token{scopes: [domain]}, domain, nil)
        refute Permissions.verify_access?(key(["api:read", "publish"]), domain, nil)
      end

      for domain <- ~w(publish owners) do
        assert Permissions.verify_access?(key([domain]), domain, package)
        assert Permissions.verify_access?(key(["#{domain}:acme/foo"]), domain, package)
        refute Permissions.verify_access?(key(["#{domain}:acme/bar"]), domain, package)
        assert Permissions.verify_access?(%Token{scopes: ["#{domain}:acme/foo"]}, domain, package)
        assert Permissions.verify_access?(key(["api:write"]), domain, package)
      end
    end

    test "publish satisfies package but not package_owners", %{package: package} do
      assert Permissions.verify_access?(key(["publish"]), "package", package)
      assert Permissions.verify_access?(key(["publish:acme/foo"]), "package", package)
      refute Permissions.verify_access?(key(["publish"]), "package_owners", package)
      refute Permissions.verify_access?(key(["owners"]), "package", package)
      assert Permissions.verify_access?(key(["package:acme/foo"]), "package_owners", package)
    end

    test "a key's api:write doesn't answer package", %{package: package} do
      refute Permissions.verify_access?(key(["api:write"]), "package", package)
      assert Permissions.verify_access?(%Token{scopes: ["api:write"]}, "package", package)
    end

    test "every capability answers api write but not api read" do
      for domain <- Permissions.capability_domains() do
        assert Permissions.verify_access?(key([domain]), "api", "write")
        refute Permissions.verify_access?(key([domain]), "api", "read")
      end
    end

    test "scopes" do
      assert :ok = Permissions.validate_scopes(~w(publish owners keys members administration))
      assert :ok = Permissions.validate_scopes(["publish:acme/foo", "owners:acme/foo"])
      assert {:error, _} = Permissions.validate_scopes(["publish:foo"])
      assert {:error, _} = Permissions.validate_scopes(["keys:acme"])

      assert Permissions.permission_to_scopes(%{domain: "publish", resource: nil}) == ["publish"]
      assert Permissions.permission_to_scopes(%{domain: "publish", resource: "acme/foo"}) == []

      assert Permissions.requires_write_access?(["publish:acme/foo"])
      assert Permissions.requires_write_access?(["members"])
      refute Permissions.requires_write_access?(["api:read", "repository:acme"])

      for scope <- ~w(publish owners keys members administration publish:acme/foo owners:acme/foo) do
        assert is_binary(Permissions.scope_description(scope))
        assert Permissions.scope_category(scope) == :api
      end
    end
  end
end
