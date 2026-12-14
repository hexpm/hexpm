defmodule Hexpm.Docs.Source do
  @moduledoc """
  Validation of package source patterns and source URLs found in ExDoc pages.
  """
  alias Hexpm.Docs.LinkPath

  @routes [
    {:github, ~r{\Ahttps://github\.com/([\w.-]+/[\w.-]+)/blob/([^/]+)/(.+)\z}},
    {:gitlab, ~r{\Ahttps://gitlab\.com/([\w.-]+(?:/[\w.-]+)+)/-/blob/([^/]+)/(.+)\z}},
    {:bitbucket, ~r{\Ahttps://bitbucket\.org/([\w.-]+/[\w.-]+)/src/([^/]+)/(.+)\z}}
  ]

  def valid_pattern?(pattern) when is_binary(pattern) and byte_size(pattern) <= 2048 do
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
end
