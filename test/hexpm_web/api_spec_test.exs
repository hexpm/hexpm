defmodule HexpmWeb.ApiSpecTest do
  use ExUnit.Case, async: true

  alias OpenApiSpex.Operation

  setup_all do
    %{spec: HexpmWeb.ApiSpec.spec()}
  end

  defp operations(spec) do
    for {path, path_item} <- spec.paths,
        {verb, %Operation{} = operation} <- Map.from_struct(path_item),
        do: {path, verb, operation}
  end

  test "documents every API route", %{spec: spec} do
    documented =
      HexpmWeb.Router.__routes__()
      |> Enum.filter(&HexpmWeb.ApiSpec.documented_route?/1)
      |> MapSet.new(&{HexpmWeb.ApiSpec.open_api_path(&1.path), &1.verb})

    assert MapSet.new(operations(spec), fn {path, verb, _} -> {path, verb} end) == documented
  end

  test "leaves out partner and deprecated routes", %{spec: spec} do
    refute Map.has_key?(spec.paths, "/api/github/secret-scanning")
    refute Map.has_key?(spec.paths, "/api/users/{name}/contact")
    refute Map.has_key?(spec.paths, "/api/users/{name}/test")
  end

  test "operation ids are unique", %{spec: spec} do
    ids = Enum.map(operations(spec), fn {_, _, operation} -> operation.operationId end)
    assert ids -- Enum.uniq(ids) == []
  end

  test "repository scoped routes get their own operation", %{spec: spec} do
    package = spec.paths["/api/packages/{name}"].get
    scoped = spec.paths["/api/repos/{repository}/packages/{name}"].get

    assert package.operationId == "getPackage"
    assert scoped.operationId == "getPackageInRepository"
    assert scoped.summary == package.summary <> " in a repository"
    refute Enum.any?(package.parameters, &(&1.name == :repository))
    assert %{in: :path, required: true} = Enum.find(scoped.parameters, &(&1.name == :repository))
  end

  test "organization scoped key routes get their own operation", %{spec: spec} do
    scoped = spec.paths["/api/orgs/{organization}/keys"].get

    assert scoped.operationId == "listKeysInOrganization"
    assert Enum.any?(scoped.parameters, &(&1.name == :organization))
  end

  test "staged docs have their own operation", %{spec: spec} do
    assert spec.paths["/api/packages/{name}/releases/{version}/staged"].get.operationId ==
             "getStagedRelease"

    assert spec.paths["/api/packages/{name}/releases/{version}/docs/staged"].get.operationId ==
             "getStagedDocs"
  end

  test "every operation documents the pipeline responses", %{spec: spec} do
    for {path, verb, operation} <- operations(spec), status <- [400, 429, 503] do
      assert Map.has_key?(operation.responses, status),
             "#{verb} #{path} doesn't document #{status}"
    end
  end
end
