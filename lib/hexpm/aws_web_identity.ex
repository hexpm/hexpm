defmodule Hexpm.AwsWebIdentity do
  @moduledoc false

  @behaviour :aws_credentials_provider

  import SweetXml, only: [sigil_x: 2]

  @endpoint ~c"https://sts.us-east-1.amazonaws.com/"
  @region "us-east-1"

  @impl true
  def fetch(%{role: role, token_path: path} = options) do
    with {:ok, token} <- File.read(path),
         token when token != "" <- String.trim(token) do
      body =
        URI.encode_query(%{
          "Action" => "AssumeRoleWithWebIdentity",
          "Version" => "2011-06-15",
          "RoleArn" => role,
          "RoleSessionName" => "hexpm",
          "WebIdentityToken" => token
        })

      request = Map.get(options, :request, &request_sts/1)

      case request.(body) do
        {:ok, 200, response} -> decode(response)
        {:ok, status, _response} -> {:error, {:sts_status, status}}
        {:error, _reason} -> {:error, :sts_request_failed}
      end
    else
      _ -> {:error, :web_identity_token_unavailable}
    end
  end

  defp request_sts(body) do
    :ok = Hexpm.Application.configure_httpc_proxy()
    request = {@endpoint, [], ~c"application/x-www-form-urlencoded", body}

    options = [
      ssl: :httpc.ssl_verify_host_options(true),
      autoredirect: false,
      connect_timeout: 3_000,
      timeout: 5_000
    ]

    case :httpc.request(:post, request, options, body_format: :binary) do
      {:ok, {{_, status, _}, _, response}} -> {:ok, status, response}
      {:error, reason} -> {:error, reason}
    end
  end

  defp decode(body) do
    credentials =
      body
      |> SweetXml.parse(dtd: :none, quiet: true)
      |> SweetXml.xpath(
        ~x"/AssumeRoleWithWebIdentityResponse/AssumeRoleWithWebIdentityResult/Credentials"o,
        access_key_id: ~x"./AccessKeyId/text()"s,
        secret_access_key: ~x"./SecretAccessKey/text()"s,
        token: ~x"./SessionToken/text()"s,
        expiration: ~x"./Expiration/text()"s
      )

    case credentials do
      %{access_key_id: id, secret_access_key: key, token: token, expiration: expiration}
      when id != "" and key != "" and token != "" ->
        case DateTime.from_iso8601(expiration) do
          {:ok, _expires_at, 0} ->
            {:ok, :aws_credentials.make_map(__MODULE__, id, key, token, @region), expiration}

          _ ->
            {:error, :invalid_sts_response}
        end

      _ ->
        {:error, :invalid_sts_response}
    end
  catch
    :exit, _ -> {:error, :invalid_sts_response}
  end
end
