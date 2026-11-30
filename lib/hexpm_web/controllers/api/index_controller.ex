defmodule HexpmWeb.API.IndexController do
  use HexpmWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias OpenApiSpex.Schema

  tags(["Miscellaneous"])

  @url %Schema{type: :string, format: :uri}
  @url_template %Schema{type: :string, description: "URL template with `{name}` placeholders"}

  operation(:index,
    summary: "API index",
    description: "URLs of the main resources.",
    operation_id: "getIndex",
    responses: [
      ok:
        {"Index", "application/json",
         %Schema{
           title: "Index",
           type: :object,
           properties: %{
             packages_url: @url,
             package_url: @url_template,
             package_retirement_url: @url_template,
             package_release_url: @url_template,
             package_owners_url: @url_template,
             keys_url: @url,
             key_url: @url_template,
             documentation_url: @url
           },
           required: [
             :packages_url,
             :package_url,
             :package_retirement_url,
             :package_release_url,
             :package_owners_url,
             :keys_url,
             :key_url,
             :documentation_url
           ]
         }}
    ]
  )

  def index(conn, _params) do
    render(conn, :index)
  end
end
