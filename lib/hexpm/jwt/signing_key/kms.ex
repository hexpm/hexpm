defmodule Hexpm.JWT.SigningKey.KMS do
  @moduledoc """
  A JWT signing key held in Google Cloud KMS, an `EC_SIGN_P256_SHA256` key
  given as the name of a key version,
  `projects/.../locations/.../keyRings/.../cryptoKeys/.../cryptoKeyVersions/N`.
  """

  @behaviour Hexpm.JWT.SigningKey

  @impl true
  def sign(key_version, bytes) do
    Hexpm.KMS.asymmetric_sign(key_version, :sha256, bytes)
  end
end
