defmodule HexpmWeb.ApiSpec.Schemas.Package do
  @moduledoc false
  require OpenApiSpex

  alias HexpmWeb.ApiSpec.Schemas
  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Package",
    type: :object,
    properties: %{
      repository: %Schema{type: :string, example: "hexpm"},
      name: %Schema{type: :string, example: "plug"},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"},
      url: %Schema{type: :string, format: :uri},
      html_url: %Schema{type: :string, format: :uri},
      docs_html_url: %Schema{
        type: :string,
        format: :uri,
        nullable: true,
        description: "Documentation, if any release has docs"
      },
      latest_version: %Schema{
        type: :string,
        description: "Highest version, including pre-releases"
      },
      latest_stable_version: %Schema{
        type: :string,
        nullable: true,
        description: "Highest version that isn't a pre-release"
      },
      configs: Schemas.BuildConfigs,
      meta: %Schema{
        type: :object,
        properties: %{
          description: %Schema{type: :string, nullable: true},
          licenses: %Schema{type: :array, items: %Schema{type: :string}},
          source_url: %Schema{type: :string, description: "Source repository URL"},
          links: %Schema{type: :object, additionalProperties: %Schema{type: :string}},
          maintainers: %Schema{type: :array, items: %Schema{type: :string}}
        },
        required: [:description, :licenses, :links, :maintainers]
      },
      releases: %Schema{type: :array, items: Schemas.ReleaseMinimal},
      retirements: %Schema{
        type: :object,
        description: "Retired releases, by version",
        additionalProperties: Schemas.Retirement
      },
      security_advisories: %Schema{type: :array, items: Schemas.Advisory},
      downloads: %Schema{
        type: :object,
        description:
          "Download counts, by period: `all`, `recent` (last 90 days), `week` and `day`",
        additionalProperties: %Schema{type: :integer}
      },
      owners: %Schema{type: :array, items: Schemas.UserMinimal}
    },
    required: [
      :repository,
      :name,
      :inserted_at,
      :updated_at,
      :url,
      :html_url,
      :docs_html_url,
      :latest_version,
      :latest_stable_version,
      :configs,
      :meta
    ]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Packages do
  @moduledoc false
  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "Packages",
    type: :array,
    items: HexpmWeb.ApiSpec.Schemas.Package
  })
end
