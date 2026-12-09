defmodule HexpmWeb.MarkdownEngine do
  @behaviour Phoenix.Template.Engine

  alias HexpmWeb.MDExPlugins.CodeCopy
  alias HexpmWeb.MDExPlugins.HeadingAnchors
  alias HexpmWeb.MDExPlugins.InlineAttributeLists

  # Placeholder that will be replaced with the actual nonce at runtime
  @nonce_placeholder "%%SCRIPT_NONCE%%"

  @header_tags [3, 4]

  # MDEx.Document.wrap/1 does not inherit the parent document's options, so
  # CodeCopy must pass the same highlighter config when re-rendering a block.
  @syntax_highlight [formatter: :html_linked]

  def syntax_highlight_opts, do: @syntax_highlight

  def compile(path, _name) do
    html = path |> File.read!() |> to_html(docs_template?(path))

    # Generate code that replaces placeholder with actual nonce at runtime
    quote do
      nonce = var!(assigns)[:script_src_nonce] || ""

      unquote(html)
      |> String.replace(unquote(@nonce_placeholder), nonce)
      |> Phoenix.HTML.raw()
    end
  end

  @doc """
  Renders a docs page's Markdown when the request runs, for pages whose
  Markdown comes from an EEx template.
  """
  def render_docs(markdown), do: markdown |> to_html(true) |> Phoenix.HTML.raw()

  defp to_html(markdown, copy_controls?) do
    markdown
    |> then(&MDEx.new(markdown: &1, syntax_highlight: syntax_highlight_opts()))
    |> MDExGFM.attach()
    |> MDEx.Document.run()
    |> MDEx.traverse_and_update(&InlineAttributeLists.transform/1)
    |> MDEx.traverse_and_update(HeadingAnchors.transform(levels: @header_tags))
    |> maybe_add_copy_controls(copy_controls?)
    |> MDEx.traverse_and_update(&transform_node/1)
    |> MDEx.to_html!()
    |> InlineAttributeLists.apply_classes()
    |> HeadingAnchors.anchor()
  end

  # Copy controls are docs-only. Blog and policy templates share this engine;
  # drop maybe_add_copy_controls/2 if those pages should get the same control.
  defp maybe_add_copy_controls(document, copy_controls?) do
    if copy_controls? do
      {document, _index} = MDEx.traverse_and_update(document, 1, &CodeCopy.transform/2)
      document
    else
      document
    end
  end

  defp docs_template?(path) do
    path
    |> Path.split()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(&(&1 == ["templates", "docs"]))
  end

  defp transform_node(%MDEx.HtmlBlock{literal: literal} = node) do
    if String.contains?(literal, "<script") and
         not String.contains?(literal, ~s|nonce="#{@nonce_placeholder}"|) do
      updated = String.replace(literal, "<script", ~s|<script nonce="#{@nonce_placeholder}"|)
      %{node | literal: updated}
    else
      node
    end
  end

  defp transform_node(node), do: node
end
