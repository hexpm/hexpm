defmodule HexpmWeb.API.KeyController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Hexpm.OAuth.Token
  alias HexpmWeb.ApiSpec
  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.{Header, Schema}

  # Before the organization is looked up, so a key gets the same answer for an
  # organization that exists and one that doesn't.
  plug :refuse_key_credential when action in [:create, :delete, :delete_all]

  plug :fetch_organization

  plug :authorize,
       [
         domains: ["keys"],
         allow_unconfirmed: true,
         fun: {AuthHelpers, :key_creation_access},
         authentication: :required
       ]
       when action == :create

  plug :authorize,
       [
         domains: ["keys"],
         fun: {AuthHelpers, :organization_access, [organization_role: "write"]},
         authentication: :required
       ]
       when action in [:delete, :delete_all]

  plug :authorize,
       [
         domains: [{"api", "read"}],
         authentication: :required,
         fun: {AuthHelpers, :organization_access}
       ]
       when action in [:index, :show]

  plug :require_organization_path

  tags(["API Keys"])

  @key_parameter [in: :path, type: :string, description: "Key name", required: true]

  @read_unauthorized "Missing or invalid credentials, or an API key without `api` read access"

  @read_forbidden "The user's email isn't verified, an OAuth token without `api` read access, " <>
                    "or the organization's single sign-on or two-factor authentication policy " <>
                    "refuses the caller"

  @write_unauthorized "Missing or invalid credentials, or an OAuth token request without a " <>
                        "valid one-time password"

  @write_forbidden "Authenticated with an API key, or an OAuth token exchanged for one, which " <>
                     "can't create or revoke keys. Also an OAuth token without the `api`, " <>
                     "`api:write` or `keys` scope or without two-factor authentication on the " <>
                     "account, the public `hexpm` organization, or the organization's single " <>
                     "sign-on or two-factor authentication policy refuses the caller."

  @totp_rate_limited "Too many failed one-time passwords"

  operation(:index,
    summary: "List API keys",
    description: """
    Keys of the authenticated user, or under `/api/orgs/{organization}` of the organization, by
    name. Revoked keys are left out. An organization's credentials list its keys under
    `/api/orgs/{organization}`.
    """,
    operation_id: "listKeys",
    security: ApiSpec.authenticated(),
    responses: [
      ok: {"Keys", "application/json", Schemas.Keys},
      unauthorized: ApiSpec.error(@read_unauthorized),
      forbidden: ApiSpec.error(@read_forbidden),
      not_found:
        ApiSpec.error(
          "Organization not found or not accessible, or organization credentials outside `/api/orgs/{organization}`"
        )
    ]
  )

  operation(:show,
    summary: "Fetch an API key",
    description:
      "A key of the authenticated user, or under `/api/orgs/{organization}` of the organization.",
    operation_id: "getKey",
    security: ApiSpec.authenticated(),
    parameters: [name: @key_parameter],
    responses: [
      ok: {"Key", "application/json", Schemas.Key},
      not_modified: ApiSpec.not_modified(),
      unauthorized: ApiSpec.error(@read_unauthorized),
      forbidden: ApiSpec.error(@read_forbidden),
      not_found:
        ApiSpec.error(
          "Key not found or revoked, organization not found or not accessible, or organization credentials outside `/api/orgs/{organization}`"
        )
    ]
  )

  operation(:create,
    summary: "Create an API key",
    description: """
    Creates a key for the authenticated user, or under `/api/orgs/{organization}` for the
    organization. The response is the only one that includes the key's secret.

    Only a signed-in user creates keys: the request needs an OAuth token with the `api`,
    `api:write` or `keys` scope. API keys, and OAuth tokens from the client credentials grant,
    can't create keys and get `403 Forbidden`, so a leaked key can't create keys that outlive
    it. The user needs two-factor authentication enabled and a one-time password in the
    `x-hex-otp` header, see [Two-factor authentication](#section/Two-factor-authentication).
    The user's email doesn't have to be verified.

    Any member can create an organization key, with the permissions their role lets them grant:
    `read` grants `api` `read`, `repository`, `repositories` and `docs`, `write` also grants
    `publish`, and `admin` grants everything. A token only grants what it holds itself. A request
    for `api` without a resource or with `write`, or with no permissions, from a member or token
    that can't grant it gets the narrower permissions they can grant instead. A key that can
    publish (`api` without a resource or with `write`, `publish` or `package`) needs two-factor
    authentication on the user's account.
    """,
    operation_id: "createKey",
    security: ApiSpec.authenticated(),
    request_body: {"Key", "application/json", Schemas.KeyCreateRequest, required: true},
    responses: [
      created:
        {"Key", "application/json", Schemas.Key,
         headers: %{
           "location" => %Header{
             description: "Path of the key, `/api/keys/{name}` for organization keys as well",
             schema: %Schema{type: :string, format: :"uri-reference"}
           }
         }},
      unauthorized: ApiSpec.error(@write_unauthorized),
      forbidden: ApiSpec.error(@write_forbidden),
      not_found: ApiSpec.error("Organization not found or not accessible"),
      unprocessable_entity:
        ApiSpec.error(
          "Invalid name, permissions or revocation time, or permissions the caller can't grant"
        ),
      too_many_requests: ApiSpec.error(@totp_rate_limited)
    ]
  )

  operation(:delete_all,
    summary: "Revoke all API keys",
    description: """
    Revokes every key of the authenticated user, or under `/api/orgs/{organization}` of the
    organization, and the OAuth tokens exchanged for them. Revoking an organization's keys needs
    the write role. Like creating keys, it needs an OAuth token with the `api`, `api:write` or `keys`
    scope.
    """,
    operation_id: "revokeAllKeys",
    security: ApiSpec.authenticated(),
    responses: [
      ok:
        {"Keys revoked", "application/json",
         %Schema{type: :object, nullable: true, description: "Always `null`"}},
      unauthorized: ApiSpec.error(@write_unauthorized),
      forbidden: ApiSpec.error(@write_forbidden <> " Also a user whose email isn't verified."),
      not_found:
        ApiSpec.error(
          "Organization not found or not accessible, or the caller doesn't have the write role"
        ),
      too_many_requests: ApiSpec.error(@totp_rate_limited)
    ]
  )

  operation(:delete,
    summary: "Revoke an API key",
    description: """
    Revokes a key of the authenticated user, or under `/api/orgs/{organization}` of the
    organization, and the OAuth tokens exchanged for it. Revoking an organization's key needs
    the write role. Like creating keys, it needs an OAuth token with the `api`, `api:write` or `keys`
    scope.
    """,
    operation_id: "revokeKey",
    security: ApiSpec.authenticated(),
    parameters: [name: @key_parameter],
    responses: [
      ok: {"The revoked key", "application/json", Schemas.Key},
      unauthorized: ApiSpec.error(@write_unauthorized),
      forbidden: ApiSpec.error(@write_forbidden <> " Also a user whose email isn't verified."),
      not_found:
        ApiSpec.error(
          "Key not found or already revoked, organization not found or not accessible, or the caller doesn't have the write role"
        ),
      too_many_requests: ApiSpec.error(@totp_rate_limited)
    ]
  )

  def index(conn, _params) do
    user_or_organization = conn.assigns.organization || conn.assigns.current_user
    authing_key = authing_key(conn)
    keys = Keys.all(user_or_organization)

    conn
    |> api_cache(:private)
    |> render(:index, keys: keys, authing_key: authing_key)
  end

  def show(conn, %{"name" => name}) do
    user_or_organization = conn.assigns.organization || conn.assigns.current_user
    authing_key = authing_key(conn)
    key = Keys.get(user_or_organization, name)

    if key do
      when_stale(conn, key, fn conn ->
        conn
        |> api_cache(:private)
        |> render(:show, key: key, authing_key: authing_key)
      end)
    else
      not_found(conn)
    end
  end

  def create(conn, params) do
    user_or_organization = conn.assigns.organization || conn.assigns.current_user
    principal = conn.assigns.current_user || conn.assigns.current_organization
    grantor = KeyGrantor.new(user_or_organization, principal, conn.assigns.auth_credential)

    case Keys.create(user_or_organization, params, audit: audit_data(conn), grantor: grantor) do
      {:ok, %{key: key}} ->
        location = ~p"/api/keys/#{key}"

        conn
        |> put_resp_header("location", location)
        |> api_cache(:private)
        |> put_status(201)
        |> render(:show, key: key, authing_key: nil)

      {:error, :key, changeset, _} ->
        validation_failed(conn, changeset)
    end
  end

  def delete(conn, %{"name" => name}) do
    user_or_organization = conn.assigns.organization || conn.assigns.current_user

    case Keys.revoke(user_or_organization, name, audit: audit_data(conn)) do
      {:ok, %{key: key}} ->
        conn
        |> api_cache(:private)
        |> put_status(200)
        |> render(:delete, key: key, authing_key: nil)

      _ ->
        not_found(conn)
    end
  end

  def delete_all(conn, _params) do
    user_or_organization = conn.assigns.organization || conn.assigns.current_user
    {:ok, _} = Keys.revoke_all(user_or_organization, audit: audit_data(conn))

    conn
    |> put_status(200)
    |> render(:delete, key: nil, authing_key: nil)
  end

  defp authing_key(%{assigns: %{auth_credential: %Key{} = key}}), do: key
  defp authing_key(_conn), do: nil

  # Only a signed-in person creates or revokes keys, so a leaked key can't create
  # keys that outlive it or revoke the owner's other keys. A client credentials
  # token was exchanged for a key and counts as one.
  defp refuse_key_credential(conn, _opts) do
    if key_credential?(conn.assigns.auth_credential) do
      forbidden(conn, refusal(action_name(conn), conn.params["organization"]))
    else
      conn
    end
  end

  defp key_credential?(%Key{}), do: true
  defp key_credential?(%Token{grant_type: "client_credentials"}), do: true
  defp key_credential?(_credential), do: false

  defp refusal(:create, nil),
    do: "API keys cannot create API keys, create the key on " <> url(~p"/dashboard/keys")

  defp refusal(:create, organization) do
    "API keys cannot create API keys, create the key on " <>
      url(~p"/dashboard/orgs/#{organization}") <>
      " or with mix hex.organization key #{organization} generate after mix hex.user auth"
  end

  defp refusal(_revoke, nil),
    do: "API keys cannot revoke API keys, revoke the key on " <> url(~p"/dashboard/keys")

  defp refusal(_revoke, organization) do
    "API keys cannot revoke API keys, revoke the key on " <>
      url(~p"/dashboard/orgs/#{organization}") <>
      " or with mix hex.organization key #{organization} revoke after mix hex.user auth"
  end

  defp require_organization_path(conn, _opts) do
    if conn.assigns.current_organization && !conn.assigns.organization do
      not_found(conn)
    else
      conn
    end
  end
end
