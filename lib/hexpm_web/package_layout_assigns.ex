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
    * `:docs_html_url` — override the computed docs URL when the page
      has special docs link logic (e.g. the package show page)
    * `:sidebar?` — load download and chart data for the package sidebar;
      defaults to `true`
    * `:dependants_count?` — load the dependant count used in the tab label;
      defaults to `true`
    * `:doc_kinds?` — load the documentation files (changelog, license, ...)
      of the current release for the mobile tab dropdown; defaults to `true`
  """
  def for_package(conn_or_socket, package, opts \\ []) do
    current_user = conn_or_socket.assigns.current_user
    releases = opts[:releases] || Releases.all(package)
    current_release = resolve_current_release(opts[:current_release], releases)
    sidebar? = Keyword.get(opts, :sidebar?, true)
    dependants_count? = Keyword.get(opts, :dependants_count?, true)
    doc_kinds? = Keyword.get(opts, :doc_kinds?, true)

    owners =
      cond do
        sidebar? -> Owners.all(package, user: [:emails, :organization])
        current_user -> Owners.all(package)
        true -> []
      end

    # The count is an aggregate over private packages, so it follows the same
    # enforcement filter the dependants list does.
    repositories =
      if dependants_count? do
        HexpmWeb.SSOEnforcement.reachable_repositories(conn_or_socket)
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
      daily_graph: if(sidebar?, do: daily_graph(package), else: []),
      release_downloads:
        if(sidebar? && current_release, do: Downloads.release(current_release), else: %{}),
      release_daily_graph:
        if(sidebar? && current_release, do: daily_graph(current_release), else: []),
      docs_html_url: docs_html_url,
      dependants_count:
        if dependants_count? do
          Keyword.get_lazy(opts, :dependants_count, fn ->
            Packages.count_dependants(repositories, package)
          end)
        end,
      doc_kinds: if(doc_kinds?, do: doc_kinds(current_release), else: %{})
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
  # release needs its vulnerable? flag and none of the others do.
  defp resolve_current_release(nil, releases) do
    case Release.latest_version(releases, only_stable: true, unstable_fallback: true) do
      nil -> nil
      release -> Releases.preload(release, [:requirements, :publisher])
    end
    |> Releases.mark_vulnerable_one()
  end

  defp resolve_current_release(release, _releases) do
    Releases.mark_vulnerable_one(release)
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
