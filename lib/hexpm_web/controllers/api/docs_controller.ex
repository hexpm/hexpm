defmodule HexpmWeb.API.DocsController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.Repository.StagedReleases
  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.{Header, Schema}

  @tarball_max_size 16 * 1024 * 1024
  @tarball_max_uncompressed_size 128 * 1024 * 1024
  @revert_blocked "This package uses staged publishing, so API keys can't revert it. " <>
                    "Revert with your Hex account and a two-factor code."

  plug :maybe_fetch_release

  plug :authorize,
       [
         domains: [{"api", "read"}],
         fun: [{AuthHelpers, :organization_access}, {AuthHelpers, :organization_billing_active}]
       ]
       when action in [:show]

  plug :authorize,
       [
         domains: ["publish", "package"],
         allow_workload_identity: true,
         fun: [{AuthHelpers, :package_owner}, {AuthHelpers, :organization_billing_active}]
       ]
       when action in [:create]

  plug :authorize,
       [
         domains: ["publish", "package"],
         fun: [{AuthHelpers, :package_owner}, {AuthHelpers, :organization_billing_active}]
       ]
       when action in [:delete]

  plug :require_release when action in [:show, :delete]
  plug :require_docs_target when action in [:create]

  plug :fetch_body, [max_size: @tarball_max_size] when action in [:create]

  tags(["Documentation"])

  @name_parameter [in: :path, type: :string, description: "Package name", required: true]
  @version_parameter [
    in: :path,
    type: :string,
    description: "Release version, a [Semantic Version](https://semver.org/)",
    required: true
  ]

  operation(:show,
    summary: "Fetch release documentation",
    description: """
    Redirects to the documentation tarball of the release on the repository CDN, for example
    `https://repo.hex.pm/docs/plug-1.0.0.tar.gz`.
    """,
    operation_id: "getReleaseDocs",
    security: ApiSpec.optionally_authenticated(),
    parameters: [name: @name_parameter, version: @version_parameter],
    responses: [
      found:
        {"Redirect to the documentation tarball", "text/html", %Schema{type: :string},
         headers: %{
           "location" => %Header{
             description: "URL of the documentation tarball",
             schema: %Schema{type: :string, format: :uri}
           }
         }},
      bad_request:
        ApiSpec.error(
          "Version isn't a valid semantic version, or the authenticated user is deactivated"
        ),
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without read access"),
      forbidden:
        ApiSpec.error(
          "Credentials without access to the repository, or the organization has no active billing"
        ),
      not_found: ApiSpec.error("Release not found, not accessible or without documentation")
    ]
  )

  operation(:create,
    summary: "Publish release documentation",
    description: """
    Uploads the documentation of a release, replacing any earlier upload. Documentation can be
    changed at any time by the package owners. The body is a gzipped tarball of the files served
    as documentation, which should have an `index.html` at the root. It can be at most 16 MiB
    compressed and 128 MiB uncompressed.

    On hex.pm the tarball is served at `https://repo.hex.pm/docs/{name}-{version}.tar.gz` and its
    contents at `https://hexdocs.pm/{name}/{version}`. The latest upload is also served at
    `https://hexdocs.pm/{name}`.

    When the package requires staged publishing for the credential, or the release is itself
    staged, the documentation is staged instead of published. The response then describes the
    staged release, which an owner approves on the dashboard.

    Requires an owner of the package. Workload identity tokens of the package can publish.
    Clients that send `Expect: 100-continue` get the `100 Continue` response after
    authorization, so a refused upload isn't sent.
    """,
    operation_id: "publishReleaseDocs",
    security: ApiSpec.authenticated(),
    parameters: [name: @name_parameter, version: @version_parameter],
    request_body:
      {"Gzipped tarball of the documentation", "application/octet-stream",
       %Schema{type: :string, format: :binary}, required: true},
    responses: [
      created:
        {"""
         Documentation published or staged. A published upload has an empty body and `Location`
         is the documentation tarball. A staged upload returns the staged release and
         `Location` is its URL.
         """, "application/json", Schemas.StagedRelease,
         headers: %{
           "location" => %Header{
             description: "Documentation tarball or staged release URL",
             schema: %Schema{type: :string, format: :uri}
           }
         }},
      bad_request:
        ApiSpec.error(
          "Version isn't a valid semantic version, or the authenticated user is deactivated"
        ),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden: ApiSpec.error("Credentials without permission to publish the documentation"),
      not_found: ApiSpec.error("Release not found or not accessible"),
      length_required: ApiSpec.error("`Expect: 100-continue` sent without `Content-Length`"),
      request_entity_too_large: ApiSpec.error("Body larger than 20 MB"),
      unprocessable_entity:
        ApiSpec.error("Invalid tarball, too large, or the documentation can't be staged"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  operation(:delete,
    summary: "Remove release documentation",
    description: """
    Removes the documentation of a release. Succeeds when the release has no documentation.
    Requires an owner of the package. Workload identity tokens can't remove documentation. When
    [staged publishing](#section/Staged-publishing) applies to the package, API keys and
    organization client credentials tokens can't remove its documentation.
    """,
    operation_id: "deleteReleaseDocs",
    security: ApiSpec.authenticated(),
    parameters: [name: @name_parameter, version: @version_parameter],
    responses: [
      no_content: "Documentation removed",
      bad_request:
        ApiSpec.error(
          "Version isn't a valid semantic version, or the authenticated user is deactivated"
        ),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden:
        ApiSpec.error(
          "Credentials without permission to remove the documentation, a workload identity token, or the package requires staged publishing"
        ),
      not_found: ApiSpec.error("Release not found or not accessible"),
      unprocessable_entity: ApiSpec.error("Release is being published"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  def show(conn, _params) do
    repository = conn.assigns.repository
    package = conn.assigns.package
    release = conn.assigns.release

    if release.has_docs do
      redirect(conn, external: Hexpm.Utils.docs_tarball_url(repository, package, release))
    else
      not_found(conn)
    end
  end

  def create(conn, %{"body" => body_path}) do
    %{size: size} = File.stat!(body_path)

    cond do
      size > @tarball_max_size ->
        validation_failed(conn, %{tar: "too big"})

      error = check_gzip(body_path) ->
        validation_failed(conn, %{tar: error})

      error = check_tarball(body_path) ->
        validation_failed(conn, %{tar: error})

      true ->
        repository = conn.assigns.repository
        package = conn.assigns.package
        release = conn.assigns.release
        request_id = List.first(get_resp_header(conn, "x-request-id"))

        if is_nil(release) ||
             StagedReleases.find(
               repository,
               conn.params["name"],
               conn.params["version"],
               "release"
             ) ||
             StagedReleases.required?(repository, package, audit_data(conn)) do
          case StagedReleases.stage_docs(
                 repository,
                 conn.params["name"],
                 conn.params["version"],
                 body_path,
                 audit_data(conn)
               ) do
            {:ok, %{staged_release: staged}} ->
              conn
              |> put_resp_header("location", HexpmWeb.ViewHelpers.url_for_staged_release(staged))
              |> api_cache(:private)
              |> put_status(201)
              |> put_view(HexpmWeb.API.StagedReleaseView)
              |> render(:show, staged_release: staged, status: "staged")

            {:error, reason} when is_atom(reason) ->
              validation_failed(conn, %{staged_release: Atom.to_string(reason)})

            {:error, changeset} ->
              validation_failed(conn, changeset)
          end
        else
          case Releases.publish_docs(package, release, body_path, audit: audit_data(conn)) do
            {:ok, %{staged_release: staged}} ->
              conn
              |> put_resp_header("location", HexpmWeb.ViewHelpers.url_for_staged_release(staged))
              |> api_cache(:private)
              |> put_status(201)
              |> put_view(HexpmWeb.API.StagedReleaseView)
              |> render(:show, staged_release: staged, status: "staged")

            {:ok, _} ->
              log_tarball(repository.name, package.name, release.version, request_id, body_path)

              conn
              |> put_resp_header(
                "location",
                Hexpm.Utils.docs_tarball_url(repository, package, release)
              )
              |> api_cache(repository)
              |> send_resp(201, "")

            {:error, reason} when is_atom(reason) ->
              validation_failed(conn, %{staged_release: Atom.to_string(reason)})

            {:error, changeset} ->
              validation_failed(conn, changeset)
          end
        end
    end
  end

  def delete(conn, _params) do
    if StagedReleases.reverts_blocked?(
         conn.assigns.repository,
         conn.assigns.package,
         audit_data(conn)
       ) do
      AuthHelpers.forbidden(conn, @revert_blocked)
    else
      case Releases.revert_docs(conn.assigns.release, audit: audit_data(conn)) do
        result when result in [:ok, nil] ->
          conn |> api_cache(:private) |> send_resp(204, "")

        {:error, :publish_policy, :staging_required, _} ->
          AuthHelpers.forbidden(conn, @revert_blocked)

        {:error, _, changeset, _} ->
          validation_failed(conn, changeset)
      end
    end
  end

  # Without a package, any publisher passes authorization, so only the
  # credential that staged the release may learn that it exists.
  defp require_docs_target(conn, _opts) do
    %{repository: repository, package: package, release: release} = conn.assigns

    staged =
      repository &&
        StagedReleases.find(repository, conn.params["name"], conn.params["version"], "release")

    if release || (staged && (package || StagedReleases.staged_by?(staged, audit_data(conn)))) do
      conn
    else
      conn |> not_found() |> halt()
    end
  end

  defp check_tarball(path) do
    case Hexpm.TarballLimits.check_docs(path) do
      :ok -> check_docs_entries(path)
      {:error, :too_big} -> "too big (uncompressed)"
      {:error, reason} -> Hexpm.TarballLimits.format_error(reason)
    end
  end

  defp check_docs_entries(path) do
    case Hexpm.Tarball.check_docs({:file, to_charlist(path)}) do
      :ok ->
        nil

      {:error, {:tarball, {:too_big_uncompressed, _}}} ->
        "too big (uncompressed)"

      {:error, {:tarball, _} = reason} ->
        Hexpm.Tarball.format_error(reason)

      {:error, reason} when reason in [:timeout, :out_of_memory] ->
        Hexpm.Tarball.format_error(reason)

      {:error, reason} ->
        Hexpm.Tarball.format_error({:tarball, reason})
    end
  end

  defp check_gzip(path) do
    z = :zlib.open()

    try do
      :zlib.inflateInit(z, 16 + 15)
      data = File.read!(path)
      if gzip_too_large?(z, data, 0), do: "too big (uncompressed)"
    rescue
      ErlangError -> Hexpm.TarballLimits.format_error({:invalid, :bad_gzip})
    after
      :zlib.close(z)
    end
  end

  defp gzip_too_large?(z, data, size) do
    case :zlib.safeInflate(z, data) do
      {:continue, output} ->
        new_size = size + IO.iodata_length(output)

        if new_size > @tarball_max_uncompressed_size do
          true
        else
          gzip_too_large?(z, [], new_size)
        end

      {:finished, output} ->
        size + IO.iodata_length(output) > @tarball_max_uncompressed_size
    end
  end

  defp log_tarball(repository, package, version, request_id, body_path) do
    # Use random ID instead of user-controlled request_id in key to prevent overwrites
    random_id = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    filename = "#{repository}-#{package}-#{version}-#{random_id}.tar.gz"
    key = Path.join(["debug", "docs", filename])
    # Store request_id in metadata for debugging (ignored by Store.Local)
    opts = [cache_control: "private", meta: %{"request-id" => request_id || "unknown"}]
    Hexpm.Store.put_file(:repo_bucket, key, body_path, opts)
  end
end
