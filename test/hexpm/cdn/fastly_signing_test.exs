defmodule Hexpm.CDN.FastlySigningTest do
  use ExUnit.Case, async: false
  import Mox
  alias Hexpm.CDN.Fastly

  @key_version "projects/hexpm-test/locations/us-east4/keyRings/hexpm/cryptoKeys/jwt-signing/cryptoKeyVersions/1"

  setup :verify_on_exit!

  setup do
    original_auth = Application.get_env(:hexpm, :kms_auth)
    original_signing_key = Application.get_env(:hexpm, :jwt_signing_key)
    Application.put_env(:hexpm, :kms_auth, {__MODULE__, :auth_headers})
    Application.put_env(:hexpm, :jwt_signing_key, {Hexpm.JWT.SigningKey.KMS, @key_version})

    on_exit(fn ->
      Application.put_env(:hexpm, :kms_auth, original_auth)
      Application.put_env(:hexpm, :jwt_signing_key, original_signing_key)
    end)

    :ok
  end

  def auth_headers, do: [{"authorization", "Bearer token"}]

  test "a repository token that can't be signed fails the check without a fetch" do
    stub(Hexpm.HTTP.Mock, :post, fn _url, _headers, _body, _opts ->
      {:ok, 403, [], %{"error" => %{"code" => 403, "status" => "PERMISSION_DENIED"}}}
    end)

    target = %{
      url: "https://repo.example/repos/acme/packages/foo",
      etag: "abc",
      repository: "acme"
    }

    assert [{^target, {:error, {:sign, message}}}] = Fastly.verify(:fastly_hexrepo, [target])
    assert message =~ "returned status 403"
  end
end
