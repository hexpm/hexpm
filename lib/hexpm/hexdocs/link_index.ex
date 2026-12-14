defmodule Hexpm.Hexdocs.LinkIndex do
  @moduledoc """
  Indexes a release's published pages and the source paths ExDoc puts in
  the page heading and footer. Preview can finish after the docs upload,
  so inference from root document names happens when reading the index.
  """

  alias Hexpm.Docs.{LinkPath, Source}
  alias Hexpm.Hexdocs.FileRewriter

  @manifest "hexdocs-links.json"
  @guide_extensions ["", ".md", ".markdown", ".livemd", ".cheatmd", ".txt"]
  @heading_selector """
  #top-content > .top-heading > a[title="View Source"],
  #top-content > h1:first-of-type > a[title="View Source"],
  #content > h1:first-of-type > a[title="View Source"]
  """
  @max_manifest 1_000_000
  @max_page 2_000_000
  @max_pages 20_000
  @max_index 4_000_000

  def build(dir, files, package, version, opts \\ []) do
    prefix = "https://preview.hex.pm/preview/#{package}/#{version}/show/"
    rewrite = Keyword.get(opts, :rewrite, false)
    pages = Enum.filter(files, &FileRewriter.html?/1)

    if length(pages) > @max_pages or Enum.sum_by(pages, &byte_size/1) > @max_index do
      if rewrite, do: FileRewriter.rewrite_files(dir, files)
      %{}
    else
      evidence =
        for path <- pages, reduce: [] do
          acc ->
            file = Path.join(dir, path)
            html = File.read!(file)
            evidence = extract(path, html, prefix)
            if rewrite, do: File.write!(file, FileRewriter.run(path, html))
            if evidence, do: [evidence | acc], else: acc
        end

      pages = pages |> Enum.filter(&LinkPath.relative?/1) |> MapSet.new()
      manifest = read_manifest(dir, files, pages)
      index(pages, evidence, manifest)
    end
  end

  # An older upload can finish after a replacement archive arrives. Compare
  # the link evidence in the served pages, since HTML rewriting can change
  # unrelated markup between releases.
  def publication_status(links, dir, files, package, version, read) do
    prefix = "https://preview.hex.pm/preview/#{package}/#{version}/show/"

    with :published <- manifest_status(dir, files, read) do
      (links["pages"] || [])
      |> Task.async_stream(
        fn path ->
          case read.(path) do
            nil ->
              :missing

            served ->
              archived = File.read!(Path.join(dir, path))

              if archived == served or
                   extract(path, archived, prefix) == extract(path, served, prefix),
                 do: :published,
                 else: :mismatch
          end
        end,
        max_concurrency: 8,
        timeout: 60_000
      )
      |> Hexpm.Utils.raise_async_stream_error()
      |> Enum.reduce_while(:published, fn
        {:ok, :published}, acc -> {:cont, acc}
        {:ok, status}, _ -> {:halt, status}
      end)
    end
  end

  defp manifest_status(dir, files, read) do
    path = Path.join(dir, @manifest)

    if @manifest in files and File.stat!(path).size <= @max_manifest do
      archived = File.read!(path)

      case read.(@manifest) do
        nil -> :missing
        ^archived -> :published
        _ -> :mismatch
      end
    else
      :published
    end
  end

  defp extract(path, html, prefix) when byte_size(html) <= @max_page do
    if LinkPath.relative?(path) and String.contains?(html, [prefix, "View Source"]) and
         String.valid?(html) do
      doc = LazyHTML.from_document(html)
      footer = href(doc, "footer.footer a[href*='/show/']")
      heading = href(doc, @heading_selector)
      source = footer_path(footer, prefix)
      url = heading_url(heading)
      if source || url, do: {path, source, url}
    end
  end

  defp extract(_, _, _), do: nil

  defp href(doc, selector) do
    case doc |> LazyHTML.query(selector) |> LazyHTML.attribute("href") |> Enum.uniq() do
      [href] -> href
      _ -> nil
    end
  end

  defp footer_path(footer, prefix) when is_binary(footer) do
    if String.starts_with?(footer, prefix) do
      path = String.replace_prefix(footer, prefix, "")
      decoded = LinkPath.decode(path)
      if LinkPath.relative?(decoded) and decoded == URI.decode(path), do: decoded
    end
  end

  defp footer_path(_, _), do: nil

  defp heading_url(url) when is_binary(url) and byte_size(url) <= 2048 do
    url = url |> String.replace(["\r", "\n", "\t"], "") |> String.replace(" ", "%20")
    url = Regex.replace(~r/#(?:L|cl-)\d+\z/, url, "")
    if Source.route(url) && Source.valid_url?(url), do: url
  end

  defp heading_url(_), do: nil

  defp index(pages, evidence, manifest) do
    patterns =
      for {_, source, url} when is_binary(source) and is_binary(url) <- evidence,
          suffix = "/" <> LinkPath.encode(source),
          String.ends_with?(url, suffix),
          prefix = String.replace_suffix(url, suffix, "/%{path}"),
          Source.valid_pattern?(prefix),
          uniq: true,
          do: prefix

    footers = for {page, source, _} <- evidence, guide?(source), do: {source, page}

    index = %{
      "pages" => MapSet.to_list(pages),
      "guides" => Map.merge(unique(footers), manifest["guides"] || %{}),
      "pattern" => only(patterns),
      "links" => manifest["links"] || %{},
      "sha256" => manifest["sha256"] || %{}
    }

    index =
      if Enum.any?(evidence, fn {_, source, url} -> guide?(url) and not guide?(source) end) do
        headings =
          for {page, _, url} <- evidence, guide?(url), into: %{}, do: {page, url}

        Map.merge(index, %{
          "headings" => headings,
          "with_footer" => Enum.map(footers, &elem(&1, 1))
        })
      else
        index
      end

    if IO.iodata_length(JSON.encode_to_iodata!(index)) <= @max_index, do: index, else: %{}
  end

  defp guide?(path) when is_binary(path),
    do: String.downcase(Path.extname(path)) in @guide_extensions

  defp guide?(_), do: false

  defp only([value]), do: value
  defp only(_), do: nil

  # A conflicting claim blocks inference at lower priority too.
  defp unique(entries) do
    Enum.reduce(entries, %{}, fn {key, value}, acc ->
      Map.update(acc, key, value, fn previous -> if previous == value, do: value end)
    end)
  end

  def guides(%{"headings" => headings} = index, filenames) do
    prefixes =
      for {_, url} <- headings,
          filename <- filenames,
          suffix = "/" <> LinkPath.encode(filename),
          String.ends_with?(url, suffix),
          uniq: true,
          do: String.replace_suffix(url, suffix, "/")

    with_footer = MapSet.new(index["with_footer"] || [])

    inferred =
      if prefix = only(prefixes) do
        for {page, url} <- headings,
            String.starts_with?(url, prefix),
            not MapSet.member?(with_footer, page),
            path = String.replace_prefix(url, prefix, "") |> LinkPath.decode(),
            LinkPath.relative?(path),
            do: {path, page}
      else
        []
      end

    Map.merge(unique(inferred), index["guides"] || %{})
  end

  def guides(index, _filenames), do: index["guides"] || %{}

  def outgoing(index, filename, content) do
    digest = get_in(index, ["sha256", filename])

    if digest && Base.encode16(:crypto.hash(:sha256, content), case: :lower) == digest do
      get_in(index, ["links", filename]) || %{}
    else
      %{}
    end
  end

  defp read_manifest(dir, files, pages) do
    path = Path.join(dir, @manifest)

    with true <- @manifest in files,
         {:ok, %{size: size}} when size <= @max_manifest <- File.stat(path),
         {:ok, content} <- File.read(path),
         {%{"version" => 1} = manifest, nil, ""} <-
           JSON.decode(content, nil, object_finish: fn pairs, acc -> {unique(pairs), acc} end),
         guides when is_map(guides) <- Map.get(manifest, "guides", %{}),
         hashes when is_map(hashes) <- Map.get(manifest, "sha256", %{}),
         links when is_list(links) <- Map.get(manifest, "links", []) do
      guides =
        for {source, page} <- guides,
            LinkPath.relative?(source),
            guide?(source),
            page in pages,
            into: %{},
            do: {source, page}

      hashes =
        for {source, hash} <- hashes,
            LinkPath.relative?(source),
            is_binary(hash),
            Regex.match?(~r/\A[0-9a-f]{64}\z/, hash),
            into: %{},
            do: {source, hash}

      links =
        for %{"source" => source, "href" => href, "target" => target} <- links,
            Map.has_key?(hashes, source),
            is_binary(href),
            byte_size(href) <= 2048,
            key = URI.decode(href),
            String.valid?(key),
            not String.contains?(key, <<0>>),
            valid = target(target, pages) do
          {source, {key, valid}}
        end

      links =
        links
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {k, v} -> {k, unique(v)} end)

      %{"guides" => guides, "sha256" => hashes, "links" => links}
    else
      _ -> %{}
    end
  end

  defp target(%{"page" => page} = target, pages) when is_binary(page) do
    fragment = target["fragment"]

    if LinkPath.relative?(page) and String.ends_with?(page, ".html") and
         (is_nil(fragment) or (is_binary(fragment) and not String.contains?(fragment, <<0>>))) do
      case {target["package"], target["version"]} do
        {nil, nil} ->
          if page in pages, do: %{"page" => page, "fragment" => fragment}

        {name, version} when is_binary(name) and is_binary(version) ->
          with true <- Regex.match?(~r/\A[a-z][a-z0-9_]{0,61}[a-z0-9]\z/, name),
               {:ok, parsed} <- Version.parse(version),
               :ok <- Hexpm.Version.validate(parsed) do
            Map.take(target, ~w(package version page fragment))
          else
            _ -> nil
          end

        _ ->
          nil
      end
    end
  end

  defp target(_, _), do: nil
end
