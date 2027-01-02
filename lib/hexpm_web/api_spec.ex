defmodule HexpmWeb.ApiSpec do
  @moduledoc """
  OpenAPI specification of the HTTP API under `/api`.

  Operations are defined next to their actions with `OpenApiSpex.ControllerSpecs`
  and collected from the router. `mix openapi` writes `priv/openapi.json`, which
  the API docs at https://hexpm.github.io/hexpm/ are built from.
  """

  @behaviour OpenApiSpex.OpenApi

  alias OpenApiSpex.{
    Components,
    Info,
    MediaType,
    OpenApi,
    Operation,
    Parameter,
    PathItem,
    Response,
    Schema,
    SecurityScheme,
    Server,
    Tag
  }

  alias HexpmWeb.ApiSpec.Schemas

  # Endpoints for integration partners, not for API clients.
  @undocumented_controllers [
    HexpmWeb.API.GitHubSecretScanningController,
    HexpmWeb.API.UserContactController
  ]

  # Deprecated routes kept for old clients.
  @undocumented_routes [
    {"/api/users/:name/test", :get}
  ]

  # Routes mounted both at /api and under one of these prefixes share their
  # action, so the prefixed operation gets the prefix's path parameter and an
  # operationId and summary of its own.
  @scopes [
    {"/api/repos/:repository", "InRepository", " in a repository",
     %{
       name: :repository,
       description:
         "Repository name. `hexpm` is the public repository, an organization's repository has the organization's name."
     }},
    {"/api/orgs/:organization", "InOrganization", " for an organization",
     %{name: :organization, description: "Organization name"}}
  ]

  # The :oauth pipeline authenticates optionally and ignores refused credentials.
  @optional_authentication_controllers [
    HexpmWeb.API.OAuthController,
    HexpmWeb.API.OIDCController
  ]

  @authentication_responses [
    {401, "Invalid, expired or revoked credentials, or Basic authentication"},
    {403, "Request from a blocked IP address"}
  ]

  @pipeline_responses [
    {400, "Missing `User-Agent` header, or the authenticated account is deactivated"},
    {429, "Rate limit exceeded, see [Rate limiting](#section/Rate-limiting)"},
    {503,
     "hex.pm is read-only for maintenance. The response has a `Retry-After` header with the seconds to wait."}
  ]

  @tags [
    {"Packages", "Packages and their metadata."},
    {"Releases", "Package releases: fetching, publishing, reverting and retiring."},
    {"Documentation", "Documentation tarballs of releases."},
    {"Owners", "Package owners."},
    {"Users", "User accounts."},
    {"Organizations", "Organizations and their members."},
    {"Repositories", "Package repositories."},
    {"API Keys", "API keys of users and organizations."},
    {"OAuth", "OAuth 2.0 authorization."},
    {"Miscellaneous", "Index, authentication check and short URLs."}
  ]

  @description """
  The HTTP API of [hex.pm](https://hex.pm), the package manager for the Erlang ecosystem.

  ## Media types

  Responses are JSON by default. Clients choose another format with the `Accept` header:

  * `application/json`
  * `application/vnd.hex+json`
  * `application/vnd.hex+erlang`
  * `application/vnd.hex+elixir`

  Request bodies can be `application/json`, `application/vnd.hex+json` or
  `application/vnd.hex+erlang`. The server refuses `application/vnd.hex+elixir` request bodies with
  `415 Unsupported Media Type`. Release and documentation uploads are tarballs, see their operations.

  The Erlang media type is
  [`erlang:term_to_binary/1`](https://www.erlang.org/doc/apps/erts/erlang.html#term_to_binary/1)
  of the same data as the JSON body: maps with binary keys, lists, numbers, binaries, the atoms
  `true` and `false`, and the atom `nil` where JSON has `null`. Request bodies can't contain
  structs.

  ## User agent

  All API requests must include a `User-Agent` header with the name and version of the client, for
  example `User-Agent: Hex/2.2.1 (Elixir/1.18.4) (OTP/28.0)`. A missing header returns `400 Bad Request`.

  ## Rate limiting

  Unauthenticated requests are limited to 100 per minute per IP address, authenticated requests to
  500 per minute per user or organization. Requests over the limit return `429 Too Many Requests`.
  The response headers report the current window:

  | Header | Description |
  | --- | --- |
  | `X-RateLimit-Limit` | Requests allowed per minute. |
  | `X-RateLimit-Remaining` | Requests left in the current window. |
  | `X-RateLimit-Reset` | When the window resets, in UNIX epoch seconds. |

  ## Pagination

  The package list and the user, organization and package audit logs return up to 100 items per
  page. Request further pages with the `page` query parameter, starting from 1. Other collections
  return all items.

  ## Conditional requests

  The package list and package, release, repository list and repository, user and API key
  responses include an `ETag` header. All of them except the two lists also include
  `Last-Modified`. Send them back in `If-None-Match` or `If-Modified-Since` to get
  `304 Not Modified` when the resource hasn't changed.

  ## Authentication

  There are two ways to authenticate requests, both with the `Authorization` header. A request with
  invalid, expired or revoked credentials returns `401 Unauthorized`. A request without access to a
  resource returns `403 Forbidden`, or `404 Not Found` where revealing that the resource exists
  would leak private data. Clients should only send credentials over HTTPS.

  ### OAuth access tokens

  Sent as `Authorization: Bearer <token>`. `POST /api/oauth/token` issues them from three grants:

  * The [device authorization grant (RFC 8628)](https://datatracker.ietf.org/doc/html/rfc8628)
    issues a token for a person. These tokens are read-only by default. Write operations need
    two-factor authentication with the `x-hex-otp` header.
  * The client credentials grant exchanges an API key for a short-lived token with the same
    permissions as the key. This token can't create or revoke API keys. A token exchanged from a
    user's API key needs the `x-hex-otp` header for write operations, the same as a device
    authorization token.
  * The [JWT bearer grant (RFC 7523)](https://www.rfc-editor.org/rfc/rfc7523) exchanges an OpenID
    Connect (OIDC) token from a CI provider for a short-lived token. See
    [Workload identity](#section/Workload-identity).

  ### API keys

  Sent as `Authorization: <key>`. Keys are created on the dashboard or with `POST /api/keys`.
  Clients must treat a key as an opaque string: keys differ in length and format, and new keys start
  with `hex_`.

  The server doesn't accept Basic authentication. A request with Basic credentials returns
  `401 Unauthorized` with a message that Basic authentication is disabled.

  ### Private repositories

  The private repository of an organization is served from
  `https://repo.hex.pm/repos/ORGANIZATION/`. Requests to it are sent with
  `Authorization: Bearer <token>`, where the token has the `repository:ORGANIZATION` scope. Get
  the token from `POST /api/oauth/token` with the client credentials grant, an organization API key
  with the `repository` or `repositories` permission as `client_secret`, no `client_id`, and the scope
  `repository:ORGANIZATION`. In CI, a [workload identity](#section/Workload-identity) token with
  that scope works too.

  ## Two-factor authentication

  Write requests made with a device authorization token, or with a client credentials token
  exchanged from a user's API key, need a one-time password from the user's authenticator app in
  the `x-hex-otp` header. Without it the server returns `401 Unauthorized` with
  `WWW-Authenticate: Bearer realm="hex", error="totp_required"`. Workload identity tokens and API
  keys don't need it.

  ## Workload identity

  Workload identity lets a CI job publish or fetch packages without a stored API key. hex.pm
  supports GitHub Actions as the only CI provider.

  1. A package owner, or an organization admin, configures a workload identity on the dashboard. It
     names a GitHub repository owner, one or more repositories, a workflow file, and optionally a
     GitHub environment. The server pins the immutable GitHub IDs of the owner and of each
     repository.
  2. The CI job requests an OIDC token from GitHub for the audience the server expects. For hex.pm
     this audience is `hexpm`. Clients must use an audience they know in advance, never one the
     server reports. See `GET /api/oidc/audience`.
  3. The CI job exchanges the OIDC token at `POST /api/oauth/token` with the JWT bearer grant and a
     scope. `package:REPOSITORY/PACKAGE` names one package to publish. `repository:ORGANIZATION`
     fetches from the private repository of an organization.
  4. The server verifies the OIDC token, finds a matching workload identity, and returns an access
     token that expires after 15 minutes.

  A token with a package scope can only publish releases and documentation of that package, and
  read the staged releases of that package. It can't revert or retire releases, or change owners,
  keys, members or settings. A token with a repository scope can only fetch from the repository.

  The server accepts each OIDC token only once. It refuses OIDC tokens that are valid for more than
  15 minutes, and OIDC tokens from `pull_request_target` and `workflow_run` events, because a pull
  request from a fork can trigger these events. A workload identity that names a public GitHub
  repository must also name a GitHub environment.

  A workload identity can't create a public package. An organization workload identity can create
  a package in the private repository of its organization.

  Releases that a workload identity publishes include the verified OIDC claims in their
  `oidc_claims` field.

  ## Staged publishing

  Staged publishing holds a release or its documentation until a person approves it. When staged
  publishing applies, the server stores the upload as a staged release instead of publishing it. A
  package maintainer with two-factor authentication approves or rejects it on the dashboard. A
  staged release expires after seven days. The API doesn't approve or reject staged releases.

  Staged publishing applies to uploads that authenticate with an API key, with an OAuth token
  exchanged from an organization API key, or with a workload identity token. It doesn't apply to
  uploads that authenticate with a user's OAuth token and an `x-hex-otp` code. It applies when one
  of these is true:

  * The package has staged publishing enabled. New packages have it enabled by default.
  * The organization that owns the private repository requires it for all of its packages.
  * The registry operators enabled emergency publishing mode. In this mode it applies to all
    releases and documentation of public packages.

  When staged publishing applies, an API key can't revert a release or its documentation, and the
  server returns `403 Forbidden`.

  The publish endpoints answer a staged upload with `201 Created`, a staged release body and a
  `Location` header with the staged release URL. Clients can poll that URL until `status` is no
  longer `staged`.

  ## Errors

  Errors return a JSON body with the HTTP status and a message. Validation failures return
  `422 Unprocessable Entity` with `errors`, a map from field to message:

  ```json
  {"status": 422, "message": "Validation error(s)", "errors": {"email": "has invalid format"}}
  ```

  The OAuth endpoints return [RFC 6749](https://www.rfc-editor.org/rfc/rfc6749#section-5.2) error
  bodies with `error` and `error_description` instead.

  ## Package search

  The `search` parameter of the package list does a wildcard match on the package name and a full
  text search of the description. `nerves` finds packages whose name matches `*nerves*` and packages
  with `nerves`, or a stemmed form of it, in the description.

  Search can also target specific fields, for example `name:nerves* extra:package,name,postgresql`:

  * `name`: package name, with the wildcard `*` allowed at the start or end.
  * `description`: full text search of the description.
  * `extra`: comma-separated search of the `extra` metadata map. `extra:type,nerves` matches
    `{"type": "nerves"}`.

  ## Related specifications

  The [Hex specifications](https://github.com/hexpm/specifications) describe the repository
  endpoints, registry and tarball formats, and package metadata.
  """

  @impl OpenApiSpex.OpenApi
  def spec() do
    %OpenApi{
      openapi: "3.0.3",
      info: %Info{
        title: "Hex API",
        version: "1.0.0",
        description: @description
      },
      servers: [%Server{url: "https://hex.pm"}],
      paths: paths(),
      tags:
        Enum.map(@tags, fn {name, description} -> %Tag{name: name, description: description} end),
      components: %Components{
        securitySchemes: %{
          "bearer" => %SecurityScheme{
            type: "http",
            scheme: "bearer",
            description: "OAuth access token from the device authorization grant."
          },
          "apiKey" => %SecurityScheme{
            type: "apiKey",
            in: "header",
            name: "Authorization",
            description: "API key."
          }
        }
      }
    }
    |> OpenApiSpex.resolve_schema_modules()
  end

  @doc """
  Security requirement for operations that need an authenticated user or organization.
  """
  def authenticated(), do: [%{"bearer" => []}, %{"apiKey" => []}]

  @doc """
  Security requirement for operations that work without authentication and return more
  with it, for example private packages.
  """
  def optionally_authenticated(), do: [%{}, %{"bearer" => []}, %{"apiKey" => []}]

  @doc """
  Response with the standard error body.
  """
  def error(description), do: {description, "application/json", Schemas.Error}

  @doc """
  Response of an action that answers conditional requests.
  """
  def not_modified() do
    "The resource hasn't changed since the `If-None-Match` or `If-Modified-Since` value, " <>
      "the body is empty. See [Conditional requests](#section/Conditional-requests)."
  end

  @doc """
  The `page` query parameter of paginated collections.
  """
  def page_parameter() do
    [in: :query, type: :integer, description: "Page number, starting from 1"]
  end

  @doc """
  Whether the route is part of the documented API.
  """
  def documented_route?(%{path: path, plug: plug, verb: verb}) do
    String.starts_with?(path, "/api") and
      String.starts_with?(inspect(plug), "HexpmWeb.API.") and
      plug not in @undocumented_controllers and
      {path, verb} not in @undocumented_routes
  end

  defp paths() do
    routes = Enum.filter(HexpmWeb.Router.__routes__(), &documented_route?/1)

    actions = MapSet.new(routes, &{&1.path, &1.verb, &1.plug, &1.plug_opts})

    routes
    |> Enum.group_by(& &1.path)
    |> Map.new(fn {path, routes} ->
      path_item =
        Enum.reduce(routes, %PathItem{}, fn route, path_item ->
          Map.put(path_item, route.verb, operation(route, actions))
        end)

      {open_api_path(path), path_item}
    end)
  end

  defp operation(route, actions) do
    action = spec_action(route)

    case route.plug.open_api_operation(action) do
      %Operation{} = operation ->
        operation
        |> put_pipeline_responses(route.plug)
        |> scope_operation(route, actions)

      nil ->
        raise "#{inspect(route.plug)} has no operation spec for #{inspect(action)}, " <>
                "used by #{route.verb} #{route.path}"
    end
  end

  # Responses the API pipelines can return before any action runs.
  defp put_pipeline_responses(operation, controller) do
    pipeline_responses =
      if controller in @optional_authentication_controllers do
        @pipeline_responses
      else
        @pipeline_responses ++ @authentication_responses
      end

    responses =
      Enum.reduce(pipeline_responses, operation.responses || %{}, fn {status, description},
                                                                     responses ->
        Map.update(responses, status, error_response(description), &with_error_schema/1)
      end)

    %{operation | responses: responses}
  end

  defp error_response(description) do
    %Response{
      description: description,
      content: %{"application/json" => %MediaType{schema: Schemas.Error}}
    }
  end

  # An action's own response for a status the pipeline can also return keeps
  # its schema and also allows the pipeline's error body.
  defp with_error_schema(
         %Response{content: %{"application/json" => %MediaType{schema: schema} = media_type}} =
           response
       ) do
    schema =
      case schema do
        Schemas.Error ->
          schema

        %Schema{oneOf: schemas} = schema when is_list(schemas) ->
          add_error_schema(schema, schemas)

        schema ->
          %Schema{oneOf: [schema, Schemas.Error]}
      end

    %{
      response
      | content: %{response.content | "application/json" => %{media_type | schema: schema}}
    }
  end

  defp with_error_schema(response), do: response

  defp add_error_schema(schema, schemas) do
    if Schemas.Error in schemas, do: schema, else: %{schema | oneOf: schemas ++ [Schemas.Error]}
  end

  # Staged release and staged docs share the action and differ in route assigns,
  # which Router.__routes__/0 doesn't return.
  defp spec_action(%{plug: HexpmWeb.API.StagedReleaseController, plug_opts: :show, path: path}) do
    if String.ends_with?(path, "/docs/staged"), do: :show_docs, else: :show
  end

  defp spec_action(%{plug_opts: action}), do: action

  defp scope_operation(operation, route, actions) do
    Enum.find_value(@scopes, operation, fn {prefix, id_suffix, summary_suffix, param} ->
      base_path = String.replace_prefix(route.path, prefix, "/api")

      if base_path != route.path and
           MapSet.member?(actions, {base_path, route.verb, route.plug, route.plug_opts}) do
        parameter = %Parameter{
          name: param.name,
          in: :path,
          required: true,
          description: param.description,
          schema: %Schema{type: :string}
        }

        %{
          operation
          | operationId: operation.operationId <> id_suffix,
            summary: operation.summary <> summary_suffix,
            parameters: [parameter | operation.parameters || []]
        }
      end
    end)
  end

  @doc false
  def open_api_path(path) do
    path
    |> String.split("/")
    |> Enum.map_join("/", fn
      ":" <> segment -> "{#{segment}}"
      segment -> segment
    end)
  end
end
