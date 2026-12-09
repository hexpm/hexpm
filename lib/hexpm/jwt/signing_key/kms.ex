defmodule Hexpm.JWT.SigningKey.KMS do
  @moduledoc """
  A JWT signing key held in Google Cloud KMS, an `EC_SIGN_P384_SHA384` key
  given as the name of a key version,
  `projects/.../locations/.../keyRings/.../cryptoKeys/.../cryptoKeyVersions/N`.

  The module is also the key's type in jose: its JWK is
  `{Hexpm.JWT.SigningKey.KMS, key_version}`, so jose's ES384 signing calls
  `sign/3` here with the JWS signing input.
  """

  @behaviour Hexpm.JWT.SigningKey

  @impl Hexpm.JWT.SigningKey
  def jwk(key_version) do
    %JOSE.JWK{kty: {__MODULE__, key_version}}
  end

  @doc false
  # The signing callback of a jose key type (jose_jwk_kty). KMS signs the
  # SHA-384 digest of the signing input.
  def sign(signing_input, :ES384, key_version) do
    key_version
    |> Hexpm.KMS.asymmetric_sign(:sha384, signing_input)
    |> der_to_raw()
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
end
