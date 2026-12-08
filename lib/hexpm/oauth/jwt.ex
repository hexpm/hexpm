defmodule Hexpm.OAuth.JWT do
  @moduledoc """
  JWT token generation and validation for OAuth tokens.
  """

  use Joken.Config

  alias Hexpm.JWT.SigningKey

  @impl true
  def token_config do
    default_claims(
      iss: "hexpm",
      aud: "hexpm:api",
      default_exp: 30 * 60
    )
  end

  @doc """
  Generates a JWT access token for a subject (user or organization) with the given scopes.

  Signed with the `at+jwt` media type registered by RFC 9068, which is how the
  CDN edge tells an access token from a refresh token.
  """
  def generate_access_token(subject_name, subject_type, scopes, opts \\ []) do
    jti = generate_jti()
    now = unix_now()

    extra_claims = %{
      "sub" => "#{subject_type}:#{subject_name}",
      "jti" => jti,
      "iat" => now,
      "nbf" => now - 30,
      "scope" => Enum.join(scopes, " ")
    }

    expires_in = Keyword.get(opts, :expires_in, 30 * 60)

    extra_claims =
      if expires_in do
        Map.put(extra_claims, "exp", unix_now() + expires_in)
      else
        extra_claims
      end

    sign(extra_claims, jti, %{"typ" => "at+jwt"})
  end

  @doc """
  Generates a JWT refresh token for a subject (user or organization).
  Expiration time should be provided via opts[:expires_in], defaults to 30 days.

  A refresh token carries no `scope` claim, so the only thing it is accepted for
  is the refresh grant, which resolves scopes from the stored `granted_scopes`.
  It keeps the generic `JWT` media type: RFC 9068 registers `at+jwt` for access
  tokens and there is no registered type for a refresh token.
  """
  def generate_refresh_token(subject_name, subject_type, opts \\ []) do
    jti = generate_jti()
    now = unix_now()

    expires_in = Keyword.get(opts, :expires_in, 30 * 24 * 60 * 60)

    extra_claims = %{
      "sub" => "#{subject_type}:#{subject_name}",
      "jti" => jti,
      "iat" => now,
      "nbf" => now - 30,
      "exp" => now + expires_in
    }

    sign(extra_claims, jti, %{})
  end

  @doc """
  Validates and decodes a JWT token.
  Returns {:ok, claims} if valid, {:error, reason} otherwise.
  """
  def verify_and_decode(token) do
    verify_with_public_keys(token, &verify_and_validate/2)
  end

  @doc """
  Verifies the token signature and returns its claims without enforcing the
  time-based claims. Revocation uses this: an expired but authentically signed
  token must still be found so its session can be ended.
  """
  def verify_signature(token) do
    verify_with_public_keys(token, &verify/2)
  end

  @doc """
  Extracts the JTI (JWT ID) from a token without full validation.
  Useful for revocation checks.
  """
  def extract_jti(token) do
    case peek_claims(token) do
      {:ok, %{"jti" => jti}} -> {:ok, jti}
      _ -> {:error, :invalid_token}
    end
  end

  @doc """
  Extracts claims without signature verification.
  Use only when you need to check claims before database lookup.
  """
  def peek_claims(token) do
    case Joken.peek_claims(token) do
      {:ok, claims} -> {:ok, claims}
      {:error, _} -> {:error, :invalid_token}
    end
  end

  defp generate_jti do
    :crypto.strong_rand_bytes(16)
    |> Base.url_encode64(padding: false)
  end

  defp sign(extra_claims, jti, headers) do
    with {:ok, claims} <- generate_claims(extra_claims) do
      {:ok, SigningKey.sign_token(SigningKey.jwt_key(), claims, headers), jti}
    end
  end

  # A token is accepted when any of the configured public keys verifies its
  # signature, so tokens signed with a key that is being replaced stay valid
  # until they expire. A key verifies with the algorithm of its curve, ES256
  # for P-256 and ES384 for P-384, and only tokens whose header names that
  # algorithm.
  defp verify_with_public_keys(token, verify) do
    Enum.reduce_while(public_key_signers(), {:error, :signature_error}, fn signer, error ->
      case verify.(token, signer) do
        {:error, :signature_error} -> {:cont, error}
        result -> {:halt, result}
      end
    end)
  end

  defp public_key_signers() do
    :hexpm
    |> Application.fetch_env!(:jwt_public_keys)
    |> :public_key.pem_decode()
    |> Enum.map(fn entry ->
      jwk = JOSE.JWK.from_pem(:public_key.pem_encode([entry]))
      {_fields, %{"crv" => curve}} = JOSE.JWK.to_map(jwk)
      Joken.Signer.create(curve_algorithm(curve), jwk)
    end)
  end

  defp curve_algorithm("P-256"), do: "ES256"
  defp curve_algorithm("P-384"), do: "ES384"

  defp unix_now do
    System.system_time(:second)
  end
end
