defmodule HexpmWeb.PackageLayoutAssignsTest do
  use HexpmWeb.ConnCase, async: true

  alias HexpmWeb.PackageLayoutAssigns

  test "skips sidebar data without the sidebar and keeps what the tabs show" do
    package = insert(:package) |> Repo.preload(:repository)
    release = insert(:release, package: package)
    insert(:requirement, release: release, dependency: insert(:package), requirement: "~> 1.0")

    dependant_release = insert(:release, package: insert(:package))
    insert(:requirement, release: dependant_release, dependency: package, requirement: "~> 1.0")
    recompute_dependants(dependant_release.package)

    conn = Plug.Conn.assign(build_conn(), :current_user, nil)

    assigns =
      PackageLayoutAssigns.for_package(conn, package,
        releases: [release],
        current_release: release,
        sidebar?: false
      )

    assert assigns[:sidebar?] == false
    assert assigns[:owners] == []
    assert assigns[:downloads] == %{}
    assert assigns[:daily_graph] == []
    assert assigns[:release_downloads] == %{}
    assert assigns[:release_daily_graph] == []
    assert assigns[:dependants_count] == 1
    assert [_] = assigns[:current_release].requirements
  end
end
