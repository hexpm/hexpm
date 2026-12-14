defmodule HexpmWeb.Readme.URLRewriter do
  @moduledoc """
  Applies package document link resolution to sanitized HTML and signs image URLs.
  """

  alias HexpmWeb.Readme.LinkResolver

  def rewrite(tree, load_links) do
    {tree, _} = LazyHTML.Tree.postwalk(tree, load_links, &rewrite_node/2)
    tree
  end

  @color_scheme_fragments %{
    "gh-light-mode-only" => "color-scheme-light",
    "gh-dark-mode-only" => "color-scheme-dark"
  }

  defp rewrite_node({tag, attrs, children} = node, ctx) when tag in ["a", "img"] do
    {attr, kind} = if tag == "a", do: {"href", :link}, else: {"src", :image}

    case List.keytake(attrs, attr, 0) do
      {{_, value}, attrs} ->
        {url, ctx} = LinkResolver.resolve(ctx, value, kind)
        {{tag, put_url(attrs, kind, url), children}, ctx}

      nil ->
        {node, ctx}
    end
  end

  defp rewrite_node(node, ctx), do: {node, ctx}

  defp put_url(attrs, _, nil), do: attrs
  defp put_url(attrs, :link, url), do: [{"href", url} | attrs]

  defp put_url(attrs, :image, url) do
    {class, url} = extract_color_scheme_class(url)
    attrs = [{"src", proxy_image_url(url)} | attrs]
    if class, do: [{"class", class} | attrs], else: attrs
  end

  defp extract_color_scheme_class(url) do
    uri = URI.parse(url)

    case Map.get(@color_scheme_fragments, uri.fragment) do
      nil -> {nil, url}
      class -> {class, %{uri | fragment: nil} |> URI.to_string()}
    end
  end

  @doc """
  Rewrites an image URL to go through the HMAC-signed image proxy.

  The proxy only fetches HTTPS URLs, so HTTP URLs are upgraded to HTTPS.
  """
  def proxy_image_url(url) do
    case URI.parse(url).scheme do
      "http" -> url |> String.replace(~r/\Ahttp:/i, "https:") |> sign_image_url()
      "https" -> sign_image_url(url)
      _ -> url
    end
  end

  defp sign_image_url(url) do
    encoded = Base.encode16(url, case: :lower)
    hmac = compute_hmac(encoded)
    img_url = Application.fetch_env!(:hexpm, :img_url)
    "#{img_url}/fetch/#{hmac}/#{encoded}"
  end

  defp compute_hmac(encoded_url) do
    secret = Application.fetch_env!(:hexpm, :img_proxy_secret)

    :crypto.mac(:hmac, :sha256, secret, encoded_url)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 40)
  end
end
