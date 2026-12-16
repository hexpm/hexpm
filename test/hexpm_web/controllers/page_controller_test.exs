defmodule HexpmWeb.PageControllerTest do
  use HexpmWeb.ConnCase

  alias Hexpm.Repository.{
    PackageDownload,
    ReleaseDownloadBreakdown
  }

  setup do
    seconds_in_a_day = 86400

    today = NaiveDateTime.utc_now()

    first_date = NaiveDateTime.add(today, -14 * seconds_in_a_day)
    second_date = NaiveDateTime.add(today, -13 * seconds_in_a_day)
    third_date = NaiveDateTime.add(today, -12 * seconds_in_a_day)

    p1 = insert(:package, inserted_at: first_date, updated_at: first_date)
    p2 = insert(:package, inserted_at: second_date, updated_at: second_date)
    p3 = insert(:package, inserted_at: third_date, updated_at: third_date)

    base_date = NaiveDateTime.add(today, -12 * seconds_in_a_day)
    rel1 = insert(:release, package: p1, version: "0.0.1", inserted_at: %{base_date | second: 01})
    insert(:release, package: p1, version: "0.0.2", inserted_at: %{base_date | second: 02})
    insert(:release, package: p1, version: "0.1.0", inserted_at: %{base_date | second: 03})
    rel2 = insert(:release, package: p2, version: "0.0.1", inserted_at: %{base_date | second: 04})
    insert(:release, package: p2, version: "0.0.2", inserted_at: %{base_date | second: 05})
    insert(:release, package: p3, version: "0.0.1", inserted_at: %{base_date | second: 06})

    insert(:download,
      package: p1,
      release: rel1,
      downloads: 7,
      day: NaiveDateTime.to_date(base_date)
    )

    insert(:download,
      package: p2,
      release: rel2,
      downloads: 2,
      day: NaiveDateTime.to_date(base_date)
    )

    insert(:download, package: p2, release: rel2, downloads: 1, day: database_days_ago(91))

    Repo.refresh_view(PackageDownload)
    Repo.refresh_view(ReleaseDownloadBreakdown)

    %{package1: p1, package2: p2, package3: p3}
  end

  test "index", c do
    conn = get(build_conn(), "/")

    assert conn.status == 200
    assert conn.assigns.total["all"] == 10
    assert conn.assigns.total["week"] == 0
    assert conn.assigns.num_packages == 3
    assert conn.assigns.num_releases == 6
    assert Enum.count(conn.assigns.releases_new) == 6
    assert Enum.count(conn.assigns.package_new) == 3

    assert [{package1, 7}, {package2, 2}] = conn.assigns.package_top
    assert package1.id == c.package1.id
    assert package1.latest_release.version == "0.1.0"
    assert package2.id == c.package2.id
    assert package2.latest_release.version == "0.0.2"

    html = response(conn, 200)
    assert html =~ "$9 / user / month"
    assert html =~ "Free organizations can publish public policies for public Hex packages"

    assert html =~
             "Paid organizations can also publish private policies covering public and private packages"
  end

  test "index resolves the latest version of each new package", c do
    conn = get(build_conn(), "/")

    versions =
      Map.new(conn.assigns.package_new, fn {name, _inserted_at, _meta, version, _downloads} ->
        {name, version && to_string(version)}
      end)

    assert versions[c.package1.name] == "0.1.0"
    assert versions[c.package2.name] == "0.0.2"
    assert versions[c.package3.name] == "0.0.1"
  end

  test "index renders relative time for new and recently updated packages" do
    html = build_conn() |> get("/") |> response(200)

    refute html =~ ~r/<span[^>]*title="[^"]+">\s*<span[^>]*title="[^"]+">/

    assert html =~ ~r/(week|weeks|day|days|hour|hours|minute|minutes) ago/
  end

  test "footer links to the abuse policy as Report Abuse" do
    html = build_conn() |> get("/") |> response(200)

    assert html =~ ~r{<a[^>]*href="/policies/abuse"[^>]*>\s*Report Abuse\s*</a>}
  end

  test "pricing identifies per-user pricing and organization policy tiers" do
    html = build_conn() |> get("/pricing") |> response(200)

    document = LazyHTML.from_document(html)

    assert prices(document, ".monthly-active") == [
             "$0 / user / month",
             "$9 / user / month"
           ]

    assert prices(document, ".price-display.hidden") == [
             "$0 / user / year",
             "$90 / user / year"
           ]

    assert html =~ "Private Dependency Policies"
    refute html =~ "Public and Private Dependency Policies"
    assert html =~ "Every organization can publish public policies for public Hex packages"
    assert html =~ "Paid organizations can also publish private policies"
  end

  test "sponsors lists each sponsor with a logo served from priv/static" do
    html = build_conn() |> get("/sponsors") |> response(200)

    logos =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("article img")
      |> Enum.map(&{LazyHTML.attribute(&1, "alt"), LazyHTML.attribute(&1, "src")})

    assert [
             {["Dashbit logo"], ["/images/dashbit.png"]},
             {["Fastly logo"], ["/images/fastly.png"]},
             {["Typesense logo"], ["/images/typesense.svg"]}
           ] = logos

    for {_alt, [src]} <- logos do
      assert File.exists?(Application.app_dir(:hexpm, Path.join("priv/static", src)))
    end
  end

  test "index renders long package names without overlapping version and time" do
    long_name = "opentelemetry_semantic_conventions"

    package =
      insert(:package,
        name: long_name,
        inserted_at: NaiveDateTime.utc_now(),
        updated_at: NaiveDateTime.utc_now(),
        meta: build(:package_metadata, description: "Distributed shared dictionary")
      )

    insert(:release, package: package, version: "0.1.0", inserted_at: NaiveDateTime.utc_now())

    html = build_conn() |> get("/") |> response(200)

    assert html =~ long_name
    assert html =~ "truncate"
  end

  defp prices(document, selector) do
    document
    |> LazyHTML.query(selector)
    |> Enum.map(fn element ->
      element
      |> LazyHTML.text()
      |> String.replace(~r/\s+/, " ")
      |> String.trim()
    end)
  end
end
