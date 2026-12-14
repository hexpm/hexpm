defmodule Hexpm.Docs.Source do
  @moduledoc """
  Validates source patterns and builds public repository URLs for package documents.
  Only recognized host routes can be converted to raw image or directory URLs.
  """
  alias Hexpm.Docs.LinkPath

  @max_pattern_size 2048
  @routes [
    {:github, ~r{\Ahttps://github\.com/([\w.-]+/[\w.-]+)/blob/([^/]+)/(.+)\z}},
    {:gitlab, ~r{\Ahttps://gitlab\.com/([\w.-]+(?:/[\w.-]+)+)/-/blob/([^/]+)/(.+)\z}},
    {:bitbucket, ~r{\Ahttps://bitbucket\.org/([\w.-]+/[\w.-]+)/src/([^/]+)/(.+)\z}}
  ]

  def valid_pattern?(pattern)
      when is_binary(pattern) and byte_size(pattern) <= @max_pattern_size do
    with [prefix, suffix] <- String.split(pattern, "%{path}"),
         true <- String.contains?(URI.parse(pattern).path || "", "%{path}"),
         true <- valid_url?(prefix <> "file" <> suffix) do
      case route(pattern) do
        nil -> true
        {_, _, _, path} -> String.contains?(path, "%{path}")
      end
    else
      _ -> false
    end
  end

  def valid_pattern?(_), do: false

  def valid_repository?(url) when is_binary(url) and byte_size(url) <= 2048 do
    valid_url?(url)
  end

  def valid_repository?(_), do: false

  def valid_url?(url) do
    with {:ok,
          %URI{
            scheme: "https",
            host: host,
            userinfo: nil,
            query: nil,
            fragment: nil,
            path: "/" <> path
          }}
         when host not in [nil, ""] <- URI.new(url),
         decoded when is_binary(decoded) <- LinkPath.decode(path) do
      LinkPath.relative?(decoded) and decoded == URI.decode(path)
    else
      _ -> false
    end
  end

  def route(url) when is_binary(url) do
    Enum.find_value(@routes, fn {host, regex} ->
      case Regex.run(regex, url) do
        [_, repo, ref, path] -> {host, repo, ref, path}
        nil -> nil
      end
    end)
  end

  def route(_), do: nil

  # A branch like release-1.0/hotfix and a tag followed by a directory
  # have the same URL shape. Require a commit for subdirectory patterns
  # carrying repository-relative paths.
  def rooted?({_, _, _, "%{path}"}), do: true

  def rooted?({_, _, ref, path}) do
    String.ends_with?(path, "/%{path}") and Regex.match?(~r/\A[0-9a-f]{40}\z/, ref)
  end

  def rooted?(_), do: false

  defp repository("https://github.com/" <> repo) do
    if Regex.match?(~r{\A[\w.-]+/[\w.-]+\z}, repo), do: {:github, repo}
  end

  defp repository("https://gitlab.com/" <> repo) do
    if Regex.match?(~r{\A[\w.-]+(?:/[\w.-]+)+\z}, repo), do: {:gitlab, repo}
  end

  defp repository("https://bitbucket.org/" <> repo) do
    if Regex.match?(~r{\A[\w.-]+/[\w.-]+\z}, repo), do: {:bitbucket, repo}
  end

  defp repository(_), do: nil

  # Keep the ref and directory separate. Either can contain slashes.
  defp structured(meta) do
    with {host, repo} <- repository(meta.source_url),
         ref when is_binary(ref) <- meta.source_ref || if(host != :bitbucket, do: "HEAD") do
      directory =
        if meta.source_directory, do: LinkPath.encode(meta.source_directory) <> "/", else: ""

      {host, repo, LinkPath.encode(ref), directory <> "%{path}"}
    end
  end

  defp source(meta) do
    route = structured(meta)

    pattern = route && file_pattern(route)

    if route && (is_nil(meta.source_url_pattern) or meta.source_url_pattern == pattern) do
      %{route: route, rooted?: true, pattern: pattern}
    else
      from_pattern(meta.source_url_pattern)
    end
  end

  defp file_pattern({host, repo, ref, path}), do: build(host, repo, ref, path, :file)

  defp from_pattern(nil), do: nil

  defp from_pattern(pattern) do
    route = route(pattern)
    %{route: route, rooted?: rooted?(route), pattern: pattern}
  end

  def supports_paths?(meta), do: match?(%{rooted?: true}, source(meta))

  def new(package, release, inferred, filename) do
    meta = release.meta

    source = source(meta) || from_pattern(inferred) || legacy_source(meta, package)

    if source && byte_size(source.pattern) <= @max_pattern_size do
      paths =
        for [^filename, target, path, type] <- meta.source_paths || [],
            into: %{},
            do: {target, {path, type}}

      source |> Map.update!(:route, &pin(&1, release.oidc_claims)) |> Map.put(:paths, paths)
    end
  end

  defp legacy_source(%{source_url: nil}, package), do: from_pattern(fallback(package.meta.links))
  defp legacy_source(_, _), do: nil

  @source_labels ["github", "gitlab", "repository", "source", "source code"]

  defp fallback(links) do
    roots =
      for {label, url} when is_binary(url) <- links || %{},
          String.downcase(String.trim(label)) in @source_labels,
          [_, host, project] <- [
            Regex.run(~r{\Ahttps://(github|gitlab)\.com/([\w.-]+/[\w.-]+)/?\z}, url)
          ],
          project = String.replace_suffix(project, ".git", ""),
          LinkPath.relative?(project),
          uniq: true do
        route = if host == "github", do: "blob", else: "-/blob"
        "https://#{host}.com/#{project}/#{route}/HEAD/%{path}"
      end

    case roots do
      [root] -> root
      _ -> nil
    end
  end

  defp pin({:github, repo, "HEAD", path} = route, %{repository: name, sha: sha})
       when is_binary(name) and is_binary(sha) do
    if String.downcase(name) == String.downcase(repo) and Regex.match?(~r/\A[0-9a-f]{40}\z/, sha),
      do: {:github, repo, sha, path},
      else: route
  end

  defp pin(route, _), do: route

  def url(nil, _, _), do: nil

  def url(%{route: nil, pattern: pattern}, path, :file) do
    if LinkPath.relative?(path), do: String.replace(pattern, "%{path}", LinkPath.encode(path))
  end

  def url(%{route: nil}, _, _), do: nil

  def url(%{route: {host, repo, ref, template}, rooted?: rooted?, paths: paths}, path, kind) do
    case Map.get(paths, path) do
      {_, "directory"} when kind == :image ->
        nil

      {target, "directory"} ->
        build(host, repo, ref, LinkPath.encode(target), :directory)

      {target, "file"} ->
        build(host, repo, ref, LinkPath.encode(target), kind)

      nil ->
        if target = source_path(rooted?, template, path) do
          build(host, repo, ref, target, kind)
        end
    end
  end

  defp source_path(rooted?, template, path) do
    cond do
      LinkPath.relative?(path) ->
        String.replace(template, "%{path}", LinkPath.encode(path))

      rooted? ->
        base = String.replace_suffix(template, "%{path}", "")
        target = LinkPath.normalize(URI.decode(base) <> path)
        if LinkPath.relative?(target), do: LinkPath.encode(target)

      true ->
        nil
    end
  end

  defp build(:github, repo, ref, path, :image),
    do: "https://raw.githubusercontent.com/#{repo}/#{ref}/#{path}"

  defp build(:github, repo, ref, path, :directory),
    do: "https://github.com/#{repo}/tree/#{ref}/#{path}"

  defp build(:github, repo, ref, path, :file),
    do: "https://github.com/#{repo}/blob/#{ref}/#{path}"

  defp build(:gitlab, repo, ref, path, kind) do
    route = %{file: "blob", directory: "tree", image: "raw"}[kind]
    "https://gitlab.com/#{repo}/-/#{route}/#{ref}/#{path}"
  end

  defp build(:bitbucket, repo, ref, path, kind) do
    route = if kind == :image, do: "raw", else: "src"
    "https://bitbucket.org/#{repo}/#{route}/#{ref}/#{path}"
  end
end
