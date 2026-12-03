defmodule HexpmWeb.Plugs.CDNRequest do
  import Plug.Conn

  # Hex's own Fastly services set this header on the requests they send to
  # hexpm. Every Fastly customer sends from the same addresses, so the CDN
  # address allowlist in HexpmWeb.Plugs.Attack only applies to requests that
  # carry the secret.
  @secret_header "x-hexpm-cdn-secret"

  def init(opts), do: opts

  def call(conn, _opts) do
    secret = Application.get_env(:hexpm, :cdn_request_secret)
    trusted? = secret?(get_req_header(conn, @secret_header), secret)

    req_headers = Enum.reject(conn.req_headers, &match?({@secret_header, _value}, &1))

    conn
    |> Map.put(:req_headers, req_headers)
    |> put_private(:hexpm_cdn_request, trusted?)
  end

  @doc """
  Whether a request from a CDN address is from one of Hex's own services.
  Without a configured secret every CDN request is.
  """
  def trusted?(conn), do: Map.get(conn.private, :hexpm_cdn_request, false)

  defp secret?(_values, secret) when secret in [nil, ""], do: true

  defp secret?([value], secret) when is_binary(secret) do
    Plug.Crypto.secure_compare(value, secret)
  end

  defp secret?(_values, _secret), do: false
end
