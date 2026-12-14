defmodule HexpmWeb.Readme.RendererTest do
  use ExUnit.Case, async: true

  alias HexpmWeb.Readme.{LinkResolver, Renderer}

  defp links do
    package =
      Hexpm.Factory.build(:package,
        name: "my_package",
        repository: Hexpm.Repository.Repository.hexpm()
      )

    LinkResolver.new(
      package,
      Hexpm.Factory.build(:release),
      %{filename: "README.md", contents: "", files: ["README.md"], tabs: %{readme: "README.md"}},
      %{}
    )
  end

  defp render(content, budget \\ HexpmWeb.SyntaxHighlight.budget()) do
    Renderer.render(
      %{filename: "README.md", contents: content},
      "my_package",
      "1.0.0",
      &links/0,
      budget
    )
  end

  test "author fragment links resolve to the anchored heading id" do
    content = """
    [Go to install](#installation)

    ## Installation
    """

    result = render(content)

    assert result =~ ~s[<h2 id="user-content-installation">]
    assert result =~ ~s[href="#user-content-installation"]
  end

  test "renders a README once however many headings and attributed tables it has" do
    headings = Enum.map_join(1..1_000, "\n", &"## Section #{&1}\n")
    tables = String.duplicate("| a |\n|---|\n| 1 |\n{: .wide}\n\n", 100)

    test_pid = self()
    to_html = {MDExNative.Comrak, :document_to_html, 2}
    Code.ensure_loaded!(MDExNative.Comrak)
    session = :trace.session_create(:readme_renders, self(), [])

    # call_time counts the calls of each process traced in the session, and
    # :trace.info/3 reads the counts without any trace messages to wait for.
    {html, calls} =
      try do
        1 = :trace.process(session, self(), true, [:call])
        1 = :trace.function(session, to_html, true, [:call_time])
        html = render(headings <> "\n" <> tables)
        {:call_time, calls} = :trace.info(session, to_html, :call_time)
        {html, calls}
      after
        :trace.session_destroy(session)
      end

    assert [{^test_pid, 1, _seconds, _microseconds}] = calls
    document = LazyHTML.from_fragment(html)
    assert Enum.count(LazyHTML.query(document, "h2[id]")) == 1_000
    assert Enum.count(LazyHTML.query(document, "table")) == 100
  end

  test "keeps inline HTML in headings and attributed tables" do
    content = """
    ## Install <em>now</em>

    | a |
    |---|
    | <strong>1</strong> |
    {: .wide}
    """

    result = render(content)

    assert result =~ ~s[<h2 id="user-content-install-now">Install <em>now</em></h2>]
    assert result =~ ~s[<td><strong>1</strong></td>]
    refute result =~ "wide"
  end

  test "numeric footnote links resolve to their target id" do
    content = """
    Reference.[^1]

    [^1]: numeric.
    """

    result = render(content)

    assert result =~ ~s[href="#fn-1"]
    assert result =~ ~s[<li id="fn-1">]
  end

  test "named footnote links resolve to their target id" do
    content = """
    Reference.[^note]

    [^note]: named.
    """

    result = render(content)

    assert result =~ ~s[href="#fn-note"]
    assert result =~ ~s[<li id="fn-note">]
  end

  test "preserves whitespace between highlighted tokens" do
    code = "def add(left, right) do\n  left + right\nend"
    document = render("```elixir\n" <> code <> "\n```\n") |> LazyHTML.from_fragment()

    assert [_code] = LazyHTML.query(document, "pre code") |> Enum.to_list()
    assert Enum.count(LazyHTML.query(document, "pre code span")) > 1
    assert document |> LazyHTML.query("pre code") |> LazyHTML.text() == code
  end

  test "preserves the complete README as plain text when the parse budget is exhausted" do
    content = String.duplicate("Paragraph with *emphasis*.\n\n", 20_000)

    document =
      Renderer.render(
        %{filename: "README.md", contents: content},
        "my_package",
        "1.0.0",
        &links/0,
        HexpmWeb.SyntaxHighlight.budget(),
        parse_time: 1
      )
      |> LazyHTML.from_fragment()

    assert [{"pre", [{"class", "plain-text"}], [^content]}] = LazyHTML.to_tree(document)
  end

  test "preserves the complete README as plain text when parsing exceeds the default memory limit" do
    content = String.duplicate("*a ", 200_000)

    document = render(content) |> LazyHTML.from_fragment()

    assert [{"pre", [{"class", "plain-text"}], [^content]}] = LazyHTML.to_tree(document)
  end

  test "highlights a long Elixir operator chain in a code block" do
    chain = Enum.map_join(1..500, " or ", &"x === #{&1}")
    code = "def f(x) when #{chain} do\n  x\nend"
    document = render("```elixir\n" <> code <> "\n```\n") |> LazyHTML.from_fragment()

    assert Enum.count(LazyHTML.query(document, "pre code span.l-keyword")) > 0
    assert document |> LazyHTML.query("pre code") |> LazyHTML.text() == code
  end

  test "takes the language from the first word of a tab-separated info string" do
    document = render("```elixir\tcaption\nx = 1\n```\n") |> LazyHTML.from_fragment()

    assert [_code] = LazyHTML.query(document, "pre code.language-elixir") |> Enum.to_list()
    assert Enum.count(LazyHTML.query(document, "pre code span")) > 0
  end

  test "preserves complete escaped code and the rest of the README after a highlighting timeout" do
    code = Enum.join(List.duplicate("value = <script>", 2_000), "\n")

    document =
      render("```elixir\n#{code}\n```\n\nAfter the code block.",
        time_limit: 1,
        match_limit: 4096
      )
      |> LazyHTML.from_fragment()

    assert document |> LazyHTML.query("pre code") |> LazyHTML.text() == code
    assert [] = LazyHTML.query(document, "pre code span:not(.l-line), script") |> Enum.to_list()
    assert document |> LazyHTML.query("p") |> LazyHTML.text() == "After the code block."
  end

  test "preserves code when the highlighting match limit is exhausted" do
    code = "fn main() { let value = (1 + (2 * (3 - 4))); }"
    markdown = "```rust\n#{code}\n```"
    full = render(markdown) |> LazyHTML.from_fragment()
    limited = render(markdown, time_limit: 0, match_limit: 1) |> LazyHTML.from_fragment()

    assert limited |> LazyHTML.query("pre code") |> LazyHTML.text() == code

    assert Enum.count(LazyHTML.query(limited, "pre code span")) <
             Enum.count(LazyHTML.query(full, "pre code span"))
  end

  test "preserves whitespace-only nodes between code spans" do
    content =
      ~s|<pre><code><span class="l-name">one</span> \t<span class="l-name">two</span>\n\n<span class="l-name">three</span></code></pre>|

    document = render(content) |> LazyHTML.from_fragment()

    assert Enum.count(LazyHTML.query(document, "pre code span")) == 3
    assert document |> LazyHTML.query("pre code") |> LazyHTML.text() == "one \ttwo\n\nthree"
  end

  test "preserves whitespace between inline elements" do
    content = ~s|<p><em>one</em> \t<strong>two</strong>\n<a href="guide.md">three</a></p>|
    document = render(content) |> LazyHTML.from_fragment()

    assert Enum.count(LazyHTML.query(document, "p > em, p > strong, p > a")) == 3
    assert document |> LazyHTML.query("p") |> LazyHTML.text() == "one \ttwo\nthree"
  end

  test "preserves blank lines in highlighted and unhighlighted code blocks" do
    code = "first = 1\n\n\nsecond = 2"

    for language <- ["", "elixir"] do
      document = render("```#{language}\n#{code}\n```\n") |> LazyHTML.from_fragment()

      assert [_code] = LazyHTML.query(document, "pre code") |> Enum.to_list()
      assert document |> LazyHTML.query("pre code") |> LazyHTML.text() == code
    end
  end

  test "preserves leading blank lines in raw pre blocks after reparsing" do
    for {content, expected} <- [
          {"<pre>\ntext</pre>", "text"},
          {"<pre>\n\ntext</pre>", "\ntext"},
          {"<pre>\n\n\ntext</pre>", "\n\ntext"},
          {"<pre>\n\n<span>text</span></pre>", "\ntext"},
          {"<div><pre>&#10;&#10;text</pre></div>", "\ntext"},
          {"<pre>\n\n</pre>", "\n"},
          {"<pre><code>\n\ntext</code></pre>", "\n\ntext"},
          {"<pre>\n<!-- comment -->\ntext</pre>", "\ntext"},
          {"<pre><span></span>\ntext</pre>", "\ntext"}
        ] do
      document = render(content) |> LazyHTML.from_document()

      assert [pre] = LazyHTML.query(document, "pre") |> Enum.to_list()
      assert LazyHTML.text(pre) == expected, "unexpected text for #{inspect(content)}"
    end
  end

  test "preserves leading newlines in plain text readmes after reparsing" do
    for filename <- ["README", "README.txt"],
        content <- ["\n  Plain text\n", "\n\n  Plain text\n\n", "\n\n", "\r\nPlain text\r\n"] do
      document =
        Renderer.render(%{filename: filename, contents: content}, "my_package", "1.0.0", &links/0)
        |> LazyHTML.from_document()

      assert [pre] = LazyHTML.query(document, "pre") |> Enum.to_list()
      assert LazyHTML.text(pre) == String.replace(content, "\r\n", "\n")
    end
  end

  test "escapes literal HTML in plain text readmes" do
    content = ~s|<img src="logo.png" onerror="alert(1)"> & <script>alert('x')</script>|

    result =
      Renderer.render(
        %{filename: "README.txt", contents: content},
        "my_package",
        "1.0.0",
        &links/0
      )

    assert result ==
             ~s|<pre class="plain-text">&lt;img src=&quot;logo.png&quot; onerror=&quot;alert(1)&quot;&gt; &amp; &lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;</pre>|

    document = LazyHTML.from_fragment(result)
    assert [{"pre", [{"class", "plain-text"}], [^content]}] = LazyHTML.to_tree(document)
    assert [] = LazyHTML.query(document, "img, script") |> Enum.to_list()
  end

  test "marks only plain text files as plain text" do
    plain_text =
      Renderer.render(
        %{filename: "LICENSE", contents: "Apache License\n"},
        "my_package",
        "1.0.0",
        &links/0
      )
      |> LazyHTML.from_fragment()

    assert [_pre] = LazyHTML.query(plain_text, "pre.plain-text") |> Enum.to_list()

    markdown = render("```\nplain code\n```\n") |> LazyHTML.from_fragment()

    assert [_pre] = LazyHTML.query(markdown, "pre") |> Enum.to_list()
    assert [] = LazyHTML.query(markdown, "pre.plain-text") |> Enum.to_list()
  end

  test "renders complete tables with alignment attributes" do
    content = """
    | Left | Center | Right |
    | :--- | :----: | ----: |
    | one  | two    | three |
    | four | five   | six   |
    """

    document = render(content) |> LazyHTML.from_fragment()

    assert [_table] = LazyHTML.query(document, "table") |> Enum.to_list()
    assert [_header] = LazyHTML.query(document, "table > thead > tr") |> Enum.to_list()
    assert Enum.count(LazyHTML.query(document, "table > tbody > tr")) == 2

    headers = LazyHTML.query(document, "table > thead > tr > th")
    cells = LazyHTML.query(document, "table > tbody > tr > td")
    assert Enum.map(headers, &LazyHTML.text/1) == ["Left", "Center", "Right"]
    assert Enum.map(cells, &LazyHTML.text/1) == ["one", "two", "three", "four", "five", "six"]
    assert LazyHTML.attribute(headers, "align") == ["left", "center", "right"]

    assert LazyHTML.attribute(cells, "align") == [
             "left",
             "center",
             "right",
             "left",
             "center",
             "right"
           ]

    assert [] = LazyHTML.query(document, "[style]") |> Enum.to_list()
  end

  test "invalid UTF-8 bytes are replaced with the replacement character" do
    content = "the \x91simple form\x92 that is used by Xmerl"

    result = render(content)

    assert result =~ "the �simple form� that is used by Xmerl"
  end

  test "invalid UTF-8 bytes in plain text readmes are replaced" do
    content = "caf\xE9 au lait"

    result =
      Renderer.render(%{filename: "README", contents: content}, "my_package", "1.0.0", &links/0)

    assert result =~ ~s|<pre class="plain-text">caf� au lait</pre>|
  end
end
