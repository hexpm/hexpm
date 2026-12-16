defmodule Hexpm.Repository.SigningKey.KMS do
  @moduledoc """
  A signing key held in Google Cloud KMS, given as the name of a key version,
  `projects/.../locations/.../keyRings/.../cryptoKeys/.../cryptoKeyVersions/N`.
  """

  @behaviour Hexpm.Repository.SigningKey

  @algorithm "EC_SIGN_P384_SHA384"

  @impl true
  def sign(key_version, bytes) do
    Hexpm.KMS.asymmetric_sign(key_version, :sha384, bytes)
  end

  @doc """
  Returns the public key of the key version. A key version's public key never
  changes, so it's fetched once and kept.
  """
  @impl true
  def public_key(key_version) do
    case :persistent_term.get({__MODULE__, key_version}, nil) do
      nil ->
        der = Hexpm.KMS.public_key(key_version, @algorithm)
        :persistent_term.put({__MODULE__, key_version}, der)
        der

      der ->
        der
    end
  end
end
