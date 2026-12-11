defmodule Hexpm.Accounts.OrganizationDeletionsTest do
  use Hexpm.DataCase, async: false
  use Oban.Testing, repo: Hexpm.RepoBase

  alias Hexpm.Accounts.{Organization, OrganizationDeletions, Organizations}
  alias Hexpm.Emails.OutboxEntry

  @day 24 * 60 * 60

  setup :verify_on_exit!

  setup do
    Mox.set_mox_global()
    stub(Hexpm.Billing.Mock, :get, fn _organization, _opts -> nil end)
    :ok
  end

  defp days_ago(days), do: DateTime.add(DateTime.utc_now(), -days * @day, :second)
  defp days_from_now(days), do: DateTime.add(DateTime.utc_now(), days * @day, :second)

  # An inactive organization with a package in its repository, which is what
  # makes it schedulable.
  defp inactive_organization(attrs) do
    organization = empty_inactive_organization(attrs)
    repository = insert(:repository, name: organization.name, organization: organization)
    insert(:package, repository_id: repository.id)
    organization
  end

  defp empty_inactive_organization(attrs) do
    attrs =
      Keyword.merge(
        [billing_active: false, trial_end: days_ago(400), billing_inactive_since: days_ago(100)],
        attrs
      )

    insert(:organization, attrs)
  end

  defp insert_policy(organization) do
    Repo.insert!(%Hexpm.Repository.Policy{
      name: "internal",
      visibility: "private",
      organization_id: organization.id
    })
  end

  defp packages?(organization) do
    Repo.exists?(
      from(p in Hexpm.Repository.Package,
        join: r in assoc(p, :repository),
        where: r.organization_id == ^organization.id
      )
    )
  end

  defp with_admin(organization) do
    user = insert(:user)
    insert(:organization_user, organization: organization, user: user, role: "admin")
    email = hd(user.emails).email
    {organization, email}
  end

  defp entries(), do: Repo.all(from(e in OutboxEntry, order_by: e.id))

  describe "the organization_deletions switch" do
    test "off does nothing" do
      organization =
        inactive_organization(
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days", "1_days"]
        )

      unscheduled = inactive_organization(billing_inactive_since: days_ago(10))
      app_env(:hexpm, :organization_deletions, :off)

      assert :off = OrganizationDeletions.run()
      assert Organizations.get(organization.name)
      refute Organizations.get(unscheduled.name).deletion_scheduled_at
      assert entries() == []
    end

    test "report posts what a run would do and writes, emails and deletes nothing" do
      {unscheduled, _email} =
        inactive_organization(billing_inactive_since: days_ago(10)) |> with_admin()

      due =
        inactive_organization(
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days", "1_days"]
        )

      app_env(:hexpm, :organization_deletions, :report)
      app_env(:hexpm, :slack_webhook_url, "https://hooks.slack.test/T/B/x")
      unscheduled_name = unscheduled.name
      due_name = due.name

      expect(Hexpm.HTTP.Mock, :post, fn _url, _headers, %{text: text} ->
        assert text =~ "report only: 1 would be scheduled, the first (#{unscheduled_name}) on"
        assert text =~ "1 would be deleted today: #{due_name}"
        {:ok, 200, [], "ok"}
      end)

      assert %{would_schedule: [{^unscheduled_name, _at}], would_delete: [^due_name]} =
               OrganizationDeletions.run()

      refute Organizations.get(unscheduled_name).deletion_scheduled_at
      assert packages?(due)
      assert entries() == []
      assert all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker) == []
    end
  end

  describe "schedule" do
    test "schedules 90 days after billing stopped and tells the admins" do
      {organization, email} =
        inactive_organization(billing_inactive_since: days_ago(10)) |> with_admin()

      assert %{scheduled: [name]} = OrganizationDeletions.run()
      assert name == organization.name

      organization = Organizations.get(name)

      assert DateTime.diff(organization.deletion_scheduled_at, days_from_now(80), :second)
             |> abs() < 60

      assert organization.deletion_notices == ["scheduled"]

      assert [entry] = entries()
      assert entry.type == "organization_data_deletion_scheduled"
      assert entry.recipients == [email]
      assert entry.subject =~ "The packages of the #{name} organization will be deleted on"
    end

    test "leaves an organization with nothing to delete alone" do
      empty = empty_inactive_organization(billing_inactive_since: days_ago(10))
      assert %{scheduled: []} = OrganizationDeletions.run()
      refute Organizations.get(empty.name).deletion_scheduled_at
      assert entries() == []
    end

    test "schedules an organization that only has policies" do
      organization = empty_inactive_organization(billing_inactive_since: days_ago(10))
      insert_policy(organization)
      name = organization.name
      assert %{scheduled: [^name]} = OrganizationDeletions.run()
    end

    test "counts from the end of the trial when that is later" do
      organization =
        inactive_organization(billing_inactive_since: days_ago(50), trial_end: days_ago(1))

      OrganizationDeletions.run()

      scheduled_at = Organizations.get(organization.name).deletion_scheduled_at
      assert DateTime.diff(scheduled_at, days_from_now(89), :second) |> abs() < 60
    end

    test "leaves active, comped, trialing and public organizations alone" do
      active = insert(:organization, billing_active: true, billing_inactive_since: days_ago(100))
      comped = inactive_organization(billing_override: true)
      trialing = inactive_organization(trial_end: days_from_now(5))

      assert %{scheduled: []} = OrganizationDeletions.run()

      for organization <- [active, comped, trialing] do
        refute Organizations.get(organization.name).deletion_scheduled_at
      end

      refute Repo.get!(Organization, 1).deletion_scheduled_at
    end

    test "counts an organization that never had billing from the end of its trial" do
      {organization, _email} =
        inactive_organization(billing_inactive_since: nil, trial_end: days_ago(10))
        |> with_admin()

      name = organization.name
      assert %{scheduled: [^name]} = OrganizationDeletions.run()

      scheduled_at = Organizations.get(name).deletion_scheduled_at
      assert DateTime.diff(scheduled_at, days_from_now(80), :second) |> abs() < 60

      # Nothing about it looks like billing coming back, so the next run
      # keeps the schedule.
      assert %{cleared: []} = OrganizationDeletions.run()
      assert Organizations.get(name).deletion_scheduled_at == scheduled_at
    end

    test "counts an organization that never started a trial from its creation" do
      organization =
        empty_inactive_organization(
          billing_inactive_since: nil,
          trial_end: nil,
          inserted_at: days_ago(10)
        )

      insert_policy(organization)
      name = organization.name
      assert %{scheduled: [^name]} = OrganizationDeletions.run()

      scheduled_at = Organizations.get(name).deletion_scheduled_at
      assert DateTime.diff(scheduled_at, days_from_now(80), :second) |> abs() < 60
    end

    test "posts one Slack message for the run" do
      for _ <- 1..3, do: inactive_organization(billing_inactive_since: days_ago(10))
      app_env(:hexpm, :slack_webhook_url, "https://hooks.slack.test/T/B/x")

      expect(Hexpm.HTTP.Mock, :post, fn _url, _headers, %{text: text} ->
        assert text =~ "3 organization(s) scheduled for data deletion, the first ("
        {:ok, 200, [], "ok"}
      end)

      assert %{scheduled: [_, _, _]} = OrganizationDeletions.run()
    end

    test "schedules once" do
      inactive_organization(billing_inactive_since: days_ago(10)) |> with_admin()
      assert %{scheduled: [_]} = OrganizationDeletions.run()
      assert %{scheduled: []} = OrganizationDeletions.run()
      assert length(entries()) == 1
    end

    test "gives an organization overdue when scheduled a week of notice" do
      {organization, _email} =
        inactive_organization(billing_inactive_since: days_ago(100)) |> with_admin()

      name = organization.name

      assert %{scheduled: [^name], reminded: [{^name, "7_days"}], deleted: []} =
               OrganizationDeletions.run()

      scheduled_at = Organizations.get(name).deletion_scheduled_at
      assert DateTime.diff(scheduled_at, days_from_now(7), :second) |> abs() < 60

      assert [
               %{type: "organization_data_deletion_scheduled"},
               %{type: "organization_data_deletion_reminder"}
             ] =
               entries()
    end
  end

  describe "remind" do
    test "reminds a week and a day before, once each" do
      {organization, email} =
        inactive_organization(
          deletion_scheduled_at: days_from_now(6),
          deletion_notices: ["scheduled"]
        )
        |> with_admin()

      assert %{reminded: [{name, "7_days"}]} = OrganizationDeletions.run()
      assert name == organization.name
      assert Organizations.get(name).deletion_notices == ["scheduled", "7_days"]

      assert [%{type: "organization_data_deletion_reminder", recipients: [^email]} = entry] =
               entries()

      assert entry.subject =~ "will be deleted in 7 days"

      assert %{reminded: []} = OrganizationDeletions.run()

      from(o in Organization, where: o.id == ^organization.id)
      |> Repo.update_all(
        set: [deletion_scheduled_at: DateTime.add(DateTime.utc_now(), 3600, :second)]
      )

      assert %{reminded: [{^name, "1_days"}]} = OrganizationDeletions.run()
      assert [_, entry] = entries()
      assert entry.subject =~ "will be deleted tomorrow"
    end

    test "records no notice when its email cannot be queued" do
      {organization, _email} =
        inactive_organization(
          deletion_scheduled_at: days_from_now(1),
          deletion_notices: ["scheduled", "7_days"]
        )
        |> with_admin()

      app_env(:hexpm, :email_base_url, "http://[")

      assert_raise URI.Error, fn -> OrganizationDeletions.run() end

      assert Organizations.get(organization.name).deletion_notices == ["scheduled", "7_days"]
      assert entries() == []
    end

    test "does not remind before the week" do
      inactive_organization(
        deletion_scheduled_at: days_from_now(8),
        deletion_notices: ["scheduled"]
      )

      assert %{reminded: []} = OrganizationDeletions.run()
      assert entries() == []
    end
  end

  describe "clear" do
    test "clears the schedule when billing is active again or comped" do
      active =
        inactive_organization(
          billing_active: true,
          deletion_scheduled_at: days_from_now(3),
          deletion_notices: ["scheduled"]
        )

      comped =
        inactive_organization(
          billing_override: true,
          deletion_scheduled_at: days_from_now(3),
          deletion_notices: ["scheduled"]
        )

      assert %{cleared: cleared} = OrganizationDeletions.run()
      assert Enum.sort(cleared) == Enum.sort([active.name, comped.name])

      for organization <- [active, comped] do
        organization = Organizations.get(organization.name)
        refute organization.deletion_scheduled_at
        assert organization.deletion_notices == []
      end
    end
  end

  describe "delete" do
    test "deletes the data on the day, keeps the organization and tells the admins" do
      repository = insert(:repository)
      organization = repository.organization
      package = insert(:package, repository_id: repository.id)
      insert(:release, package: package)
      insert_policy(organization)

      from(o in Organization, where: o.id == ^organization.id)
      |> Repo.update_all(
        set: [
          billing_active: false,
          trial_end: days_ago(400),
          billing_inactive_since: days_ago(100),
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days", "1_days"]
        ]
      )

      {_organization, email} = with_admin(organization)
      name = organization.name
      Hexpm.Store.Memory.written_at(~U[2026-01-01 00:00:00Z])
      Hexpm.Store.put(:repo_bucket, "repos/#{name}/tarballs/pkg-1.0.0.tar", "TARBALL", [])

      assert %{deleted: [{^name, :ok}]} = OrganizationDeletions.run()

      for job <- all_enqueued(worker: Hexpm.Accounts.OrganizationDataWorker) do
        assert :ok = perform_job(Hexpm.Accounts.OrganizationDataWorker, job.args)
      end

      organization = Organizations.get(name)
      assert organization
      refute organization.deletion_scheduled_at
      assert organization.deletion_notices == []
      assert Repo.get_by(Hexpm.Repository.Repository, organization_id: organization.id)
      refute packages?(organization)

      refute Repo.exists?(
               from(p in Hexpm.Repository.Policy, where: p.organization_id == ^organization.id)
             )

      refute Repo.exists?(Hexpm.Accounts.ReservedUsername.by_name(name))

      assert Repo.get_by(Hexpm.Accounts.AuditLog,
               action: "organization.delete_data",
               organization_id: organization.id
             )

      assert %{user_id: nil, user_agent: "SYSTEM", status: "ok"} =
               Repo.get_by!(Hexpm.AdminTasks.AuditLog, action: "delete_organization_data")

      assert Hexpm.Store.list(:repo_bucket, "repos/#{name}/") |> Enum.to_list() == []
      assert Hexpm.Store.get(:deletions_bucket, "organizations/#{name}", [])
      assert [%{type: "organization_data_deleted", recipients: [^email]}] = entries()

      # With nothing left, the next run doesn't schedule it again.
      assert %{scheduled: [], deleted: []} = OrganizationDeletions.run()
    end

    test "deletes at most five per run, oldest schedule first" do
      organizations =
        for days <- 1..7 do
          inactive_organization(
            deletion_scheduled_at: days_ago(days),
            deletion_notices: ["scheduled", "7_days", "1_days"]
          )
        end

      assert %{deleted: deleted} = OrganizationDeletions.run()
      assert length(deleted) == 5

      [first, second | _rest] = organizations
      assert packages?(first)
      assert packages?(second)
      refute packages?(List.last(organizations))
    end

    test "skips and clears an organization whose subscription is live" do
      organization =
        inactive_organization(
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days", "1_days"]
        )

      name = organization.name

      stub(Hexpm.Billing.Mock, :get, fn ^name, _opts ->
        %{"subscription" => %{"status" => "active"}}
      end)

      expect(Hexpm.Billing.Mock, :cancel, 0, fn _name ->
        flunk("cancelled a live subscription")
      end)

      assert %{deleted: [{^name, {:skipped, :billing_live}}]} = OrganizationDeletions.run()

      organization = Organizations.get(name)
      assert packages?(organization)
      refute organization.deletion_scheduled_at
    end

    test "skips an organization when the billing service is unreachable" do
      organization =
        inactive_organization(
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days", "1_days"]
        )

      name = organization.name

      stub(Hexpm.Billing.Mock, :get, fn ^name, _opts -> raise "billing down" end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert %{deleted: [{^name, {:error, %RuntimeError{}}}]} = OrganizationDeletions.run()
        end)

      assert log =~ "Organization data deletion failed"
      assert log =~ "billing down"
      assert Organizations.get(name).deletion_scheduled_at
    end

    test "does not delete before the day, without the last reminder, or with billing back" do
      notices = ["scheduled", "7_days", "1_days"]

      pending =
        inactive_organization(deletion_scheduled_at: days_from_now(1), deletion_notices: notices)

      unreminded =
        inactive_organization(
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days"]
        )

      back =
        inactive_organization(
          billing_active: true,
          deletion_scheduled_at: days_ago(1),
          deletion_notices: notices
        )

      assert %{deleted: []} = OrganizationDeletions.run()
      assert packages?(pending)
      assert packages?(unreminded)
      assert packages?(back)
    end

    test "does not delete in the run that sent the last reminder" do
      {organization, _email} =
        inactive_organization(
          deletion_scheduled_at: days_ago(1),
          deletion_notices: ["scheduled", "7_days"]
        )
        |> with_admin()

      name = organization.name
      assert %{reminded: [{^name, "1_days"}], deleted: []} = OrganizationDeletions.run()
      assert %{reminded: [], deleted: [{^name, :ok}]} = OrganizationDeletions.run()
    end
  end

  describe "telemetry" do
    test "a run reports how many organizations each step took" do
      ref = make_ref()
      parent = self()

      :telemetry.attach(
        {__MODULE__, ref},
        [:hexpm, :organization_deletions, :run],
        fn _event, measurements, _metadata, _config -> send(parent, {ref, measurements}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach({__MODULE__, ref}) end)

      inactive_organization(billing_inactive_since: days_ago(10))

      inactive_organization(
        deletion_scheduled_at: days_ago(1),
        deletion_notices: ["scheduled", "7_days", "1_days"]
      )

      OrganizationDeletions.run()

      assert_receive {^ref,
                      %{
                        cleared: 0,
                        scheduled: 1,
                        reminded: 0,
                        deleted: 1,
                        skipped: 0,
                        failed: 0
                      }}
    end

    test "state_counts/0 counts organizations with and without billing and the scheduled ones" do
      insert(:organization, billing_active: true)
      inactive_organization(billing_override: true)
      inactive_organization(trial_end: days_from_now(5))
      inactive_organization([])
      inactive_organization(billing_inactive_since: nil, trial_end: nil)
      inactive_organization(deletion_scheduled_at: days_from_now(3))

      assert OrganizationDeletions.state_counts() == %{active: 3, inactive: 3, scheduled: 1}
    end
  end

  describe "Worker" do
    test "runs under the cron monitor" do
      app_env(:hexpm, :sentry_impl, Hexpm.CronMonitor.SentryMock)
      expect(Hexpm.CronMonitor.SentryMock, :capture_check_in, fn _opts -> {:ok, "id"} end)

      expect(Hexpm.CronMonitor.SentryMock, :capture_check_in, fn opts ->
        assert opts[:status] == :ok
        {:ok, "id"}
      end)

      assert :ok = perform_job(OrganizationDeletions.Worker, %{})
    end
  end
end
