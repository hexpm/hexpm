defmodule HexpmWeb.API.OAuthController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  import HexpmWeb.RequestHelpers, only: [build_usage_info: 1]

  alias Hexpm.Accounts.{Organization, User}
  alias Hexpm.{SecurityLog, WorkloadIdentities, UserSessions}
  alias Hexpm.OAuth.{Clients, Token, Tokens, AuthorizationCodes, DeviceCodes}
  alias HexpmWeb.ApiSpec.Schemas
  alias HexpmWeb.Plugs.Attack
  alias OpenApiSpex.Schema

  @jwt_bearer_grant_type "urn:ietf:params:oauth:grant-type:jwt-bearer"

  # RFC 6749 section 5.1: a response carrying tokens must not be stored
  plug :put_no_store when action == :token

  @request_content %{"application/x-www-form-urlencoded" => [], "application/json" => []}

  tags(["OAuth"])

  operation(:token,
    summary: "Request an access token",
    description: """
    The OAuth 2.0 token endpoint. The `grant_type` parameter selects the grant:

    * `urn:ietf:params:oauth:grant-type:device_code`: polls for the token of a device
      authorization ([RFC 8628](https://datatracker.ietf.org/doc/html/rfc8628)). Poll no faster
      than the `interval` from the device authorization response. While the user hasn't
      approved the request the response is `400` with `authorization_pending`. Each successful
      poll issues a new token pair and revokes the previous one.
    * `refresh_token`: exchanges a refresh token for a new access token and refresh token, and
      revokes the old pair. Scopes are derived again from the originally granted scopes, so
      organization scopes follow the user's current memberships.
    * `authorization_code`: exchanges an authorization code from the browser authorization
      flow. PKCE is required.
    * `client_credentials`: exchanges an API key, sent as `client_secret`, for a short-lived
      access token limited to the key's permissions. `client_id` is optional. No refresh token
      is issued.
    * `urn:ietf:params:oauth:grant-type:jwt-bearer`: exchanges an OIDC token from a CI
      provider with a workload identity configured on hex.pm for an access token scoped to one
      package or repository. No `client_id` is needed. The access token expires after 15
      minutes and no refresh token is issued. Only available when workload identity is enabled.

    Confidential clients authenticate with `client_secret` in the request body; HTTP Basic
    client authentication isn't supported. An `Authorization` header isn't needed, and an
    invalid one is ignored. Responses carry `Cache-Control: no-store`.
    """,
    operation_id: "createToken",
    request_body: {"Token request", @request_content, Schemas.TokenRequest, required: true},
    responses: [
      ok: {"Access token", "application/json", Schemas.Token},
      bad_request:
        {"""
         OAuth error. `invalid_request`: a required parameter is missing or invalid.
         `invalid_client`: unknown client or wrong client credentials, or for the client
         credentials grant an invalid or revoked API key. `invalid_grant`: the code, device
         code, refresh token or OIDC token is invalid, expired, revoked or already used, or the
         account is deactivated. `unauthorized_client`: the client isn't allowed the grant type.
         `unsupported_grant_type`: unknown or disabled grant type. `invalid_scope`: the requested
         scopes exceed what the client, API key or workload identity allows.
         `authorization_pending`: the user hasn't approved the device authorization yet.
         `expired_token`: the device code expired.
         """, "application/json", Schemas.OAuthError},
      forbidden:
        {"""
         `access_denied`: the user denied the device authorization, or for the JWT bearer grant
         no workload identity matches the OIDC token and scope, or the organization has no
         active billing subscription.
         """, "application/json", Schemas.OAuthError},
      too_many_requests:
        {"""
         `slow_down`: too many failed JWT bearer requests for the repository in the OIDC token.
         The request rate limit returns the standard error body.
         """, "application/json", %Schema{oneOf: [Schemas.OAuthError, Schemas.Error]}},
      internal_server_error:
        {"`server_error`: the token couldn't be issued", "application/json", Schemas.OAuthError}
    ]
  )

  operation(:device_authorization,
    summary: "Start a device authorization",
    description: """
    Starts the OAuth 2.0 device authorization grant
    ([RFC 8628](https://datatracker.ietf.org/doc/html/rfc8628)), which lets command line tools
    authenticate a user without the user entering credentials in the terminal. Show the user
    `verification_uri` and `user_code`, or open `verification_uri_complete` in their browser,
    then poll `POST /api/oauth/token` with the `device_code` grant every `interval` seconds
    until the user approves or denies the request or the device code expires. An invalid
    `Authorization` header is ignored.
    """,
    operation_id: "createDeviceAuthorization",
    request_body:
      {"Device authorization request", @request_content, Schemas.DeviceAuthorizationRequest,
       required: true},
    responses: [
      ok: {"Device authorization", "application/json", Schemas.DeviceAuthorization},
      bad_request:
        {"""
         OAuth error. `invalid_client`: missing or unknown `client_id`. `unauthorized_client`:
         the client isn't allowed the device code grant. `invalid_scope`: a requested scope
         isn't allowed for the client. `invalid_request`: an invalid parameter, such as a `name`
         over 255 characters.
         """, "application/json", Schemas.OAuthError}
    ]
  )

  operation(:revoke,
    summary: "Revoke a token",
    description: """
    Revokes an access token or refresh token
    ([RFC 7009](https://datatracker.ietf.org/doc/html/rfc7009)). For a token that belongs to a
    session, such as one from the device authorization grant, the session and all of its
    tokens are revoked. Expired tokens can be revoked. The response is `200` with an empty body
    whether or not the token was found or revoked, so it can't be used to test tokens. An
    invalid `Authorization` header is ignored.
    """,
    operation_id: "revokeToken",
    request_body:
      {"Token revocation request", @request_content, Schemas.TokenRevocationRequest,
       required: true},
    responses: [
      ok: "Request processed, the body is empty"
    ]
  )

  operation(:revoke_by_hash,
    summary: "Revoke a session by refresh token hash",
    description: """
    Revokes the session of a refresh token, and every token of the session, given the SHA-256
    hash of the refresh token. This allows revocation when only the hash of the token is
    available. The response is `200` with an empty body whether or not a token was found. An
    invalid `Authorization` header is ignored.
    """,
    operation_id: "revokeTokenByHash",
    request_body:
      {"Token hash revocation request", @request_content, Schemas.TokenHashRevocationRequest,
       required: true},
    responses: [
      ok: "Request processed, the body is empty"
    ]
  )

  defp safe_param(params, key), do: safe_string(params[key])

  @doc """
  Standard OAuth 2.0 token endpoint for API access.
  Handles multiple grant types: authorization_code, device_code, refresh_token,
  client_credentials, jwt-bearer.
  """
  def token(conn, params) do
    case get_grant_type(params) do
      "authorization_code" ->
        handle_authorization_code_grant(conn, params)

      "urn:ietf:params:oauth:grant-type:device_code" ->
        handle_device_code_grant(conn, params)

      "refresh_token" ->
        handle_refresh_token_grant(conn, params)

      "client_credentials" ->
        handle_client_credentials_grant(conn, params)

      @jwt_bearer_grant_type ->
        handle_jwt_bearer_grant(conn, params)

      invalid_grant ->
        render_oauth_error(
          conn,
          :unsupported_grant_type,
          "Unsupported grant type: #{inspect(invalid_grant)}"
        )
    end
  end

  @doc """
  Device authorization endpoint for device flow.
  """
  def device_authorization(conn, params) do
    with {:ok, client} <- validate_client(safe_param(params, "client_id")),
         :ok <-
           validate_client_supports_grant(client, "urn:ietf:params:oauth:grant-type:device_code"),
         {:ok, scopes} <- validate_scopes(client, params["scope"]) do
      case DeviceCodes.initiate_device_authorization(conn, client.client_id, scopes,
             name: safe_param(params, "name")
           ) do
        {:ok, response} ->
          render(conn, :device_authorization, device_response: response)

        {:error, %Ecto.Changeset{} = changeset} ->
          render_oauth_error(conn, :invalid_request, changeset_description(changeset))
      end
    else
      {:error, error, description} ->
        render_oauth_error(conn, error, description)

      {:error, error} ->
        render_oauth_error(conn, :invalid_client, error)
    end
  end

  @doc """
  OAuth 2.0 token revocation endpoint (RFC 7009).
  """
  def revoke(conn, params) do
    case revoke_token(params) do
      :ok ->
        # RFC 7009 specifies 200 OK for successful revocation
        send_resp(conn, 200, "")

      {:error, _reason} ->
        # RFC 7009 specifies 200 OK even for invalid tokens (security)
        send_resp(conn, 200, "")
    end
  end

  @doc """
  OAuth session revocation endpoint using a refresh token hash.
  Allows revocation of the session and all its tokens when the actual token value is not available.
  """
  def revoke_by_hash(conn, params) do
    case revoke_token_by_hash(params) do
      :ok ->
        send_resp(conn, 200, "")

      {:error, _reason} ->
        # Return 200 OK even for invalid tokens (security per RFC 7009)
        send_resp(conn, 200, "")
    end
  end

  defp get_grant_type(%{"grant_type" => grant_type}), do: grant_type
  defp get_grant_type(_), do: nil

  defp handle_authorization_code_grant(conn, params) do
    with {:ok, client} <- authenticate_client(params),
         :ok <- validate_client_supports_grant(client, "authorization_code"),
         {:ok, auth_code} <-
           validate_authorization_code(safe_param(params, "code"), client.client_id),
         :ok <- validate_active_user(auth_code.user),
         :ok <- validate_redirect_uri_match(auth_code, params["redirect_uri"]),
         :ok <- validate_pkce(auth_code, safe_param(params, "code_verifier")) do
      usage_info = build_usage_info(conn)
      audit = %{audit_data(conn) | user: auth_code.user}

      case Tokens.create_session_and_token_for_user(
             auth_code.user,
             client.client_id,
             auth_code.scopes,
             "authorization_code",
             "authorization_code:#{auth_code.id}",
             name: safe_param(params, "name"),
             with_refresh_token: true,
             usage_info: usage_info,
             audit: audit,
             browser_session_id: auth_code.user_session_id,
             organization_ids: auth_code.organization_ids,
             authorization_code: auth_code
           ) do
        {:ok, token} ->
          render(conn, :token, token: token)

        {:error, :already_used} ->
          render_oauth_error(
            conn,
            :invalid_grant,
            "Authorization code expired or already used"
          )

        {:error, %Ecto.Changeset{data: %Hexpm.UserSession{}} = changeset} ->
          render_oauth_error(conn, :invalid_request, changeset_description(changeset))

        {:error, changeset} ->
          render_oauth_error(
            conn,
            :server_error,
            "Failed to create token: #{inspect(changeset.errors)}"
          )
      end
    else
      {:error, error, description} ->
        render_oauth_error(conn, error, description)
    end
  end

  defp handle_device_code_grant(conn, params) do
    with {:ok, client} <- validate_client(safe_param(params, "client_id")),
         :ok <-
           validate_client_supports_grant(client, "urn:ietf:params:oauth:grant-type:device_code") do
      usage_info = build_usage_info(conn)

      case DeviceCodes.poll_device_token(
             safe_param(params, "device_code"),
             safe_param(params, "client_id"),
             usage_info
           ) do
        {:ok, token} ->
          render(conn, :token, token: token)

        {:error, error, description} ->
          render_oauth_error(conn, error, description)
      end
    else
      {:error, error, description} ->
        render_oauth_error(conn, error, description)

      {:error, error} ->
        render_oauth_error(conn, :invalid_client, error)
    end
  end

  defp handle_refresh_token_grant(conn, params) do
    with {:ok, client} <- authenticate_client(params),
         :ok <- validate_client_supports_grant(client, "refresh_token"),
         {:ok, token} <-
           validate_refresh_token(safe_param(params, "refresh_token"), client.client_id) do
      usage_info = build_usage_info(conn)

      # Refresh from the originally granted scopes so dynamic scopes
      # ("repositories") are re-expanded against current organization
      # memberships, instead of carrying the expansion frozen at session
      # creation for the session's whole lifetime.
      case Tokens.revoke_and_create_token(
             token,
             client.client_id,
             token.granted_scopes,
             "refresh_token",
             "token:#{token.jti}",
             with_refresh_token: true,
             user_session_id: token.user_session_id,
             usage_info: usage_info
           ) do
        {:ok, new_token} ->
          render(conn, :token, token: new_token)

        {:error, :token_revoked} ->
          refresh_failure(conn, :revoked)

        {:error, :token_expired} ->
          refresh_failure(conn, :expired)

        {:error, :session_revoked} ->
          refresh_failure(conn, :session_revoked)

        {:error, %Ecto.Changeset{data: %Hexpm.UserSession{}} = changeset} ->
          render_oauth_error(conn, :invalid_request, changeset_description(changeset))

        {:error, changeset} ->
          render_oauth_error(
            conn,
            :server_error,
            "Failed to create token: #{inspect(changeset.errors)}"
          )
      end
    else
      {:error, :refresh_token, reason} ->
        refresh_failure(conn, reason)

      {:error, error, description} ->
        render_oauth_error(conn, error, description)
    end
  end

  defp refresh_failure(conn, reason) do
    SecurityLog.auth_failure(conn, :refresh_token, reason)
    render_oauth_error(conn, :invalid_grant, refresh_failure_description(reason))
  end

  defp refresh_failure_description(:revoked), do: "Refresh token has been revoked"
  defp refresh_failure_description(:expired), do: "Refresh token has expired"
  defp refresh_failure_description(:session_revoked), do: "Session has been revoked"
  defp refresh_failure_description(:invalid), do: "Invalid refresh token"
  defp refresh_failure_description(:deactivated), do: "Account has been deactivated"

  defp handle_client_credentials_grant(conn, params) do
    with {:ok, client_id} <- validate_client_credentials_client(safe_param(params, "client_id")),
         {:ok, api_key_secret} <- validate_api_key_secret(safe_param(params, "client_secret")),
         {:ok, auth_info} <- authenticate_api_key(api_key_secret, conn),
         :ok <- validate_user_key_repository_scopes(params["scope"], auth_info.auth_credential),
         {:ok, scopes} <- expand_and_validate_scopes(params["scope"], auth_info) do
      usage_info = build_usage_info(conn)

      # Determine user or organization from the API key
      user_or_org = auth_info.user || auth_info.organization

      case Tokens.create_session_and_token_for_api_key(
             user_or_org,
             client_id,
             scopes,
             "client_credentials",
             "key:#{auth_info.auth_credential.id}",
             name: safe_param(params, "name"),
             usage_info: usage_info,
             credential: auth_info.auth_credential
           ) do
        {:ok, token} ->
          render(conn, :token, token: token)

        {:error, %Ecto.Changeset{data: %Hexpm.UserSession{}} = changeset} ->
          render_oauth_error(conn, :invalid_request, changeset_description(changeset))

        {:error, changeset} ->
          render_oauth_error(
            conn,
            :server_error,
            "Failed to create token: #{inspect(changeset.errors)}"
          )
      end
    else
      {:error, :user_repository_key} ->
        conn
        |> put_user_repository_key_error()
        |> render_oauth_error(
          :invalid_scope,
          "user keys no longer grant repository access, use an organization key"
        )

      {:error, error} when is_atom(error) ->
        render_oauth_error(conn, error, error_description(error))

      {:error, error, description} ->
        render_oauth_error(conn, error, description)

      {:error, error} ->
        render_oauth_error(conn, :invalid_client, error)
    end
  end

  defp handle_jwt_bearer_grant(conn, params) do
    if WorkloadIdentities.available?() do
      with {:ok, scope} <- parse_workload_identity_scope(params["scope"]),
           {:ok, assertion} <- fetch_assertion(params),
           {:ok, verified} <- verify_assertion(assertion),
           :ok <- check_mint_rate_limit(verified),
           {:ok, token} <- mint_workload_identity_token(verified, scope) do
        render(conn, :token, token: token)
      else
        {:error, error, description} ->
          render_oauth_error(conn, error, description)
      end
    else
      render_oauth_error(
        conn,
        :unsupported_grant_type,
        "Unsupported grant type: #{@jwt_bearer_grant_type}"
      )
    end
  end

  defp verify_assertion(assertion) do
    case WorkloadIdentities.verify(assertion) do
      {:ok, verified} ->
        {:ok, verified}

      {:error, reason} ->
        {error, description} = jwt_bearer_error(reason)
        {:error, error, description}
    end
  end

  # Only failures on a verified token count toward a repository's limit. Anyone
  # can send an unverified token from the addresses CI runners share, and
  # rejecting one costs a signature check, so those only count toward the
  # per-address limit in HexpmWeb.Plugs.Attack.
  defp check_mint_rate_limit(verified) do
    if Attack.workload_identity_mint_blocked?(WorkloadIdentities.rate_limit_key(verified)) do
      {:error, :slow_down, "Too many failed mint requests. Please try again later."}
    else
      :ok
    end
  end

  defp mint_workload_identity_token(verified, scope) do
    case WorkloadIdentities.mint(verified, scope) do
      {:ok, token} ->
        {:ok, token}

      {:error, reason} ->
        {error, description} = jwt_bearer_error(reason)

        if counts_toward_mint_limit?(reason, error) do
          Attack.workload_identity_mint_throttle(WorkloadIdentities.rate_limit_key(verified))
        end

        {:error, error, description}
    end
  end

  # A rejected event or a replayed token says nothing about the workload identities Hex
  # has, and a pull request from a fork can produce either, so counting them
  # would let outsiders block the repository's releases.
  defp counts_toward_mint_limit?(reason, _error)
       when reason in [:event_not_allowed, :token_replayed],
       do: false

  defp counts_toward_mint_limit?(_reason, error), do: error != :server_error

  defp parse_workload_identity_scope(scope_string) when is_binary(scope_string) do
    case String.split(scope_string, " ", trim: true) do
      [scope] -> parse_workload_identity_scope_value(scope)
      _ -> {:error, :invalid_scope, "Expected exactly one package or repository scope"}
    end
  end

  defp parse_workload_identity_scope(_), do: {:error, :invalid_scope, "Missing scope parameter"}

  defp parse_workload_identity_scope_value("package:" <> resource) do
    case String.split(resource, "/", parts: 2) do
      [repository, package] when repository != "" and package != "" ->
        {:ok, repository: repository, package: package}

      _ ->
        {:error, :invalid_scope, "Expected a package scope in the form package:repository/name"}
    end
  end

  defp parse_workload_identity_scope_value("repository:" <> repository)
       when repository != "" do
    {:ok, repository: repository}
  end

  defp parse_workload_identity_scope_value(_) do
    {:error, :invalid_scope, "Expected a single package or repository scope"}
  end

  # A GitHub Actions OIDC token is about 1 KB. Refusing anything over this
  # before decoding it keeps a large body from costing a decode and a
  # signature check.
  @max_assertion_bytes 16_384

  defp fetch_assertion(params) do
    case safe_param(params, "assertion") do
      nil ->
        {:error, :invalid_request, "Missing assertion"}

      assertion when byte_size(assertion) > @max_assertion_bytes ->
        {:error, :invalid_request, "Assertion is larger than #{@max_assertion_bytes} bytes"}

      assertion ->
        {:ok, assertion}
    end
  end

  defp jwt_bearer_error(:disabled),
    do: {:unsupported_grant_type, "Workload Identity is disabled"}

  defp jwt_bearer_error(reason)
       when reason in [:repository_not_found, :package_not_found, :no_matching_identity],
       do: {:access_denied, "No matching workload identity"}

  defp jwt_bearer_error(:billing_inactive),
    do: {:access_denied, "The organization has no active billing subscription"}

  defp jwt_bearer_error(:invalid_package_name),
    do: {:invalid_scope, "The scope doesn't name a valid package"}

  defp jwt_bearer_error(:token_replayed), do: {:invalid_grant, "OIDC token has already been used"}
  defp jwt_bearer_error(:issuer_not_allowed), do: {:invalid_grant, "OIDC issuer is not allowed"}

  defp jwt_bearer_error(:event_not_allowed),
    do:
      {:invalid_grant,
       "OIDC tokens from pull_request_target and workflow_run workflows are not accepted"}

  defp jwt_bearer_error(reason)
       when reason in [
              :invalid_token,
              :algorithm_rejected,
              :signature_invalid,
              :audience_mismatch,
              :token_expired,
              :token_not_yet_valid,
              :issued_at_in_future,
              :lifetime_too_long,
              :issuer_mismatch,
              :jti_missing,
              :issuer_missing
            ] do
    {:invalid_grant, "Invalid OIDC token"}
  end

  defp jwt_bearer_error(_reason), do: {:server_error, "Failed to mint token"}

  defp validate_user_key_repository_scopes(scope_string, %Key{user_id: user_id})
       when not is_nil(user_id) and (is_binary(scope_string) or is_nil(scope_string)) do
    repository_scope? =
      (scope_string || "")
      |> String.split(" ", trim: true)
      |> Enum.any?(&(&1 == "repositories" or String.starts_with?(&1, "repository:")))

    if repository_scope? do
      {:error, :user_repository_key}
    else
      :ok
    end
  end

  defp validate_user_key_repository_scopes(_scope_string, _auth_credential), do: :ok

  defp validate_client_supports_grant(client, grant_type) do
    if Clients.supports_grant_type?(client, grant_type) do
      :ok
    else
      {:error, :unauthorized_client, "Client not authorized for this grant type"}
    end
  end

  defp validate_client_credentials_client(nil), do: {:ok, nil}

  defp validate_client_credentials_client(client_id) do
    with {:ok, client} <- validate_client(client_id),
         :ok <- validate_client_supports_grant(client, "client_credentials") do
      {:ok, client.client_id}
    end
  end

  defp validate_api_key_secret(nil), do: {:error, :invalid_request}
  defp validate_api_key_secret(""), do: {:error, :invalid_request}
  defp validate_api_key_secret(secret) when is_binary(secret), do: {:ok, secret}

  defp authenticate_api_key(api_key_secret, conn) do
    usage_info = build_usage_info(conn)

    case Hexpm.Accounts.Auth.key_auth(api_key_secret, usage_info, preload: :oauth) do
      {:ok, auth_info} ->
        if deactivated?(auth_info.user) do
          SecurityLog.auth_failure(conn, :api_key, :deactivated, key: auth_info.auth_credential)
          {:error, :invalid_grant, "Account has been deactivated"}
        else
          {:ok, auth_info}
        end

      {:error, :invalid} ->
        SecurityLog.auth_failure(conn, :api_key, :invalid)
        {:error, :invalid_client}

      {:error, :revoked, key} ->
        SecurityLog.auth_failure(conn, :api_key, :revoked, key: key)
        {:error, :invalid_client}
    end
  end

  defp expand_and_validate_scopes(scope_string, auth_info)
       when is_binary(scope_string) or is_nil(scope_string) do
    user_or_org = auth_info.user || auth_info.organization
    api_key = auth_info.auth_credential

    requested_scopes =
      (scope_string || "")
      |> String.split(" ", trim: true)
      |> Enum.flat_map(&translate_api_scope(&1, api_key.permissions))
      |> Enum.uniq()

    # Expand scopes, constraining by API key permissions
    # The expansion itself ensures scopes don't exceed key permissions
    expanded_scopes =
      Hexpm.Permissions.expand_repositories_scope(user_or_org, requested_scopes, api_key)

    # Final validation: check that all requested scopes are allowed
    # This validates non-repository scopes (like "api")
    if validate_scopes_against_key(expanded_scopes, api_key.permissions, user_or_org) do
      {:ok, expanded_scopes}
    else
      {:error, :invalid_scope, "Requested scopes exceed API key permissions"}
    end
  end

  defp expand_and_validate_scopes(_scope_string, _auth_info) do
    {:error, :invalid_scope, "Invalid scope parameter"}
  end

  # A request for `api` or `api:write` is read as the capabilities a key holds
  # when it doesn't hold the full API. A key holding the full API gets the
  # literal scope, and one holding neither is refused.
  defp translate_api_scope(scope, permissions) when scope in ["api", "api:write"] do
    held = Enum.flat_map(permissions, &Hexpm.Permissions.permission_to_scopes/1)
    capabilities = Enum.filter(held, &(&1 in Hexpm.Permissions.capability_domains()))

    cond do
      Enum.any?(permissions, &(&1.domain == "api" and &1.resource in [nil, "write"])) -> [scope]
      capabilities == [] -> [scope]
      "api:read" in held -> ["api:read" | capabilities]
      true -> capabilities
    end
  end

  defp translate_api_scope(scope, _permissions), do: [scope]

  defp validate_scopes_against_key(scopes, permissions, user_or_org) do
    allowed_scopes =
      permissions
      |> Enum.flat_map(&Hexpm.Permissions.permission_to_scopes/1)
      |> MapSet.new()

    Enum.all?(scopes, fn scope ->
      scope in allowed_scopes or
        (:all_repositories in allowed_scopes and reaches_repository?(user_or_org, scope))
    end)
  end

  # The `repositories` permission means every repository this principal reaches,
  # not every repository there is, so the name has to be resolved against the
  # principal rather than matched as a prefix. The CDN edges verify
  # `repository:<org>` from the token alone, so a scope minted here is access to
  # that organization until the token expires.
  #
  # The public repository is the exception: `expand_repositories_scope/3` adds it
  # for every principal and it carries nothing private.
  defp reaches_repository?(user_or_org, "repository:" <> organization) do
    organization == Organization.hexpm(recursive: false).name or
      match?(
        {:ok, _},
        Hexpm.Permissions.verify_user_access(user_or_org, "repository", organization)
      )
  end

  defp reaches_repository?(_user_or_org, _scope), do: false

  defp error_description(:invalid_request), do: "Missing or invalid client_secret"
  defp error_description(:invalid_client), do: "Invalid API key"

  defp revoke_token(%{"token" => token_value, "client_id" => client_id})
       when is_binary(token_value) and is_binary(client_id) do
    with {:ok, _client} <- validate_client(client_id),
         {:ok, token} <- lookup_token_for_revocation(token_value, client_id) do
      case revoke(token) do
        {:ok, _} -> :ok
        {:error, _} -> {:error, :revocation_failed}
      end
    else
      {:error, _} -> {:error, :invalid_token}
    end
  end

  defp revoke_token(%{"token" => token_value}) when is_binary(token_value) do
    case lookup_token_for_revocation(token_value, nil) do
      {:ok, %Token{client_id: nil} = token} ->
        case revoke(token) do
          {:ok, _} -> :ok
          {:error, _} -> {:error, :revocation_failed}
        end

      _ ->
        {:error, :invalid_token}
    end
  end

  defp revoke_token(_params), do: {:error, :invalid_request}

  # RFC 7009 section 2.1: either token of a pair revokes the other. Marking only
  # the row presented would leave the session and its organization access alive,
  # and a sibling token would refresh straight back into the same scopes. A
  # token with no session came from the client credentials grant and has no
  # refresh token to reach.
  defp revoke(%Token{user_session_id: nil} = token), do: Tokens.revoke(token)
  defp revoke(%Token{} = token), do: UserSessions.revoke_for_oauth_token(token)

  defp revoke_token_by_hash(%{"token_hash" => token_hash})
       when is_binary(token_hash) and token_hash != "" do
    case Tokens.lookup_by_refresh_token_hash(token_hash) do
      {:ok, token} ->
        case UserSessions.revoke_for_oauth_token(token) do
          {:ok, _} -> :ok
          {:error, _} -> {:error, :revocation_failed}
        end

      {:error, :not_found} ->
        {:error, :not_found}
    end
  end

  defp revoke_token_by_hash(_params), do: {:error, :invalid_request}

  defp lookup_token_for_revocation(token_value, client_id) do
    case lookup_for_revocation(token_value, :access, client_id) do
      {:ok, token} -> {:ok, token}
      {:error, _} -> lookup_for_revocation(token_value, :refresh, client_id)
    end
  end

  defp lookup_for_revocation(token_value, type, client_id) do
    case Tokens.lookup(token_value, type,
           client_id: client_id,
           validate: false,
           verify: :signature,
           preload: []
         ) do
      {:ok, token} -> {:ok, token}
      {:error, _} -> {:error, :invalid_token}
    end
  end

  defp validate_client(client_id) when is_binary(client_id) and client_id != "" do
    case Clients.get(client_id) do
      nil -> {:error, "Invalid client"}
      client -> {:ok, client}
    end
  end

  defp validate_client(_), do: {:error, "Missing client_id"}

  defp authenticate_client(params) do
    with {:ok, client} <- validate_client(safe_param(params, "client_id")) do
      if Clients.requires_authentication?(client) do
        case Clients.authenticate?(client, safe_param(params, "client_secret")) do
          true -> {:ok, client}
          false -> {:error, :invalid_client, "Invalid client credentials"}
        end
      else
        {:ok, client}
      end
    else
      {:error, error} -> {:error, :invalid_client, error}
    end
  end

  defp validate_scopes(client, scope_string)
       when is_binary(scope_string) or is_nil(scope_string) do
    scopes =
      (scope_string || "")
      |> String.split(" ", trim: true)
      |> Hexpm.Permissions.expand_api_scope()

    if Clients.supports_scopes?(client, scopes) do
      {:ok, scopes}
    else
      {:error, :invalid_scope, "Invalid scope"}
    end
  end

  defp validate_scopes(_client, _scope_string), do: {:error, :invalid_scope, "Invalid scope"}

  defp validate_authorization_code(code, client_id) when is_binary(code) and code != "" do
    case AuthorizationCodes.get_by_code(code, client_id) do
      nil ->
        {:error, :invalid_grant, "Invalid authorization code"}

      auth_code ->
        if AuthorizationCodes.valid?(auth_code) do
          {:ok, Hexpm.Repo.preload(auth_code, :user)}
        else
          {:error, :invalid_grant, "Authorization code expired or already used"}
        end
    end
  end

  defp validate_authorization_code(_, _),
    do: {:error, :invalid_grant, "Missing authorization code"}

  defp validate_active_user(user) do
    if deactivated?(user), do: {:error, :invalid_grant, "Account has been deactivated"}, else: :ok
  end

  defp deactivated?(%User{deactivated_at: %DateTime{}}), do: true
  defp deactivated?(_user), do: false

  defp validate_redirect_uri_match(auth_code, redirect_uri) do
    if auth_code.redirect_uri == redirect_uri do
      :ok
    else
      {:error, :invalid_grant, "Redirect URI mismatch"}
    end
  end

  defp validate_pkce(auth_code, code_verifier)
       when is_binary(code_verifier) and code_verifier != "" do
    if AuthorizationCodes.verify_code_challenge(auth_code, code_verifier) do
      :ok
    else
      {:error, :invalid_grant, "Invalid code verifier"}
    end
  end

  defp validate_pkce(_, _),
    do: {:error, :invalid_grant, "Missing required parameter: code_verifier"}

  defp validate_refresh_token(user_refresh_token, client_id)
       when is_binary(user_refresh_token) and user_refresh_token != "" do
    case Tokens.lookup(user_refresh_token, :refresh, client_id: client_id, validate: false) do
      {:ok, token} ->
        cond do
          Tokens.revoked?(token) -> {:error, :refresh_token, :revoked}
          Tokens.refresh_token_expired?(token) -> {:error, :refresh_token, :expired}
          deactivated?(token.user) -> {:error, :refresh_token, :deactivated}
          true -> {:ok, token}
        end

      {:error, _} ->
        {:error, :refresh_token, :invalid}
    end
  end

  defp validate_refresh_token(_, _), do: {:error, :invalid_grant, "Missing refresh token"}

  defp changeset_description(changeset) do
    changeset
    |> translate_errors()
    |> Enum.map_join("; ", fn
      {field, message} when is_binary(message) -> "#{field} #{message}"
      {field, _message} -> "#{field} is invalid"
    end)
  end

  defp put_no_store(conn, _opts) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("pragma", "no-cache")
  end

  defp render_oauth_error(conn, error_type, description) do
    status = error_status(error_type)

    conn
    |> put_status(status)
    |> render(:error, error_type: error_type, description: description)
  end

  defp error_status(:invalid_request), do: 400
  # RFC 6749 section 5.2: 401 is for a client that authenticated with the
  # Authorization header, and hexpm's clients authenticate in the request body
  defp error_status(:invalid_client), do: 400
  defp error_status(:invalid_grant), do: 400
  defp error_status(:unauthorized_client), do: 400
  defp error_status(:unsupported_grant_type), do: 400
  defp error_status(:invalid_scope), do: 400
  defp error_status(:access_denied), do: 403
  defp error_status(:server_error), do: 500
  defp error_status(:authorization_pending), do: 400
  defp error_status(:expired_token), do: 400
  defp error_status(:slow_down), do: 429
  defp error_status(_), do: 400
end
