defmodule Hexpm.Repository.Downloads do
  use Hexpm.Context

  def last_day() do
    Repo.one(Download.last_day())
  end

  def package(package) do
    PackageDownload.package(package)
    |> Repo.all()
    |> Map.new()
  end

  def release(release) do
    ReleaseDownloadBreakdown.views(release)
    |> Repo.all()
    |> Map.new()
  end

  def releases_views(releases, views) do
    releases
    |> Enum.map(& &1.id)
    |> ReleaseDownloadBreakdown.releases_views(views)
    |> Repo.all()
    |> Enum.reduce(%{}, fn {id, view, dls}, acc ->
      Map.update(acc, id, %{view => dls}, &Map.put(&1, view, dls))
    end)
  end

  @adoption_days 90
  @adoption_groups 5
  @adoption_min_downloads 25_000

  @doc """
  Each day's share of the package's downloads for groups of its versions, over
  the #{@adoption_days} days up to `last_day`, grouped by minor version and by
  version.

  The groups are the newest version and the #{@adoption_groups - 1} other
  versions with the most downloads in the last 7 days, newest version first,
  then `"Other"` for the rest. `releases` are
  sorted newest version first and `releases_views` holds their `"week"` and
  `"recent"` downloads from `releases_views/2`.

  Returns `nil` for a package with fewer than #{@adoption_min_downloads}
  downloads in the last 90 days, where a few downloads move the daily shares
  from 0% to 100% and back.
  """
  def version_adoption(package, releases, releases_views, last_day) do
    if sum_views(releases, releases_views, "recent") >= @adoption_min_downloads do
      adoption_charts(package, releases, releases_views, last_day)
    end
  end

  defp adoption_charts(package, releases, releases_views, last_day) do
    first_day = Date.add(last_day, 1 - @adoption_days)
    days = Enum.to_list(Date.range(first_day, last_day))
    minor = adoption_groups(releases, releases_views, :minor)
    version = adoption_groups(releases, releases_views, :version)

    rows =
      Download.by_release_groups(
        package.id,
        Enum.map(releases, & &1.id),
        adoption_group_indexes(minor, releases),
        adoption_group_indexes(version, releases),
        first_day,
        last_day
      )
      |> Repo.all()

    minor_counts = adoption_counts(rows, fn {day, group, _, dls} -> {{day, group}, dls} end)
    version_counts = adoption_counts(rows, fn {day, _, group, dls} -> {{day, group}, dls} end)
    totals = adoption_counts(rows, fn {day, _, _, dls} -> {day, dls} end)

    %{
      minor: adoption_chart(minor, minor_counts, totals, days),
      version: adoption_chart(version, version_counts, totals, days)
    }
  end

  # The newest group is always shown, so a release that has just come out has
  # its own band before it catches up with the older ones.
  defp adoption_groups(releases, releases_views, grouping) do
    groups =
      releases
      |> Enum.chunk_by(&adoption_key(&1, grouping))
      |> Enum.map(fn releases ->
        %{
          releases: releases,
          label: adoption_label(hd(releases), grouping),
          week: sum_views(releases, releases_views, "week"),
          recent: sum_views(releases, releases_views, "recent")
        }
      end)
      |> Enum.filter(&(&1.recent > 0))
      |> Enum.with_index()

    {top, rest} =
      case groups do
        [] ->
          {[], []}

        [newest | older] ->
          {top, rest} =
            older
            |> Enum.sort_by(fn {group, _index} -> {group.week, group.recent} end, :desc)
            |> Enum.split(@adoption_groups - 1)

          {[newest | top], rest}
      end

    top =
      top
      |> Enum.sort_by(fn {_group, index} -> index end)
      |> Enum.map(fn {group, _index} -> group end)

    other = %{
      label: "Other",
      releases: [],
      week: Enum.sum_by(rest, fn {group, _index} -> group.week end)
    }

    {top ++ [other], sum_views(releases, releases_views, "week")}
  end

  defp adoption_key(release, :minor), do: {release.version.major, release.version.minor}
  defp adoption_key(release, :version), do: release.version

  defp adoption_label(release, :minor),
    do: "#{release.version.major}.#{release.version.minor}.x"

  defp adoption_label(release, :version), do: to_string(release.version)

  defp sum_views(releases, releases_views, view) do
    Enum.sum_by(releases, &(releases_views[&1.id][view] || 0))
  end

  defp adoption_group_indexes({groups, _total_week}, releases) do
    indexes =
      for {group, index} <- Enum.with_index(groups),
          release <- group.releases,
          into: %{},
          do: {release.id, index}

    other = length(groups) - 1
    Enum.map(releases, &Map.get(indexes, &1.id, other))
  end

  defp adoption_counts(rows, fun) do
    Enum.reduce(rows, %{}, fn row, acc ->
      {key, dls} = fun.(row)
      Map.update(acc, key, dls, &(&1 + dls))
    end)
  end

  defp adoption_chart({groups, total_week}, counts, totals, days) do
    groups =
      groups
      |> Enum.with_index()
      |> Enum.map(fn {group, index} ->
        %{
          label: group.label,
          other?: group.releases == [],
          week_share: if(total_week > 0, do: group.week / total_week, else: 0.0),
          shares:
            Enum.map(days, fn day ->
              total = Map.get(totals, day, 0)
              if total > 0, do: Map.get(counts, {day, index}, 0) / total, else: 0.0
            end),
          released: first_release_day(group.releases, days)
        }
      end)
      |> Enum.reject(&(&1.other? and Enum.all?(&1.shares, fn share -> share == 0 end)))

    %{days: days, groups: groups}
  end

  defp first_release_day([], _days), do: nil

  defp first_release_day(releases, days) do
    {stable, pre} = Enum.split_with(releases, &(&1.version.pre == []))
    release = Enum.min_by(if(stable == [], do: pre, else: stable), & &1.inserted_at, DateTime)
    day = DateTime.to_date(release.inserted_at)

    if index = Enum.find_index(days, &(&1 == day)) do
      %{version: to_string(release.version), index: index}
    end
  end

  def packages_all_views(packages) do
    PackageDownload.packages_and_all_download_views(packages)
    |> Repo.all()
    |> Enum.reduce(%{}, fn {id, view, dls}, acc ->
      Map.update(acc, id, %{view => dls}, &Map.put(&1, view, dls))
    end)
  end

  def top_packages(repository, view, count) do
    top = Repo.all(PackageDownload.top(repository, view, count))

    packages =
      top
      |> Enum.map(fn {package, _downloads} -> package end)
      |> Packages.attach_latest_releases()

    Enum.zip_with(packages, top, fn package, {_package, downloads} ->
      {package, downloads}
    end)
  end

  def total() do
    PackageDownload.total()
    |> Repo.all()
    |> Map.new()
  end

  def for_period(package_or_release, group_by, opts \\ []) do
    date_filters = Keyword.take(opts, [:downloads_after, :downloads_before])
    date_filtered? = Enum.any?(date_filters, fn {_key, value} -> match?(%Date{}, value) end)

    base =
      case package_or_release do
        %Package{id: package_id} ->
          Download.by_period(package_id, group_by || :all)

        %Release{id: release_id} ->
          ReleaseDownloadBreakdown.by_period(release_id, group_by || :all, date_filtered?)
      end

    query =
      date_filters
      |> Enum.reduce(base, fn
        {:downloads_after, %Date{} = date}, query -> Download.since_date(query, date)
        {:downloads_after, nil}, query -> query
        {:downloads_before, %Date{} = date}, query -> Download.before_date(query, date)
        {:downloads_before, nil}, query -> query
      end)

    Repo.all(query)
  end

  def for_packages_period(packages, group_by, opts \\ []) do
    package_ids = Enum.map(packages, & &1.id)

    base = Download.by_packages_period(package_ids, group_by || :all)

    query =
      opts
      |> Keyword.take([:downloads_after, :downloads_before])
      |> Enum.reduce(base, fn
        {:downloads_after, %Date{} = date}, query -> Download.since_date(query, date)
        {:downloads_after, nil}, query -> query
        {:downloads_before, %Date{} = date}, query -> Download.before_date(query, date)
        {:downloads_before, nil}, query -> query
      end)

    query
    |> Repo.all()
    |> Enum.group_by(& &1.package_id)
  end
end
