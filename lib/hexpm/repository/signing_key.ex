defmodule Hexpm.Repository.SigningKey do
  @moduledoc """
  ECDSA P-384 keys that sign registry files. A key is `{module, key}`, where
  `module` implements this behaviour and `key` is what it needs to reach the
  private key. Signatures are DER-encoded ECDSA signatures over the SHA-384 of
  the bytes and public keys are DER-encoded SubjectPublicKeyInfo.
  """

  @type t() :: {module(), term()}
  @type hex_core_key() :: %{public_key: binary(), sign: (binary() -> binary())}

  @callback sign(key :: term(), bytes :: binary()) :: binary()
  @callback public_key(key :: term()) :: binary()

  @spec registry_keys() :: [t()]
  def registry_keys() do
    Application.get_env(:hexpm, :registry_signing_keys, [])
  end

  @spec sign(t(), binary()) :: binary()
  def sign({module, key}, bytes), do: module.sign(key, bytes)

  @spec public_key(t()) :: binary()
  def public_key({module, key}), do: module.public_key(key)

  @spec to_hex_core(t()) :: hex_core_key()
  def to_hex_core(signing_key) do
    %{public_key: public_key(signing_key), sign: &sign(signing_key, &1)}
  end
end
