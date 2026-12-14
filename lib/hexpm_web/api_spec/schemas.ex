defmodule HexpmWeb.ApiSpec.Schemas do
  @moduledoc """
  Schemas shared by operations of several controllers.
  """

  alias OpenApiSpex.Schema

  defmodule Error do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Error",
      type: :object,
      properties: %{
        status: %Schema{type: :integer, description: "HTTP status code"},
        message: %Schema{type: :string, description: "Error message"},
        error: %Schema{
          type: :string,
          description: "Error code, for example `temporarily_unavailable` in read-only mode"
        },
        errors: %Schema{
          description: """
          Validation errors: a map from field name to message or nested errors, or a message
          for a refusal that isn't about one field
          """,
          oneOf: [
            %Schema{type: :object, additionalProperties: %Schema{}},
            %Schema{type: :string}
          ]
        }
      },
      required: [:status],
      example: %{"status" => 404, "message" => "Page not found"}
    })
  end

  defmodule UserMinimal do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "UserMinimal",
      type: :object,
      properties: %{
        username: %Schema{type: :string},
        email: %Schema{type: :string, description: "Public email, if the user has one"},
        url: %Schema{type: :string, format: :uri}
      },
      required: [:username, :url]
    })
  end

  defmodule AuditLog do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "AuditLog",
      type: :object,
      properties: %{
        action: %Schema{type: :string, example: "release.publish"},
        user_agent: %Schema{type: :string, nullable: true},
        params: %Schema{
          type: :object,
          description: "Action specific data",
          additionalProperties: %Schema{}
        }
      },
      required: [:action, :user_agent, :params]
    })
  end

  defmodule AuditLogs do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "AuditLogs",
      type: :array,
      items: AuditLog
    })
  end

  defmodule Retirement do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Retirement",
      type: :object,
      properties: %{
        reason: %Schema{
          type: :string,
          enum: ["other", "invalid", "security", "deprecated", "renamed"]
        },
        message: %Schema{type: :string, nullable: true}
      },
      required: [:reason, :message]
    })
  end

  defmodule Advisory do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Advisory",
      description: "Security advisory affecting the package",
      type: :object,
      properties: %{
        id: %Schema{type: :string, example: "GHSA-xxxx-xxxx-xxxx"},
        summary: %Schema{type: :string},
        aliases: %Schema{type: :array, items: %Schema{type: :string}},
        published_at: %Schema{type: :string, format: :"date-time"},
        modified_at: %Schema{type: :string, format: :"date-time"},
        withdrawn_at: %Schema{type: :string, format: :"date-time", nullable: true},
        cvss_vector: %Schema{type: :string, nullable: true},
        cvss_score: %Schema{type: :number, nullable: true},
        cvss_rating: %Schema{type: :string, nullable: true},
        references: %Schema{
          type: :array,
          items: %Schema{
            type: :object,
            properties: %{type: %Schema{type: :string}, url: %Schema{type: :string, format: :uri}},
            required: [:type, :url]
          }
        },
        affected: %Schema{
          type: :array,
          description: "Version requirements of the affected releases",
          items: %Schema{type: :string}
        },
        api_url: %Schema{type: :string, format: :uri, description: "Advisory in the OSV API"},
        html_url: %Schema{type: :string, format: :uri, description: "Advisory on osv.dev"}
      },
      required: [
        :id,
        :summary,
        :aliases,
        :published_at,
        :modified_at,
        :withdrawn_at,
        :cvss_vector,
        :cvss_score,
        :cvss_rating,
        :references,
        :affected,
        :api_url,
        :html_url
      ]
    })
  end

  defmodule ReleaseMinimal do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "ReleaseMinimal",
      type: :object,
      properties: %{
        version: %Schema{type: :string, example: "1.0.0"},
        url: %Schema{type: :string, format: :uri},
        has_docs: %Schema{type: :boolean},
        inserted_at: %Schema{type: :string, format: :"date-time"},
        downloads: %Schema{
          type: :object,
          description:
            "Download counts, by period: `all`, `recent` (last 90 days), `week` and `day`",
          additionalProperties: %Schema{type: :integer}
        }
      },
      required: [:version, :url, :has_docs, :inserted_at]
    })
  end

  defmodule BuildConfigs do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "BuildConfigs",
      description: "Dependency declarations for the build tools",
      type: :object,
      properties: %{
        "mix.exs": %Schema{type: :string, example: ~s({:plug, "~> 1.0"})},
        "rebar.config": %Schema{type: :string, example: ~s({plug, "1.0.0"})},
        "erlang.mk": %Schema{type: :string, example: "dep_plug = hex 1.0.0"}
      },
      required: [:"mix.exs", :"rebar.config", :"erlang.mk"]
    })
  end
end
