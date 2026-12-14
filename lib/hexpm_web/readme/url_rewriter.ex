defmodule HexpmWeb.Readme.URLRewriter do
  @moduledoc """
  Applies package document link resolution to sanitized HTML and signs image URLs.
  """

  alias HexpmWeb.Readme.LinkResolver

  def rewrite(tree, links), do: rewrite_nodes(tree, links)

  defp rewrite_nodes(nodes, urls) when is_list(nodes) do
    Enum.map(nodes, &rewrite_node(&1, urls))
  end

  defp rewrite_node({tag, attrs, children}, urls) do
    attrs = rewrite_attrs(tag, attrs, urls)
    children = rewrite_nodes(children, urls)
    {tag, attrs, children}
  end

  defp rewrite_node(other, _urls), do: other

  @color_scheme_fragments %{
    "gh-light-mode-only" => "color-scheme-light",
    "gh-dark-mode-only" => "color-scheme-dark"
  }

  defp rewrite_attrs("img", attrs, urls) do
    case List.keytake(attrs, "src", 0) do
      {{"src", src_value}, attrs} ->
        if url = LinkResolver.resolve(urls, src_value, :image) do
          {class, url} = extract_color_scheme_class(url)
          attrs = [{"src", proxy_image_url(url)} | attrs]
          if class, do: [{"class", class} | attrs], else: attrs
        else
          attrs
        end

      nil ->
        attrs
    end
  end

  defp rewrite_attrs("a", attrs, urls) do
    Enum.flat_map(attrs, fn
      {"href", href} ->
        if url = LinkResolver.resolve(urls, href, :link), do: [{"href", url}], else: []

      attr ->
        [attr]
    end)
  end

  defp rewrite_attrs(_tag, attrs, _urls), do: attrs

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
