defmodule HexpmWeb.API.OwnerController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas

  plug :maybe_fetch_package

  plug :authorize,
       [
         domains: [{"api", "read"}],
         fun: {AuthHelpers, :organization_access}
       ]
       when action in [:index, :show]

  plug :authorize,
       [
         domains: ["owners", "package_owners"],
         fun: [
           {AuthHelpers, :package_owner, [owner_level: "full"]},
           {AuthHelpers, :organization_billing_active, [owner_level: "full"]}
         ]
       ]
       when action in [:create, :delete]

  tags(["Owners"])

  @name_parameter [in: :path, type: :string, description: "Package name", required: true]

  operation(:index,
    summary: "List package owners",
    description: """
    Users and organizations that own the package, ordered by username. Owners can publish, revert
    and retire releases. There are two ownership levels, `full` and `maintainer`, and only full
    owners can add and remove owners.
    """,
    operation_id: "listPackageOwners",
    security: ApiSpec.optionally_authenticated(),
    parameters: [name: @name_parameter],
    responses: [
      ok: {"Owners", "application/json", Schemas.Owners},
      bad_request: ApiSpec.error("The authenticated user is deactivated"),
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without read access"),
      forbidden: ApiSpec.error("Credentials without access to the repository"),
      not_found: ApiSpec.error("Package not found or not accessible")
    ]
  )

  operation(:show,
    summary: "Fetch a package owner",
    description: "Returns the user if they own the package, with their ownership level.",
    operation_id: "getPackageOwner",
    security: ApiSpec.optionally_authenticated(),
    parameters: [
      name: @name_parameter,
      username: [
        in: :path,
        type: :string,
        description: "Username or organization name, or the user's public email address",
        required: true
      ]
    ],
    responses: [
      ok: {"Owner", "application/json", Schemas.Owner},
      bad_request: ApiSpec.error("The authenticated user is deactivated"),
      unauthorized: ApiSpec.error("Invalid credentials, or an API key without read access"),
      forbidden: ApiSpec.error("Credentials without access to the repository"),
      not_found: ApiSpec.error("Package or user not found, or the user isn't an owner")
    ]
  )

  operation(:create,
    summary: "Add a package owner",
    description: """
    Adds the user or organization as an owner of the package, or changes the ownership level of
    an existing owner. Requires a full owner of the package. The new owner must have a verified
    primary email, and for a private package be a member of the organization. An organization is
    added with `transfer`, which removes all other owners. The last full owner can't be demoted.
    """,
    operation_id: "addPackageOwner",
    security: ApiSpec.authenticated(),
    parameters: [
      name: @name_parameter,
      username: [
        in: :path,
        type: :string,
        description: "Username or organization name, or the user's public email address",
        required: true
      ]
    ],
    request_body: {"Ownership", "application/json", Schemas.OwnerAdd},
    responses: [
      no_content: "Owner added",
      bad_request: ApiSpec.error("The authenticated user is deactivated"),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden: ApiSpec.error("Credentials without permission to manage the package's owners"),
      not_found: ApiSpec.error("Package or user not found, or the package isn't accessible"),
      unprocessable_entity: ApiSpec.error("The user can't be added as an owner"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  operation(:delete,
    summary: "Remove a package owner",
    description: """
    Removes the user or organization as an owner of the package. Requires a full owner of the
    package. A package in the public repository can't lose its last owner or its last full owner.
    """,
    operation_id: "removePackageOwner",
    security: ApiSpec.authenticated(),
    parameters: [
      name: @name_parameter,
      username: [
        in: :path,
        type: :string,
        description: "Username or organization name, or an email address of the user",
        required: true
      ]
    ],
    responses: [
      no_content: "Owner removed",
      bad_request: ApiSpec.error("The authenticated user is deactivated"),
      unauthorized:
        ApiSpec.error(
          "Invalid credentials, an API key without permission, or a missing or invalid two-factor code"
        ),
      forbidden: ApiSpec.error("Credentials without permission to manage the package's owners"),
      not_found: ApiSpec.error("Package or user not found, or the package isn't accessible"),
      unprocessable_entity: ApiSpec.error("The user isn't an owner or is the last (full) owner"),
      too_many_requests: ApiSpec.error("Too many failed two-factor authentication attempts")
    ]
  )

  def index(conn, _params) do
    if package = conn.assigns.package do
      owners = Owners.all(package, user: :emails)

      conn
      |> api_cache(:private)
      |> render(:index, owners: owners)
    else
      not_found(conn)
    end
  end

  def show(conn, %{"username" => name}) do
    package = conn.assigns.package
    name = URI.decode_www_form(name)
    user = Users.public_get(name, [:emails])

    if package && user do
      if owner = Owners.get(package, user) do
        conn
        |> api_cache(:private)
        |> render(:show, owner: owner)
      else
        not_found(conn)
      end
    else
      not_found(conn)
    end
  end

  def create(conn, %{"username" => name} = params) do
    if package = conn.assigns.package do
      name = URI.decode_www_form(name)
      new_owner = Users.public_get(name, [:emails])

      if new_owner do
        case Owners.add(package, new_owner, params, audit: audit_data(conn)) do
          {:ok, _owner} ->
            conn
            |> api_cache(:private)
            |> send_resp(204, "")

          {:error, :not_member} ->
            validation_failed(conn, %{
              "username" =>
                "cannot add owner to private package when the user is not a member of the organization"
            })

          {:error, :unverified_primary_email} ->
            validation_failed(conn, %{
              "username" => "cannot add owner until the user has verified their primary email"
            })

          {:error, :private_transfer} ->
            validation_failed(conn, %{
              "username" =>
                "private packages belong to their organization and cannot be transferred"
            })

          {:error, :not_organization_transfer} ->
            validation_failed(conn, %{
              "username" =>
                "organization ownership can only be transferred, removing all existing owners"
            })

          {:error, :organization_level} ->
            validation_failed(conn, %{
              "level" => "ownership level is required to be \"full\" for organization ownership"
            })

          {:error, :organization_user_conflict} ->
            validation_failed(conn, %{
              "username" =>
                "cannot add organization as owner until user account and organization is merged, " <>
                  "please contact support@hex.pm to manually merge accounts"
            })

          {:error, :last_full_owner} ->
            validation_failed(conn, %{
              "username" => "cannot demote the last full owner of a package"
            })

          {:error, :not_full_owner} ->
            render_error(conn, 403, message: "account not authorized for this action")

          {:error, changeset} ->
            validation_failed(conn, changeset)
        end
      else
        not_found(conn)
      end
    else
      not_found(conn)
    end
  end

  def delete(conn, %{"username" => name}) do
    if package = conn.assigns.package do
      name = URI.decode_www_form(name)
      remove_owner = Users.get(name)

      if remove_owner do
        case Owners.remove(package, remove_owner, audit: audit_data(conn)) do
          :ok ->
            conn
            |> api_cache(:private)
            |> send_resp(204, "")

          {:error, :not_owner} ->
            validation_failed(conn, %{"username" => "user is not an owner of package"})

          {:error, :last_owner} ->
            validation_failed(conn, %{"username" => "cannot remove last owner of package"})

          {:error, :last_full_owner} ->
            validation_failed(conn, %{
              "username" => "cannot remove the last full owner of package"
            })

          {:error, :not_full_owner} ->
            render_error(conn, 403, message: "account not authorized for this action")
        end
      else
        not_found(conn)
      end
    else
      not_found(conn)
    end
  end
end
