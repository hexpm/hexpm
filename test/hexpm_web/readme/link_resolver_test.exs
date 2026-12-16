defmodule HexpmWeb.Readme.LinkResolverTest do
  use ExUnit.Case, async: true

  import Hexpm.Factory
  alias HexpmWeb.Readme.{LinkResolver, Renderer}

  @sha String.duplicate("a", 40)
  @pattern "https://github.com/acme/demo/blob/v1.0.0/%{path}"
  @root "http://localhost:5000/packages/demo/1.0.0"
  @docs "http://demo.localhost:5002/1.0.0"

  defp context(opts \\ []) do
    repo = opts[:repository] || "hexpm"
    id = if repo == "hexpm", do: 1, else: 2

    package =
      build(:package,
        name: "demo",
        meta: build(:package_metadata, links: opts[:links]),
        repository_id: id,
        repository: %Hexpm.Repository.Repository{id: id, name: repo}
      )

    meta =
      build(:release_metadata,
        source_url: opts[:url],
        source_ref: opts[:ref],
        source_directory: opts[:directory],
        source_url_pattern: opts[:pattern],
        source_paths: opts[:paths]
      )

    release = build(:release, meta: meta, oidc_claims: opts[:claims])

    files = ["README.md" | opts[:files] || []]

    doc = %{
      filename: "README.md",
      contents: opts[:content] || "",
      files: files,
      tabs: Hexpm.Docs.Files.resolve_all(files)
    }

    LinkResolver.new(package, release, doc, opts[:index] || %{})
  end

  defp link(ctx, href), do: elem(LinkResolver.resolve(ctx, href, :link), 0)
  defp image(ctx, src), do: elem(LinkResolver.resolve(ctx, src, :image), 0)

  defp render(doc, ctx), do: Renderer.render(doc, ctx.package, ctx.version, fn -> ctx end)

  test "keeps branches and repository directories separate" do
    ctx =
      context(
        url: "https://github.com/acme/demo",
        ref: "release/1#tag",
        directory: "apps/my demo",
        index: %{"pattern" => @pattern},
        paths: [["README.md", "examples", "samples", "directory"]]
      )

    assert link(ctx, "api.ex") ==
             "https://github.com/acme/demo/blob/release/1%23tag/apps/my%20demo/api.ex"

    assert link(ctx, "../../LICENSE") ==
             "https://github.com/acme/demo/blob/release/1%23tag/LICENSE"

    refute link(ctx, "../../../outside")
    assert link(ctx, "examples") == "https://github.com/acme/demo/tree/release/1%23tag/samples"

    assert image(ctx, "../logo.png") ==
             "https://raw.githubusercontent.com/acme/demo/release/1%23tag/apps/logo.png"
  end

  test "inferred patterns use the same encoded size limit as explicit patterns" do
    ctx = context(url: "https://github.com/acme/demo", directory: String.duplicate("é", 400))
    refute link(ctx, "api.ex")
    refute image(ctx, "logo.png")
  end

  test "an explicit repository prevents guessing a different project from package links" do
    for url <- ["https://code.example.org/acme/demo", "https://bitbucket.org/acme/demo"] do
      ctx = context(url: url, links: %{"GitHub" => "https://github.com/acme/other"})
      refute link(ctx, "api.ex")
      refute image(ctx, "logo.png")
    end
  end

  test "structured source URLs use host routes, explicit overrides and private isolation" do
    assert link(context(url: "https://gitlab.com/group/sub/demo"), "lib.ex") ==
             "https://gitlab.com/group/sub/demo/-/blob/HEAD/lib.ex"

    refute link(context(url: "https://bitbucket.org/acme/demo"), "lib.ex")

    assert link(context(url: "https://bitbucket.org/acme/demo", ref: "v1"), "lib.ex") ==
             "https://bitbucket.org/acme/demo/src/v1/lib.ex"

    assert link(
             context(url: "https://github.com/acme/demo", pattern: "https://example.org/%{path}"),
             "lib.ex"
           ) ==
             "https://example.org/lib.ex"

    refute link(context(url: "https://github.com/acme/demo", repository: "private"), "lib.ex")
  end

  test "tabs take precedence over guides and guides take precedence over packaged source" do
    index = %{
      "pages" => ["exit_statuses.html"],
      "guides" => %{"CHANGELOG.md" => "changelog.html", "guides/setup.md" => "start.html"}
    }

    ctx =
      context(
        files: ~w(CHANGELOG.md guides/setup.md lib/demo.ex LICENSE LICENSE.md),
        index: index
      )

    assert link(ctx, "./CHANGELOG.md?d=1#notes") == @root <> "/changelog?d=1#user-content-notes"
    assert link(ctx, "README.md#fn-1") == @root <> "#fn-1"

    assert link(ctx, "exit_statuses.html#issue-statuses") ==
             @docs <> "/exit_statuses.html#issue-statuses"

    assert link(ctx, "/guides/setup.md?d=1#notes") == @docs <> "/start.html?d=1#notes"
    assert link(ctx, "LICENSE.md") == @root <> "/license"
    assert link(ctx, "LICENSE") == "http://localhost:5000/preview/demo/1.0.0/LICENSE"
    refute link(ctx, "license.md")
    assert link(ctx, "lib/demo.ex") =~ "/preview/demo/1.0.0/lib/demo.ex"
  end

  test "a missing filename doesn't match a tab with a different extension" do
    ctx = context(files: ["LICENSE"])
    refute link(ctx, "LICENSE.md")
    assert link(ctx, "LICENSE") == @root <> "/license"
  end

  test "single decoding, parent traversal and ambiguous ref boundaries" do
    ctx =
      context(pattern: "https://github.com/rusterlium/rustler/blob/#{@sha}/rustler_mix/%{path}")

    assert link(ctx, "../LICENSE-MIT") ==
             "https://github.com/rusterlium/rustler/blob/#{@sha}/LICENSE-MIT"

    assert link(ctx, "a%20b/%252F") =~ "/rustler_mix/a%20b/%252F"

    for path <- ~w(../../outside %2e%2e/../outside a%2Fb a%5cb a%00b a%ZZ a%FF) do
      refute link(ctx, path)
      refute image(ctx, path)
    end

    refute link(
             context(pattern: "https://github.com/acme/demo/blob/feature/foo/%{path}"),
             "../oops"
           )

    refute link(context(pattern: @pattern), "../oops")

    refute link(
             context(pattern: "https://github.com/acme/demo/blob/release-1.0/hotfix/%{path}"),
             "../oops"
           )
  end

  test "private paths cannot leave the package or use any repository fallback" do
    for opts <- [
          [links: %{"GitHub" => "https://github.com/acme/demo"}],
          [index: %{"pattern" => @pattern}],
          [pattern: "https://github.com/acme/demo/blob/#{@sha}/sub/%{path}"]
        ] do
      ctx = context([repository: "acme", files: ["a/b"]] ++ opts)

      for path <- ~w(missing ../file ../../outside %2e%2e/file a%2Fb) do
        refute link(ctx, path)
        refute image(ctx, path)
      end
    end
  end

  test "metadata, recovered sources and matching workflow revisions take precedence in order" do
    links = %{
      "GitHub" => "https://github.com/acme/demo",
      "Issues" => "https://github.com/acme/demo/issues"
    }

    claims = %{repository: "acme/demo", sha: @sha}
    index = %{"pattern" => "https://github.com/acme/demo/blob/main/%{path}"}

    assert link(context(pattern: @pattern, index: index, claims: claims), "file") =~
             "/blob/v1.0.0/file"

    assert link(context(index: index, links: links, claims: claims), "file") =~ "/blob/main/file"
    assert link(context(links: links, claims: claims), "file") =~ "/blob/#{@sha}/file"

    assert link(context(links: links, claims: %{claims | repository: "other/demo"}), "file") =~
             "/blob/HEAD/file"

    refute link(context(links: Map.put(links, "Source", "https://github.com/acme/other")), "file")
  end

  test "repository fallback requires a source label and ignores unrelated links" do
    links = %{
      "OpenTelemetry Erlang" => "https://github.com/open-telemetry/opentelemetry-erlang",
      "Sponsor" => "https://github.com/sponsors/acme"
    }

    refute link(context(links: links), "file")
    refute image(context(links: Map.take(links, ["Sponsor"])), "logo.png")

    for label <- ["Github", "Repository", "Source", "Source Code"] do
      ctx = context(links: Map.put(links, label, "https://github.com/marcdel/o11y"))

      assert image(ctx, "o11y.png") ==
               "https://raw.githubusercontent.com/marcdel/o11y/HEAD/o11y.png"
    end

    ctx = context(links: %{"GitLab" => "https://gitlab.com/group/demo"})
    assert link(ctx, "file") == "https://gitlab.com/group/demo/-/blob/HEAD/file"
  end

  test "unmapped filenames use the source pattern regardless of their first character" do
    assert link(context(pattern: @pattern), "%60notes.md") ==
             "https://github.com/acme/demo/blob/v1.0.0/%60notes.md"
  end

  test "explicit source paths identify directories and files outside the package base" do
    paths = [
      ["README.md", "examples", "examples", "directory"],
      ["README.md", "grpc/lib/file.ex", "grpc/lib/file.ex", "file"]
    ]

    ctx =
      context(
        pattern: "https://github.com/org/demo/blob/#{@sha}/grpc/%{path}",
        paths: paths,
        files: ~w(lib/a/b.ex)
      )

    assert link(ctx, "grpc/lib/file.ex") ==
             "https://github.com/org/demo/blob/#{@sha}/grpc/lib/file.ex"

    assert link(ctx, "examples/") =~ "/tree/#{@sha}/examples"
    assert link(ctx, "lib") =~ "/blob/#{@sha}/grpc/lib"
    assert link(ctx, "LICENSE") =~ "/blob/#{@sha}/grpc/LICENSE"
    refute image(ctx, "examples")
  end

  test "raw images and directory routes use the host's route segment" do
    ctx =
      context(
        pattern: "https://gitlab.com/group/sub/demo/-/blob/v1/%{path}",
        paths: [["README.md", "dir", "dir", "directory"]]
      )

    assert image(ctx, "logo.png") == "https://gitlab.com/group/sub/demo/-/raw/v1/logo.png"
    assert link(ctx, "dir") == "https://gitlab.com/group/sub/demo/-/tree/v1/dir"
    ctx = context(pattern: "https://bitbucket.org/org/demo/src/v1/%{path}")
    assert image(ctx, "logo.png") == "https://bitbucket.org/org/demo/raw/v1/logo.png"
    ctx = context(pattern: "https://example.org/code/%{path}")
    assert link(ctx, "file") == "https://example.org/code/file"
    refute image(ctx, "logo.png")
  end

  test "the Finch logo uses the signed raw image proxy, packaged images win" do
    ctx =
      context(
        pattern: "https://github.com/sneako/finch/blob/v0.25.0/%{path}",
        files: ["local.png"]
      )

    doc = %{
      filename: "README.md",
      contents: "![Finch](assets/Finch_logo_onWhite.png#gh-light-mode-only)"
    }

    html = render(doc, ctx)
    raw = "https://raw.githubusercontent.com/sneako/finch/v0.25.0/assets/Finch_logo_onWhite.png"
    assert html =~ HexpmWeb.Readme.URLRewriter.proxy_image_url(raw)
    assert html =~ "color-scheme-light"
    assert image(ctx, "local.png") == "http://localhost:5000/preview/demo/1.0.0/local.png"
  end

  test "ExDoc links preserve distinct fragments, require a matching digest and stay local for private packages" do
    content =
      "[First](`e:phoenix_ecto:main#one`) [Second](`e:phoenix_ecto:main#two`) [Macro](`mock/2`)"

    target = %{"package" => "phoenix_ecto", "version" => "4.7.0", "page" => "main.html"}

    index = %{
      "sha256" => %{"README.md" => Base.encode16(:crypto.hash(:sha256, content), case: :lower)},
      "links" => %{
        "README.md" => %{
          "`e:phoenix_ecto:main#one`" => Map.put(target, "fragment", "first"),
          "`e:phoenix_ecto:main#two`" => Map.put(target, "fragment", "second"),
          "`mock/2`" => %{"page" => "Mockery.html", "fragment" => "mock/2"}
        }
      }
    }

    doc = %{filename: "README.md", contents: content}
    html = render(doc, context(index: index, content: content))
    assert html =~ "http://phoenix-ecto.localhost:5002/4.7.0/main.html#first"
    assert html =~ "main.html#second"
    assert html =~ @docs <> "/Mockery.html#mock/2"
    refute render(doc, context(index: index, content: "changed")) =~ "href="
    private = render(doc, context(index: index, content: content, repository: "acme"))
    refute private =~ "phoenix-ecto"
    assert private =~ "http://acme.localhost:5002/demo/1.0.0/Mockery.html#mock/2"
  end

  test "unresolved targets retain text and alt text without a destination" do
    doc = %{filename: "README.md", contents: "[**Missing**](missing) ![Logo](logo.png)"}
    html = render(doc, context())
    assert html =~ "<strong>Missing</strong>"
    assert html =~ ~s(alt="Logo")
    refute html =~ "href="
    refute html =~ "src="
  end
end
