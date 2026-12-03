defmodule HexpmWeb.Plugs.CDNRequestTest do
  use ExUnit.Case

  import Plug.Test

  alias HexpmWeb.Plugs.CDNRequest

  @secret "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

  defp request(headers) do
    CDNRequest.call(%{conn(:get, "/") | req_headers: headers}, [])
  end

  test "trusts every request without a configured secret" do
    for secret <- [nil, ""] do
      Application.put_env(:hexpm, :cdn_request_secret, secret)
      on_exit(fn -> Application.delete_env(:hexpm, :cdn_request_secret) end)

      assert CDNRequest.trusted?(request([]))
      assert CDNRequest.trusted?(request([{"x-hexpm-cdn-secret", "wrong"}]))
    end
  end

  test "trusts a request with the configured secret" do
    Application.put_env(:hexpm, :cdn_request_secret, @secret)
    on_exit(fn -> Application.delete_env(:hexpm, :cdn_request_secret) end)

    assert CDNRequest.trusted?(request([{"x-hexpm-cdn-secret", @secret}]))
    refute CDNRequest.trusted?(request([]))

    for value <- ["", "wrong", String.upcase(@secret), @secret <> "0"] do
      refute CDNRequest.trusted?(request([{"x-hexpm-cdn-secret", value}]))
    end

    conn =
      request([
        {"x-hexpm-cdn-secret", @secret},
        {"accept", "*/*"},
        {"x-hexpm-cdn-secret", @secret}
      ])

    refute CDNRequest.trusted?(conn)
    assert conn.req_headers == [{"accept", "*/*"}]
  end

  test "removes the secret header" do
    Application.put_env(:hexpm, :cdn_request_secret, @secret)
    on_exit(fn -> Application.delete_env(:hexpm, :cdn_request_secret) end)

    conn = request([{"x-hexpm-cdn-secret", @secret}, {"accept", "*/*"}])
    assert conn.req_headers == [{"accept", "*/*"}]
  end
end
