defmodule Hexpm.JWT.SigningKeyTest do
  use ExUnit.Case, async: false
  import Mox

  alias Hexpm.JWT.SigningKey
  alias Hexpm.OAuth.JWT

  @key_version "projects/hexpm-test/locations/us-east4/keyRings/hexpm/cryptoKeys/jwt-signing/cryptoKeyVersions/1"
  @kms_url "https://cloudkms.googleapis.com/v1/" <> @key_version
  @claims %{"iss" => "hexpm", "sub" => "hexpm"}

  setup :verify_on_exit!

  setup do
    original_auth = Application.get_env(:hexpm, :kms_auth)
    original_signing_key = Application.get_env(:hexpm, :jwt_signing_key)
    original_public_keys = Application.get_env(:hexpm, :jwt_public_keys)
    Application.put_env(:hexpm, :kms_auth, {__MODULE__, :auth_headers})

    on_exit(fn ->
      Application.put_env(:hexpm, :kms_auth, original_auth)
      Application.put_env(:hexpm, :jwt_signing_key, original_signing_key)
      Application.put_env(:hexpm, :jwt_public_keys, original_public_keys)
    end)

    :ok
  end

  def auth_headers, do: [{"authorization", "Bearer token"}]

  describe "sign_token/3" do
    test "signs with ES384 so the public key verifies the token" do
      token = SigningKey.sign_token(SigningKey.jwt_key(), @claims)

      assert header(token) == %{"alg" => "ES384", "typ" => "JWT"}
      assert {:ok, @claims} = Joken.Signer.verify(token, public_key_signer())
    end

    test "merges the headers" do
      token =
        SigningKey.sign_token(SigningKey.jwt_key(), @claims, %{"typ" => "at+jwt", "kid" => "a"})

      assert header(token) == %{"alg" => "ES384", "typ" => "at+jwt", "kid" => "a"}
      assert {:ok, @claims} = Joken.Signer.verify(token, public_key_signer())
    end

    test "signs through KMS" do
      {SigningKey.Local, pem} = SigningKey.jwt_key()
      test = self()

      expect(Hexpm.HTTP.Mock, :post, fn url, headers, body, opts ->
        assert opts == [receive_timeout: 5_000]
        assert url == @kms_url <> ":asymmetricSign"

        assert headers == [
                 {"content-type", "application/json"},
                 {"authorization", "Bearer token"}
               ]

        assert %{"digest" => %{"sha384" => digest}} = body
        send(test, {:digest, Base.decode64!(digest)})

        # KMS signs the digest it's given, so the local key signs the same
        # digest here.
        signature = :public_key.sign({:digest, Base.decode64!(digest)}, :sha384, private_key(pem))
        {:ok, 200, [], %{"name" => @key_version, "signature" => Base.encode64(signature)}}
      end)

      token = SigningKey.sign_token({SigningKey.KMS, @key_version}, @claims, %{"kid" => "a"})

      [header, payload, _signature] = String.split(token, ".")
      assert_received {:digest, digest}
      assert digest == :crypto.hash(:sha384, header <> "." <> payload)
      assert {:ok, @claims} = Joken.Signer.verify(token, public_key_signer())
    end

    test "raises when KMS returns an error status" do
      expect(Hexpm.HTTP.Mock, :post, fn _url, _headers, _body, _opts ->
        {:ok, 403, [], %{"error" => %{"code" => 403, "status" => "PERMISSION_DENIED"}}}
      end)

      assert_raise RuntimeError, "KMS POST #{@kms_url}:asymmetricSign returned status 403", fn ->
        SigningKey.sign_token({SigningKey.KMS, @key_version}, @claims)
      end
    end
  end

  describe "KMS.der_to_raw/1" do
    test "pads r and s to 48 bytes each" do
      r = 1
      s = 0xFF

      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})

      assert SigningKey.KMS.der_to_raw(der) ==
               <<0::size(47)-unit(8), 1, 0::size(47)-unit(8), 0xFF>>
    end

    test "drops the sign byte DER puts before an integer with its high bit set" do
      r = 0x80 * Integer.pow(256, 47)
      s = Integer.pow(256, 48) - 1

      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
      # Both integers take 49 bytes in DER: 0x00 and then the 48 bytes.
      assert byte_size(der) == 2 + 2 * (2 + 49)

      assert SigningKey.KMS.der_to_raw(der) ==
               <<0x80, 0::size(47)-unit(8)>> <> :binary.copy(<<0xFF>>, 48)
    end
  end

  describe "OAuth JWT verification" do
    test "accepts a token signed by any of the public keys" do
      other = :public_key.generate_key({:namedCurve, :secp384r1})
      test_public_keys = Application.fetch_env!(:hexpm, :jwt_public_keys)

      {:ok, token, _jti} = JWT.generate_access_token("testuser", "user", ["api"])

      Application.put_env(:hexpm, :jwt_signing_key, {SigningKey.Local, private_key_pem(other)})
      {:ok, other_token, _jti} = JWT.generate_access_token("testuser", "user", ["api"])

      assert {:error, :signature_error} = JWT.verify_and_decode(other_token)
      assert {:error, :signature_error} = JWT.verify_signature(other_token)

      Application.put_env(:hexpm, :jwt_public_keys, test_public_keys <> public_key_pem(other))

      assert {:ok, %{"sub" => "user:testuser"}} = JWT.verify_and_decode(token)
      assert {:ok, %{"sub" => "user:testuser"}} = JWT.verify_and_decode(other_token)
      assert {:ok, %{"sub" => "user:testuser"}} = JWT.verify_signature(other_token)
    end

    test "accepts an ES256 token signed by a P-256 key in the public keys" do
      p256 = :public_key.generate_key({:namedCurve, :secp256r1})
      signer = Joken.Signer.create("ES256", %{"pem" => private_key_pem(p256)})
      {:ok, token, _claims} = JWT.generate_and_sign(%{"sub" => "user:testuser"}, signer)
      test_public_keys = Application.fetch_env!(:hexpm, :jwt_public_keys)

      assert {:error, :signature_error} = JWT.verify_and_decode(token)

      Application.put_env(:hexpm, :jwt_public_keys, test_public_keys <> public_key_pem(p256))

      assert header(token)["alg"] == "ES256"
      assert {:ok, %{"sub" => "user:testuser"}} = JWT.verify_and_decode(token)
      assert {:ok, %{"sub" => "user:testuser"}} = JWT.verify_signature(token)
    end

    test "refuses a token labelled ES256 signed by a P-384 key in the public keys" do
      {SigningKey.Local, pem} = SigningKey.jwt_key()
      token = sign_as("ES256", private_key(pem), :sha384, 48)

      assert {:error, :signature_error} = JWT.verify_and_decode(token)
      assert {:error, :signature_error} = JWT.verify_signature(token)
    end

    test "refuses a token labelled ES384 signed by a P-256 key in the public keys" do
      p256 = :public_key.generate_key({:namedCurve, :secp256r1})
      test_public_keys = Application.fetch_env!(:hexpm, :jwt_public_keys)
      Application.put_env(:hexpm, :jwt_public_keys, test_public_keys <> public_key_pem(p256))
      token = sign_as("ES384", p256, :sha256, 32)

      assert {:error, :signature_error} = JWT.verify_and_decode(token)
      assert {:error, :signature_error} = JWT.verify_signature(token)
    end

    test "reports a failed claim of a token a public key verifies" do
      {:ok, token, _jti} =
        JWT.generate_access_token("testuser", "user", ["api"], expires_in: -60)

      other = :public_key.generate_key({:namedCurve, :secp256r1})
      test_public_keys = Application.fetch_env!(:hexpm, :jwt_public_keys)
      Application.put_env(:hexpm, :jwt_public_keys, test_public_keys <> public_key_pem(other))

      assert {:error, [message: "Invalid token", claim: "exp", claim_val: _]} =
               JWT.verify_and_decode(token)
    end
  end

  defp public_key_signer() do
    Joken.Signer.create("ES384", %{"pem" => Application.fetch_env!(:hexpm, :jwt_public_keys)})
  end

  # A token whose header names `alg`, signed with the key's own digest and
  # signature size, so only the algorithm in the header is wrong for the key.
  defp sign_as(alg, key, digest, size) do
    {:ok, claims} = JWT.generate_claims(%{"sub" => "user:testuser"})
    header = %{"alg" => alg, "typ" => "JWT"}
    signing_input = encode(JSON.encode!(header)) <> "." <> encode(JSON.encode!(claims))
    der = :public_key.sign(signing_input, digest, key)
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    signature = <<r::unsigned-big-size(size)-unit(8), s::unsigned-big-size(size)-unit(8)>>
    signing_input <> "." <> encode(signature)
  end

  defp encode(data), do: Base.url_encode64(data, padding: false)

  defp private_key_pem(key) do
    :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])
  end

  defp public_key_pem({:ECPrivateKey, _version, _private, parameters, public, _attributes}) do
    :public_key.pem_encode([
      :public_key.pem_entry_encode(:SubjectPublicKeyInfo, {{:ECPoint, public}, parameters})
    ])
  end

  defp private_key(pem) do
    [entry] = :public_key.pem_decode(pem)
    :public_key.pem_entry_decode(entry)
  end

  defp header(token) do
    [header, _payload, _signature] = String.split(token, ".")

    header
    |> Base.url_decode64!(padding: false)
    |> JSON.decode!()
  end
end
