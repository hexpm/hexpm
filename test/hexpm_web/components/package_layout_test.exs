defmodule HexpmWeb.Components.PackageLayoutTest do
  use HexpmWeb.ConnCase, async: false

  alias Hexpm.Diff.Cache

  setup do
    PlugAttack.Storage.Ets.clean(HexpmWeb.Plugs.Attack.Storage)

    package = insert(:package, name: "layout_tabs")
    dependency = insert(:package)
    insert(:release, package: package, version: "1.0.0")
    release = insert(:release, package: package, version: "2.0.0")
    insert(:requirement, release: release, dependency: dependency, requirement: "~> 1.0")

    Repo.insert!(%Hexpm.Repository.ReleaseDocFiles{
      release_id: release.id,
      files: %{"readme" => "README.md", "changelog" => "CHANGELOG.md"}
    })

    dependant = insert(:package)
    dependant_release = insert(:release, package: dependant)
    insert(:requirement, release: dependant_release, dependency: package, requirement: "~> 2.0")
    recompute_dependants(dependant)

    put_preview_files(package, release, [{"README.md", "readme"}])
    put_ready_diff(package)

    %{package: package}
  end

  test "every package page renders the same tabs", %{package: package} do
    pages = [
      "/packages/#{package.name}",
      "/packages/#{package.name}/2.0.0",
      "/packages/#{package.name}/versions",
      "/packages/#{package.name}/dependents",
      "/packages/#{package.name}/audit-logs",
      "/packages/#{package.name}/2.0.0/dependencies",
      "/packages/#{package.name}/2.0.0/files",
      "/diff/#{package.name}/1.0.0..2.0.0"
    ]

    expected = %{
      desktop: ["Documentation", "2 Versions", "1 Dependency", "1 Dependant", "Files", "Activity"],
      mobile: [
        "Documentation",
        "Changelog",
        "2 Versions",
        "1 Dependency",
        "1 Dependant",
        "Files",
        "Activity"
      ]
    }

    assert Map.new(pages, &{&1, tabs(&1)}) == Map.new(pages, &{&1, expected})
  end

  defp tabs(path) do
    document =
      build_conn()
      |> get(path)
      |> html_response(200)
      |> LazyHTML.from_document()

    %{
      desktop: labels(document, "#package-tabs a span"),
      mobile: labels(document, ".package-tabs-mobile-menu a span")
    }
  end

  defp labels(document, selector) do
    document
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  defp put_preview_files(package, release, files) do
    prefix = "#{package.name}-#{release.version}"

    Hexpm.Store.put(
      :preview_bucket,
      "file_lists/#{prefix}.json",
      Jason.encode!(Enum.map(files, &elem(&1, 0)))
    )

    for {filename, contents} <- files do
      Hexpm.Store.put(
        :preview_bucket,
        "files/#{package.name}/#{release.version}/#{filename}",
        contents
      )
    end
  end

  defp put_ready_diff(package) do
    {:ok, request} = Hexpm.Diff.prepare("hexpm", package.name, "1.0.0", "2.0.0", [])
    Cache.put_piece!(request, 0, %{type: "too_large", file: "file.bin"})

    Cache.put_metadata!(request, %{
      total_diffs: 1,
      total_additions: 1,
      total_deletions: 1,
      files_changed: 1,
      files: ["file.bin"]
    })
  end
end
