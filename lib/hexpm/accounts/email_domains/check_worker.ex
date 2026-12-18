defmodule Hexpm.Accounts.EmailDomains.CheckWorker do
  use Oban.Worker,
    queue: :periodic,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  alias Hexpm.Accounts.EmailDomains
  alias Hexpm.CronMonitor

  require Logger

  @monitor_slug "hexpm-email-domains"
  @monitor_schedule "30 3 * * *"

  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(60)

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    if Hexpm.Repo.write_mode?() do
      CronMonitor.run(@monitor_slug, @monitor_schedule, &check/0)
    else
      :ok
    end
  end

  defp check() do
    with {:ok, counts} <- EmailDomains.check_all() do
      blocked = EmailDomains.blocked_primary_counts()

      Logger.info(
        "[email_domains] Checked #{counts.checked} hosts, #{counts.failed} lookups failed, " <>
          "#{counts.deferred} deferred to the next run; " <>
          "#{blocked.emails} primary addresses on #{blocked.hosts} hosts would be blocked"
      )

      :ok
    end
  end
end
