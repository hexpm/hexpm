defmodule HexpmWeb.Readme.LinkResolver do
  @moduledoc """
  Resolves sanitized package page links from the selected release's file list,
  docs index and source metadata. All lookups during traversal are local.
  """
  alias Hexpm.Docs.{LinkPath, Source}
  alias Hexpm.Hexdocs.LinkIndex
  alias HexpmWeb.{Endpoint, ReadmeToken, ViewHelpers}

  def new(package, release, doc, index) do
    repository = package.repository.name
    version = to_string(release.version)
    public = repository == "hexpm"
    base = Endpoint.url() <> ViewHelpers.path_for_release(package, version)

    %{
      repository: repository,
      package: package.name,
      version: version,
      tabs:
        Map.new(doc.tabs, fn {kind, filename} ->
          {filename, Endpoint.url() <> ViewHelpers.path_for_doc(package, version, kind)}
        end),
      files: MapSet.new(doc.files),
      directories: Enum.reduce(doc.files, MapSet.new(), &add_parents/2),
      pages: MapSet.new(index["pages"] || []),
      guides: LinkIndex.guides(index, Map.values(doc.tabs)),
      outgoing: LinkIndex.outgoing(index, doc.filename, doc.contents),
      source: if(public, do: Source.new(package, release, index["pattern"], doc.filename)),
      preview:
        if(public,
          do: "#{Application.fetch_env!(:hexpm, :cdn_url)}/preview/#{package.name}/#{version}",
          else: base <> "/raw"
        ),
      image: unless(public, do: base <> "/readme-image"),
      token: unless(public, do: ReadmeToken.sign(repository, package.name, version))
    }
  end

  defp add_parents(path, dirs) do
    parent = Path.dirname(path)

    if parent == "." or parent == path or parent in dirs do
      dirs
    else
      add_parents(parent, MapSet.put(dirs, parent))
    end
  end

  def resolve(_, "", _), do: ""
  def resolve(_, "//" <> _ = url, _), do: "https:" <> url
  def resolve(_, "#" <> fragment, _), do: "#" <> heading(fragment)

  def resolve(ctx, url, kind) do
    uri = URI.parse(url)

    if uri.scheme do
      url
    else
      if path = LinkPath.decode(uri.path) do
        case kind do
          :link -> link(ctx, path, uri, url)
          :image -> image(ctx, path, uri)
        end
      end
    end
  end

  defp link(ctx, path, uri, url) do
    cond do
      tab = ctx.tabs[path] ->
        tab_url(tab, uri)

      path in ctx.pages ->
        docs_url(ctx, path) <> suffix(uri)

      page = ctx.guides[path] ->
        docs_url(ctx, page) <> suffix(uri)

      target = outgoing(ctx, path, url) ->
        mapped_url(ctx, target)

      path in ctx.files ->
        "#{ctx.preview}/#{LinkPath.encode(path)}" <> suffix(uri)

      path == "LICENSE.md" && ctx.tabs["LICENSE"] ->
        tab_url(ctx.tabs["LICENSE"], uri)

      String.starts_with?(path, "`") ->
        nil

      true ->
        kind = if path in ctx.directories, do: :directory, else: :file
        if source = Source.url(ctx.source, path, kind), do: source <> suffix(uri)
    end
  end

  defp outgoing(ctx, path, url) do
    if map_size(ctx.outgoing) > 0 and LinkPath.relative?(path) do
      case ctx.outgoing[URI.decode(url)] do
        %{"package" => _} when ctx.repository != "hexpm" -> nil
        target -> target
      end
    end
  end

  defp image(ctx, path, uri) do
    cond do
      path in ctx.files and ctx.token != nil ->
        query = if uri.query, do: uri.query <> "&", else: ""

        "#{ctx.image}/#{LinkPath.encode(path)}" <>
          suffix(%{uri | query: query <> "token=" <> ctx.token})

      path in ctx.files ->
        "#{ctx.preview}/#{LinkPath.encode(path)}" <> suffix(uri)

      path in ctx.directories ->
        nil

      true ->
        if source = Source.url(ctx.source, path, :image), do: source <> suffix(uri)
    end
  end

  defp tab_url(tab, uri), do: tab <> suffix(%{uri | fragment: heading(uri.fragment)})
  defp heading(fragment) when fragment in [nil, ""], do: fragment

  defp heading(fragment) do
    if Regex.match?(~r/^fn(ref)?-.+$/, fragment),
      do: fragment,
      else: "user-content-" <> String.trim_leading(fragment, "#")
  end

  defp suffix(uri), do: URI.to_string(%URI{query: uri.query, fragment: uri.fragment})

  defp docs_url(ctx, page) do
    Hexpm.Utils.docs_html_url(
      ctx.repository,
      ctx.package,
      "/#{ctx.version}/#{LinkPath.encode(page)}"
    )
  end

  defp mapped_url(ctx, target) do
    fragment = if target["fragment"], do: "#" <> URI.encode(target["fragment"]), else: ""

    case target do
      %{"package" => package, "version" => version} ->
        docs_url(%{ctx | package: package, version: version}, target["page"]) <> fragment

      _ ->
        docs_url(ctx, target["page"]) <> fragment
    end
  end
end
