defmodule HexpmWeb.ApiSpec.Schemas.UserPackage do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "UserPackage",
    description: "Package owned by the user",
    type: :object,
    properties: %{
      name: %Schema{type: :string, example: "ecto"},
      repository: %Schema{type: :string, example: "hexpm"},
      url: %Schema{type: :string, format: :uri},
      html_url: %Schema{type: :string, format: :uri}
    },
    required: [:name, :repository, :url, :html_url]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.UserHandles do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  @url %Schema{type: :string, format: :uri}

  OpenApiSpex.schema(%{
    title: "UserHandles",
    description: "Links to the user's accounts on other services, only for the services set",
    type: :object,
    properties: %{
      twitter: @url,
      bluesky: @url,
      github: @url,
      elixirforum: @url,
      freenode: @url,
      slack: @url
    },
    example: %{"github" => "https://github.com/ericmj"}
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.UserOrganization do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "UserOrganization",
    description: "Organization the user is a member of",
    type: :object,
    properties: %{
      name: %Schema{type: :string, example: "acme"},
      role: %Schema{type: :string, enum: ["admin", "write", "read"]}
    },
    required: [:name, :role]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.User do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "User",
    type: :object,
    properties: %{
      username: %Schema{type: :string, example: "ericmj"},
      email: %Schema{type: :string, description: "Public email, if the user has one"},
      full_name: %Schema{type: :string, nullable: true},
      handles: Schemas.UserHandles,
      url: %Schema{type: :string, format: :uri},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"},
      packages: %Schema{
        type: :array,
        description:
          "Packages the user owns that the caller can see, public repository first, then by repository and name",
        items: Schemas.UserPackage
      },
      owned_packages: %Schema{
        type: :object,
        deprecated: true,
        description: "Package API URLs by package name. Use `packages` instead.",
        additionalProperties: %Schema{type: :string, format: :uri}
      }
    },
    required: [
      :username,
      :full_name,
      :handles,
      :url,
      :inserted_at,
      :updated_at,
      :packages,
      :owned_packages
    ]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.UserCurrent do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "UserCurrent",
    description: "The authenticated user, with their organizations",
    type: :object,
    properties:
      Map.put(Schemas.User.schema().properties, :organizations, %Schema{
        type: :array,
        description: "Organizations the user is a member of, by name",
        items: Schemas.UserOrganization
      }),
    required: Schemas.User.schema().required ++ [:organizations]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Organization do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Organization",
    type: :object,
    properties: %{
      name: %Schema{type: :string, example: "acme"},
      billing_active: %Schema{
        type: :boolean,
        description: "Whether the organization has an active subscription"
      },
      seats: %Schema{
        type: :integer,
        nullable: true,
        description:
          "Seats in the organization's plan, `null` without a billing account. Only included when fetching or updating a single organization."
      },
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:name, :billing_active, :inserted_at, :updated_at]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Organizations do
  @moduledoc false
  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "Organizations",
    type: :array,
    items: HexpmWeb.ApiSpec.Schemas.Organization
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.OrganizationUpdateRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "OrganizationUpdateRequest",
    type: :object,
    properties: %{
      seats: %Schema{
        type: :integer,
        minimum: 0,
        description:
          "New number of seats, at least the number of members. An integer string is also accepted.",
        example: 10
      }
    },
    required: [:seats]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.MemberMinimal do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "MemberMinimal",
    type: :object,
    properties: %{
      username: %Schema{type: :string, example: "ericmj"},
      email: %Schema{type: :string, description: "Public email, if the user has one"},
      url: %Schema{type: :string, format: :uri},
      role: %Schema{type: :string, enum: ["admin", "write", "read"]},
      tfa_status: %Schema{
        type: :string,
        enum: ["enabled", "pending", "overdue"],
        description:
          "Two-factor authentication enrollment: `enabled`, `pending` before the organization's deadline, `overdue` after it. Only included when the caller is an admin of the organization."
      }
    },
    required: [:username, :url, :role]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Members do
  @moduledoc false
  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "Members",
    type: :array,
    items: HexpmWeb.ApiSpec.Schemas.MemberMinimal
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Member do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Member",
    type: :object,
    properties: %{
      username: %Schema{type: :string, example: "ericmj"},
      email: %Schema{type: :string, description: "Public email, if the user has one"},
      full_name: %Schema{type: :string, nullable: true},
      handles: Schemas.UserHandles,
      url: %Schema{type: :string, format: :uri},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"},
      role: Schemas.MemberMinimal.schema().properties.role,
      tfa_status: Schemas.MemberMinimal.schema().properties.tfa_status
    },
    required: [:username, :full_name, :handles, :url, :inserted_at, :updated_at, :role]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.MemberInvitation do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "MemberInvitation",
    description: "Pending invitation to join the organization",
    type: :object,
    properties: %{
      username: %Schema{type: :string, example: "ericmj"},
      email: %Schema{type: :string, description: "Public email, if the user has one"},
      url: %Schema{type: :string, format: :uri},
      role: %Schema{type: :string, enum: ["admin", "write", "read"]},
      expires_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:username, :url, :role, :expires_at]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.MemberInvitationRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "MemberInvitationRequest",
    type: :object,
    properties: %{
      name: %Schema{
        type: :string,
        description: "Username, or public email address, of the user to invite",
        example: "ericmj"
      },
      role: %Schema{type: :string, enum: ["admin", "write", "read"]}
    },
    required: [:name, :role]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.MemberUpdateRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "MemberUpdateRequest",
    type: :object,
    properties: %{
      role: %Schema{type: :string, enum: ["admin", "write", "read"]}
    },
    required: [:role]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Repository do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Repository",
    type: :object,
    properties: %{
      name: %Schema{type: :string, example: "acme"},
      inserted_at: %Schema{
        type: :string,
        format: :"date-time",
        nullable: true,
        description: "`null` for the public `hexpm` repository in the repository list"
      },
      updated_at: %Schema{
        type: :string,
        format: :"date-time",
        nullable: true,
        description: "`null` for the public `hexpm` repository in the repository list"
      }
    },
    required: [:name, :inserted_at, :updated_at]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Repositories do
  @moduledoc false
  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "Repositories",
    type: :array,
    items: HexpmWeb.ApiSpec.Schemas.Repository
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.KeyPermission do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "KeyPermission",
    description: """
    One permission of a key. The domain decides what the resource names:

    | Domain | Resource | Grants |
    | --- | --- | --- |
    | `api` | none, `read` or `write` | API access. No resource is the same as `write`, which includes `read` and every capability domain below. |
    | `package` | `repository/package` | Every write action on one package, and API read access. The resource is required. |
    | `publish` | none or `repository/package` | Publishing and reverting releases and docs of all packages, or of one. |
    | `owners` | none or `repository/package` | Managing package owners of all packages, or of one. |
    | `repository` | organization name | Fetching packages from one organization's repository. Organization keys only. |
    | `repositories` | none | Fetching packages from every repository the owner can access. Organization keys only. |
    | `docs` | organization name | Fetching one organization's private documentation. |
    | `members` | none | Managing organization members. |
    | `administration` | none | Managing organization settings, such as seats. |
    | `keys` | none | Creating and revoking keys. Only OAuth tokens hold it, a key can't be given it. |

    A package resource without a `/` is in the public repository, so `ecto` is stored as `hexpm/ecto`.
    """,
    type: :object,
    properties: %{
      domain: %Schema{
        type: :string,
        enum:
          ~w(api package repository repositories docs publish owners keys members administration)
      },
      resource: %Schema{type: :string, nullable: true, maxLength: 512}
    },
    required: [:domain, :resource],
    example: %{"domain" => "api", "resource" => "read"}
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Key do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Key",
    description: "API key. The secret is only returned when the key is created.",
    type: :object,
    properties: %{
      name: %Schema{type: :string, example: "my_computer"},
      authing_key: %Schema{
        type: :boolean,
        description: "Whether this is the key that authenticated the request"
      },
      secret: %Schema{
        type: :string,
        nullable: true,
        description:
          "The key's secret, sent in the `Authorization` header. Only set in the response that creates the key, `null` otherwise."
      },
      token_format: %Schema{
        type: :string,
        enum: ["v1", "v2"],
        description: "`v2` secrets start with `hex_`, `v1` is the format of older keys"
      },
      permissions: %Schema{type: :array, items: Schemas.KeyPermission},
      revoke_at: %Schema{
        type: :string,
        format: :"date-time",
        nullable: true,
        description: "When the key stops working"
      },
      last_use: %Schema{
        type: :object,
        description: "The last request authenticated with the key, if it has been used",
        properties: %{
          used_at: %Schema{type: :string, format: :"date-time"},
          ip: %Schema{type: :string, nullable: true},
          user_agent: %Schema{type: :string, nullable: true}
        },
        required: [:used_at, :ip, :user_agent]
      },
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"},
      url: %Schema{
        type: :string,
        format: :uri,
        description: "`/api/keys/{name}`, for organization keys as well"
      }
    },
    required: [
      :name,
      :authing_key,
      :secret,
      :token_format,
      :permissions,
      :revoke_at,
      :inserted_at,
      :updated_at,
      :url
    ]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Keys do
  @moduledoc false
  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "Keys",
    type: :array,
    items: HexpmWeb.ApiSpec.Schemas.Key
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.KeyCreateRequest do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "KeyCreateRequest",
    type: :object,
    properties: %{
      name: %Schema{
        type: :string,
        maxLength: 255,
        description:
          "Key name. If a key with the name exists, a suffix is added, for example `my_computer-2`.",
        example: "my_computer"
      },
      permissions: %Schema{
        type: :array,
        maxItems: 1000,
        description:
          "Permissions of the key, `api` without a resource when empty or left out. A caller that may not grant `api` or `api` `write` gets the capabilities their organization role and credential allow instead.",
        items: %Schema{
          type: :object,
          properties: %{
            domain: Schemas.KeyPermission.schema().properties.domain,
            resource: %Schema{type: :string, nullable: true}
          },
          required: [:domain]
        }
      },
      revoke_at: %Schema{
        type: :string,
        format: :"date-time",
        description: "When the key stops working, must be in the future"
      }
    },
    required: [:name],
    example: %{
      "name" => "my_computer",
      "permissions" => [%{"domain" => "api", "resource" => "write"}]
    }
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.AuthKey do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "AuthKey",
    description: "The API key that authenticated the request",
    type: :object,
    properties: %{
      key: %Schema{
        type: :object,
        properties: %{
          name: %Schema{type: :string, example: "my_computer"},
          owner: %Schema{
            type: :object,
            properties: %{
              type: %Schema{type: :string, enum: ["user", "organization"]},
              name: %Schema{type: :string, description: "Username or organization name"}
            },
            required: [:type, :name]
          }
        },
        required: [:name, :owner]
      }
    },
    required: [:key]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.ShortURL do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "ShortURL",
    type: :object,
    properties: %{
      url: %Schema{type: :string, format: :uri, example: "https://hex.pm/l/aBc12"}
    },
    required: [:url]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.ShortURLRequest do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "ShortURLRequest",
    type: :object,
    properties: %{
      url: %Schema{
        type: :string,
        description: "Diff link on `hex.pm/diffs` or `diff.hex.pm`",
        example: "https://diff.hex.pm/diffs?diffs[]=plug:1.0.0:1.1.0"
      }
    },
    required: [:url]
  })
end
