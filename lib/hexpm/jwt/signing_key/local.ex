defmodule Hexpm.JWT.SigningKey.Local do
  @moduledoc """
  A JWT signing key held in memory, given as a PEM-encoded EC P-384 private
  key.
  """

  @behaviour Hexpm.JWT.SigningKey

  @impl true
  def jwk(pem) do
    JOSE.JWK.from_pem(pem)
  end
end
