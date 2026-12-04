defmodule Hexpm.PromEx.Plugins.HexpmKeyListMetricsTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Hexpm.PromEx.Plugins.Hexpm, as: Plugin

  setup do
    ref = make_ref()
    parent = self()

    :telemetry.attach(
      {__MODULE__, ref},
      [:hexpm, :registry, :key_list],
      fn _event, measurements, metadata, _config ->
        send(parent, {ref, measurements, metadata})
      end,
      nil
    )

    :telemetry.attach_many(
      {__MODULE__, ref, :status},
      [
        [:hexpm, :registry, :key_list, :read],
        [:hexpm, :registry, :signing_keys],
        [:hexpm, :registry, :signing_keys, :configured]
      ],
      fn event, measurements, metadata, _config ->
        send(parent, {ref, List.last(event), measurements, metadata})
      end,
      nil
    )

    on_exit(fn ->
      :telemetry.detach({__MODULE__, ref})
      :telemetry.detach({__MODULE__, ref, :status})
      Hexpm.Store.delete(:repo_bucket, "keys/signing")
      Hexpm.Store.delete(:repo_bucket, "keys/intermediate")
    end)

    %{ref: ref, key: :public_key.generate_key({:namedCurve, :secp256r1})}
  end

  defmodule UnreachableStore do
    def get(_bucket, _key, _opts), do: raise("GCS GET returned status 503")
  end

  defmodule UnreachableKey do
    @behaviour Hexpm.Repository.SigningKey
    def sign(_key, _bytes), do: raise("KMS POST failed")
    def public_key(_key), do: raise("KMS GET failed")
  end

  defp put_env(key, value) do
    original = Application.get_env(:hexpm, key)
    Application.put_env(:hexpm, key, value)
    on_exit(fn -> Application.put_env(:hexpm, key, original) end)
  end

  defp active_key(key) do
    %{
      algorithm: :KEY_ALGORITHM_ECDSA_P256_SHA256,
      public_key: :hex_registry.public_key_der(key),
      status: :KEY_ACTIVE
    }
  end

  test "emits the expiry of each published list", %{ref: ref, key: key} do
    signing =
      :hex_registry.build_signing_keys(
        %{version: 3, expires_at: 1_800_000_000, signing_keys: [active_key(key)]},
        [key]
      )

    intermediate =
      :hex_registry.build_intermediate_keys(
        %{
          version: 1,
          expires_at: 1_900_000_000,
          intermediate_keys: [active_key(key)],
          root_keys: [active_key(key)]
        },
        [key]
      )

    Hexpm.Store.put(:repo_bucket, "keys/signing", signing, [])
    Hexpm.Store.put(:repo_bucket, "keys/intermediate", intermediate, [])

    assert :ok = Plugin.execute_key_list_metrics()

    assert_received {^ref, %{expires_at: 1_800_000_000}, %{list: :signing}}
    assert_received {^ref, %{expires_at: 1_900_000_000}, %{list: :intermediate}}
    assert_received {^ref, :read, %{readable: 1}, %{list: :signing}}
    assert_received {^ref, :read, %{readable: 1}, %{list: :intermediate}}
  end

  test "reads nothing while the application is starting", %{ref: ref} do
    Hexpm.Store.put(:repo_bucket, "keys/signing", "not a list", [])

    log = capture_log(fn -> assert :ok = Plugin.execute_key_list_metrics(false) end)

    assert log == ""
    refute_received {^ref, _, _}
    refute_received {^ref, _, _, _}
  end

  test "gives no reading when the store can't be reached", %{ref: ref} do
    put_env(:repo_bucket, {UnreachableStore, "repo_bucket"})

    log = capture_log(fn -> assert :ok = Plugin.execute_key_list_metrics() end)

    assert log =~ "signing key list metric skipped: GCS GET returned status 503"
    assert log =~ "intermediate key list metric skipped"
    assert_received {^ref, :configured, %{count: 1}, %{}}
    refute_received {^ref, _, _}
    refute_received {^ref, _, _, _}
  end

  test "a list without its required fields isn't readable", %{ref: ref} do
    empty = :zlib.gzip(:hex_pb_signed.encode_msg(%{payload: "", signatures: []}, :SignedKeys))
    Hexpm.Store.put(:repo_bucket, "keys/signing", empty, [])

    assert :ok = Plugin.execute_key_list_metrics()

    assert_received {^ref, :read, %{readable: 0}, %{list: :signing}}
    refute_received {^ref, _, %{list: :signing}}
  end

  test "an unlisted count that needs an unreachable public key is skipped alone", %{
    ref: ref,
    key: key
  } do
    put_env(:registry_signing_keys, [{UnreachableKey, "key"}])

    assert :ok = Plugin.execute_key_list_metrics()
    assert_received {^ref, :signing_keys, %{unlisted: 1}, _}

    signing =
      :hex_registry.build_signing_keys(
        %{version: 1, expires_at: 1_800_000_000, signing_keys: [active_key(key)]},
        [key]
      )

    Hexpm.Store.put(:repo_bucket, "keys/signing", signing, [])
    log = capture_log(fn -> assert :ok = Plugin.execute_key_list_metrics() end)

    assert log =~ "unlisted signing keys metric skipped: KMS GET failed"
    assert_received {^ref, :read, %{readable: 1}, %{list: :signing}}
    assert_received {^ref, %{expires_at: 1_800_000_000}, %{list: :signing}}
    assert_received {^ref, :read, %{readable: 0}, %{list: :intermediate}}
    refute_received {^ref, :signing_keys, _, _}
  end

  test "a list that isn't published has no expiry and isn't readable", %{ref: ref} do
    assert :ok = Plugin.execute_key_list_metrics()
    refute_received {^ref, _, _}
    assert_received {^ref, :read, %{readable: 0}, %{list: :signing}}
    assert_received {^ref, :read, %{readable: 0}, %{list: :intermediate}}
  end

  test "an object that can't be decoded isn't readable", %{ref: ref, key: key} do
    signing =
      :hex_registry.build_signing_keys(
        %{version: 1, expires_at: 1_800_000_000, signing_keys: [active_key(key)]},
        [key]
      )

    Hexpm.Store.put(:repo_bucket, "keys/signing", signing, [])
    Hexpm.Store.put(:repo_bucket, "keys/intermediate", "not a list", [])

    assert :ok = Plugin.execute_key_list_metrics()

    assert_received {^ref, %{expires_at: 1_800_000_000}, %{list: :signing}}
    assert_received {^ref, :read, %{readable: 0}, %{list: :intermediate}}
    refute_received {^ref, _, %{list: :intermediate}}
  end

  test "says whether each list could be read", %{ref: ref, key: key} do
    signing =
      :hex_registry.build_signing_keys(
        %{version: 1, expires_at: 1_800_000_000, signing_keys: [active_key(key)]},
        [key]
      )

    Hexpm.Store.put(:repo_bucket, "keys/signing", signing, [])
    assert :ok = Plugin.execute_key_list_metrics()
    assert_received {^ref, :read, %{readable: 1}, %{list: :signing}}
    assert_received {^ref, :read, %{readable: 0}, %{list: :intermediate}}

    Hexpm.Store.delete(:repo_bucket, "keys/signing")
    Hexpm.Store.put(:repo_bucket, "keys/intermediate", "not a list", [])
    capture_log(fn -> assert :ok = Plugin.execute_key_list_metrics() end)
    assert_received {^ref, :read, %{readable: 0}, %{list: :signing}}
    assert_received {^ref, :read, %{readable: 0}, %{list: :intermediate}}
  end

  test "counts the signing keys that the published list doesn't name as active", %{
    ref: ref,
    key: other
  } do
    [configured] = Hexpm.Repository.SigningKey.registry_keys()

    listed = fn status ->
      %{
        algorithm: :KEY_ALGORITHM_ECDSA_P384_SHA384,
        public_key: Hexpm.Repository.SigningKey.public_key(configured),
        status: status
      }
    end

    publish = fn keys ->
      list = %{version: 1, expires_at: 1_800_000_000, signing_keys: keys}

      Hexpm.Store.put(
        :repo_bucket,
        "keys/signing",
        :hex_registry.build_signing_keys(list, [other]),
        []
      )

      assert :ok = Plugin.execute_key_list_metrics()
    end

    assert :ok = Plugin.execute_key_list_metrics()
    assert_received {^ref, :signing_keys, %{unlisted: 1}, _}

    publish.([active_key(other)])
    assert_received {^ref, :signing_keys, %{unlisted: 1}, _}

    publish.([active_key(other), listed.(:KEY_REVOKED)])
    assert_received {^ref, :signing_keys, %{unlisted: 1}, _}

    publish.([active_key(other), Map.delete(listed.(:KEY_ACTIVE), :algorithm)])
    assert_received {^ref, :signing_keys, %{unlisted: 1}, _}

    publish.([active_key(other), listed.(:KEY_ACTIVE)])
    assert_received {^ref, :signing_keys, %{unlisted: 0}, _}

    put_env(:registry_signing_keys, [])
    Hexpm.Store.delete(:repo_bucket, "keys/signing")
    assert :ok = Plugin.execute_key_list_metrics()
    assert_received {^ref, :signing_keys, %{unlisted: 0}, _}
  end

  test "counts the configured signing keys", %{ref: ref} do
    assert :ok = Plugin.execute_key_list_metrics()
    assert_received {^ref, :configured, %{count: 1}, %{}}

    put_env(:registry_signing_keys, [])
    assert :ok = Plugin.execute_key_list_metrics()
    assert_received {^ref, :configured, %{count: 0}, %{}}
  end

  test "exports the configured signing key count to Prometheus" do
    [polling] =
      Enum.filter(
        Plugin.polling_metrics(otp_app: :hexpm),
        &(&1.group_name == :hexpm_registry_key_list_polling_metrics)
      )

    start_supervised!(PromEx.Storage.Core.child_spec(__MODULE__.Metrics, polling.metrics))
    put_env(:registry_signing_keys, [])
    assert :ok = Plugin.execute_key_list_metrics()

    samples =
      __MODULE__.Metrics
      |> PromEx.Storage.Core.scrape()
      |> String.split("\n", trim: true)

    assert "hexpm_registry_signing_keys_configured 0" in samples
  end
end
