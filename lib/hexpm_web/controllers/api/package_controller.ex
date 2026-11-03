defmodule HexpmWeb.API.PackageController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  plug :fetch_repository when action in [:index]
  plug :maybe_fetch_package when action in [:show, :audit_logs]

  plug :authorize, domains: [{"api", "read"}], fun: {AuthHelpers, :organization_access}

  @sort_params ~w(name recent_downloads total_downloads inserted_at updated_at)
  @packages_per_page 100

  tags(["Packages"])

  operation(:index,
    summary: "List packages",
    description: """
    Lists packages in the public repository and, when authenticated, the repositories of the
    user's or organization's organizations. Packages include their releases and download counts.
    """,
    operation_id: "listPackages",
    security: ApiSpec.optionally_authenticated(),
    parameters: [
      sort: [
        in: :query,
        description: "Sort order, `downloads` is an alias of `total_downloads`",
        schema: %Schema{
          type: :string,
          enum: ~w(name recent_downloads total_downloads downloads inserted_at updated_at),
          default: "name"
        }
      ],
      search: [
        in: :query,
        type: :string,
        description: "Search query, see [Package search](#section/Package-search)"
      ],
      per_page: [
        in: :query,
        description: "Packages per page",
        schema: %Schema{type: :integer, maximum: 100, default: 100}
      ],
      page: ApiSpec.page_parameter()
    ],
    responses: [
      ok: {"Packages", "application/json", Schemas.Packages},
      not_modified: ApiSpec.not_modified(),
      not_found: ApiSpec.error("Repository not found or not accessible")
    ]
  )

  operation(:show,
    summary: "Fetch a package",
    description:
      "Includes the package's releases, retirements, security advisories, downloads and owners.",
    operation_id: "getPackage",
    security: ApiSpec.optionally_authenticated(),
    parameters: [name: [in: :path, type: :string, description: "Package name", required: true]],
    responses: [
      ok: {"Package", "application/json", Schemas.Package},
      not_modified: ApiSpec.not_modified(),
      not_found: ApiSpec.error("Package not found or not accessible")
    ]
  )

  operation(:audit_logs,
    summary: "List package audit logs",
    description: """
    Actions performed on the package, newest first. Packages in the public repository don't need
    credentials. A package in an organization's repository needs credentials of a member of the
    organization, other callers get `404 Not Found`.
    """,
    operation_id: "listPackageAuditLogs",
    security: ApiSpec.optionally_authenticated(),
    parameters: [
      name: [in: :path, type: :string, description: "Package name", required: true],
      page: ApiSpec.page_parameter()
    ],
    responses: [
      ok: {"Audit logs", "application/json", Schemas.AuditLogs},
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, an OAuth token without `api` read access, or the organization's single sign-on or two-factor authentication policy refuses the caller"
        ),
      not_found: ApiSpec.error("Package not found or not accessible")
    ]
  )

  def index(conn, params) do
    repositories = repositories(conn)
    page = Hexpm.Utils.safe_int(params["page"])
    search = Hexpm.Utils.parse_search(params["search"])
    sort = sort(params["sort"])
    per_page = Hexpm.Utils.safe_int(params["per_page"]) || @packages_per_page
    per_page = Enum.min([per_page, @packages_per_page])
    packages = Packages.search_with_versions(repositories, page, per_page, search, sort)

    when_stale(conn, packages, [modified: false], fn conn ->
      conn
      |> api_cache(repositories)
      |> render(:index, packages: packages)
    end)
  end

  def show(conn, params) do
    if package = conn.assigns.package do
      when_stale(conn, package, fn conn ->
        package = Packages.preload(package, releases_preload(params))

        owners = Enum.map(Owners.all(package, user: :emails), & &1.user)
        package = %{package | owners: owners}

        conn
        |> api_cache(conn.assigns.repository)
        |> render(:show, package: package)
      end)
    else
      not_found(conn)
    end
  end

  def audit_logs(conn, params) do
    if package = conn.assigns.package do
      audit_logs = AuditLogs.all_by(package, Hexpm.Utils.safe_int(params["page"]), 100)

      render(conn, :audit_logs, audit_logs: audit_logs)
    else
      not_found(conn)
    end
  end

  defp releases_preload(%{"release_downloads" => "true"}) do
    if Hexpm.FeatureFlags.mode(:release_download_breakdowns) == :enabled,
      do: {:releases, :download_breakdowns},
      else: :releases
  end

  defp releases_preload(_params), do: :releases

  defp sort(nil), do: sort("name")
  defp sort("downloads"), do: sort("total_downloads")
  defp sort(param), do: Hexpm.Utils.safe_to_atom(param, @sort_params)

  defp repositories(conn) do
    cond do
      repository = conn.assigns.repository ->
        [repository]

      conn.assigns.current_user ->
        HexpmWeb.SSOEnforcement.reachable_repositories(conn)

      organization = conn.assigns.current_organization ->
        [Repository.hexpm(), organization.repository]

      true ->
        [Repository.hexpm()]
    end
  end
end
