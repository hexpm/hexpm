defmodule HexpmWeb.ApiSpec.Schemas.OAuthError do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "OAuthError",
    description: "OAuth 2.0 error response, as defined in RFC 6749 section 5.2",
    type: :object,
    properties: %{
      error: %Schema{
        type: :string,
        description: "Error code, the codes each status uses are listed in the response"
      },
      error_description: %Schema{type: :string, description: "Human-readable explanation"}
    },
    required: [:error, :error_description],
    example: %{"error" => "invalid_grant", "error_description" => "Invalid device code"}
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRequestAuthorizationCode do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenRequestAuthorizationCode",
    description: "Authorization code grant with PKCE (RFC 6749 section 4.1.3, RFC 7636)",
    type: :object,
    properties: %{
      grant_type: %Schema{type: :string, enum: ["authorization_code"]},
      client_id: %Schema{type: :string, description: "OAuth client identifier"},
      client_secret: %Schema{
        type: :string,
        description: "Client secret, required for confidential clients"
      },
      code: %Schema{
        type: :string,
        description: "Authorization code from the authorization endpoint"
      },
      redirect_uri: %Schema{
        type: :string,
        description: "Must equal the `redirect_uri` of the authorization request"
      },
      code_verifier: %Schema{
        type: :string,
        description: "PKCE code verifier matching the code challenge of the authorization request"
      },
      name: %Schema{
        type: :string,
        maxLength: 255,
        description:
          "Name of the session shown in the user's dashboard, for example `Hex (hostname)`"
      }
    },
    required: [:grant_type, :client_id, :code, :redirect_uri, :code_verifier]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRequestDeviceCode do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenRequestDeviceCode",
    description: "Device authorization grant polling request (RFC 8628 section 3.4)",
    type: :object,
    properties: %{
      grant_type: %Schema{
        type: :string,
        enum: ["urn:ietf:params:oauth:grant-type:device_code"]
      },
      client_id: %Schema{
        type: :string,
        description: "OAuth client identifier the device authorization was made with"
      },
      device_code: %Schema{
        type: :string,
        description: "`device_code` from the device authorization response"
      }
    },
    required: [:grant_type, :client_id, :device_code]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRequestRefreshToken do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenRequestRefreshToken",
    description: "Refresh token grant (RFC 6749 section 6)",
    type: :object,
    properties: %{
      grant_type: %Schema{type: :string, enum: ["refresh_token"]},
      client_id: %Schema{
        type: :string,
        description: "OAuth client identifier the refresh token was issued to"
      },
      client_secret: %Schema{
        type: :string,
        description: "Client secret, required for confidential clients"
      },
      refresh_token: %Schema{type: :string, description: "Refresh token to exchange"}
    },
    required: [:grant_type, :client_id, :refresh_token]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRequestClientCredentials do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenRequestClientCredentials",
    description: "Client credentials grant that exchanges an API key for an access token",
    type: :object,
    properties: %{
      grant_type: %Schema{type: :string, enum: ["client_credentials"]},
      client_id: %Schema{
        type: :string,
        description: "OAuth client identifier, shown with the session in the dashboard"
      },
      client_secret: %Schema{
        type: :string,
        description: "Secret of a user or organization API key"
      },
      scope: %Schema{
        type: :string,
        description: """
        Space-separated scopes, each of which the API key's permissions must cover. When the key
        doesn't hold the full API, `api` and `api:write` are read as the narrower capabilities
        the key holds.
        """,
        example: "api:read repositories"
      },
      name: %Schema{
        type: :string,
        maxLength: 255,
        description: "Name of the session shown in the dashboard"
      }
    },
    required: [:grant_type, :client_secret]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRequestJwtBearer do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenRequestJwtBearer",
    description: """
    JWT bearer grant (RFC 7523) that exchanges a workload identity OIDC token, for example from
    GitHub Actions, for an access token. No OAuth client is involved.
    """,
    type: :object,
    properties: %{
      grant_type: %Schema{
        type: :string,
        enum: ["urn:ietf:params:oauth:grant-type:jwt-bearer"]
      },
      assertion: %Schema{
        type: :string,
        maxLength: 16_384,
        description: """
        OIDC token from the CI provider, issued for the audience the client is configured with,
        `hexpm` by default. Clients must not request the token for the audience that
        `GET /api/oidc/audience` returns. They only compare that audience with the configured
        one and stop if the two differ.
        """
      },
      scope: %Schema{
        type: :string,
        description:
          "Exactly one scope, `package:<repository>/<package>` or `repository:<repository>`",
        example: "package:hexpm/plug"
      }
    },
    required: [:grant_type, :assertion, :scope]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRequest do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas

  OpenApiSpex.schema(%{
    title: "TokenRequest",
    oneOf: [
      Schemas.TokenRequestAuthorizationCode,
      Schemas.TokenRequestDeviceCode,
      Schemas.TokenRequestRefreshToken,
      Schemas.TokenRequestClientCredentials,
      Schemas.TokenRequestJwtBearer
    ],
    discriminator: %OpenApiSpex.Discriminator{
      propertyName: "grant_type",
      mapping: %{
        "authorization_code" => "#/components/schemas/TokenRequestAuthorizationCode",
        "urn:ietf:params:oauth:grant-type:device_code" =>
          "#/components/schemas/TokenRequestDeviceCode",
        "refresh_token" => "#/components/schemas/TokenRequestRefreshToken",
        "client_credentials" => "#/components/schemas/TokenRequestClientCredentials",
        "urn:ietf:params:oauth:grant-type:jwt-bearer" =>
          "#/components/schemas/TokenRequestJwtBearer"
      }
    }
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Token do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Token",
    description: "Access token response (RFC 6749 section 5.1)",
    type: :object,
    properties: %{
      access_token: %Schema{type: :string, description: "JWT for the `Authorization` header"},
      token_type: %Schema{type: :string, enum: ["bearer"]},
      expires_in: %Schema{
        type: :integer,
        description: "Seconds until the access token expires",
        example: 1800
      },
      scope: %Schema{
        type: :string,
        description: "Space-separated scopes the access token grants",
        example: "api:read api:write"
      },
      refresh_token: %Schema{
        type: :string,
        description:
          "Refresh token, returned by the authorization code, device code and refresh token grants"
      },
      organization_reauth_required: %Schema{
        type: :array,
        description: """
        Organizations whose scopes were left out of `scope` because the organization requires
        single sign-on or two-factor authentication that the session doesn't currently satisfy.
        Request a new authorization for them with `POST /api/oauth/organization_authorization`,
        then refresh the token. Only present when the list isn't empty.
        """,
        items: %Schema{
          type: :object,
          properties: %{
            organization: %Schema{type: :string, description: "Organization name"},
            requirements: %Schema{
              type: :array,
              description:
                "Requirements the session doesn't meet: `sso` for single sign-on, `tfa` for two-factor authentication",
              items: %Schema{type: :string, enum: ["tfa", "sso"]}
            }
          },
          required: [:organization, :requirements]
        }
      }
    },
    required: [:access_token, :token_type, :expires_in, :scope],
    example: %{
      "access_token" => "eyJhbGciOi...",
      "refresh_token" => "eyJhbGciOi...",
      "token_type" => "bearer",
      "expires_in" => 1800,
      "scope" => "api:read"
    }
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.DeviceAuthorizationRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "DeviceAuthorizationRequest",
    type: :object,
    properties: %{
      client_id: %Schema{type: :string, description: "OAuth client identifier"},
      scope: %Schema{
        type: :string,
        description: """
        Space-separated scopes to request, each of which the client must be allowed. `api` is
        expanded to `api:read api:write`. The user chooses which of them to grant when approving
        and has to grant at least one, so a request without scopes can't be approved.
        """,
        example: "api repositories"
      },
      name: %Schema{
        type: :string,
        maxLength: 255,
        description:
          "Name of the session shown in the user's dashboard, for example `Hex (hostname)`"
      }
    },
    required: [:client_id]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.DeviceAuthorization do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "DeviceAuthorization",
    description: "Device authorization response (RFC 8628 section 3.2)",
    type: :object,
    properties: %{
      device_code: %Schema{
        type: :string,
        description: "Code the client polls the token endpoint with"
      },
      user_code: %Schema{
        type: :string,
        description: "Code the user enters on the verification page",
        example: "WDJBMJHT"
      },
      verification_uri: %Schema{
        type: :string,
        format: :uri,
        description: "Page where the user enters the user code",
        example: "https://hex.pm/oauth/device"
      },
      verification_uri_complete: %Schema{
        type: :string,
        format: :uri,
        description: "Verification page with the user code filled in",
        example: "https://hex.pm/oauth/device?user_code=WDJBMJHT"
      },
      expires_in: %Schema{
        type: :integer,
        description: "Seconds until the device code expires",
        example: 600
      },
      interval: %Schema{
        type: :integer,
        description: "Seconds the client should wait between polling requests",
        example: 5
      }
    },
    required: [
      :device_code,
      :user_code,
      :verification_uri,
      :verification_uri_complete,
      :expires_in,
      :interval
    ]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenRevocationRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenRevocationRequest",
    type: :object,
    properties: %{
      token: %Schema{type: :string, description: "Access token or refresh token to revoke"},
      client_id: %Schema{
        type: :string,
        description:
          "OAuth client identifier the token was issued to. Without it only tokens issued without a client, the ones from the JWT bearer grant, are revoked."
      }
    },
    required: [:token]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.TokenHashRevocationRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "TokenHashRevocationRequest",
    type: :object,
    properties: %{
      token_hash: %Schema{
        type: :string,
        description: "Hex-encoded SHA-256 hash of the refresh token, in either letter case"
      }
    },
    required: [:token_hash]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.SSOAuthorizationRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "SSOAuthorizationRequest",
    type: :object,
    properties: %{
      organizations: %Schema{
        type: :array,
        description:
          "Names of the organizations to authorize the session for, usually the ones in `organization_reauth_required` of a token response",
        items: %Schema{type: :string, minLength: 1, maxLength: 100},
        minItems: 1,
        maxItems: 20
      }
    },
    required: [:organizations]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.SSOAuthorization do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "SSOAuthorization",
    type: :object,
    properties: %{
      verification_uri: %Schema{
        type: :string,
        format: :uri,
        description:
          "Page the user opens in a browser signed in to the same account to meet the organizations' requirements"
      },
      expires_in: %Schema{
        type: :integer,
        description: "Seconds until the verification URI expires",
        example: 600
      }
    },
    required: [:verification_uri, :expires_in]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.OIDCAudience do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "OIDCAudience",
    type: :object,
    properties: %{
      audience: %Schema{
        type: :string,
        description:
          "Audience (`aud` claim) the server expects. Clients compare it with their configured audience and must not request an OIDC token for it.",
        example: "hexpm"
      }
    },
    required: [:audience]
  })
end
