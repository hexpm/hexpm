defmodule HexpmWeb.ReadmeController do
  use HexpmWeb, :controller

  alias Hexpm.Docs.Files
  alias Hexpm.Preview
  alias HexpmWeb.Readme.{LinkResolver, Renderer}
  alias HexpmWeb.ReadmeToken

  plug :put_root_layout, false
  plug :put_layout, false
  plug :put_doc_kind when action in [:show]

  @private_cache_control "private, no-store"

  def not_found(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(404, "Not Found")
  end

  defp put_doc_kind(conn, _opts) do
    case Files.parse_segment(Map.get(conn.params, "kind", "readme")) do
      nil -> conn |> not_found(conn.params) |> halt()
      kind -> assign(conn, :doc_kind, kind)
    end
  end

  def show(conn, %{"repository" => repository, "version" => version, "token" => token} = params) do
    name = params["name"]
    kind = conn.assigns.doc_kind

    with :ok <- ReadmeToken.verify(token, repository, name, version),
         package when not is_nil(package) <- Packages.get(repository, name),
         {:ok, parsed} <- Version.parse(version),
         release when not is_nil(release) <- Releases.get(package, parsed) do
      serve_readme(conn, repository, package, release, kind, @private_cache_control)
    else
      _ -> send_no_readme(conn, @private_cache_control)
    end
  end

  def show(conn, %{"repository" => _repository} = params) do
    not_found(conn, params)
  end

  def show(conn, %{"version" => version} = params) do
    name = params["name"]
    kind = conn.assigns.doc_kind

    with package when not is_nil(package) <- Packages.get("hexpm", name),
         {:ok, parsed} <- Version.parse(version),
         release when not is_nil(release) <- Releases.get(package, parsed) do
      serve_readme(conn, "hexpm", package, release, kind, "public, max-age=86400")
    else
      _ -> send_no_readme(conn)
    end
  end

  def show(conn, params) do
    name = params["name"]

    case Releases.latest_version("hexpm", name, only_stable: true, unstable_fallback: true) do
      nil ->
        send_no_readme(conn)

      version ->
        conn
        |> put_resp_header("cache-control", "public, max-age=3600")
        |> redirect(to: doc_path(name, version, conn.assigns.doc_kind))
    end
  end

  defp doc_path(name, version, :readme), do: "/#{name}/#{version}"
  defp doc_path(name, version, kind), do: "/#{name}/#{version}?" <> URI.encode_query(kind: kind)

  defp serve_readme(conn, repository, package, release, kind, cache_control) do
    version = to_string(release.version)

    case Preview.doc(repository, package.name, version, kind) do
      {:ok, doc} ->
        links =
          if Renderer.markdown?(doc.filename) do
            LinkResolver.new(package, release, doc, doc_index(release))
          end

        html = Renderer.render(doc, links)

        conn
        |> put_resp_header("cache-control", cache_control)
        |> render(:show, readme_html: html, parent_origins: parent_origins())

      {:too_large, filename, size} ->
        message =
          "#{filename} is too large to be displayed (#{Float.round(size / 1_000_000, 1)} MB)."

        html = message |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

        conn
        |> put_resp_header("cache-control", cache_control)
        |> render(:show, readme_html: "<p>#{html}</p>", parent_origins: parent_origins())

      :error ->
        send_no_readme(conn, cache_control)
    end
  end

  defp doc_index(%{has_docs: true, id: id}), do: Releases.doc_links(id) || enqueue_backfill(id)
  defp doc_index(_), do: %{}

  defp enqueue_backfill(id) do
    if Hexpm.Repo.write_mode?(), do: Hexpm.Hexdocs.Workers.BackfillLinks.enqueue_on_demand(id)
    %{}
  end

  defp send_no_readme(conn, cache_control \\ "public, max-age=3600") do
    send_no_readme(conn, 200, cache_control)
  end

  @doc """
  Renders the page that tells the package page there's no README to show.
  """
  def send_no_readme(conn, status, cache_control) do
    conn
    |> put_status(status)
    |> put_view(HexpmWeb.ReadmeView)
    |> put_root_layout(false)
    |> put_layout(false)
    |> put_resp_header("cache-control", cache_control)
    |> render(:no_readme, parent_origins: parent_origins())
  end

  defp parent_origins do
    case Application.get_env(:hexpm, :host) do
      nil -> ["*"]
      # TODO: Remove new.hex.pm when new.hex.pm replaces hex.pm
      host -> ["https://#{host}", "https://new.#{host}"]
    end
  end
end
