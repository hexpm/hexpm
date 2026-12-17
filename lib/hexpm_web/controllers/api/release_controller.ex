defmodule HexpmWeb.API.ReleaseController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.{Header, Schema}

  @tarball_max_size 16 * 1024 * 1024
  @metadata_string_max_size 255
  @revert_blocked "This package uses staged publishing, so API keys can't revert it. " <>
                    "Revert with your Hex account and a two-factor code."

  plug :maybe_fetch_release when action in [:show, :delete]
  plug :maybe_fetch_package when action in [:create]

  plug :authorize,
       [domains: [{"api", "read"}], fun: {AuthHelpers, :organization_access}]
       when action in [:show]

  plug :authorize,
       [
         authentication: :required,
         domains: ["publish", "package"],
         allow_workload_identity: true,
         fun: [{AuthHelpers, :package_owner}, {AuthHelpers, :organization_billing_active}]
       ]
       when action in [:create]

  plug :authorize,
       [
         authentication: :required,
         domains: ["publish", "package"],
         fun: [{AuthHelpers, :package_owner}, {AuthHelpers, :organization_billing_active}]
       ]
       when action in [:delete]

  plug :require_release when action in [:delete]

  # The package a publish names is in the tarball, so a caller with no
  # credential is refused before the body is read and the package is
  # authorized once the tarball is parsed.
  plug :require_authentication when action in [:publish]
  plug :fetch_body, [max_size: @tarball_max_size] when action in [:create, :publish]
  plug :parse_tarball when action in [:publish]
  plug :maybe_fetch_package when action in [:publish]

  plug :authorize,
       [
         authentication: :required,
         domains: ["publish", "package"],
         allow_workload_identity: true,
         fun: [{AuthHelpers, :package_owner}, {AuthHelpers, :organization_billing_active}]
       ]
       when action in [:publish]

  plug :fetch_owner when action in [:create, :publish]

  @download_period_params ~w(day month all)

  tags(["Releases"])

  @tarball_body {"Package tarball, see the [package tarball specification](https://github.com/hexpm/specifications/blob/main/package_tarball.md)",
                 "application/octet-stream", %Schema{type: :string, format: :binary},
                 required: true}

  @publish_parameters [
    replace: [
      in: :query,
      description:
        "Whether to replace an existing release with the same version while it can still be modified. With `false`, publishing an existing version fails.",
      schema: %Schema{type: :boolean, default: true}
    ],
    owner: [
      in: :query,
      type: :string,
      description:
        "Organization that owns the package if the publish creates it, instead of the publishing user"
    ]
  ]

  @publish_description """
  Publishes a release from a package tarball, creating the package if it doesn't exist. See
  the [package tarball specification](https://github.com/hexpm/specifications/blob/main/package_tarball.md)
  for the body. Send `Expect: 100-continue` with `Content-Length` to have missing or invalid
  credentials and bodies over 16 MB refused before the body is sent.

  A release can be modified by publishing it again, or reverted, for one hour after it was
  published, or for one day after the package was created. Releases in organization
  repositories can always be modified.

  The request can authenticate with a workload identity token, see
  [Workload identity](#section/Workload-identity).

  When the package or its organization requires staged publishing and the request uses an API
  key, a workload identity or an organization's client credentials token, the release isn't
  published. It is staged until a package owner approves it, and the response is a staged
  release with status `201 Created`. In emergency publishing mode the same credentials have
  their releases of all public packages staged, see
  [Staged publishing](#section/Staged-publishing).
  """

  @publish_responses [
    ok: {"Existing release replaced", "application/json", Schemas.Release},
    created:
      {"Release published, or staged for approval", "application/json",
       %Schema{oneOf: [Schemas.Release, Schemas.StagedRelease]},
       headers: %{
         "location" => %Header{
           description: "Path of the published release, or absolute URL of the staged release",
           schema: %Schema{type: :string, format: :"uri-reference"}
         }
       }},
    bad_request: ApiSpec.error("Deactivated user account"),
    unauthorized:
      ApiSpec.error("Missing or invalid credentials, or a missing or invalid one-time password"),
    forbidden:
      ApiSpec.error(
        "Credentials without permission to publish the package, or the organization's SSO, two-factor or billing requirements aren't met"
      ),
    not_found: ApiSpec.error("Repository or package not found or not accessible"),
    length_required: ApiSpec.error("`Expect: 100-continue` sent without `Content-Length`"),
    request_entity_too_large: ApiSpec.error("Body larger than 20 MB"),
    unprocessable_entity:
      ApiSpec.error(
        "Invalid tarball or metadata, a body over 16 MB with `Expect: 100-continue`, an unknown `owner`, or a release that can't be modified"
      ),
    too_many_requests: ApiSpec.error("Too many invalid one-time passwords")
  ]

  operation(:publish,
    summary: "Publish a release",
    description: @publish_description,
    operation_id: "publishRelease",
    security: ApiSpec.authenticated(),
    parameters: @publish_parameters,
    request_body: @tarball_body,
    responses: @publish_responses
  )

  operation(:create,
    summary: "Publish a release of a package",
    description: """
    #{@publish_description}
    The package name in the tarball metadata has to match the `name` path parameter.
    """,
    operation_id: "createRelease",
    security: ApiSpec.authenticated(),
    parameters:
      [name: [in: :path, type: :string, description: "Package name", required: true]] ++
        @publish_parameters,
    request_body: @tarball_body,
    responses: @publish_responses
  )

  operation(:show,
    summary: "Fetch a release",
    description:
      "Includes the release's requirements, retirement, publisher, security advisories and downloads.",
    operation_id: "getRelease",
    security: ApiSpec.optionally_authenticated(),
    parameters: [
      name: [in: :path, type: :string, description: "Package name", required: true],
      version: [in: :path, type: :string, description: "Release version", required: true],
      downloads: [
        in: :query,
        description: "Return downloads per day or per month instead of the total",
        schema: %Schema{type: :string, enum: ~w(day month all), default: "all"}
      ],
      downloads_after: [
        in: :query,
        description: "Only count downloads on or after this date",
        schema: %Schema{type: :string, format: :date}
      ],
      downloads_before: [
        in: :query,
        description: "Only count downloads on or before this date",
        schema: %Schema{type: :string, format: :date}
      ]
    ],
    responses: [
      ok: {"Release", "application/json", Schemas.Release},
      not_modified: ApiSpec.not_modified(),
      bad_request: ApiSpec.error("Invalid version, or a deactivated user account"),
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without read access"),
      forbidden:
        ApiSpec.error(
          "Unverified email, a token without read scope, or the organization's SSO requirements aren't met"
        ),
      not_found: ApiSpec.error("Release not found or not accessible")
    ]
  )

  operation(:delete,
    summary: "Revert a release",
    description: """
    Deletes a release. This is only allowed while the release can be modified: for one hour
    after it was published, or one day after the package was created. Releases in organization
    repositories can always be reverted. Reverting the only release of a package deletes the
    package.

    API keys and organization client credentials tokens can't revert a package that uses
    staged publishing, and workload identities can't revert releases.
    """,
    operation_id: "deleteRelease",
    security: ApiSpec.authenticated(),
    parameters: [
      name: [in: :path, type: :string, description: "Package name", required: true],
      version: [in: :path, type: :string, description: "Release version", required: true]
    ],
    responses: [
      no_content: "Release reverted",
      bad_request: ApiSpec.error("Invalid version, or a deactivated user account"),
      unauthorized:
        ApiSpec.error("Missing or invalid credentials, or a missing or invalid one-time password"),
      forbidden:
        ApiSpec.error(
          "Credentials without permission to revert the release, the package uses staged publishing, or the organization's SSO, two-factor or billing requirements aren't met"
        ),
      not_found: ApiSpec.error("Release not found or not accessible"),
      unprocessable_entity:
        ApiSpec.error(
          "Release can no longer be reverted, or is being published from an approved staged release"
        ),
      too_many_requests: ApiSpec.error("Too many invalid one-time passwords")
    ]
  )

  def publish(conn, %{"body" => body_path} = params) do
    case release_metadata(body_path) do
      {:ok, meta, inner_checksum, outer_checksum} ->
        replace? = Map.get(params, "replace", true)

        publish_release(
          conn.assigns.repository,
          conn.assigns.package,
          publisher_for(conn),
          body_path,
          meta,
          inner_checksum,
          outer_checksum,
          audit: audit_data(conn),
          replace: replace?,
          owner: conn.assigns.owner,
          workload_identity: workload_identity_context(conn)
        )

      {:error, errors} ->
        {:error, %{tar: errors}}
    end
    |> publish_result(conn)
  end

  def create(conn, %{"body" => body_path}) do
    handle_tarball(
      conn,
      conn.assigns.repository,
      conn.assigns.package,
      publisher_for(conn),
      body_path
    )
  end

  def show(conn, params) do
    if release = conn.assigns.release do
      downloads_period = Hexpm.Utils.safe_to_atom(params["downloads"], @download_period_params)
      downloads_after = Hexpm.Utils.safe_date(params["downloads_after"])
      downloads_before = Hexpm.Utils.safe_date(params["downloads_before"])

      downloads =
        Downloads.for_period(release, downloads_period,
          downloads_after: downloads_after,
          downloads_before: downloads_before
        )

      release =
        release
        |> Releases.preload([:requirements, :publisher, :security_advisories])
        |> Map.put(:downloads, downloads)

      when_stale(conn, release, fn conn ->
        conn
        |> api_cache(conn.assigns.repository)
        |> render(:show, release: release)
      end)
    else
      not_found(conn)
    end
  end

  def delete(conn, _params) do
    package = conn.assigns.package
    release = conn.assigns.release

    if Hexpm.Repository.StagedReleases.reverts_blocked?(
         conn.assigns.repository,
         package,
         audit_data(conn)
       ) do
      AuthHelpers.forbidden(conn, @revert_blocked)
    else
      case Releases.revert(package, release, audit: audit_data(conn)) do
        :ok ->
          conn
          |> api_cache(:private)
          |> send_resp(204, "")

        {:error, :publish_policy, :staging_required, _} ->
          AuthHelpers.forbidden(conn, @revert_blocked)

        {:error, _, changeset, _} ->
          validation_failed(conn, changeset)
      end
    end
  end

  defp require_authentication(conn, _opts) do
    if conn.assigns.current_user || conn.assigns.current_organization ||
         conn.assigns.workload_identity do
      conn
    else
      AuthHelpers.error(conn, {:error, :missing})
    end
  end

  defp parse_tarball(conn, _opts) do
    case release_metadata(conn.params["body"], :metadata) do
      {:ok, meta, _inner_checksum, _outer_checksum} ->
        params = Map.put(conn.params, "name", meta["name"])

        %{conn | params: params}
        |> assign(:meta, meta)

      {:error, errors} ->
        validation_failed(conn, %{tar: errors})
    end
  end

  defp handle_tarball(conn, repository, package, user, body_path) do
    case release_metadata(body_path) do
      {:ok, meta, inner_checksum, outer_checksum} ->
        # Validate that tarball name matches URL parameter name
        cond do
          conn.params["name"] && meta["name"] != conn.params["name"] ->
            {:error, %{name: "metadata does not match package name"}}

          true ->
            replace? = Map.get(conn.params, "replace", true)

            publish_release(
              repository,
              package,
              user,
              body_path,
              meta,
              inner_checksum,
              outer_checksum,
              audit: audit_data(conn),
              replace: replace?,
              owner: conn.assigns.owner,
              workload_identity: workload_identity_context(conn)
            )
        end

      {:error, errors} ->
        {:error, %{tar: errors}}
    end
    |> publish_result(conn)
  end

  defp publish_release(repository, package, user, body, meta, inner, outer, opts) do
    audit = opts[:audit]

    always_direct? =
      match?(%User{}, audit.user) && match?(%Hexpm.OAuth.Token{}, audit.auth_credential)

    if always_direct?,
      do: log_tarball(repository.name, meta["name"], meta["version"], audit[:request_id], body)

    result = Releases.publish(repository, package, user, body, meta, inner, outer, opts)

    unless always_direct? || match?({:ok, %{action: :staged}}, result) ||
             match?({:error, :staged, _}, result) do
      log_tarball(repository.name, meta["name"], meta["version"], opts[:audit][:request_id], body)
    end

    result
  end

  defp publish_result({:error, :staged, %Ecto.Changeset{} = changeset}, conn),
    do: validation_failed(conn, normalize_errors(changeset))

  defp publish_result({:error, :staged, error}, conn), do: publish_result({:error, error}, conn)

  defp publish_result({:ok, %{action: :staged, staged_release: staged}}, conn) do
    conn
    |> put_resp_header("location", HexpmWeb.ViewHelpers.url_for_staged_release(staged))
    |> api_cache(:private)
    |> put_status(201)
    |> put_view(HexpmWeb.API.StagedReleaseView)
    |> render(:show, staged_release: staged, status: "staged")
  end

  defp publish_result({:ok, %{action: :insert, package: package, release: release}}, conn) do
    location = ~p"/api/packages/#{package}/releases/#{release}"

    conn
    |> put_resp_header("location", location)
    |> api_cache(conn.assigns.repository)
    |> put_status(201)
    |> render(:show, release: release)
  end

  defp publish_result({:ok, %{action: :update, release: release}}, conn) do
    conn
    |> api_cache(conn.assigns.repository)
    |> render(:show, release: release)
  end

  defp publish_result({:error, error}, conn) when is_atom(error) do
    validation_failed(conn, %{staged_release: Atom.to_string(error)})
  end

  defp publish_result({:error, errors}, conn) do
    validation_failed(conn, errors)
  end

  defp publish_result({:error, _, changeset, _}, conn) do
    validation_failed(conn, normalize_errors(changeset))
  end

  defp normalize_errors(%{changes: %{requirements: requirements}} = changeset) do
    requirements =
      Enum.map(requirements, fn %{errors: errors} = req ->
        name = Ecto.Changeset.get_field(req, :name)
        %{req | errors: for({_, v} <- errors, do: {name, v}, into: %{})}
      end)

    put_in(changeset.changes.requirements, requirements)
  end

  defp normalize_errors(changeset), do: changeset

  defp log_tarball(repository, package, version, request_id, body_path) do
    # Use random ID instead of user-controlled request_id in key to prevent overwrites
    random_id = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    # The name and version come from metadata that isn't validated yet, so they
    # are only put in the key when they are a valid package name and version.
    filename =
      if package =~ ~r"\A[a-z][a-z0-9_]*\z" and match?({:ok, _}, Version.parse(version)) do
        "#{repository}-#{package}-#{version}-#{random_id}.tar.gz"
      else
        "#{repository}-#{random_id}.tar.gz"
      end

    key = Path.join(["debug", "tarballs", filename])
    # Store request_id in metadata for debugging (ignored by Store.Local)
    opts = [cache_control: "private", meta: %{"request-id" => request_id || "unknown"}]
    Hexpm.Store.put_file(:repo_bucket, key, body_path, opts)
  end

  defp release_metadata(body_path, mode \\ :validate)

  defp release_metadata(body_path, :metadata) do
    with :ok <- check_tarball(Hexpm.TarballLimits.check_package_outer(body_path)) do
      unpack_release_metadata(body_path, :none)
    end
  end

  defp release_metadata(body_path, :validate) do
    with :ok <- check_tarball(Hexpm.TarballLimits.check_package(body_path)) do
      tmp_dir = Hexpm.TmpDir.tmp_dir("release-tarball")

      try do
        unpack_release_metadata(body_path, String.to_charlist(tmp_dir))
      after
        Hexpm.TmpDir.ensure_accessible(tmp_dir)
        Hexpm.TmpDir.cleanup()
      end
    end
  end

  defp check_tarball(:ok), do: :ok
  defp check_tarball({:error, reason}), do: {:error, Hexpm.TarballLimits.format_error(reason)}

  defp unpack_release_metadata(body_path, output) do
    case :hex_tarball.unpack({:file, String.to_charlist(body_path)}, output) do
      {:ok, %{inner_checksum: inner_checksum, outer_checksum: outer_checksum, metadata: metadata}} ->
        with :ok <- check_metadata_structs(metadata),
             :ok <- check_metadata_string(metadata, "name"),
             :ok <- check_metadata_string(metadata, "version"),
             :ok <- check_metadata_text(metadata) do
          {:ok, metadata, inner_checksum, outer_checksum}
        end

      {:error, reason} ->
        {:error, List.to_string(:hex_tarball.format_error(reason))}
    end
  end

  # The name and version are used in queries and storage keys before the
  # changesets validate them, so they are checked for type and size first.
  # Valid ones are far shorter than the limit.
  defp check_metadata_string(metadata, field) do
    case metadata[field] do
      value when is_binary(value) and byte_size(value) <= @metadata_string_max_size ->
        :ok

      _ ->
        {:error,
         "metadata #{field} must be a string of at most #{@metadata_string_max_size} bytes"}
    end
  end

  # Metadata is stored as text and jsonb, which hold neither a NUL byte nor
  # invalid UTF-8, and nothing upstream of the insert checks for them.
  defp check_metadata_structs(metadata) do
    if Hexpm.Utils.contains_struct?(metadata),
      do: {:error, "metadata must not contain Elixir structs"},
      else: :ok
  end

  defp check_metadata_text(metadata) do
    if Hexpm.Utils.storable_text?(metadata),
      do: :ok,
      else: {:error, "metadata must be valid UTF-8 without NUL bytes"}
  end

  # A new package can be created owned by an organization instead of by the
  # publisher. The organization's SSO and 2FA requirements apply to creating it,
  # the same as to publishing a package it already owns.
  defp fetch_owner(conn, _opts) do
    case conn.params["owner"] do
      nil ->
        assign(conn, :owner, nil)

      name when is_binary(name) ->
        case Organizations.get(name, [:user]) do
          nil -> validation_failed(conn, %{owner: "doesn't exist"})
          organization -> check_owner_access(conn, organization)
        end

      _ ->
        validation_failed(conn, %{owner: "is invalid"})
    end
  end

  defp check_owner_access(conn, organization) do
    user = conn.assigns.current_user

    with %User{} <- user,
         {:error, refusal} <- HexpmWeb.SSOEnforcement.check(conn, organization, user) do
      message =
        Hexpm.Accounts.OrganizationAuth.refusal_message(
          refusal,
          organization,
          conn.assigns[:auth_credential]
        )

      AuthHelpers.error(conn, {:error, :auth, message})
    else
      _ -> assign(conn, :owner, organization)
    end
  end

  defp publisher_for(conn) do
    cond do
      Map.get(conn.assigns, :workload_identity) -> nil
      conn.assigns.current_user -> conn.assigns.current_user
      conn.assigns.current_organization -> conn.assigns.current_organization.user
    end
  end

  defp workload_identity_context(conn) do
    case Map.get(conn.assigns, :workload_identity) do
      %Hexpm.WorkloadIdentities.WorkloadIdentity{} = tp ->
        %{workload_identity_id: tp.id, oidc_claims: conn.assigns.auth_credential.oidc_claims}

      _ ->
        nil
    end
  end
end
