defmodule Hexpm.KMS do
  @moduledoc """
  Google Cloud KMS requests for asymmetric keys, each given as the name of a
  key version,
  `projects/.../locations/.../keyRings/.../cryptoKeys/.../cryptoKeyVersions/N`.
  """

  @url "https://cloudkms.googleapis.com/v1/"
  @request_opts [receive_timeout: 5_000]

  @doc """
  Signs the `hash` digest of the bytes with the key version and returns the
  DER-encoded signature. `hash` is the digest algorithm of the key version.
  """
  @spec asymmetric_sign(String.t(), :sha256 | :sha384, binary()) :: binary()
  def asymmetric_sign(key_version, hash, bytes) when hash in [:sha256, :sha384] do
    url = @url <> key_version <> ":asymmetricSign"
    digest = Base.encode64(:crypto.hash(hash, bytes))
    body = %{"digest" => %{Atom.to_string(hash) => digest}}

    request = fn ->
      headers = [{"content-type", "application/json"} | headers()]
      Hexpm.HTTP.impl().post(url, headers, body, @request_opts)
    end

    case request(:post, url, request) do
      {:ok, 200, _headers, %{"signature" => signature}} -> Base.decode64!(signature)
      {:ok, status, _headers, _body} -> raise "KMS POST #{url} returned status #{status}"
      {:error, reason} -> raise "KMS POST #{url} failed: #{inspect(reason)}"
    end
  end

  @doc """
  Returns the public key of the key version as DER-encoded
  SubjectPublicKeyInfo, raising unless the key version's algorithm is
  `algorithm`.
  """
  @spec public_key(String.t(), String.t()) :: binary()
  def public_key(key_version, algorithm) do
    url = @url <> key_version <> "/publicKey"
    request = fn -> Hexpm.HTTP.impl().get(url, headers(), @request_opts) end

    case request(:get, url, request) do
      {:ok, 200, _headers, %{"pem" => pem, "algorithm" => ^algorithm}} ->
        [{:SubjectPublicKeyInfo, der, :not_encrypted}] = :public_key.pem_decode(pem)
        der

      {:ok, 200, _headers, %{"algorithm" => other}} ->
        raise "KMS key #{key_version} has algorithm #{other}, expected #{algorithm}"

      {:ok, status, _headers, _body} ->
        raise "KMS GET #{url} returned status #{status}"

      {:error, reason} ->
        raise "KMS GET #{url} failed: #{inspect(reason)}"
    end
  end

  defp headers() do
    case Application.get_env(:hexpm, :kms_auth) do
      nil ->
        token = Goth.fetch!(Hexpm.Goth)
        [{"authorization", "#{token.type} #{token.token}"}]

      {module, function} ->
        apply(module, function, [])
    end
  end

  defp request(method, url, fun) do
    Hexpm.HTTP.track_request(method, url, fn ->
      Hexpm.HTTP.retry(fun, "kms #{url}",
        attempts: 5,
        base_delay: 200,
        statuses: [429, 500..599]
      )
    end)
  end
end
