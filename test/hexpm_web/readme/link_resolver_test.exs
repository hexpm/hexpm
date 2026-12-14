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
      build(:release_metadata, source_url_pattern: opts[:pattern], source_paths: opts[:paths])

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

  defp link(ctx, href), do: LinkResolver.resolve(ctx, href, :link)
  defp image(ctx, src), do: LinkResolver.resolve(ctx, src, :image)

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

  test "the license alias applies to a missing root file after docs" do
    ctx = context(files: ["LICENSE"])
    assert link(ctx, "LICENSE.md") == @root <> "/license"
    refute link(ctx, "nested/LICENSE.md")
    ctx = context(files: ["LICENSE"], index: %{"guides" => %{"LICENSE.md" => "license.html"}})
    assert link(ctx, "LICENSE.md") == @docs <> "/license.html"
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

    for url <- ["https://github.com/acme/other", "https://github.com/sponsors/acme"] do
      refute link(context(links: Map.put(links, "Other", url)), "file")
    end

    refute link(context(pattern: @pattern), "%60m:Example%60")
  end

  test "directories need evidence and source paths can point outside the package base" do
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
    assert link(ctx, "lib") =~ "/tree/#{@sha}/grpc/lib"
    assert link(ctx, "LICENSE") =~ "/blob/#{@sha}/grpc/LICENSE"
    refute image(ctx, "examples")
    refute image(ctx, "lib")
  end

  test "raw images and directory routes use the host's route segment" do
    ctx =
      context(pattern: "https://gitlab.com/group/sub/demo/-/blob/v1/%{path}", files: ["dir/a"])

    assert image(ctx, "logo.png") == "https://gitlab.com/group/sub/demo/-/raw/v1/logo.png"
    assert link(ctx, "dir") == "https://gitlab.com/group/sub/demo/-/tree/v1/dir"
    ctx = context(pattern: "https://bitbucket.org/org/demo/src/v1/%{path}")
    assert image(ctx, "logo.png") == "https://bitbucket.org/org/demo/raw/v1/logo.png"
    ctx = context(pattern: "https://example.org/code/%{path}", files: ["dir/a"])
    assert link(ctx, "file") == "https://example.org/code/file"
    refute link(ctx, "dir")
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

    html = Renderer.render(doc, ctx)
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
    html = Renderer.render(doc, context(index: index, content: content))
    assert html =~ "http://phoenix-ecto.localhost:5002/4.7.0/main.html#first"
    assert html =~ "main.html#second"
    assert html =~ @docs <> "/Mockery.html#mock/2"
    refute Renderer.render(doc, context(index: index, content: "changed")) =~ "href="
    private = Renderer.render(doc, context(index: index, content: content, repository: "acme"))
    refute private =~ "phoenix-ecto"
    assert private =~ "http://acme.localhost:5002/demo/1.0.0/Mockery.html#mock/2"
  end

  test "unresolved targets retain text and alt text without a destination" do
    doc = %{filename: "README.md", contents: "[**Missing**](missing) ![Logo](logo.png)"}
    html = Renderer.render(doc, context())
    assert html =~ "<strong>Missing</strong>"
    assert html =~ ~s(alt="Logo")
    refute html =~ "href="
    refute html =~ "src="
  end
end
