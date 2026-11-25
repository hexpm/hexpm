defmodule HexpmWeb.API.StagedReleaseController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.Repository.{StagedRelease, StagedReleases}
  alias Hexpm.Repo
  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :maybe_fetch_package

  plug :authorize,
    authentication: :required,
    domains: [{"api", "read"}, "package"],
    allow_workload_identity: true,
    fun: {AuthHelpers, :package_owner}

  plug :fetch_staged

  tags(["Releases"])

  @parameters [
    name: [in: :path, type: :string, description: "Package name", required: true],
    version: [in: :path, type: :string, description: "Release version", required: true]
  ]

  operation(:show,
    summary: "Fetch a staged release",
    description: """
    A release tarball published to a package that requires staged publishing, held until a
    package owner approves it. Readable by the credential that staged it and by users who can
    approve it. After the staged release is approved, rejected or expires, it stays readable
    with the status `approved`, `rejected` or `expired`.
    """,
    operation_id: "getStagedRelease",
    security: ApiSpec.authenticated(),
    parameters: @parameters,
    responses: [
      ok: {"Staged release", "application/json", Schemas.StagedRelease},
      bad_request: ApiSpec.error("Deactivated user account"),
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or an API key without read access"),
      forbidden:
        ApiSpec.error(
          "Unverified email, a token without read scope, credentials without access to the package, or the organization's SSO or billing requirements aren't met"
        ),
      not_found: ApiSpec.error("Staged release not found or not accessible")
    ]
  )

  operation(:show_docs,
    summary: "Fetch staged documentation",
    description: """
    A documentation tarball published to a package that requires staged publishing, held until
    a package owner approves it. Readable by the credential that staged it and by users who can
    approve it. After the staged documentation is approved, rejected or expires, it stays
    readable with the status `approved`, `rejected` or `expired`.
    """,
    operation_id: "getStagedDocs",
    security: ApiSpec.authenticated(),
    parameters: @parameters,
    responses: [
      ok: {"Staged documentation", "application/json", Schemas.StagedRelease},
      bad_request: ApiSpec.error("Deactivated user account"),
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or an API key without read access"),
      forbidden:
        ApiSpec.error(
          "Unverified email, a token without read scope, credentials without access to the package, or the organization's SSO or billing requirements aren't met"
        ),
      not_found: ApiSpec.error("Staged documentation not found or not accessible")
    ]
  )

  def show(conn, _params) do
    staged = conn.assigns.staged_release

    if StagedReleases.readable?(staged, audit_data(conn)) do
      status =
        conn.assigns.staged_status ||
          if(StagedReleases.expired?(staged), do: "expired", else: "staged")

      conn |> api_cache(:private) |> render(:show, staged_release: staged, status: status)
    else
      not_found(conn)
    end
  end

  defp fetch_staged(conn, _opts) do
    %{"repository" => repository_name, "name" => name, "version" => version} = conn.params
    kind = conn.assigns.staged_kind

    {staged, status} =
      case StagedReleases.get(repository_name, name, version, kind) do
        nil -> terminal(conn.assigns.repository, name, version, kind)
        staged -> {staged, nil}
      end

    if staged do
      conn
      |> assign(:staged_release, staged)
      |> assign(:staged_status, status)
    else
      conn |> not_found() |> halt()
    end
  end

  defp terminal(repository, name, version, kind) do
    with %Repository{} <- repository,
         {:ok, version} <- Version.parse(version),
         log when not is_nil(log) <-
           Repo.one(
             from(l in AuditLog,
               where:
                 l.action in ["release.approve", "release.reject", "release.stage_expire"] and
                   fragment("? -> 'staged_release' ->> 'repository_id'", l.params) ==
                     ^to_string(repository.id) and
                   fragment("? -> 'staged_release' ->> 'name'", l.params) == ^name and
                   fragment("? -> 'staged_release' ->> 'version'", l.params) ==
                     ^to_string(version) and
                   fragment("? -> 'staged_release' ->> 'kind'", l.params) == ^kind,
               order_by: [desc: l.id],
               limit: 1
             )
           ) do
      data = log.params["staged_release"]

      staged =
        %StagedRelease{
          repository_id: data["repository_id"],
          name: data["name"],
          version: version,
          kind: data["kind"],
          key_id: data["key_id"],
          workload_identity_id: data["workload_identity_id"],
          user_id: data["user_id"],
          organization_id: data["organization_id"],
          credential_type: data["credential_type"],
          credential_name: data["credential_name"],
          outer_checksum: decode_checksum(data["outer_checksum"]),
          docs_checksum: decode_checksum(data["docs_checksum"]),
          expires_at: parse_expiry(data["expires_at"])
        }
        |> Repo.preload(repository: :organization)

      {staged,
       %{
         "release.approve" => "approved",
         "release.reject" => "rejected",
         "release.stage_expire" => "expired"
       }[log.action]}
    else
      _ -> {nil, nil}
    end
  end

  defp decode_checksum(nil), do: nil
  defp decode_checksum(checksum), do: Base.decode16!(checksum, case: :mixed)

  defp parse_expiry(value) do
    {:ok, datetime, _} = DateTime.from_iso8601(value)
    datetime
  end
end
