defmodule HexpmWeb.PackageControllerTest do
  use HexpmWeb.ConnCase, async: true

  alias Hexpm.Repository.Releases

  test "different source links keep distinct labels" do
    url = "https://github.com/acme/demo"
    links = %{"Source" => url <> "/tree/main/apps/demo", "GitHub" => url <> ".git"}
    package = insert(:package, meta: build(:package_metadata, source_url: url, links: links))
    insert(:release, package: package)
    html = build_conn() |> get("/packages/#{package.name}") |> html_response(200)
    assert html =~ ~r/href="https:\/\/github.com\/acme\/demo"[^>]*>\s*Source repository\s*</
    assert html =~ ~s(href="#{url}/tree/main/apps/demo")
    refute html =~ ~s(href="#{url}.git")
  end

  setup do
    user1 = insert(:user)
    user2 = insert(:user)

    repository1 = insert(:repository)
    repository2 = insert(:repository)

    package1 = insert(:package)
    package2 = insert(:package)
    package3 = insert(:package, repository_id: repository1.id)
    package4 = insert(:package, repository_id: repository2.id)
    package5 = insert(:package, name: "with_underscore")

    insert(
      :release,
      package: package1,
      version: "0.0.1",
      meta: build(:release_metadata, app: package1.name),
      has_docs: true
    )

    insert(
      :release,
      package: package1,
      version: "0.0.2",
      meta: build(:release_metadata, app: package1.name),
      has_docs: nil
    )

    insert(
      :release,
      package: package1,
      version: %Version{major: 0, minor: 0, patch: 3, pre: ["dev", 0, 1]},
      meta: build(:release_metadata, app: package1.name),
      has_docs: true
    )

    insert(
      :release,
      package: package2,
      version: "1.0.0",
      meta: build(:release_metadata, app: package2.name)
    )

    insert(
      :release,
      package: package3,
      version: "0.0.1",
      meta: build(:release_metadata, app: package3.name)
    )

    insert(
      :release,
      package: package4,
      version: "0.0.1",
      meta: build(:release_metadata, app: package4.name)
    )

    package5_release =
      insert(
        :release,
        package: package5,
        version: "0.0.1",
        meta: build(:release_metadata, app: package5.name)
      )

    insert(:organization_user, user: user1, organization: repository1.organization)

    %{
      package1: package1,
      package2: package2,
      package3: package3,
      package4: package4,
      package5: package5,
      package5_release: package5_release,
      repository1: repository1,
      repository2: repository2,
      user1: user1,
      user2: user2
    }
  end

  describe "GET /packages" do
    test "list all", %{package1: package1, package2: package2} do
      conn = get(build_conn(), "/packages")
      result = response(conn, 200)
      assert result =~ ~r/#{package1.name}.*0.0.2/s
      assert result =~ package2.name
    end

    test "search with search query", %{package1: package1, package2: package2} do
      conn = get(build_conn(), "/packages?search=#{package1.name}")
      assert response(conn, 200) =~ ~r/#{package1.name}.*0.0.2/s

      conn = get(build_conn(), "/packages?search=#{package2.name}")
      assert response(conn, 200) =~ ~r/#{package2.name}.*1.0.0/s
    end

    test "search with whitespace", %{package5: package5, package5_release: package5_release} do
      insert(:download,
        package: package5,
        release: package5_release,
        downloads: 1_234,
        day: Hexpm.Utils.utc_yesterday()
      )

      :ok = Hexpm.Repo.refresh_view(Hexpm.Repository.PackageDownload)

      conn = get(build_conn(), "/packages?search=with underscore")
      assert response(conn, 200) =~ "Exact Match"
      assert response(conn, 200) =~ "total downloads: 1 234"
      assert response(conn, 200) =~ ~r/#{package5.name}.*0.0.1/s
      refute response(conn, 200) =~ "No Results Found"
    end

    test "search with exact match", %{package5: package5, package5_release: package5_release} do
      insert(:download,
        package: package5,
        release: package5_release,
        downloads: 5_000,
        day: Hexpm.Utils.utc_yesterday()
      )

      :ok = Hexpm.Repo.refresh_view(Hexpm.Repository.PackageDownload)

      conn = get(build_conn(), "/packages?search=with_underscore")
      assert response(conn, 200) =~ "Exact Match"
      assert response(conn, 200) =~ "total downloads: 5 000"
      refute response(conn, 200) =~ "Search Results"
    end

    test "search with build_tool match" do
      conn = get(build_conn(), "/packages?search=build_tool%3Amix")
      assert response(conn, 200) =~ "packages found"
    end

    test "search without match" do
      conn = get(build_conn(), "/packages?search=nonexistent")
      assert response(conn, 200) =~ "No Results Found"
      refute response(conn, 200) =~ "Exact Match"
    end

    test "list private packages", %{
      user1: user1,
      package3: package3,
      package4: package4,
      repository1: repository1,
      repository2: repository2
    } do
      conn =
        build_conn()
        |> test_login(user1)
        |> get("/packages")

      result = response(conn, 200)
      assert result =~ "#{repository1.name} / #{package3.name}"
      refute result =~ "#{repository2.name} / #{package4.name}"
    end

    test "depends search only returns packages from repositories the user can access", %{
      user1: user1,
      repository1: repository1,
      repository2: repository2
    } do
      dependency = insert(:package, name: "repo_visible_dep", repository_id: repository1.id)
      visible = insert(:package, name: "repo_visible_match", repository_id: repository1.id)
      hidden = insert(:package, name: "repo_hidden_match", repository_id: repository2.id)

      insert(:release, package: dependency, version: "1.0.0")

      rel = insert(:release, package: visible, version: "1.0.0")
      insert(:requirement, release: rel, dependency: dependency, requirement: "~> 1.0")
      recompute_dependants(visible)

      rel = insert(:release, package: hidden, version: "1.0.0")
      insert(:requirement, release: rel, dependency: dependency, requirement: "~> 1.0")
      recompute_dependants(hidden)

      search = URI.encode_www_form("depends:#{repository1.name}:#{dependency.name}")

      result =
        build_conn()
        |> test_login(user1)
        |> get("/packages?search=#{search}")
        |> response(200)

      assert result =~ "#{repository1.name} / #{visible.name}"
      refute result =~ "#{repository2.name} / #{hidden.name}"
    end

    test "depends search can match visible packages via a hidden dependency package", %{
      user1: user1,
      repository1: repository1,
      repository2: repository2
    } do
      hidden_dependency =
        insert(:package, name: "repo_hidden_dependency", repository_id: repository2.id)

      visible = insert(:package, name: "repo_visible_inference", repository_id: repository1.id)
      hidden = insert(:package, name: "repo_hidden_inference", repository_id: repository2.id)

      insert(:release, package: hidden_dependency, version: "1.0.0")

      rel = insert(:release, package: visible, version: "1.0.0")
      insert(:requirement, release: rel, dependency: hidden_dependency, requirement: "~> 1.0")
      recompute_dependants(visible)

      rel = insert(:release, package: hidden, version: "1.0.0")
      insert(:requirement, release: rel, dependency: hidden_dependency, requirement: "~> 1.0")
      recompute_dependants(hidden)

      search = URI.encode_www_form("depends:#{repository2.name}:#{hidden_dependency.name}")

      result =
        build_conn()
        |> test_login(user1)
        |> get("/packages?search=#{search}")
        |> response(200)

      assert result =~ "#{repository1.name} / #{visible.name}"
      refute result =~ "#{repository2.name} / #{hidden.name}"
    end
  end

  describe "GET /packages/:name" do
    test "does not query data the page never renders", %{package1: package1} do
      queries = capture_queries(fn -> get(build_conn(), "/packages/#{package1.name}") end)

      refute Enum.any?(queries, &(&1 =~ ~s(FROM "audit_logs")))

      # The dependants tab label needs a count. Listing them is the dependents page.
      assert Enum.count(queries, &(&1 =~ ~s(FROM "package_dependants"))) == 1
    end

    test "counts dependants once on the dependents page", %{package1: package1} do
      queries =
        capture_queries(fn -> get(build_conn(), "/packages/#{package1.name}/dependents") end)

      counts =
        Enum.count(queries, &(&1 =~ "count(*)" and &1 =~ ~s(FROM "package_dependants")))

      assert counts == 1
    end

    test "groups the owner pages under a Settings tab" do
      owner = insert(:user)
      maintainer = insert(:user)

      package =
        insert(:package,
          package_owners: [
            build(:package_owner, user: owner, level: "full"),
            build(:package_owner, user: maintainer, level: "maintainer")
          ]
        )

      insert(:release, package: package, meta: build(:release_metadata, app: package.name))

      tabs = fn conn ->
        conn
        |> get("/packages/#{package.name}")
        |> response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("#package-tabs a")
        |> Enum.map(&(&1 |> LazyHTML.text(separator: " ") |> String.trim()))
      end

      assert build_conn() |> test_login(owner) |> tabs.() == [
               "Documentation",
               "1 Version",
               "0 Dependencies",
               "0 Dependants",
               "Files",
               "Activity",
               "Settings"
             ]

      assert "Settings" in (build_conn() |> test_login(maintainer) |> tabs.())
      refute "Settings" in (build_conn() |> test_login(insert(:user)) |> tabs.())
      refute "Settings" in tabs.(build_conn())
    end

    test "shows organization members the Settings tab and organization admins the Manage link" do
      organization = insert(:organization)
      repository = insert(:repository, organization: organization, name: organization.name)

      public =
        insert(:package,
          repository_id: 1,
          package_owners: [build(:package_owner, user: organization.user, level: "full")]
        )

      admin = insert(:user)
      member = insert(:user)
      owner = insert(:user)
      insert(:organization_user, organization: organization, user: admin, role: "admin")
      insert(:organization_user, organization: organization, user: member, role: "read")
      insert(:organization_user, organization: organization, user: owner, role: "write")

      private =
        insert(:package,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: owner, level: "full")]
        )

      for package <- [public, private] do
        insert(:release, package: package, meta: build(:release_metadata, app: package.name))
      end

      settings = fn user, path ->
        document =
          build_conn()
          |> test_login(user)
          |> get(path)
          |> html_response(200)
          |> LazyHTML.from_document()

        tabs =
          document
          |> LazyHTML.query("#package-tabs a")
          |> Enum.map(&(&1 |> LazyHTML.text(separator: " ") |> String.trim()))

        links =
          document
          |> LazyHTML.query(~s(a[href="#{path}/owners"]))
          |> Enum.map(&(&1 |> LazyHTML.text(separator: " ") |> String.trim()))

        {"Settings" in tabs, "Manage" in links}
      end

      for path <- ["/packages/#{public.name}", "/packages/#{repository.name}/#{private.name}"] do
        assert settings.(admin, path) == {true, true}
        assert settings.(member, path) == {true, false}
      end

      assert settings.(insert(:user), "/packages/#{public.name}") == {false, false}
    end

    test "leaves the Settings tab out for members of the public repository's organization" do
      package =
        insert(:package, package_owners: [build(:package_owner, user: insert(:user))])

      insert(:release, package: package, meta: build(:release_metadata, app: package.name))
      member = insert(:user)

      insert(:organization_user,
        organization: Hexpm.Repo.get!(Hexpm.Accounts.Organization, 1),
        user: member,
        role: "admin"
      )

      tabs =
        build_conn()
        |> test_login(member)
        |> get("/packages/#{package.name}")
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("#package-tabs a")
        |> Enum.map(&(&1 |> LazyHTML.text(separator: " ") |> String.trim()))

      refute "Settings" in tabs
    end

    test "banners the release on screen when an advisory affects it", %{package1: package1} do
      advise(package1, "GHSA-current-release", "0.0.2")

      # 0.0.2 is the latest stable, so it is what the package page opens on.
      assert response(get(build_conn(), "/packages/#{package1.name}"), 200) =~
               "This version has known vulnerabilities"

      refute response(get(build_conn(), "/packages/#{package1.name}/0.0.1"), 200) =~
               "This version has known vulnerabilities"
    end

    test "show package", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}")
      html = response(conn, 200)

      assert html =~ escape(~s({:#{package1.name}, "~> 0.0.2"}))

      document = LazyHTML.from_document(html)
      assert link_text(document, "/packages/#{package1.name}/report") == "Report package"

      assert [_report_link] =
               LazyHTML.query(document, ".grid > #report-package-link.bg-grey-100")
               |> Enum.to_list()

      assert link_text(document, "/packages/#{package1.name}/dependents") == "0 Dependants"
      assert link_text(document, "/packages/#{package1.name}/dependencies") == "0 Dependencies"
      assert link_text(document, "/packages/#{package1.name}/versions") == "3 Versions"

      assert package_tab_hrefs(document, package1.name) == [
               "/packages/#{package1.name}",
               "/packages/#{package1.name}/versions",
               "/packages/#{package1.name}/dependencies",
               "/packages/#{package1.name}/dependents",
               "/packages/#{package1.name}/0.0.2/files",
               "/packages/#{package1.name}/audit-logs"
             ]

      assert [_ | _] =
               LazyHTML.query(document, "details summary.package-tabs-mobile-trigger")
               |> Enum.to_list()
    end

    test "show package with long name" do
      long_name = "opentelemetry_semantic_conventions"

      package =
        insert(:package,
          name: long_name,
          meta: build(:package_metadata, description: "Test package for long name overflow")
        )

      insert(
        :release,
        package: package,
        version: "0.1.0",
        meta: build(:release_metadata, app: long_name)
      )

      conn = get(build_conn(), "/packages/#{long_name}")
      html = response(conn, 200)

      assert html =~ long_name
      assert html =~ "min-w-0 break-words"

      document = LazyHTML.from_document(html)

      assert [_ | _] =
               LazyHTML.query(document, "details summary.package-tabs-mobile-trigger")
               |> Enum.to_list()
    end

    test "show package uses singular dependant label for one dependant", %{package1: package1} do
      add_dependant(package1, "single_dependant")

      html =
        build_conn()
        |> get("/packages/#{package1.name}")
        |> html_response(200)

      document = LazyHTML.from_document(html)
      assert link_text(document, "/packages/#{package1.name}/dependents") == "1 Dependant"
    end

    test "show package uses plural dependant label for multiple dependants", %{package1: package1} do
      add_dependant(package1, "first_dependant")
      add_dependant(package1, "second_dependant")

      html =
        build_conn()
        |> get("/packages/#{package1.name}")
        |> html_response(200)

      document = LazyHTML.from_document(html)
      assert link_text(document, "/packages/#{package1.name}/dependents") == "2 Dependants"
    end

    test "package name is case sensitive", %{package1: package1} do
      get(build_conn(), "/packages/#{String.upcase(package1.name)}")
      |> response(404)
    end

    test "show package requires repository", %{package3: package3} do
      build_conn()
      |> get("/packages/#{package3.name}")
      |> response(404)
    end

    test "show package details with activity link", %{package1: package} do
      insert(:audit_log, action: "docs.publish", params: %{package: %{id: package.id}})

      html_response =
        build_conn()
        |> get("/packages/#{package.name}")
        |> html_response(200)

      # Activity tab link should be present
      assert html_response =~ "Activity"
      # Check we have the package details sidebar
      assert html_response =~ "Package Details"
      assert html_response =~ "Checksum"
    end

    test "show documentation link when available", %{package1: package} do
      html_response =
        build_conn()
        |> get("/packages/#{package.name}")
        |> html_response(200)

      # Should have documentation button in header
      assert html_response =~ "HexDocs"
    end
  end

  describe "GET /packages/:name/:version" do
    test "show package version", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/0.0.1")
      assert response(conn, 200) =~ escape(~s({:#{package1.name}, "~> 0.0.1"}))
    end

    test "show publisher info", %{package1: package1} do
      release =
        insert(
          :release,
          package: package1,
          publisher: build(:user),
          version: "0.1.0",
          meta: build(:release_metadata, app: package1.name)
        )

      conn = get(build_conn(), "/packages/#{package1.name}/0.1.0")
      assert response(conn, 200) =~ release.publisher.username
    end

    test "show provenance for releases published by a workload identity", %{package1: package1} do
      insert(
        :release,
        package: package1,
        version: "0.1.0",
        meta: build(:release_metadata, app: package1.name),
        oidc_claims: %Hexpm.WorkloadIdentities.ClaimsSnapshot{
          repository: "acme/widget",
          workflow_ref: "acme/widget/.github/workflows/release.yml@refs/tags/v0.1.0",
          sha: "0123456789abcdef0123456789abcdef01234567",
          ref: "refs/tags/v0.1.0",
          ref_type: "tag",
          environment: "hex",
          actor: "octocat",
          event_name: "push",
          run_id: "42",
          run_attempt: "1"
        }
      )

      body = get(build_conn(), "/packages/#{package1.name}/0.1.0") |> response(200)

      assert body =~ "Provenance"

      assert body =~
               "https://github.com/acme/widget/commit/0123456789abcdef0123456789abcdef01234567"

      assert body =~ "acme/widget@0123456"

      assert body =~
               "https://github.com/acme/widget/blob/0123456789abcdef0123456789abcdef01234567/.github/workflows/release.yml"

      assert body =~ "https://github.com/acme/widget/actions/runs/42/attempts/1"
      assert body =~ "https://github.com/acme/widget/tree/v0.1.0"
      assert body =~ "https://github.com/octocat"

      assert body =~
               "https://github.com/acme/widget/deployments/activity_log?environments_filter=hex"

      assert body =~ "hex"
    end

    test "hide provenance for releases published by a user", %{package1: package1} do
      insert(
        :release,
        package: package1,
        publisher: build(:user),
        version: "0.1.0",
        meta: build(:release_metadata, app: package1.name)
      )

      body = get(build_conn(), "/packages/#{package1.name}/0.1.0") |> response(200)

      refute body =~ "Provenance"
    end

    test "show package from other repository", %{
      user1: user1,
      repository1: repository1,
      package3: package3
    } do
      conn =
        build_conn()
        |> test_login(user1)
        |> get("/packages/#{repository1.name}/#{package3.name}")

      body = response(conn, 200)

      assert body =~
               escape(~s({:#{package3.name}, "~> 0.0.1", organization: "#{repository1.name}"}))

      assert [readme_url] =
               body
               |> LazyHTML.from_document()
               |> LazyHTML.query("#readme-frame")
               |> LazyHTML.attribute("src")

      assert readme_url =~ "/#{repository1.name}/#{package3.name}/0.0.1?token="
      [_url, token] = String.split(readme_url, "token=")
      assert :ok = HexpmWeb.ReadmeToken.verify(token, repository1.name, package3.name, "0.0.1")
    end

    test "dont show private package", %{
      user2: user2,
      repository1: repository1,
      package3: package3
    } do
      build_conn()
      |> test_login(user2)
      |> get("/packages/#{repository1.name}/#{package3.name}")
      |> response(404)
    end

    test "show hexpm package", %{package1: package1} do
      conn = get(build_conn(), "/packages/hexpm/#{package1.name}")
      assert response(conn, 200) =~ escape(~s({:#{package1.name}, "~> 0.0.2"}))
    end

    test "show package requires repository", %{package3: package3} do
      build_conn()
      |> get("/packages/#{package3.name}/0.0.1")
      |> response(404)
    end

    test "version-pinned page links Dependencies tab to versioned dependencies",
         %{package1: package1} do
      body = response(get(build_conn(), "/packages/#{package1.name}/0.0.1"), 200)
      assert body =~ "/packages/#{package1.name}/0.0.1/dependencies"
    end
  end

  describe "GET /packages/:repository/:name/:version" do
    test "show hexpm package", %{package1: package1} do
      conn = get(build_conn(), "/packages/hexpm/#{package1.name}/0.0.1")
      assert response(conn, 200) =~ escape(~s({:#{package1.name}, "~> 0.0.1"}))
    end

    test "show package", %{user1: user1, repository1: repository1, package3: package3} do
      conn =
        build_conn()
        |> test_login(user1)
        |> get("/packages/#{repository1.name}/#{package3.name}/0.0.1")

      assert response(conn, 200) =~
               escape(~s({:#{package3.name}, "~> 0.0.1", organization: "#{repository1.name}"}))
    end

    test "repository name is case sensitive", %{
      user1: user1,
      repository1: repository1,
      package3: package3
    } do
      build_conn()
      |> test_login(user1)
      |> get("/packages/#{String.upcase(repository1.name)}/#{package3.name}/0.0.1")
      |> response(404)
    end

    test "dont show private package", %{
      user2: user2,
      repository1: repository1,
      package3: package3
    } do
      build_conn()
      |> test_login(user2)
      |> get("/packages/#{repository1.name}/#{package3.name}/0.0.1")
      |> response(404)
    end
  end

  describe "GET /packages/:name/:version/:kind" do
    test "renders a recognized doc kind" do
      package =
        doc_package("doc_kind_pkg", ["README.md", "CHANGELOG.md"])

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/changelog"), 200)

      assert body =~ "readme-frame"
      assert body =~ "/#{package.name}/1.0.0?kind=changelog"
    end

    test "renders a recognized doc kind for a repository-scoped package", %{
      user1: user1,
      repository1: repository1
    } do
      package =
        doc_package(
          "repo_doc_kind_pkg",
          ["README.md", "CHANGELOG.md"],
          repository_id: repository1.id,
          repository: repository1.name
        )

      conn =
        build_conn()
        |> test_login(user1)
        |> get("/packages/#{repository1.name}/#{package.name}/1.0.0/changelog")

      body = response(conn, 200)

      assert [doc_url] =
               body
               |> LazyHTML.from_document()
               |> LazyHTML.query("#readme-frame")
               |> LazyHTML.attribute("src")

      assert doc_url =~ "token="
      assert doc_url =~ "kind=changelog"
    end

    test "README pages keep the package-level canonical URL" do
      package = doc_package("readme_canonical_pkg", ["README.md"])

      for path <- ["/packages/#{package.name}", "/packages/#{package.name}/1.0.0"] do
        assert canonical_url(response(get(build_conn(), path), 200)) ==
                 "/packages/#{package.name}"
      end
    end

    test "doc kind pages canonicalize to their own versioned URL" do
      package =
        doc_package("changelog_canonical_pkg", [
          "README.md",
          "CHANGELOG.md"
        ])

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/changelog"), 200)

      assert canonical_url(body) ==
               HexpmWeb.Endpoint.url() <> "/packages/#{package.name}/1.0.0/changelog"
    end

    test "renders a threat model at its own URL" do
      package = doc_package("threat_model_pkg", ["README.md", "THREAT_MODEL.md"])

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/threat_model"), 200)

      assert body =~ "/#{package.name}/1.0.0?kind=threat_model"
      assert body =~ "Threat Model"
    end

    test "404s for a version the package does not have" do
      package = insert(:package, name: "doc_kind_missing_version")

      insert(:release,
        package: package,
        version: "1.0.0",
        meta: build(:release_metadata, app: package.name)
      )

      conn = get(build_conn(), "/packages/#{package.name}/9.9.9/changelog")
      assert response(conn, 404)
    end

    test "unknown package 404s" do
      conn = get(build_conn(), "/packages/nonexistent_doc_pkg/1.0.0/changelog")
      assert response(conn, 404)
    end
  end

  describe "downloads card" do
    setup %{package1: package1} do
      releases = Releases.all(package1)
      release1 = Enum.find(releases, &(to_string(&1.version) == "0.0.1"))
      release2 = Enum.find(releases, &(to_string(&1.version) == "0.0.2"))
      yesterday = Hexpm.Utils.utc_yesterday()

      insert(:download, package: package1, release: release1, downloads: 300, day: yesterday)
      insert(:download, package: package1, release: release2, downloads: 100, day: yesterday)

      insert(:download,
        package: package1,
        release: release2,
        downloads: 1_000,
        day: Date.add(yesterday, -60)
      )

      :ok = Repo.refresh_view(Hexpm.Repository.PackageDownload)
      :ok = Repo.refresh_view(Hexpm.Repository.ReleaseDownloadBreakdown)
      :ok
    end

    test "shows all versions on the package page", %{package1: package1} do
      document = get(build_conn(), "/packages/#{package1.name}") |> html_response(200)

      assert checked_download_scope(document) == ["package"]

      package_panel = download_panel_text(document, "#downloads-package")

      assert package_panel =~
               "yesterday 400 last 7 days 400 last 90 days 1 400 all time 1 400"

      assert download_panel_text(document, "#downloads-release") =~
               "yesterday 100 last 7 days 100 last 90 days 1 100 all time 1 100"

      assert document
             |> LazyHTML.from_document()
             |> LazyHTML.query("[role=radiogroup]")
             |> LazyHTML.text() =~ "latest"
    end

    test "shows the version on a version page", %{package1: package1} do
      document = get(build_conn(), "/packages/#{package1.name}/0.0.1") |> html_response(200)

      assert checked_download_scope(document) == ["release"]

      assert download_panel_text(document, "#downloads-release") =~
               "yesterday 300 last 7 days 300 last 90 days 300 all time 300"

      refute document
             |> LazyHTML.from_document()
             |> LazyHTML.query("[role=radiogroup]")
             |> LazyHTML.text() =~ "latest"
    end

    defp checked_download_scope(document) do
      document
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s(input[name="downloads-scope"][checked]))
      |> LazyHTML.attribute("value")
    end

    defp download_panel_text(document, selector) do
      document
      |> LazyHTML.from_document()
      |> LazyHTML.query(selector)
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end
  end

  describe "Documentation files nav" do
    test "shows only the kinds the release actually has" do
      package =
        doc_package("doc_nav_pkg", [
          "README.md",
          "CHANGELOG.md",
          "LICENSE"
        ])

      body = response(get(build_conn(), "/packages/#{package.name}"), 200)

      document = LazyHTML.from_document(body)

      labels =
        document
        |> LazyHTML.query(~s(nav[aria-label="Documentation files"] a))
        |> Enum.map(&(LazyHTML.text(&1, separator: " ") |> String.trim()))

      assert "Changelog" in labels
      assert "License" in labels
      refute "Security" in labels
    end

    test "no documentation files nav for a readme-only package" do
      package = doc_package("readme_only_pkg", ["README.md"])

      body = response(get(build_conn(), "/packages/#{package.name}"), 200)

      refute body =~ "aria-label=\"Documentation files\""
    end

    test "deep link to a missing kind explains it and stays the active entry" do
      package = doc_package("missing_kind_pkg", ["README.md"])

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/security"), 200)

      assert body =~ "does not publish a Security file"

      document = LazyHTML.from_document(body)

      assert [security_link] = LazyHTML.query(document, "a[aria-current=page]") |> Enum.to_list()
      assert LazyHTML.text(security_link, separator: " ") =~ "Security"

      assert [_ | _] =
               LazyHTML.query(document, ".package-tabs-mobile-menu a")
               |> Enum.filter(&(LazyHTML.text(&1, separator: " ") =~ "Security"))

      assert [_ | _] =
               LazyHTML.query(document, ".package-tabs-mobile-menu a")
               |> Enum.filter(&(LazyHTML.text(&1, separator: " ") =~ "Documentation"))
    end

    test "the active documentation file carries aria-current" do
      package =
        doc_package("active_entry_pkg", [
          "README.md",
          "CHANGELOG.md"
        ])

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/changelog"), 200)

      document = LazyHTML.from_document(body)
      assert [changelog_link] = LazyHTML.query(document, "a[aria-current=page]") |> Enum.to_list()
      assert LazyHTML.text(changelog_link, separator: " ") =~ "Changelog"
    end

    test "mobile dropdown lists the available doc kinds" do
      package = doc_package("mobile_doc_pkg", ["README.md", "LICENSE"])

      body = response(get(build_conn(), "/packages/#{package.name}"), 200)

      document = LazyHTML.from_document(body)

      assert [_ | _] =
               LazyHTML.query(document, ".package-tabs-mobile-menu a[href$=\"/license\"]")
               |> Enum.to_list()
    end

    test "following the Readme link does not 404" do
      package =
        doc_package("docfile_link_pkg", [
          "README.md",
          "CHANGELOG.md"
        ])

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/changelog"), 200)

      document = LazyHTML.from_document(body)

      assert [readme_link] =
               LazyHTML.query(document, "nav[aria-label=\"Documentation files\"] a")
               |> Enum.filter(&(LazyHTML.text(&1, separator: " ") =~ "Readme"))

      assert [readme_href] = LazyHTML.attribute(readme_link, "href")
      refute readme_href =~ "/readme"

      response(get(build_conn(), readme_href), 200)
    end

    test "version picker links keep the selected doc kind" do
      package =
        doc_package("version_picker_doc_pkg", [
          "README.md",
          "CHANGELOG.md"
        ])

      insert(:release,
        package: package,
        version: "1.1.0",
        meta: build(:release_metadata, app: package.name)
      )

      body = response(get(build_conn(), "/packages/#{package.name}/1.0.0/changelog"), 200)

      assert body =~ ~s(href="/packages/#{package.name}/1.1.0/changelog")
    end

    test "mobile dropdown shows doc kinds on non-Documentation tabs too" do
      package =
        doc_package("versions_tab_doc_kinds_pkg", [
          "README.md",
          "CHANGELOG.md"
        ])

      body = response(get(build_conn(), "/packages/#{package.name}/versions"), 200)

      document = LazyHTML.from_document(body)

      assert [_ | _] =
               LazyHTML.query(document, ".package-tabs-mobile-menu a[href$=\"/changelog\"]")
               |> Enum.to_list()
    end
  end

  describe "GET /packages/:name/audit-logs" do
    test "sets title correctly" do
      _package = insert(:package, name: "Test")

      conn = get(build_conn(), "/packages/Test/audit-logs")

      assert response(conn, :ok) =~ "Recent Activities for Test"
    end

    test "renders audit_logs correctly" do
      package = insert(:package, name: "Test")
      insert(:audit_log, action: "docs.publish", params: %{package: %{id: package.id}})

      conn = get(build_conn(), "/packages/Test/audit-logs")

      assert response(conn, :ok) =~ "Publish documentation"
    end

    test "paginates audit logs 100 per page" do
      package = insert(:package, name: "Test")
      base_time = ~U[2024-01-01 00:00:00Z]

      Enum.each(1..101, fn version ->
        timestamp = DateTime.add(base_time, version, :second)

        insert(:audit_log,
          action: "release.publish",
          params: %{
            "package" => %{"id" => package.id},
            "release" => %{"version" => "0.0.#{version}"}
          },
          inserted_at: timestamp
        )
      end)

      first_page =
        build_conn()
        |> get("/packages/Test/audit-logs")
        |> response(:ok)

      first_document = LazyHTML.from_document(first_page)
      first_page_activities = table_column_texts(first_document, 2)

      assert "Publish release 0.0.101" in first_page_activities
      assert "Publish release 0.0.2" in first_page_activities
      refute "Publish release 0.0.1" in first_page_activities
      assert first_page =~ "/packages/Test/audit-logs?page=2"

      second_page =
        build_conn()
        |> get("/packages/Test/audit-logs?page=2")
        |> response(:ok)

      second_document = LazyHTML.from_document(second_page)
      second_page_activities = table_column_texts(second_document, 2)

      assert "Publish release 0.0.1" in second_page_activities
      refute "Publish release 0.0.2" in second_page_activities
      assert current_page(second_document) == "2"
      assert normalized_text(second_document) =~ "101 total"
    end

    test "computes daily_graph for sidebar", %{package1: package1} do
      release = Hexpm.Repository.Releases.all(package1) |> List.first()

      insert(:download,
        package: package1,
        release: release,
        downloads: 42,
        day: Date.utc_today() |> Date.add(-2)
      )

      conn = get(build_conn(), "/packages/#{package1.name}/audit-logs")
      assert response(conn, 200)
      assert conn.assigns.daily_graph != []
      assert Enum.any?(conn.assigns.daily_graph, fn n -> n > 0 end)
    end
  end

  describe "GET /packages/:repository/:name/audit-logs" do
    test "requires access to this repository" do
      repository = insert(:repository, name: "Repo")
      _package = insert(:package, repository_id: repository.id, name: "Test")

      conn = get(build_conn(), "/packages/Repo/Test/audit-logs")

      assert response(conn, :not_found)
    end
  end

  describe "GET /packages/:name/versions" do
    test "renders versions page", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/versions")
      result = response(conn, 200)
      assert result =~ "0.0.1"
      assert result =~ "0.0.2"

      document = LazyHTML.from_document(result)
      assert link_text(document, "/packages/#{package1.name}/versions") == "3 Versions"
    end

    test "shows version adoption and the last 7 days of downloads", %{package1: package1} do
      releases = Releases.all(package1)
      yesterday = Hexpm.Utils.utc_yesterday()

      for {version, count} <- [{"0.0.1", 30_000}, {"0.0.2", 10_000}] do
        release = Enum.find(releases, &(to_string(&1.version) == version))
        insert(:download, package: package1, release: release, downloads: count, day: yesterday)
      end

      :ok = Repo.refresh_view(Hexpm.Repository.ReleaseDownloadBreakdown)

      document =
        get(build_conn(), "/packages/#{package1.name}/versions")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert document |> LazyHTML.query("#version-adoption-minor") |> LazyHTML.text() =~
               ~r/0\.0\.x\s+100%/

      version_text = document |> LazyHTML.query("#version-adoption-version") |> LazyHTML.text()
      assert version_text =~ ~r/0\.0\.2\s+25%.*0\.0\.1\s+75%/s

      rows =
        document
        |> LazyHTML.query("table tbody tr")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.take(7)))

      assert ["0.0.1", _, _, _, "30", "000", "75%"] = Enum.find(rows, &(hd(&1) == "0.0.1"))
    end

    test "hides version adoption below 25 000 downloads in 90 days", %{package1: package1} do
      releases = Releases.all(package1)
      yesterday = Hexpm.Utils.utc_yesterday()

      for {version, count} <- [{"0.0.1", 20_000}, {"0.0.2", 4_999}] do
        release = Enum.find(releases, &(to_string(&1.version) == version))
        insert(:download, package: package1, release: release, downloads: count, day: yesterday)
      end

      :ok = Repo.refresh_view(Hexpm.Repository.ReleaseDownloadBreakdown)

      document =
        get(build_conn(), "/packages/#{package1.name}/versions")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert document |> LazyHTML.query("#version-adoption") |> Enum.empty?()
    end

    test "returns 404 for unknown package" do
      conn = get(build_conn(), "/packages/nonexistent_package/versions")
      assert response(conn, 404)
    end

    test "renders releases in descending SemVer order" do
      package = insert(:package, name: "web_semver_order")

      for version <- ["1.0.0-rc.10", "10.0.0", "1.0.0-rc.2", "2.0.0"] do
        insert(:release, package: package, version: version)
      end

      body = response(get(build_conn(), "/packages/#{package.name}/versions"), 200)

      assert body =~
               ~r/10\.0\.0.*2\.0\.0.*1\.0\.0-rc\.10.*1\.0\.0-rc\.2/s
    end

    test "marks the versions an advisory affects", %{package1: package1, package2: package2} do
      advise(package1, "GHSA-versions-page", "0.0.1")

      assert response(get(build_conn(), "/packages/#{package1.name}/versions"), 200) =~
               "Vulnerable"

      refute response(get(build_conn(), "/packages/#{package2.name}/versions"), 200) =~
               "Vulnerable"
    end

    test "names the most severe advisories of a vulnerable version, by CVE where it has one",
         %{package1: package1} do
      records =
        for {id, summary, aliases, score, published_at} <- [
              {"GHSA-low", "Log injection", [], 3.1, ~U[2024-04-01 00:00:00Z]},
              {"GHSA-with-cve", "Atom exhaustion in the parser", ["CVE-2026-0001"], 7.5,
               ~U[2024-02-01 00:00:00Z]},
              {"EEF-with-cve", "Atom exhaustion in the parser", ["CVE-2026-0001"], 7.5,
               ~U[2024-02-02 00:00:00Z]},
              {"GHSA-unscored", "Path traversal in uploads", [], nil, ~U[2024-05-01 00:00:00Z]},
              {"GHSA-critical", "Remote code execution", [], 9.8, ~U[2024-01-01 00:00:00Z]}
            ] do
          %{
            id: id,
            summary: summary,
            aliases: aliases,
            published_at: published_at,
            modified_at: published_at,
            withdrawn_at: nil,
            cvss_vector: nil,
            cvss_score: score,
            cvss_rating: nil,
            references: [],
            affected: [%{package: package1.name, requirements: [], versions: ["0.0.1"]}]
          }
        end

      {:ok, _} = Hexpm.Security.Advisories.upsert(records, %{package1.name => package1.id})

      text =
        get(build_conn(), "/packages/#{package1.name}/versions")
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("table")
        |> LazyHTML.text()
        |> String.split()
        |> Enum.join(" ")

      assert text =~
               "GHSA-critical Remote code execution CVE-2026-0001 Atom exhaustion in the parser " <>
                 "GHSA-low Log injection and 1 more"
    end

    test "returns 404 for private package without auth", %{
      package3: package3,
      repository1: repository1
    } do
      conn = get(build_conn(), "/packages/#{repository1.name}/#{package3.name}/versions")
      assert response(conn, 404)
    end

    test "computes daily_graph for sidebar", %{package1: package1} do
      release = Hexpm.Repository.Releases.all(package1) |> List.first()

      insert(:download,
        package: package1,
        release: release,
        downloads: 42,
        day: Date.utc_today() |> Date.add(-2)
      )

      conn = get(build_conn(), "/packages/#{package1.name}/versions")
      assert response(conn, 200)
      assert conn.assigns.daily_graph != []
      assert Enum.any?(conn.assigns.daily_graph, fn n -> n > 0 end)
    end
  end

  describe "GET /packages/:name/advisories" do
    test "shows empty state when no advisories", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/advisories")
      result = response(conn, 200)
      assert result =~ "No security advisories found for this package"
    end

    test "renders an advisory with cvss, references, and affected ranges",
         %{package1: package1} do
      record = %{
        id: "GHSA-test-html",
        summary: "Test advisory for HTML rendering",
        aliases: ["CVE-2024-99999"],
        published_at: ~U[2024-04-03 16:46:30Z],
        modified_at: ~U[2024-04-05 01:28:39Z],
        withdrawn_at: nil,
        cvss_vector: "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H",
        cvss_score: 9.8,
        cvss_rating: "critical",
        references: [%{type: "WEB", url: "https://example.com/advisory"}],
        affected: [
          %{
            package: package1.name,
            requirements: [Version.parse_requirement!(">= 0.0.1 and < 0.0.2")],
            versions: ["0.0.1"]
          }
        ]
      }

      Hexpm.Security.Advisories.upsert([record], %{package1.name => package1.id})

      conn = get(build_conn(), "/packages/#{package1.name}/advisories")
      result = response(conn, 200)

      assert result =~ "GHSA-test-html"
      assert result =~ "CVE-2024-99999"
      assert result =~ "Test advisory for HTML rendering"
      assert result =~ "Critical"
      assert result =~ "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H"
      assert result =~ "&gt;= 0.0.1 and &lt; 0.0.2"
      assert result =~ "https://example.com/advisory"

      document = LazyHTML.from_document(result)

      assert package_tab_hrefs(document, package1.name) == [
               "/packages/#{package1.name}",
               "/packages/#{package1.name}/versions",
               "/packages/#{package1.name}/dependencies",
               "/packages/#{package1.name}/dependents",
               "/packages/#{package1.name}/advisories",
               "/packages/#{package1.name}/0.0.2/files",
               "/packages/#{package1.name}/audit-logs"
             ]
    end

    test "groups advisories sharing aliases for display", %{package1: package1} do
      records = [
        %{
          id: "GHSA-628h-q48j-jr6q",
          summary: "GHSA duplicate summary",
          aliases: ["CVE-2026-32689"],
          published_at: ~U[2026-05-08 00:00:00Z],
          modified_at: ~U[2026-05-08 00:00:00Z],
          withdrawn_at: nil,
          cvss_vector: nil,
          cvss_score: nil,
          cvss_rating: nil,
          references: [
            %{
              type: "WEB",
              url:
                "https://github.com/phoenixframework/phoenix/security/advisories/GHSA-628h-q48j-jr6q"
            }
          ],
          affected: [
            %{
              package: package1.name,
              requirements: [Version.parse_requirement!(">= 1.8.0 and < 1.8.6")],
              versions: []
            }
          ]
        },
        %{
          id: "EEF-CVE-2026-32689",
          summary: "EEF canonical summary",
          aliases: ["CVE-2026-32689", "GHSA-628h-q48j-jr6q"],
          published_at: ~U[2026-05-05 00:00:00Z],
          modified_at: ~U[2026-05-10 00:00:00Z],
          withdrawn_at: nil,
          cvss_vector: nil,
          cvss_score: nil,
          cvss_rating: nil,
          references: [
            %{type: "ADVISORY", url: "https://cna.erlef.org/cves/CVE-2026-32689.html"}
          ],
          affected: [
            %{
              package: package1.name,
              requirements: [Version.parse_requirement!(">= 1.7.0 and < 1.7.22")],
              versions: []
            }
          ]
        }
      ]

      Hexpm.Security.Advisories.upsert(records, %{package1.name => package1.id})

      conn = get(build_conn(), "/packages/#{package1.name}/advisories")
      result = response(conn, 200)

      document = LazyHTML.from_document(result)
      assert link_text(document, "/packages/#{package1.name}/advisories") == "1 Advisory"

      assert LazyHTML.query(
               document,
               ~s(a[href="https://osv.dev/vulnerability/EEF-CVE-2026-32689"])
             )
             |> Enum.count() == 1

      assert result =~ "EEF canonical summary"
      refute result =~ "GHSA duplicate summary"
      assert result =~ "CVE-2026-32689"
      assert result =~ "GHSA-628h-q48j-jr6q"
      assert result =~ "https://cna.erlef.org/cves/CVE-2026-32689.html"

      assert result =~
               "https://github.com/phoenixframework/phoenix/security/advisories/GHSA-628h-q48j-jr6q"

      assert result =~ "&gt;= 1.7.0 and &lt; 1.7.22"
      assert result =~ "&gt;= 1.8.0 and &lt; 1.8.6"
    end

    test "withdrawn advisories are excluded", %{package1: package1} do
      record = %{
        id: "GHSA-withdrawn-html",
        summary: "Withdrawn advisory",
        aliases: [],
        published_at: ~U[2024-04-03 16:46:30Z],
        modified_at: ~U[2024-04-05 01:28:39Z],
        withdrawn_at: ~U[2024-05-01 00:00:00Z],
        cvss_vector: nil,
        cvss_score: nil,
        cvss_rating: nil,
        references: [],
        affected: [
          %{package: package1.name, requirements: [], versions: ["0.0.1"]}
        ]
      }

      Hexpm.Security.Advisories.upsert([record], %{package1.name => package1.id})

      conn = get(build_conn(), "/packages/#{package1.name}/advisories")
      result = response(conn, 200)
      refute result =~ "GHSA-withdrawn-html"
      assert result =~ "No security advisories found for this package"
    end

    test "returns 404 for unknown package" do
      conn = get(build_conn(), "/packages/nonexistent_package/advisories")
      assert response(conn, 404)
    end

    test "version page shows only advisories affecting that version", %{package1: package1} do
      Hexpm.Security.Advisories.upsert(
        [
          advisory_record("GHSA-affects-001", package1.name, ">= 0.0.1 and < 0.0.2"),
          advisory_record("GHSA-affects-002", package1.name, ">= 0.0.2 and < 0.0.3")
        ],
        %{package1.name => package1.id}
      )

      conn = get(build_conn(), "/packages/#{package1.name}/0.0.1/advisories")
      result = response(conn, 200)
      assert result =~ "GHSA-affects-001"
      refute result =~ "GHSA-affects-002"
      assert result =~ "Showing advisories affecting version"

      document = LazyHTML.from_document(result)
      assert link_text(document, "/packages/#{package1.name}/advisories") == "2 Advisories"

      conn = get(build_conn(), "/packages/#{package1.name}/advisories")
      result = response(conn, 200)
      assert result =~ "GHSA-affects-001"
      assert result =~ "GHSA-affects-002"
      refute result =~ "Showing advisories affecting version"
    end

    test "version page without advisories shows empty state", %{package1: package1} do
      Hexpm.Security.Advisories.upsert(
        [advisory_record("GHSA-affects-001", package1.name, ">= 0.0.1 and < 0.0.2")],
        %{package1.name => package1.id}
      )

      conn = get(build_conn(), "/packages/#{package1.name}/0.0.2/advisories")
      result = response(conn, 200)
      refute result =~ "GHSA-affects-001"
      assert result =~ "No security advisories found for this version"
    end

    test "returns 404 for unknown version", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/9.9.9/advisories")
      assert response(conn, 404)
    end

    test "private package advisories, package-wide and per version", %{
      user1: user1,
      repository1: repository1,
      package3: package3
    } do
      Hexpm.Security.Advisories.upsert(
        [advisory_record("GHSA-private-001", package3.name, "== 0.0.1")],
        %{package3.name => package3.id}
      )

      for path <- [
            "/packages/#{repository1.name}/#{package3.name}/advisories",
            "/packages/#{repository1.name}/#{package3.name}/0.0.1/advisories"
          ] do
        result =
          build_conn()
          |> test_login(user1)
          |> get(path)
          |> response(200)

        assert result =~ "GHSA-private-001"
      end

      conn = get(build_conn(), "/packages/#{repository1.name}/#{package3.name}/0.0.1/advisories")
      assert response(conn, 404)
    end

    test "versions page links vulnerable releases to their own advisories",
         %{package1: package1} do
      Hexpm.Security.Advisories.upsert(
        [advisory_record("GHSA-affects-001", package1.name, ">= 0.0.1 and < 0.0.2")],
        %{package1.name => package1.id}
      )

      document =
        build_conn()
        |> get("/packages/#{package1.name}/versions")
        |> response(200)
        |> LazyHTML.from_document()

      hrefs =
        document
        |> LazyHTML.query(~s(a[href$="/advisories"]))
        |> Enum.map(&List.first(LazyHTML.attribute(&1, "href")))
        |> Enum.uniq()
        |> Enum.sort()

      assert hrefs == [
               "/packages/#{package1.name}/0.0.1/advisories",
               "/packages/#{package1.name}/advisories"
             ]
    end

    test "release banner links to that release's advisories", %{package1: package1} do
      Hexpm.Security.Advisories.upsert(
        [advisory_record("GHSA-affects-001", package1.name, ">= 0.0.1 and < 0.0.2")],
        %{package1.name => package1.id}
      )

      document =
        build_conn()
        |> get("/packages/#{package1.name}/0.0.1")
        |> response(200)
        |> LazyHTML.from_document()

      assert link_text(document, "/packages/#{package1.name}/0.0.1/advisories") ==
               "View advisories"
    end
  end

  defp advisory_record(id, package_name, requirement) do
    %{
      id: id,
      summary: "Summary of #{id}",
      aliases: [],
      published_at: ~U[2024-04-03 16:46:30Z],
      modified_at: ~U[2024-04-05 01:28:39Z],
      withdrawn_at: nil,
      cvss_vector: nil,
      cvss_score: nil,
      cvss_rating: nil,
      references: [],
      affected: [
        %{
          package: package_name,
          requirements: [Version.parse_requirement!(requirement)],
          versions: []
        }
      ]
    }
  end

  describe "GET /packages/:name/dependents" do
    test "renders dependants page", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/dependents")
      assert response(conn, 200) =~ "Packages depending on"
    end

    test "returns 404 for private package without auth", %{
      package3: package3,
      repository1: repository1
    } do
      conn = get(build_conn(), "/packages/#{repository1.name}/#{package3.name}/dependents")
      assert response(conn, 404)
    end

    test "shows requirement for each dependant", %{package1: package1} do
      add_dependant(package1, "requiring_package")

      html = get(build_conn(), "/packages/#{package1.name}/dependents") |> response(200)

      assert html =~ "requiring_package"
      assert html =~ "~&gt; 0.0.1"
    end

    test "computes daily_graph for sidebar", %{package1: package1} do
      release = Hexpm.Repository.Releases.all(package1) |> List.first()

      insert(:download,
        package: package1,
        release: release,
        downloads: 42,
        day: Date.utc_today() |> Date.add(-2)
      )

      conn = get(build_conn(), "/packages/#{package1.name}/dependents")
      assert response(conn, 200)
      assert conn.assigns.daily_graph != []
      assert Enum.any?(conn.assigns.daily_graph, fn n -> n > 0 end)
    end
  end

  describe "GET /packages/:name/dependencies" do
    test "renders dependencies page", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/dependencies")
      assert response(conn, 200) =~ "Dependencies of"
    end

    test "returns 404 for private package without auth", %{
      package3: package3,
      repository1: repository1
    } do
      conn = get(build_conn(), "/packages/#{repository1.name}/#{package3.name}/dependencies")
      assert response(conn, 404)
    end

    test "computes daily_graph for sidebar", %{package1: package1} do
      release = Hexpm.Repository.Releases.all(package1) |> List.first()

      insert(:download,
        package: package1,
        release: release,
        downloads: 42,
        day: Date.utc_today() |> Date.add(-2)
      )

      conn = get(build_conn(), "/packages/#{package1.name}/dependencies")
      assert response(conn, 200)
      assert conn.assigns.daily_graph != []
      assert Enum.any?(conn.assigns.daily_graph, fn n -> n > 0 end)
    end
  end

  describe "GET /packages/:name/:version/dependencies" do
    test "renders dependencies page for the selected version", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/0.0.1/dependencies")
      body = response(conn, 200)
      assert body =~ "Dependencies of"
      assert body =~ "gleam add #{package1.name}@0.0.1"
    end

    test "returns 404 when version does not exist", %{package1: package1} do
      conn = get(build_conn(), "/packages/#{package1.name}/9.9.9/dependencies")
      assert response(conn, 404)
    end

    test "renders for repository/name/version triple", %{
      package3: package3,
      repository1: repository1,
      user1: user1
    } do
      conn =
        build_conn()
        |> test_login(user1)
        |> get("/packages/#{repository1.name}/#{package3.name}/0.0.1/dependencies")

      assert response(conn, 200) =~ "Dependencies of"
    end

    test "renders for repository/name unversioned dependencies", %{
      package3: package3,
      repository1: repository1,
      user1: user1
    } do
      conn =
        build_conn()
        |> test_login(user1)
        |> get("/packages/#{repository1.name}/#{package3.name}/dependencies")

      assert response(conn, 200) =~ "Dependencies of"
    end
  end

  defp canonical_url(body) do
    [url] =
      body
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s(link[rel="canonical"]))
      |> LazyHTML.attribute("href")

    url
  end

  defp escape(html) do
    {:safe, safe} = Phoenix.HTML.html_escape(html)
    IO.iodata_to_binary(safe)
  end

  defp doc_package(name, filenames, opts \\ []) do
    package = insert(:package, [name: name] ++ Keyword.take(opts, [:repository_id]))

    insert(:release,
      package: package,
      version: "1.0.0",
      meta: build(:release_metadata, app: name)
    )

    Releases.put_doc_files(
      Keyword.get(opts, :repository, "hexpm"),
      name,
      "1.0.0",
      filenames
    )

    package
  end

  defp advise(package, id, version) do
    record = %{
      id: id,
      summary: "summary",
      aliases: [],
      published_at: ~U[2024-01-01 00:00:00Z],
      modified_at: ~U[2024-01-01 00:00:00Z],
      withdrawn_at: nil,
      cvss_vector: nil,
      cvss_score: nil,
      cvss_rating: nil,
      references: [],
      affected: [%{package: package.name, requirements: [], versions: [version]}]
    }

    {:ok, _} = Hexpm.Security.Advisories.upsert([record], %{package.name => package.id})
  end

  defp add_dependant(package, name) do
    dependant = insert(:package, name: name, repository_id: package.repository_id)

    release =
      insert(
        :release,
        package: dependant,
        meta: build(:release_metadata, app: dependant.name)
      )

    insert(:requirement, release: release, dependency: package, requirement: "~> 0.0.1")
    recompute_dependants(dependant)
  end

  # Tabs render in both the mobile (<details>) and desktop nav, so a single href
  # appears multiple times. Return the text of just the first match.
  defp link_text(document, href) do
    case LazyHTML.query(document, ~s(a[href="#{href}"])) |> Enum.to_list() do
      [link | _rest] ->
        link
        |> LazyHTML.text(separator: " ")
        |> String.replace(~r/\s+/, " ")
        |> String.trim()

      [] ->
        nil
    end
  end

  defp package_tab_hrefs(document, package_name) do
    package_paths = [
      "/packages/#{package_name}",
      "/packages/#{package_name}/0.0.2/files",
      "/packages/#{package_name}/versions",
      "/packages/#{package_name}/dependencies",
      "/packages/#{package_name}/dependents",
      "/packages/#{package_name}/advisories",
      "/packages/#{package_name}/audit-logs"
    ]

    document
    |> LazyHTML.query("a")
    |> Enum.map(&List.first(LazyHTML.attribute(&1, "href")))
    |> Enum.filter(&(&1 in package_paths))
    |> Enum.uniq()
  end

  defp table_column_texts(document, column_index) do
    document
    |> LazyHTML.query("tbody tr")
    |> Enum.map(fn row ->
      row
      |> LazyHTML.query("td")
      |> Enum.at(column_index - 1)
      |> case do
        nil ->
          nil

        cell ->
          LazyHTML.text(cell, separator: " ") |> String.replace(~r/\s+/, " ") |> String.trim()
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp current_page(document) do
    case LazyHTML.query(document, ~s([aria-current="page"])) |> Enum.to_list() do
      [page | _rest] -> LazyHTML.text(page, separator: " ") |> String.trim()
      [] -> nil
    end
  end

  defp normalized_text(document) do
    document
    |> LazyHTML.text(separator: " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end
end
