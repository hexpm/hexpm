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

    on_exit(fn ->
      :telemetry.detach({__MODULE__, ref})
      Hexpm.Store.delete(:repo_bucket, "keys/signing")
      Hexpm.Store.delete(:repo_bucket, "keys/intermediate")
    end)

    %{ref: ref, key: :public_key.generate_key({:namedCurve, :secp256r1})}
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
  end

  test "reads nothing while the application is starting", %{ref: ref} do
    Hexpm.Store.put(:repo_bucket, "keys/signing", "not a list", [])

    log = capture_log(fn -> assert :ok = Plugin.execute_key_list_metrics(false) end)

    assert log == ""
    refute_received {^ref, _, _}
  end

  test "emits nothing for a list that isn't published", %{ref: ref} do
    assert :ok = Plugin.execute_key_list_metrics()
    refute_received {^ref, _, _}
  end

  test "skips a list that can't be decoded", %{ref: ref, key: key} do
    signing =
      :hex_registry.build_signing_keys(
        %{version: 1, expires_at: 1_800_000_000, signing_keys: [active_key(key)]},
        [key]
      )

    Hexpm.Store.put(:repo_bucket, "keys/signing", signing, [])
    Hexpm.Store.put(:repo_bucket, "keys/intermediate", "not a list", [])

    log = capture_log(fn -> assert :ok = Plugin.execute_key_list_metrics() end)

    assert log =~ "intermediate key list metric skipped"
    assert_received {^ref, %{expires_at: 1_800_000_000}, %{list: :signing}}
    refute_received {^ref, _, %{list: :intermediate}}
  end
end
