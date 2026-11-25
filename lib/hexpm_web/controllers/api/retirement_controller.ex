defmodule HexpmWeb.API.RetirementController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :maybe_fetch_package when action in [:create_all]
  plug :maybe_fetch_release when action in [:create, :delete]

  plug :authorize, domains: ["publish", "package"], fun: {AuthHelpers, :package_owner}

  tags(["Releases"])

  @name_parameter [in: :path, type: :string, description: "Package name", required: true]
  @version_parameter [
    in: :path,
    type: :string,
    description: "Release version, a [Semantic Version](https://semver.org/)",
    required: true
  ]

  operation(:create_all,
    summary: "Retire all releases of a package",
    description: """
    Marks every release of the package as retired with the same reason and message. Releases that
    are already retired keep their retirement unless `replace` is `true`. Requires an owner of the
    package.
    """,
    operation_id: "retirePackage",
    security: ApiSpec.authenticated(),
    parameters: [name: @name_parameter],
    request_body: {"Retirement", "application/json", Schemas.RetireAllReleases, required: true},
    responses: [
      no_content: "Releases retired",
      bad_request: ApiSpec.error("The authenticated user is deactivated"),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden: ApiSpec.error("Credentials without permission to retire the package"),
      not_found: ApiSpec.error("Package not found or not accessible"),
      unprocessable_entity: ApiSpec.error("Invalid retirement"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  operation(:create,
    summary: "Retire a release",
    description: """
    Marks a release as retired. A retired release can still be resolved and fetched, and clients
    warn when they use it. Retiring a retired release replaces its retirement. Requires an owner of
    the package.
    """,
    operation_id: "retireRelease",
    security: ApiSpec.authenticated(),
    parameters: [name: @name_parameter, version: @version_parameter],
    request_body: {"Retirement", "application/json", Schemas.RetireRelease, required: true},
    responses: [
      no_content: "Release retired",
      bad_request:
        ApiSpec.error(
          "Version isn't a valid semantic version, or the authenticated user is deactivated"
        ),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden: ApiSpec.error("Credentials without permission to retire the release"),
      not_found: ApiSpec.error("Release not found or not accessible"),
      unprocessable_entity: ApiSpec.error("Invalid retirement"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  operation(:delete,
    summary: "Unretire a release",
    description: """
    Removes the retirement of a release. Succeeds whether or not the release is retired. Requires
    an owner of the package.
    """,
    operation_id: "unretireRelease",
    security: ApiSpec.authenticated(),
    parameters: [name: @name_parameter, version: @version_parameter],
    responses: [
      no_content: "Release unretired",
      bad_request:
        ApiSpec.error(
          "Version isn't a valid semantic version, or the authenticated user is deactivated"
        ),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden: ApiSpec.error("Credentials without permission to unretire the release"),
      not_found: ApiSpec.error("Release not found or not accessible"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  def create_all(conn, params) do
    if package = conn.assigns.package do
      {replace?, params} = Map.pop(params, "replace", false)

      case Releases.retire(package, params,
             audit: audit_data(conn),
             replace: replace? in [true, "true"]
           ) do
        {:ok, _count} ->
          conn
          |> api_cache(:private)
          |> send_resp(204, "")

        {:error, _, changeset, _} ->
          validation_failed(conn, changeset)
      end
    else
      not_found(conn)
    end
  end

  def create(conn, params) do
    package = conn.assigns.package

    if release = conn.assigns.release do
      case Releases.retire(package, release, params, audit: audit_data(conn)) do
        :ok ->
          conn
          |> api_cache(:private)
          |> send_resp(204, "")

        {:error, _, changeset, _} ->
          validation_failed(conn, changeset)
      end
    else
      not_found(conn)
    end
  end

  def delete(conn, _params) do
    package = conn.assigns.package

    if release = conn.assigns.release do
      Releases.unretire(package, release, audit: audit_data(conn))

      conn
      |> api_cache(:private)
      |> send_resp(204, "")
    else
      not_found(conn)
    end
  end
end
