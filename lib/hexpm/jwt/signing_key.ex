defmodule Hexpm.JWT.SigningKey do
  @moduledoc """
  ECDSA P-384 keys that sign JWTs with ES384. A key is `{module, key}`, where
  `module` implements this behaviour and `key` is what it needs to reach the
  private key. jose signs the token with the JWK that `c:jwk/1` returns.
  """

  @type t() :: {module(), term()}

  @callback jwk(key :: term()) :: JOSE.JWK.t()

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
    jws = Map.merge(%{"alg" => "ES384", "typ" => "JWT"}, headers)

    {_modules, token} =
      module.jwk(key)
      |> JOSE.JWS.sign(JSON.encode!(claims), jws)
      |> JOSE.JWS.compact()

    token
  end
end
