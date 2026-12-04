defmodule Hexpm.Repository.SigningKey.Local do
  @moduledoc """
  A signing key held in memory, given as a PEM-encoded EC private key.
  """

  @behaviour Hexpm.Repository.SigningKey

  @impl true
  def sign(pem, bytes) do
    :public_key.sign(bytes, :sha384, private_key(pem))
  end

  @impl true
  def public_key(pem) do
    {:ECPrivateKey, _version, _private, parameters, public, _attributes} = private_key(pem)

    {:SubjectPublicKeyInfo, der, :not_encrypted} =
      :public_key.pem_entry_encode(:SubjectPublicKeyInfo, {{:ECPoint, public}, parameters})

    der
  end

  defp private_key(pem) do
    [entry] = :public_key.pem_decode(pem)
    :public_key.pem_entry_decode(entry)
  end
end
