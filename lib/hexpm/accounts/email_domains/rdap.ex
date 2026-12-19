defmodule Hexpm.Accounts.EmailDomains.RDAP do
  @moduledoc """
  Domain registration data over RDAP (RFC 9082, RFC 9083).

  Servers come from the IANA bootstrap file, plus TLDs whose registry answers
  RDAP without being listed there.
  """

  alias Hexpm.HTTP

  @bootstrap_url "https://data.iana.org/rdap/dns.json"

  @unlisted_servers %{
    "ac" => "https://rdap.identitydigital.services/rdap/",
    "io" => "https://rdap.identitydigital.services/rdap/",
    "me" => "https://rdap.identitydigital.services/rdap/",
    "sh" => "https://rdap.identitydigital.services/rdap/"
  }

  # RFC 8056 statuses after which the registrant can no longer renew the domain
  # as usual and the registry is about to release it.
  @lapsed_statuses ["redemption period", "pending delete"]

  @timeout 10_000
  @max_redirects 3
  @max_body_bytes 1_000_000

  @doc """
  The RDAP base URL for each TLD.
  """
  def servers() do
    case HTTP.impl().get(@bootstrap_url, [], http_opts()) do
      {:ok, 200, _headers, body} ->
        with {:ok, %{"services" => services}} <- JSON.decode(body) do
          {:ok, Map.merge(@unlisted_servers, bootstrap_servers(services))}
        else
          _ -> {:error, :invalid_bootstrap}
        end

      {:ok, status, _headers, _body} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp bootstrap_servers(services) do
    for [tlds, urls] <- services,
        url = Enum.find(urls, &String.starts_with?(&1, "https://")),
        url != nil,
        tld <- tlds,
        into: %{},
        do: {String.downcase(tld), url}
  end

  @doc """
  Looks up a registrable domain. Returns `{:ok, info}` for a registered domain,
  `:not_found` when the server has no record of the name,
  `:rate_limited` when the server asks to slow down, and `:error` for anything
  that doesn't say what state the domain is in.
  """
  def lookup(server, domain) do
    url =
      String.trim_trailing(server, "/") <>
        "/domain/" <> URI.encode(domain, &URI.char_unreserved?/1)

    get(url, @max_redirects)
  end

  # A registry can redirect a query to the server that holds the name, as
  # hostmaster.ua does for names under dp.ua (RFC 7480 section 5.2).
  defp get(url, redirects) do
    case HTTP.impl().get(url, [{"accept", "application/rdap+json"}], http_opts()) do
      {:ok, status, headers, _body} when status in [301, 302, 303, 307, 308] and redirects > 0 ->
        case List.keyfind(headers, "location", 0) do
          {"location", location} -> follow(URI.merge(url, location), redirects)
          nil -> :error
        end

      {:ok, 200, _headers, body} ->
        case JSON.decode(body) do
          {:ok, %{} = response} -> {:ok, parse(response)}
          _ -> :error
        end

      {:ok, 404, _headers, _body} ->
        :not_found

      {:ok, 429, _headers, _body} ->
        :rate_limited

      _ ->
        :error
    end
  end

  defp follow(%URI{scheme: "https", host: host} = uri, redirects) when host not in [nil, ""],
    do: get(URI.to_string(uri), redirects - 1)

  defp follow(_uri, _redirects), do: :error

  defp parse(response) do
    statuses =
      response
      |> Map.get("status", [])
      |> List.wrap()
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.downcase/1)

    events = response |> Map.get("events", []) |> List.wrap()

    %{
      lapsed?: Enum.any?(statuses, &(&1 in @lapsed_statuses)),
      registered_at: event_date(events, "registration"),
      expires_at: event_date(events, "expiration")
    }
  end

  defp event_date(events, action) do
    Enum.find_value(events, fn
      %{"eventAction" => ^action, "eventDate" => date} when is_binary(date) ->
        case DateTime.from_iso8601(date) do
          {:ok, datetime, _offset} -> datetime
          _ -> nil
        end

      _ ->
        nil
    end)
  end

  defp http_opts() do
    [
      finch: Hexpm.RDAPFinch,
      decode_body: false,
      max_body_bytes: @max_body_bytes,
      receive_timeout: @timeout,
      request_timeout: @timeout
    ]
  end
end
