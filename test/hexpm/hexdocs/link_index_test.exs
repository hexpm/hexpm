defmodule Hexpm.Hexdocs.LinkIndexTest do
  use ExUnit.Case, async: true

  alias Hexpm.Hexdocs.{FileRewriter, LinkIndex}
  @moduletag :tmp_dir

  defp build(dir, files, opts \\ []) do
    for {name, content} <- files, do: File.write!(Path.join(dir, name), content)
    LinkIndex.build(dir, Map.keys(files), "demo", "1.0.0", opts)
  end

  defp page(path, opts \\ []) do
    ref = Keyword.get(opts, :ref, "v1.0")
    prefix = "https://preview.hex.pm/preview/demo/1.0.0/show/"

    footer =
      if Keyword.get(opts, :footer, true), do: ~s(<a href="#{prefix}#{path}">current file</a>)

    """
    <html><head></head><body>
    <div id="top-content"><div class="top-heading"><h1>Title</h1>
    <a title="View Source" href="https://github.com/acme/demo/blob/#{ref}/#{path}#L1">Source</a>
    </div></div>
    <a title="View Source" href="https://github.com/wrong/repo/blob/main/README.md">Source</a>
    <footer class="footer"><a href="https://preview.hex.pm/preview/demo/1.0.0">Hex Preview</a>#{footer}</footer>
    </body></html>
    """
  end

  test "a renamed guide and module contribute the same pattern without rewriting the guide twice",
       %{tmp_dir: dir} do
    html = page("guides/explanations/0.client.md")
    files = %{"0-client.html" => html, "Demo.html" => page("lib/demo.ex")}
    index = build(dir, files, rewrite: true)
    assert index["guides"] == %{"guides/explanations/0.client.md" => "0-client.html"}
    assert index["pattern"] == "https://github.com/acme/demo/blob/v1.0/%{path}"
    assert File.read!(Path.join(dir, "0-client.html")) == FileRewriter.run("0-client.html", html)
    assert build(dir, files) == index
    assert File.read!(Path.join(dir, "0-client.html")) == html
  end

  test "exact guides need no stored heading data", %{tmp_dir: dir} do
    index = build(dir, %{"start.html" => page("guides/start.md")})
    refute Map.has_key?(index, "headings")
    refute Map.has_key?(index, "with_footer")
    assert LinkIndex.guides(index, ["README.md"]) == %{"guides/start.md" => "start.html"}
  end

  test "a guide with a footer can establish the root for a guide without one", %{tmp_dir: dir} do
    files = %{
      "readme.html" => page("README.md"),
      "start.html" => page("guides/start.md", footer: false)
    }

    index = build(dir, files)
    assert LinkIndex.guides(index, []) == %{"README.md" => "readme.html"}

    assert LinkIndex.guides(index, ["README.md"]) == %{
             "README.md" => "readme.html",
             "guides/start.md" => "start.html"
           }
  end

  test "older ExDoc headings supply a ref, links in later headings are ignored", %{tmp_dir: dir} do
    html = """
    <div id="content">
      <h1>Demo <a title="View Source" href="https://github.com/acme/demo/blob/v1.0/lib/demo.ex#L4">Source</a></h1>
      <h1>Example <a title="View Source" href="https://github.com/other/demo/blob/main/lib/demo.ex">Example</a></h1>
      <footer class="footer"><a href="https://preview.hex.pm/preview/demo/1.0.0/show/lib/demo.ex">current file</a></footer>
    </div>
    """

    index = build(dir, %{"Demo.html" => html})
    assert index["pattern"] == "https://github.com/acme/demo/blob/v1.0/%{path}"
    assert index["guides"] == %{}
  end

  test "extensionless guides and browser whitespace in source URLs", %{tmp_dir: dir} do
    files = %{
      "notice.html" => page("NOTICE"),
      "start.html" => page("guides/Getting Started.md", ref: "v1.0\n")
    }

    index = build(dir, files)
    assert index["guides"]["NOTICE"] == "notice.html"
    assert index["pattern"] == "https://github.com/acme/demo/blob/v1.0/%{path}"
    assert build(dir, Map.take(files, ["start.html"]))["pattern"] == index["pattern"]
  end

  test "syn heading links become guides once the root filenames are known", %{tmp_dir: dir} do
    files = %{
      "readme.html" => page("README.md", footer: false),
      "changelog.html" => page("CHANGELOG.md", footer: false),
      "registry.html" => page("REGISTRY.md", footer: false),
      "options.html" => page("OPTIONS.md", footer: false),
      "other.html" => page("OTHER.md", footer: false, ref: "other")
    }

    index = build(dir, files)
    refute index["pattern"]
    assert LinkIndex.guides(index, []) == %{}
    guides = LinkIndex.guides(index, ~w(README.md CHANGELOG.md))
    assert guides["REGISTRY.md"] == "registry.html"
    assert guides["OPTIONS.md"] == "options.html"
    refute guides["OTHER.md"]
    assert LinkIndex.guides(index, ~w(README.md OTHER.md)) == %{}
  end

  test "disagreement disables inference, unrelated footer links are ignored", %{tmp_dir: dir} do
    files = %{
      "a.html" => page("guide.md"),
      "b.html" => page("guide.md", ref: "other"),
      "wrong.html" => String.replace(page("wrong.md"), "/demo/1.0.0/", "/other/1.0.0/")
    }

    index = build(dir, files)
    refute index["pattern"]
    refute index["guides"]["guide.md"]
    refute index["guides"]["wrong.md"]
  end

  test "versioned manifest takes priority and only matching sources can supply outgoing links", %{
    tmp_dir: dir
  } do
    local = %{"page" => "a.html", "fragment" => "example"}
    dependency = %{"package" => "phoenix_ecto", "version" => "4.7.0", "page" => "main.html"}
    link = fn href, target -> %{"source" => "README.md", "href" => href, "target" => target} end

    manifest = %{
      "version" => 1,
      "guides" => %{"a.md" => "renamed.html", "b.md" => "absent.html", "../c.md" => "a.html"},
      "sha256" => %{"README.md" => Base.encode16(:crypto.hash(:sha256, "Hello"), case: :lower)},
      "links" => [
        link.("macro", local),
        link.("conflict", local),
        link.("conflict", dependency),
        link.("missing", %{"page" => "absent.html"}),
        link.("escape", %{dependency | "page" => "../a.html"}),
        link.("bad", %{dependency | "package" => "example.com"}),
        link.("dependency", dependency)
      ]
    }

    files = %{"a.html" => page("a.md"), "renamed.html" => ""}
    index = build(dir, Map.put(files, "hexdocs-links.json", JSON.encode!(manifest)))
    assert index["guides"] == %{"a.md" => "renamed.html"}

    assert LinkIndex.outgoing(index, "README.md", "Hello") == %{
             "macro" => local,
             "dependency" => dependency,
             "conflict" => nil
           }

    assert LinkIndex.outgoing(index, "README.md", "Changed") == %{}

    for bad <- ["{", ~s({"version":2}), ~s({"version":1,"links":{}})] do
      assert build(dir, Map.put(files, "hexdocs-links.json", bad))["guides"] == %{
               "a.md" => "a.html"
             }
    end
  end
end
