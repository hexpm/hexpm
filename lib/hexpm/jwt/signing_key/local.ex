defmodule Hexpm.JWT.SigningKey.Local do
  @moduledoc """
  A JWT signing key held in memory, given as a PEM-encoded EC P-384 private
  key.
  """

  @behaviour Hexpm.JWT.SigningKey

  @impl true
  def sign(pem, bytes) do
    [entry] = :public_key.pem_decode(pem)
    :public_key.sign(bytes, :sha384, :public_key.pem_entry_decode(entry))
  end
end
