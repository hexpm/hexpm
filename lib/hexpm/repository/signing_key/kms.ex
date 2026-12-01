defmodule Hexpm.Repository.SigningKey.KMS do
  @moduledoc """
  A signing key held in Google Cloud KMS, given as the name of a key version,
  `projects/.../locations/.../keyRings/.../cryptoKeys/.../cryptoKeyVersions/N`.
  """

  @behaviour Hexpm.Repository.SigningKey

  @url "https://cloudkms.googleapis.com/v1/"
  @algorithm "EC_SIGN_P256_SHA256"
  @request_opts [receive_timeout: 5_000]

  @impl true
  def sign(key_version, bytes) do
    url = @url <> key_version <> ":asymmetricSign"
    body = %{"digest" => %{"sha256" => Base.encode64(:crypto.hash(:sha256, bytes))}}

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
  Returns the public key of the key version. A key version's public key never
  changes, so it's fetched once and kept.
  """
  @impl true
  def public_key(key_version) do
    case :persistent_term.get({__MODULE__, key_version}, nil) do
      nil ->
        der = fetch_public_key(key_version)
        :persistent_term.put({__MODULE__, key_version}, der)
        der

      der ->
        der
    end
  end

  defp fetch_public_key(key_version) do
    url = @url <> key_version <> "/publicKey"
    request = fn -> Hexpm.HTTP.impl().get(url, headers(), @request_opts) end

    case request(:get, url, request) do
      {:ok, 200, _headers, %{"pem" => pem, "algorithm" => @algorithm}} ->
        [{:SubjectPublicKeyInfo, der, :not_encrypted}] = :public_key.pem_decode(pem)
        der

      {:ok, 200, _headers, %{"algorithm" => algorithm}} ->
        raise "KMS key #{key_version} has algorithm #{algorithm}, expected #{@algorithm}"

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
