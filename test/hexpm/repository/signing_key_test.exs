defmodule Hexpm.Repository.SigningKeyTest do
  use ExUnit.Case, async: false
  import Mox

  alias Hexpm.Repository.SigningKey

  @key_version "projects/hexpm-test/locations/us-east4/keyRings/hexpm/cryptoKeys/registry-signing/cryptoKeyVersions/1"
  @kms_url "https://cloudkms.googleapis.com/v1/" <> @key_version

  setup :verify_on_exit!

  setup do
    original_auth = Application.get_env(:hexpm, :kms_auth)
    Application.put_env(:hexpm, :kms_auth, {__MODULE__, :auth_headers})

    on_exit(fn ->
      Application.put_env(:hexpm, :kms_auth, original_auth)
      :persistent_term.erase({SigningKey.KMS, @key_version})
    end)

    :ok
  end

  def auth_headers, do: [{"authorization", "Bearer token"}]

  def counting_auth_headers do
    calls = Process.get(:kms_auth_calls) + 1
    Process.put(:kms_auth_calls, calls)
    [{"authorization", "Bearer token #{calls}"}]
  end

  describe "local key" do
    test "is configured from the fixture" do
      assert [{SigningKey.Local, pem}] = SigningKey.registry_keys()
      assert pem == File.read!("test/fixtures/registry_signing_key.pem")
    end

    test "signs with ECDSA P-256 SHA-256 and verifies against its public key" do
      [signing_key] = SigningKey.registry_keys()

      signature = SigningKey.sign(signing_key, "registry bytes")
      public_key = decode_spki(SigningKey.public_key(signing_key))

      assert {{:ECPoint, _point}, {:namedCurve, {1, 2, 840, 10045, 3, 1, 7}}} = public_key
      assert :public_key.verify("registry bytes", :sha256, signature, public_key)
      refute :public_key.verify("other bytes", :sha256, signature, public_key)
    end

    test "converts to a hex_core signing key" do
      [signing_key] = SigningKey.registry_keys()

      assert %{public_key: der, sign: sign} = SigningKey.to_hex_core(signing_key)
      assert der == SigningKey.public_key(signing_key)

      assert :public_key.verify(
               "registry bytes",
               :sha256,
               sign.("registry bytes"),
               decode_spki(der)
             )
    end
  end

  describe "KMS key" do
    setup do
      [{SigningKey.Local, pem}] = SigningKey.registry_keys()
      %{local: pem}
    end

    test "signs the SHA-256 digest of the bytes", %{local: local} do
      signature = SigningKey.Local.sign(local, "registry bytes")
      digest = Base.encode64(:crypto.hash(:sha256, "registry bytes"))

      expect(Hexpm.HTTP.Mock, :post, fn url, headers, body, opts ->
        assert opts == [receive_timeout: 5_000]
        assert url == @kms_url <> ":asymmetricSign"

        assert headers == [
                 {"content-type", "application/json"},
                 {"authorization", "Bearer token"}
               ]

        assert body == %{"digest" => %{"sha256" => digest}}

        {:ok, 200, [{"content-type", "application/json"}],
         %{"name" => @key_version, "signature" => Base.encode64(signature)}}
      end)

      assert SigningKey.sign({SigningKey.KMS, @key_version}, "registry bytes") == signature
    end

    test "fetches the public key as DER SubjectPublicKeyInfo", %{local: local} do
      der = SigningKey.Local.public_key(local)
      pem = :public_key.pem_encode([{:SubjectPublicKeyInfo, der, :not_encrypted}])

      expect(Hexpm.HTTP.Mock, :get, fn url, headers, opts ->
        assert opts == [receive_timeout: 5_000]
        assert url == @kms_url <> "/publicKey"
        assert headers == [{"authorization", "Bearer token"}]

        {:ok, 200, [{"content-type", "application/json"}],
         %{"pem" => pem, "algorithm" => "EC_SIGN_P256_SHA256"}}
      end)

      assert SigningKey.public_key({SigningKey.KMS, @key_version}) == der
    end

    test "converts to a hex_core signing key that signs through KMS", %{local: local} do
      der = SigningKey.Local.public_key(local)
      pem = :public_key.pem_encode([{:SubjectPublicKeyInfo, der, :not_encrypted}])
      signature = SigningKey.Local.sign(local, "registry bytes")

      expect(Hexpm.HTTP.Mock, :get, fn _url, _headers, _opts ->
        {:ok, 200, [], %{"pem" => pem, "algorithm" => "EC_SIGN_P256_SHA256"}}
      end)

      expect(Hexpm.HTTP.Mock, :post, fn _url, _headers, _body, _opts ->
        {:ok, 200, [], %{"signature" => Base.encode64(signature)}}
      end)

      assert %{public_key: ^der, sign: sign} =
               SigningKey.to_hex_core({SigningKey.KMS, @key_version})

      assert sign.("registry bytes") == signature
    end

    test "fetches the public key once", %{local: local} do
      der = SigningKey.Local.public_key(local)
      pem = :public_key.pem_encode([{:SubjectPublicKeyInfo, der, :not_encrypted}])

      expect(Hexpm.HTTP.Mock, :get, 1, fn _url, _headers, _opts ->
        {:ok, 200, [], %{"pem" => pem, "algorithm" => "EC_SIGN_P256_SHA256"}}
      end)

      assert SigningKey.public_key({SigningKey.KMS, @key_version}) == der
      assert SigningKey.public_key({SigningKey.KMS, @key_version}) == der
    end

    test "raises when the key isn't ECDSA P-256 with SHA-256", %{local: local} do
      der = SigningKey.Local.public_key(local)
      pem = :public_key.pem_encode([{:SubjectPublicKeyInfo, der, :not_encrypted}])

      expect(Hexpm.HTTP.Mock, :get, fn _url, _headers, _opts ->
        {:ok, 200, [], %{"pem" => pem, "algorithm" => "RSA_SIGN_PKCS1_2048_SHA256"}}
      end)

      message =
        "KMS key #{@key_version} has algorithm RSA_SIGN_PKCS1_2048_SHA256, " <>
          "expected EC_SIGN_P256_SHA256"

      assert_raise RuntimeError, message, fn ->
        SigningKey.public_key({SigningKey.KMS, @key_version})
      end
    end

    test "fetches the token again when a request is retried" do
      test = self()
      Application.put_env(:hexpm, :kms_auth, {__MODULE__, :counting_auth_headers})
      Process.put(:kms_auth_calls, 0)

      expect(Hexpm.HTTP.Mock, :post, 2, fn _url, headers, _body, _opts ->
        send(test, {:authorization, List.keyfind(headers, "authorization", 0)})

        case Process.get(:kms_auth_calls) do
          1 -> {:ok, 503, [], %{}}
          2 -> {:ok, 200, [], %{"signature" => Base.encode64("signature")}}
        end
      end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert SigningKey.sign({SigningKey.KMS, @key_version}, "registry bytes") == "signature"
        end)

      assert log =~ "status 503"
      assert_received {:authorization, {"authorization", "Bearer token 1"}}
      assert_received {:authorization, {"authorization", "Bearer token 2"}}
    end

    test "a registry file isn't built with a signature that doesn't verify", %{local: local} do
      der = SigningKey.Local.public_key(local)
      pem = :public_key.pem_encode([{:SubjectPublicKeyInfo, der, :not_encrypted}])
      other = :public_key.generate_key({:namedCurve, :secp256r1})
      original = Application.get_env(:hexpm, :registry_signing_keys)
      Application.put_env(:hexpm, :registry_signing_keys, [{SigningKey.KMS, @key_version}])
      on_exit(fn -> Application.put_env(:hexpm, :registry_signing_keys, original) end)

      expect(Hexpm.HTTP.Mock, :get, fn _url, _headers, _opts ->
        {:ok, 200, [], %{"pem" => pem, "algorithm" => "EC_SIGN_P256_SHA256"}}
      end)

      expect(Hexpm.HTTP.Mock, :post, fn _url, _headers, %{"digest" => _digest}, _opts ->
        signature = :public_key.sign("other bytes", :sha256, other)
        {:ok, 200, [], %{"signature" => Base.encode64(signature)}}
      end)

      payload = :hex_registry.encode_names(%{repository: "hexpm", packages: []})
      key_id = :crypto.hash(:sha256, der)

      error =
        assert_raise ErlangError, fn ->
          Hexpm.Repository.Storage.sign_and_gzip(payload, :names)
        end

      assert error.original == {:bad_signature, key_id}
    end

    test "raises on an error status" do
      expect(Hexpm.HTTP.Mock, :post, fn _url, _headers, _body, _opts ->
        {:ok, 403, [], %{"error" => %{"code" => 403, "status" => "PERMISSION_DENIED"}}}
      end)

      assert_raise RuntimeError, "KMS POST #{@kms_url}:asymmetricSign returned status 403", fn ->
        SigningKey.sign({SigningKey.KMS, @key_version}, "registry bytes")
      end

      expect(Hexpm.HTTP.Mock, :get, fn _url, _headers, _opts ->
        {:ok, 404, [], %{"error" => %{"code" => 404, "status" => "NOT_FOUND"}}}
      end)

      assert_raise RuntimeError, "KMS GET #{@kms_url}/publicKey returned status 404", fn ->
        SigningKey.public_key({SigningKey.KMS, @key_version})
      end
    end
  end

  defp decode_spki(der) do
    :public_key.pem_entry_decode({:SubjectPublicKeyInfo, der, :not_encrypted})
  end
end
