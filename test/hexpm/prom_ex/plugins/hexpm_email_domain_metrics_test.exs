defmodule Hexpm.PromEx.Plugins.HexpmEmailDomainMetricsTest do
  use Hexpm.DataCase, async: true

  import ExUnit.CaptureLog

  alias Hexpm.PromEx.Plugins.Hexpm, as: Plugin

  setup do
    ref = make_ref()
    parent = self()

    :telemetry.attach(
      {__MODULE__, ref},
      [:hexpm, :email_domains, :coverage],
      fn _event, measurements, _metadata, _config -> send(parent, {ref, measurements}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach({__MODULE__, ref}) end)
    %{ref: ref}
  end

  test "emits the email domain coverage", %{ref: ref} do
    insert(:email_domain, host: "example.com")

    assert :ok = Plugin.execute_email_domain_metrics()

    assert_receive {^ref, %{never_checked: 1, overdue: 0, lapsed: 0, blocked_primary_emails: 0}}
  end

  test "skips the reading when the database cannot be read", %{ref: ref} do
    parent = self()

    log =
      capture_log(fn ->
        spawn(fn -> send(parent, {:result, Plugin.execute_email_domain_metrics()}) end)
        assert_receive {:result, :ok}, 5_000
      end)

    assert log =~ "email domain metrics skipped"
    refute_received {^ref, _}
  end
end
