defmodule HexpmWeb.ApiSpec.Schemas.RetireRelease do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "RetireRelease",
    type: :object,
    properties: %{
      reason: %Schema{
        type: :string,
        enum: ["other", "invalid", "security", "deprecated", "renamed"],
        description: "Reason for retiring the release"
      },
      message: %Schema{
        type: :string,
        minLength: 3,
        maxLength: 140,
        description: "Clarifying message for the retirement"
      }
    },
    required: [:reason],
    example: %{
      "reason" => "deprecated",
      "message" => "This package has been deprecated in favor of ecto."
    }
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.RetireAllReleases do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "RetireAllReleases",
    type: :object,
    properties: %{
      reason: %Schema{
        type: :string,
        enum: ["other", "invalid", "security", "deprecated", "renamed"],
        description: "Reason for retiring the releases"
      },
      message: %Schema{
        type: :string,
        minLength: 3,
        maxLength: 140,
        description: "Clarifying message for the retirement"
      },
      replace: %Schema{
        type: :boolean,
        default: false,
        description:
          "Replace the retirement of releases that are already retired. " <>
            "Without it those releases keep their retirement."
      }
    },
    required: [:reason],
    example: %{"reason" => "renamed", "message" => "Renamed to plug_cowboy"}
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Owner do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "Owner",
    description: "User or organization that owns the package",
    type: :object,
    properties: %{
      username: %Schema{type: :string, example: "ericmj"},
      full_name: %Schema{type: :string, nullable: true},
      email: %Schema{type: :string, description: "Public email, if the user has one"},
      handles: %Schema{
        type: :object,
        description: "URLs of the user's accounts on other services, by service name",
        additionalProperties: %Schema{type: :string, format: :uri},
        example: %{"GitHub" => "https://github.com/ericmj"}
      },
      url: %Schema{type: :string, format: :uri},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"},
      level: %Schema{
        type: :string,
        enum: ["full", "maintainer"],
        description: "Ownership level"
      }
    },
    required: [:username, :full_name, :handles, :url, :inserted_at, :updated_at, :level]
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.Owners do
  @moduledoc false
  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "Owners",
    type: :array,
    items: HexpmWeb.ApiSpec.Schemas.Owner
  })
end

defmodule HexpmWeb.ApiSpec.Schemas.OwnerAdd do
  @moduledoc false
  require OpenApiSpex

  alias OpenApiSpex.Schema

  OpenApiSpex.schema(%{
    title: "OwnerAdd",
    type: :object,
    properties: %{
      level: %Schema{
        type: :string,
        enum: ["full", "maintainer"],
        default: "full",
        description:
          "Ownership level. Full owners can add and remove owners, maintainers can't. " <>
            "An organization can only be a full owner."
      },
      transfer: %Schema{
        type: :boolean,
        default: false,
        description:
          "Make the user the only owner, removing all other owners and the package's workload " <>
            "identities. Required to add an organization, not allowed for private packages."
      }
    },
    example: %{"level" => "maintainer"}
  })
end
