defmodule HexpmWeb.API.RepositoryController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :fetch_repository when action in [:show]

  plug :authorize,
       [domains: [{"api", "read"}]]
       when action in [:index]

  plug :authorize,
       [domains: [{"api", "read"}], fun: {AuthHelpers, :organization_access}]
       when action in [:show]

  tags(["Repositories"])

  operation(:index,
    summary: "List repositories",
    description: """
    The public `hexpm` repository first, then by name the repositories of the authenticated
    user's organizations, or of an organization key's organization. Repositories of
    organizations whose single sign-on the user hasn't signed in with are left out.
    """,
    operation_id: "listRepositories",
    security: ApiSpec.optionally_authenticated(),
    responses: [
      ok: {"Repositories", "application/json", Schemas.Repositories},
      not_modified: ApiSpec.not_modified(),
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, or an OAuth token without `api` read access"
        )
    ]
  )

  operation(:show,
    summary: "Fetch a repository",
    description: "The public `hexpm` repository can be fetched without authentication.",
    operation_id: "getRepository",
    security: ApiSpec.optionally_authenticated(),
    parameters: [
      repository: [
        in: :path,
        type: :string,
        description:
          "Repository name. `hexpm` is the public repository, an organization's repository has the organization's name.",
        required: true
      ]
    ],
    responses: [
      ok: {"Repository", "application/json", Schemas.Repository},
      not_modified: ApiSpec.not_modified(),
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without `api` read access"),
      forbidden:
        ApiSpec.error(
          "The user's email isn't verified, an OAuth token without `api` read access, or the organization's single sign-on or two-factor authentication policy refuses the caller"
        ),
      not_found: ApiSpec.error("Repository not found or not accessible")
    ]
  )

  def index(conn, _params) do
    repositories =
      (Repositories.all_public() ++
         all_by_user(conn) ++
         all_by_organization(conn.assigns.current_organization))
      |> Enum.sort_by(fn repository ->
        if repository.id == 1, do: {0, nil}, else: {1, repository.name}
      end)

    when_stale(conn, repositories, [modified: false], fn conn ->
      conn
      |> api_cache(:logged_in)
      |> render(:index, repositories: repositories)
    end)
  end

  def show(conn, _params) do
    repository = conn.assigns.repository

    when_stale(conn, repository, fn conn ->
      conn
      |> api_cache(repository)
      |> render(:show, repository: repository)
    end)
  end

  defp all_by_user(conn) do
    case conn.assigns.current_user do
      nil ->
        []

      user ->
        conn
        |> HexpmWeb.SSOEnforcement.reachable(Organizations.all_by_user(user, [:repository]))
        |> Enum.map(& &1.repository)
    end
  end

  defp all_by_organization(nil), do: []
  defp all_by_organization(organization), do: [organization.repository]
end
