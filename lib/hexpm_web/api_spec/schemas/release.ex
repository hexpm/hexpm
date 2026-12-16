defmodule HexpmWeb.ApiSpec.Schemas.Release do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  @nullable_string %Schema{type: :string, nullable: true}

  # OpenAPI 3.0 only applies `nullable` to a schema with a `type`, so a property
  # without one allows `null` with this alternative.
  @null %Schema{type: :object, nullable: true, enum: [nil]}

  @oidc_claims ~w(repository repository_id repository_owner repository_owner_id workflow_ref
                  job_workflow_ref environment sha ref ref_type run_id run_number run_attempt
                  actor actor_id event_name)a

  OpenApiSpex.schema(%{
    title: "Release",
    type: :object,
    properties: %{
      version: %Schema{type: :string, example: "1.0.0"},
      checksum: %Schema{
        type: :string,
        description: "SHA-256 checksum of the package tarball, hex-encoded in lowercase"
      },
      has_docs: %Schema{type: :boolean, description: "Whether the release has documentation"},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"},
      retirement: %Schema{
        oneOf: [Schemas.Retirement, @null],
        description: "Retirement status, `null` if the release isn't retired"
      },
      package_url: %Schema{type: :string, format: :uri},
      url: %Schema{type: :string, format: :uri},
      html_url: %Schema{type: :string, format: :uri},
      docs_html_url: %Schema{
        type: :string,
        format: :uri,
        nullable: true,
        description: "Documentation, `null` if the release has none"
      },
      requirements: %Schema{
        type: :object,
        description: "Dependencies, by package name",
        additionalProperties: %Schema{
          type: :object,
          properties: %{
            app: %Schema{
              type: :string,
              description: "OTP application name, usually the package name"
            },
            requirement: %Schema{type: :string, example: "~> 1.0"},
            optional: %Schema{
              type: :boolean,
              description:
                "An optional dependency is only used when another package in the dependency tree also requires it"
            }
          },
          required: [:app, :requirement, :optional]
        }
      },
      configs: Schemas.BuildConfigs,
      meta: %Schema{
        type: :object,
        properties: %{
          app: %Schema{type: :string, description: "OTP application name"},
          source_url: %Schema{type: :string, description: "Source repository URL"},
          source_ref: %Schema{
            type: :string,
            description: "Branch, tag or commit for this release"
          },
          source_directory: %Schema{
            type: :string,
            description: "Project directory relative to the repository root"
          },
          source_url_pattern: %Schema{
            type: :string,
            description: "Explicit file URL with a %{path} placeholder"
          },
          build_tools: %Schema{
            type: :array,
            items: %Schema{type: :string},
            description: "Build tools that can build the package"
          },
          elixir: %Schema{
            type: :string,
            nullable: true,
            description: "Elixir version requirement"
          }
        },
        required: [:app, :build_tools, :elixir]
      },
      downloads: %Schema{
        description: """
        Download count. With the `downloads` query parameter unset or `all`, the total as an
        integer, or an empty array when the release has no downloads. With `day` or `month`, an
        array of `[period, count]` pairs, where the period is `YYYY-MM-DD` or `YYYY-MM`.
        `null` in publish responses.
        """,
        anyOf: [
          %Schema{type: :integer},
          %Schema{
            type: :array,
            items: %Schema{
              type: :array,
              items: %Schema{anyOf: [%Schema{type: :string}, %Schema{type: :integer}]},
              minItems: 2,
              maxItems: 2
            }
          },
          @null
        ]
      },
      publisher: %Schema{
        oneOf: [Schemas.UserMinimal, @null],
        description: "User who published the release, `null` for a workload identity"
      },
      oidc_claims: %Schema{
        type: :object,
        nullable: true,
        description:
          "OIDC token claims of the workload identity that published the release, `null` if a user published it",
        properties: Map.new(@oidc_claims, &{&1, @nullable_string}),
        required: @oidc_claims
      },
      security_advisories: %Schema{
        type: :array,
        items: Schemas.Advisory,
        description: "Security advisories affecting the release, included when fetching a release"
      }
    },
    required: [
      :version,
      :checksum,
      :has_docs,
      :inserted_at,
      :updated_at,
      :retirement,
      :package_url,
      :url,
      :html_url,
      :docs_html_url,
      :requirements,
      :configs,
      :meta,
      :downloads,
      :publisher,
      :oidc_claims
    ]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.StagedRelease do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "StagedRelease",
    description: """
    A release or documentation publish held for approval by a package owner, or the outcome of
    one that was approved, rejected or expired.
    """,
    type: :object,
    properties: %{
      name: %Schema{type: :string, description: "Package name", example: "plug"},
      version: %Schema{type: :string, example: "1.0.0"},
      kind: %Schema{
        type: :string,
        enum: ["release", "docs"],
        description: "Whether a release tarball or a documentation tarball was staged"
      },
      status: %Schema{
        type: :string,
        enum: ["staged", "approved", "rejected", "expired"]
      },
      checksum: %Schema{
        type: :string,
        nullable: true,
        description: "SHA-256 checksum of the staged tarball, hex-encoded in lowercase"
      },
      approval_checksum: %Schema{
        type: :string,
        description:
          "SHA-256 checksum of the tarball, the publishing credential and the new package's owner, which an approval has to match"
      },
      expires_at: %Schema{
        type: :string,
        format: :"date-time",
        description: "When an unapproved staged release expires"
      },
      url: %Schema{type: :string, format: :uri},
      html_url: %Schema{
        type: :string,
        format: :uri,
        description: "Dashboard page where package owners approve or reject it"
      }
    },
    required: [
      :name,
      :version,
      :kind,
      :status,
      :checksum,
      :approval_checksum,
      :expires_at,
      :url,
      :html_url
    ]
  })
end
