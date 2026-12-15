defmodule Hexpm.Repository.DownloadsTest do
  use Hexpm.DataCase, async: true

  alias Hexpm.Repository.{Downloads, ReleaseDownloadBreakdown, Releases}

  describe "version_adoption/4" do
    test "is nil below 25 000 downloads in 90 days" do
      package = insert(:package)
      release = insert(:release, package: package, version: "1.0.0")

      insert(:download,
        package: package,
        release: release,
        downloads: 24_999,
        day: database_days_ago(1)
      )

      :ok = Repo.refresh_view(ReleaseDownloadBreakdown, concurrently: false)

      releases = Releases.all(package)
      releases_views = Downloads.releases_views(releases, ["week", "recent"])

      assert Downloads.version_adoption(package, releases, releases_views, database_days_ago(1)) ==
               nil
    end

    setup do
      package = insert(:package)
      last_day = database_days_ago(1)
      old = DateTime.add(DateTime.utc_now(), -365, :day)

      downloads = [
        {"0.1.0", 1_000},
        {"0.2.0", 2_000},
        {"1.0.0", 10_000},
        {"1.1.0", 20_000},
        {"1.2.0", 30_000},
        {"1.3.0", 5_000},
        {"1.3.1", 16_000},
        {"2.0.0", 40_000}
      ]

      for {version, count} <- downloads do
        inserted_at =
          if version == "2.0.0",
            do: DateTime.new!(Date.add(last_day, -9), ~T[12:00:00]),
            else: old

        release = insert(:release, package: package, version: version, inserted_at: inserted_at)
        insert(:download, package: package, release: release, downloads: count, day: last_day)
      end

      :ok = Repo.refresh_view(ReleaseDownloadBreakdown, concurrently: false)

      releases = Releases.all(package)
      releases_views = Downloads.releases_views(releases, ["week", "recent"])

      %{
        adoption: Downloads.version_adoption(package, releases, releases_views, last_day),
        last_day: last_day
      }
    end

    test "groups by minor version", %{adoption: adoption, last_day: last_day} do
      %{days: days, groups: groups} = adoption.minor

      assert length(days) == 90
      assert List.last(days) == last_day

      assert Enum.map(groups, &{&1.label, List.last(&1.shares)}) == [
               {"2.0.x", 40_000 / 124_000},
               {"1.3.x", 21_000 / 124_000},
               {"1.2.x", 30_000 / 124_000},
               {"1.1.x", 20_000 / 124_000},
               {"1.0.x", 10_000 / 124_000},
               {"Other", 3_000 / 124_000}
             ]

      assert Enum.all?(groups, &(hd(&1.shares) == 0.0))
      assert hd(groups).week_share == 40_000 / 124_000
      assert hd(groups).released == %{version: "2.0.0", index: 80}
      assert Enum.all?(tl(groups), &is_nil(&1.released))
    end

    test "always shows the newest version" do
      package = insert(:package)
      last_day = database_days_ago(1)

      for {version, count} <- [
            {"1.0.0", 60_000},
            {"1.1.0", 50_000},
            {"1.2.0", 40_000},
            {"1.3.0", 30_000},
            {"1.4.0", 20_000},
            {"1.5.0", 1_000}
          ] do
        release = insert(:release, package: package, version: version)
        insert(:download, package: package, release: release, downloads: count, day: last_day)
      end

      :ok = Repo.refresh_view(ReleaseDownloadBreakdown, concurrently: false)
      releases = Releases.all(package)
      releases_views = Downloads.releases_views(releases, ["week", "recent"])
      adoption = Downloads.version_adoption(package, releases, releases_views, last_day)

      assert Enum.map(adoption.version.groups, & &1.label) ==
               ["1.5.0", "1.3.0", "1.2.0", "1.1.0", "1.0.0", "Other"]
    end

    test "groups by version", %{adoption: adoption} do
      assert Enum.map(adoption.version.groups, &{&1.label, List.last(&1.shares)}) == [
               {"2.0.0", 40_000 / 124_000},
               {"1.3.1", 16_000 / 124_000},
               {"1.2.0", 30_000 / 124_000},
               {"1.1.0", 20_000 / 124_000},
               {"1.0.0", 10_000 / 124_000},
               {"Other", 8_000 / 124_000}
             ]
    end
  end
end
