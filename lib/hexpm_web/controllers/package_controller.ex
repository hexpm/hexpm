defmodule HexpmWeb.PackageController do
  use HexpmWeb, :controller

  alias Hexpm.Docs.Files
  alias Hexpm.Security.Advisories
  alias HexpmWeb.{PackageLayoutAssigns, ViewHelpers}

  @packages_per_page 30
  @versions_per_page 100
  @activity_per_page 100

  def show(conn, params) do
    # TODO: Show flash if private package and organization does not have active billing

    params = fixup_params(params)

    access_package(conn, params, fn package, _repositories ->
      releases = Releases.all(package)

      {release, type} =
        if version = params["version"] do
          {matching_release(releases, version), :release}
        else
          {Release.latest_version(releases, only_stable: true, unstable_fallback: true), :package}
        end

      if release do
        package(conn, package, releases, release, type, :readme)
      else
        not_found(conn)
      end
    end)
  end

  def docs_file(conn, params) do
    params = fixup_params(params)
    %{doc_kind: kind} = conn.assigns

    access_package(conn, params, fn package, _repositories ->
      releases = Releases.all(package)

      if release = matching_release(releases, params["version"]) do
        package(conn, package, releases, release, :release, kind)
      else
        not_found(conn)
      end
    end)
  end

  def dependencies(conn, params) do
    params = fixup_params(params)

    access_package(conn, params, fn package, _repositories ->
      releases = Releases.all(package)

      release =
        if version = params["version"] do
          matching_release(releases, version)
        else
          current_release(releases)
        end

      if release do
        release = preload_release(release)

        render(
          conn,
          "dependencies.html",
          [
            title: "Dependencies of #{package.name}",
            container: "container",
            releases: releases,
            version_pinned?: params["version"] != nil
          ] ++
            PackageLayoutAssigns.for_package(conn, package,
              releases: releases,
              current_release: release
            )
        )
      else
        not_found(conn)
      end
    end)
  end

  def dependents(conn, params) do
    access_package(conn, params, fn package, repositories ->
      page_param = Hexpm.Utils.safe_int(params["page"]) || 1
      per_page = @packages_per_page
      releases = Releases.all(package)
      current_release = current_release(releases)

      dependants_count = Packages.count_dependants(repositories, package)
      page = Hexpm.Utils.safe_page(page_param, dependants_count, per_page)

      dependants =
        repositories
        |> Packages.dependants(package, page, per_page, :recent_downloads)
        |> Packages.attach_latest_releases()

      dependants_downloads = Downloads.packages_all_views(dependants)
      dependants_requirements = Packages.dependant_requirements(dependants, package)

      render(
        conn,
        "dependents.html",
        [
          title: "Packages depending on #{package.name}",
          container: "container",
          releases: releases,
          dependants: dependants,
          dependants_downloads: dependants_downloads,
          dependants_requirements: dependants_requirements,
          page: page,
          per_page: per_page
        ] ++
          PackageLayoutAssigns.for_package(conn, package,
            releases: releases,
            current_release: current_release,
            dependants_count: dependants_count
          )
      )
    end)
  end

  def versions(conn, params) do
    access_package(conn, params, fn package, _repositories ->
      releases = Releases.all(package)
      page_param = Hexpm.Utils.safe_int(params["page"]) || 1
      per_page = @versions_per_page
      total_count = Enum.count(releases)
      page = Hexpm.Utils.safe_page(page_param, total_count, per_page)
      current_release = current_release(releases)
      releases_downloads = Downloads.releases_views(releases, ["week", "recent"])

      last_download_day =
        Hexpm.Cache.fetch(:last_download_day, &Downloads.last_day/0, 3600) || Date.utc_today()

      # The versions table marks every vulnerable row, but only the page being
      # shown, not all of a package's releases.
      paginated_releases =
        releases
        |> paginate_list(page, per_page)
        |> Releases.mark_vulnerable()

      render(
        conn,
        "versions.html",
        [
          title: "#{package.name} versions",
          container: "container",
          releases: paginated_releases,
          all_versions: Enum.map(releases, & &1.version),
          page: page,
          per_page: per_page,
          releases_total_count: total_count,
          releases_downloads: releases_downloads,
          release_advisories:
            paginated_releases
            |> Enum.filter(& &1.vulnerable?)
            |> Advisories.summaries_for_releases(3),
          version_adoption:
            Downloads.version_adoption(package, releases, releases_downloads, last_download_day),
          can_retire?: can_retire?(package, conn.assigns.current_user)
        ] ++
          PackageLayoutAssigns.for_package(conn, package,
            releases: releases,
            current_release: current_release
          )
      )
    end)
  end

  def advisories(conn, params) do
    params = fixup_params(params)

    access_package(conn, params, fn package, _repositories ->
      releases = Releases.all(package)
      version = params["version"]

      {release, subject} =
        if version do
          release = matching_release(releases, version)
          {release && preload_release(release), release}
        else
          {current_release(releases), package}
        end

      if subject do
        advisories =
          subject
          |> Advisories.all()
          |> Advisories.group_for_display()

        render(
          conn,
          "advisories.html",
          [
            title: "Security Advisories for #{package.name}",
            container: "container",
            releases: releases,
            advisories: advisories,
            version_pinned?: version != nil
          ] ++
            PackageLayoutAssigns.for_package(conn, package,
              releases: releases,
              current_release: release
            )
        )
      else
        not_found(conn)
      end
    end)
  end

  def audit_logs(conn, params) do
    access_package(conn, params, fn package, _repositories ->
      page_param = Hexpm.Utils.safe_int(params["page"]) || 1
      per_page = @activity_per_page
      total_count = AuditLogs.count_by(package)
      page = Hexpm.Utils.safe_page(page_param, total_count, per_page)
      audit_logs = AuditLogs.all_by(package, page, per_page)
      releases = Releases.all(package)
      current_release = current_release(releases)

      render(
        conn,
        "audit_logs.html",
        [
          title: "Recent Activities for #{package.name}",
          container: "container",
          releases: releases,
          audit_logs: audit_logs,
          audit_logs_total_count: total_count,
          page: page,
          per_page: per_page
        ] ++
          PackageLayoutAssigns.for_package(conn, package,
            releases: releases,
            current_release: current_release
          )
      )
    end)
  end

  defp current_release(releases) do
    case Release.latest_version(releases, only_stable: true, unstable_fallback: true) do
      nil -> nil
      release -> preload_release(release)
    end
  end

  defp preload_release(release) do
    Releases.preload(release, [:requirements, :publisher])
  end

  defp access_package(conn, params, fun) do
    %{"repository" => repository, "name" => name} = params

    # Should have access even though organization does not have active billing
    case HexpmWeb.RepositoryAccess.fetch_package(conn, repository, name) do
      {:ok, package} ->
        fun.(package, HexpmWeb.SSOEnforcement.reachable_repositories(conn))

      {:error, requirement, organization} when requirement in [:sso_required, :tfa_required] ->
        HexpmWeb.SSOEnforcement.redirect_to_login(conn, organization)

      _ ->
        not_found(conn)
    end
  end

  defp can_retire?(_package, nil = _user), do: false
  defp can_retire?(package, user), do: Packages.owner_with_access?(package, user, "maintainer")

  defp matching_release(releases, version) do
    Enum.find(releases, &(to_string(&1.version) == version))
  end

  defp package(conn, package, releases, release, type, doc_kind) do
    release =
      Releases.preload(release, [:requirements, :publisher, :security_advisories])

    render(
      conn,
      "show.html",
      [
        title: doc_title(package, doc_kind),
        description: package.meta.description,
        container: "container",
        canonical_url: doc_canonical_url(package, release, doc_kind),
        releases: releases,
        version_pinned?: type == :release,
        type: type,
        doc_kind: doc_kind
      ] ++
        PackageLayoutAssigns.for_package(conn, package,
          releases: releases,
          current_release: release,
          docs_html_url: show_docs_html_url(package, type, release, releases)
        )
    )
  end

  defp doc_title(package, :readme), do: package.name
  defp doc_title(package, doc_kind), do: "#{package.name} · #{Files.label(doc_kind)}"

  defp doc_canonical_url(package, _release, :readme), do: ~p"/packages/#{package}"

  # Absolute because this also feeds `og:url`.
  defp doc_canonical_url(package, release, doc_kind),
    do: HexpmWeb.Endpoint.url() <> ViewHelpers.path_for_doc(package, release, doc_kind)

  defp show_docs_html_url(package, :package, _release, releases) do
    latest_release_with_docs =
      Release.latest_version(releases,
        only_stable: true,
        unstable_fallback: true,
        with_docs: true
      )

    latest_release_with_docs &&
      Hexpm.Utils.docs_html_url(package.repository, package, nil)
  end

  defp show_docs_html_url(package, :release, %{has_docs: true} = release, _releases),
    do: Hexpm.Utils.docs_html_url(package.repository, package, release)

  defp show_docs_html_url(_package, _type, _release, _releases), do: nil

  defp paginate_list(list, page, per_page) do
    offset = (page - 1) * per_page
    Enum.slice(list, offset, per_page)
  end

  defp fixup_params(%{"name" => name, "version" => version} = params) do
    case Version.parse(version) do
      {:ok, _} ->
        params

      :error ->
        params
        |> Map.put("repository", name)
        |> Map.put("name", version)
        |> Map.delete("version")
    end
  end

  defp fixup_params(params) do
    params
  end
end
