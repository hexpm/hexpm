defmodule HexpmWeb.MDExPlugins.CodeCopy do
  @moduledoc """
  Wraps fenced and indented code blocks with a copy control.

  The control reuses the existing `CopyButton` script. The text placed on the
  clipboard is the code block's source (`literal`), not the highlighted HTML
  and not the markdown fences.
  """

  @doc """
  `MDEx.traverse_and_update/3` callback that wraps each `MDEx.CodeBlock`.

  Unlike the other `mdex_plugins/`, this callback is arity-2: the accumulator
  is the next unique id index (needed because a doc can contain several code
  blocks). Start at `1`.
  """
  def transform(%MDEx.CodeBlock{} = node, index) do
    {wrap_with_copy_control(node, "markdown-code-#{index}"), index + 1}
  end

  def transform(node, index), do: {node, index}

  defp wrap_with_copy_control(%MDEx.CodeBlock{literal: source} = node, id) do
    highlighted =
      node
      |> MDEx.Document.wrap()
      |> MDEx.to_html!(syntax_highlight: HexpmWeb.MarkdownEngine.syntax_highlight_opts())
      |> String.trim()

    escaped_source =
      source
      |> Phoenix.HTML.html_escape()
      |> Phoenix.HTML.safe_to_string()

    icon_html =
      HexpmWeb.ViewIcons.icon(:heroicon, "square-2-stack", class: "size-4")
      |> Phoenix.HTML.safe_to_string()

    %MDEx.HtmlBlock{
      literal: """
      <div id="#{id}" class="markdown-code-block lumis flex items-start gap-2" data-value="#{escaped_source}">
      #{highlighted}
      <button type="button" id="#{id}-copy" phx-hook="CopyButton" data-copy-target="#{id}" class="shrink-0 -mt-2 -mr-2 size-8 flex items-center justify-center rounded text-grey-600 dark:text-grey-300 hover:text-grey-900 dark:hover:text-white hover:bg-grey-100 dark:hover:bg-grey-700 transition-colors" aria-label="Copy" title="Copy">
      #{icon_html}
      </button>
      </div>
      """
    }
  end
end
