defmodule Hexpm.JWT.SigningKey do
  @moduledoc """
  ECDSA P-384 keys that sign JWTs with ES384. A key is `{module, key}`, where
  `module` implements this behaviour and `key` is what it needs to reach the
  private key. `c:sign/2` returns a DER-encoded ECDSA signature over the
  SHA-384 of the bytes.
  """

  @type t() :: {module(), term()}

  @callback sign(key :: term(), bytes :: binary()) :: binary()

  @doc """
  The key that signs OAuth tokens.
  """
  @spec jwt_key() :: t()
  def jwt_key() do
    Application.fetch_env!(:hexpm, :jwt_signing_key)
  end

  @doc """
  Returns the claims as a compact JWS signed with ES384. The header is
  `alg` and a `typ` of `JWT`, merged with `headers`.
  """
  @spec sign_token(t(), map(), map()) :: String.t()
  def sign_token({module, key}, claims, headers \\ %{}) do
    header = Map.merge(%{"alg" => "ES384", "typ" => "JWT"}, headers)
    signing_input = encode(JSON.encode!(header)) <> "." <> encode(JSON.encode!(claims))
    signature = der_to_raw(module.sign(key, signing_input))
    signing_input <> "." <> encode(signature)
  end

  @doc """
  Converts a DER-encoded ECDSA P-384 signature to the 96 bytes of `r` and `s`,
  each big-endian and padded to 48 bytes, that a JWS carries (RFC 7518,
  section 3.4).
  """
  @spec der_to_raw(binary()) :: binary()
  def der_to_raw(der) do
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    <<r::unsigned-big-384, s::unsigned-big-384>>
  end

  defp encode(data), do: Base.url_encode64(data, padding: false)
end
