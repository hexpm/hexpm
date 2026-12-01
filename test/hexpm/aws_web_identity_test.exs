defmodule Hexpm.AwsWebIdentityTest do
  use ExUnit.Case, async: true

  alias Hexpm.AwsWebIdentity

  @role "arn:aws:iam::123456789012:role/hexpm-staging"
  @response """
  <AssumeRoleWithWebIdentityResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
    <AssumeRoleWithWebIdentityResult>
      <Credentials>
        <AccessKeyId>role-id</AccessKeyId>
        <SecretAccessKey>role-key</SecretAccessKey>
        <SessionToken>role-token</SessionToken>
        <Expiration>2099-12-01T10:00:00Z</Expiration>
      </Credentials>
    </AssumeRoleWithWebIdentityResult>
  </AssumeRoleWithWebIdentityResponse>
  """

  @tag :tmp_dir
  test "rereads the projected token and supplies the STS expiration to the cache", %{tmp_dir: dir} do
    path = Path.join(dir, "token")

    request = fn body ->
      send(self(), {:form, URI.decode_query(body)})
      {:ok, 200, @response}
    end

    options = %{role: @role, token_path: path, request: request}

    for token <- ["projected.token+one", "projected.token+two"] do
      File.write!(path, token <> "\n")

      assert {:ok,
              %{
                access_key_id: "role-id",
                secret_access_key: "role-key",
                token: "role-token",
                region: "us-east-1"
              }, "2099-12-01T10:00:00Z"} = AwsWebIdentity.fetch(options)

      assert_received {:form,
                       %{
                         "Action" => "AssumeRoleWithWebIdentity",
                         "RoleArn" => @role,
                         "RoleSessionName" => "hexpm",
                         "Version" => "2011-06-15",
                         "WebIdentityToken" => ^token
                       }}
    end
  end

  @tag :tmp_dir
  test "does not return sensitive request or response data on failures", %{tmp_dir: dir} do
    path = Path.join(dir, "token")
    File.write!(path, "projected.test.token")
    options = %{role: @role, token_path: path}

    for {response, expected} <- [
          {{:ok, 403, "payload from STS"}, {:sts_status, 403}},
          {{:error, "request includes token"}, :sts_request_failed},
          {{:ok, 200, "<not-valid-xml"}, :invalid_sts_response},
          {{:ok, 200, "<empty/>"}, :invalid_sts_response}
        ] do
      assert AwsWebIdentity.fetch(Map.put(options, :request, fn _body -> response end)) ==
               {:error, expected}
    end
  end
end
