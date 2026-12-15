defmodule HexpmWeb.PackageLayoutAssigns do
  @moduledoc """
  Single source of truth for the assigns that
  `HexpmWeb.Components.PackageLayout` needs.

  Every controller action that renders a template containing
  `<.package_layout {@package_layout} ...>` MUST build its assigns via
  `for_package/3`. The returned keyword list contains the shared header,
  version dropdown, and sidebar data, plus a `:package_layout` map that
  the template spreads into the component.

  Adding a new package tab? Call `for_package/3` and merge its result
  into your render assigns — nothing else to remember.

  Adding a new field the package layout depends on? Add it here once,
  and every tab gets it.
  """

  alias Hexpm.Repository.{Downloads, Owners, Packages, Release, Releases}

  @doc """
  Builds the layout assigns for `package`.

  Takes the connection or the LiveView socket rather than the user, because the
  dependant count is filtered by SSO enforcement and that reads the session as
  well as the account.

  Options:

    * `:releases` — preloaded list of releases (avoids an extra DB query)
    * `:current_release` — override the default current release (used by
      version-pinned routes like `/packages/:name/:version`)
    * `:graph_release` — release to scope the downloads chart to; when
      `nil` the chart shows package-wide downloads
    * `:docs_html_url` — override the computed docs URL when the page
      has special docs link logic (e.g. the package show page)
    * `:dependants_count` — the dependant count, when the page has already
      counted them
    * `:sidebar?` — render the package sidebar and load its download and
      chart data; defaults to `true`

  The header and tabs render the same data on every page, so nothing they
  show can be switched off here.
  """
  def for_package(conn_or_socket, package, opts \\ []) do
    current_user = conn_or_socket.assigns.current_user
    releases = opts[:releases] || Releases.all(package)
    sidebar? = Keyword.get(opts, :sidebar?, true)
    current_release = resolve_current_release(opts[:current_release], releases, sidebar?)
    graph_release = opts[:graph_release]

    owners =
      cond do
        sidebar? -> Owners.all(package, user: [:emails, :organization])
        current_user -> Owners.all(package)
        true -> []
      end

    docs_html_url =
      Keyword.get_lazy(opts, :docs_html_url, fn ->
        latest_release_with_docs =
          Release.latest_version(releases,
            only_stable: true,
            unstable_fallback: true,
            with_docs: true
          )

        Hexpm.Utils.current_docs_html_url(package, current_release, latest_release_with_docs)
      end)

    layout = [
      package: package,
      current_user: current_user,
      repository_name: package.repository.name,
      all_releases: releases,
      current_release: current_release,
      versions_count: Enum.count(releases),
      owners: owners,
      settings_access: settings_access(package, current_user, owners),
      downloads: if(sidebar?, do: Downloads.package(package), else: %{}),
      daily_graph: if(sidebar?, do: daily_graph(graph_release || package), else: []),
      graph_release: graph_release,
      docs_html_url: docs_html_url,
      # The count is an aggregate over private packages, so it follows the same
      # enforcement filter the dependants list does.
      dependants_count:
        Keyword.get_lazy(opts, :dependants_count, fn ->
          repositories = HexpmWeb.SSOEnforcement.reachable_repositories(conn_or_socket)
          Packages.count_dependants(repositories, package)
        end),
      doc_kinds: doc_kinds(current_release),
      sidebar?: sidebar?
    ]

    [{:package_layout, Map.new(layout)} | layout]
  end

  # What `HexpmWeb.RepositoryAccess.package_settings/2` lets the user do on the
  # settings pages. An admin of an organization that owns the package, or of a
  # private package's organization, is a full owner.
  defp settings_access(_package, nil = _current_user, _owners), do: nil

  defp settings_access(package, current_user, owners) do
    if Owners.full_owner?(owners, current_user) do
      :manage
    else
      memberships = Packages.organization_memberships(package, current_user)

      cond do
        Enum.any?(memberships, &(&1.role == "admin")) -> :manage
        memberships != [] -> :view
        Enum.any?(owners, &(&1.user_id == current_user.id)) -> :view
        true -> nil
      end
    end
  end

  defp doc_kinds(nil), do: %{}
  defp doc_kinds(current_release), do: Releases.doc_files(current_release)

  # The layout shows a security banner for the release on screen, so that one
  # release needs its vulnerable? flag and none of the others do. The dependency
  # tab counts its requirements and the sidebar shows its downloads and
  # publisher; preloading skips what the caller already loaded.
  defp resolve_current_release(nil, releases, sidebar?) do
    case Release.latest_version(releases, only_stable: true, unstable_fallback: true) do
      nil -> nil
      release -> resolve_current_release(release, releases, sidebar?)
    end
  end

  defp resolve_current_release(release, _releases, sidebar?) do
    preloads = if sidebar?, do: [:requirements, :downloads, :publisher], else: [:requirements]

    release
    |> Releases.preload(preloads)
    |> Releases.mark_vulnerable_one()
  end

  defp daily_graph(package_or_release) do
    last_day =
      Hexpm.Cache.fetch(:last_download_day, &Downloads.last_day/0, 3600) || Date.utc_today()

    start_day = Date.add(last_day, -30)

    by_day =
      package_or_release
      |> Downloads.for_period(:day, downloads_after: start_day)
      |> Map.new(&{Date.from_iso8601!(&1.day), &1})

    Enum.map(Date.range(start_day, last_day), fn day ->
      if dl = by_day[day], do: dl.downloads, else: 0
    end)
  end
end
