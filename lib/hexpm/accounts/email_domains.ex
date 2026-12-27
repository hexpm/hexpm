defmodule Hexpm.Accounts.EmailDomains do
  @moduledoc """
  Tracks whether the domains of users' email addresses are still registered.

  When a domain lapses, whoever registers it next receives its mail.
  `check_all/1` records when each domain was seen lapsed or registered, and
  `EmailDomain.blocked_emails/0` compares that with when each address was last
  verified.
  """

  use Hexpm.Context

  alias Hexpm.Accounts.EmailDomains.{RDAP, Resolver}
  alias Hexpm.Emails.Outbox

  require EmailDomain
  require Logger

  # Runs start on a daily cron, so a domain stamped by yesterday's run is a few
  # seconds short of a day old when today's starts. The margin keeps it due.
  @run_margin 60 * 60
  @daily 24 * 60 * 60 - @run_margin
  @weekly 7 * 24 * 60 * 60 - @run_margin
  @expiry_window 7 * 24 * 60 * 60

  # Registries throttle RDAP queries from one address, so each server gets one
  # query at a time with a pause between them, and at most this many per run.
  # A run's lookups beyond that stay due for the next run.
  @rdap_interval 1_000
  @rdap_lookups_per_run 600
  @rdap_timeout 30_000
  @dns_concurrency 5
  @dns_timeout 5_000
  @group_concurrency 10

  @doc """
  The registrable domain of a mail host, `example.co.uk` for
  `mail.example.co.uk`, or nil when the host isn't under a public suffix.
  """
  def registrable_domain(host) do
    case Domainatrex.parse(host) do
      {:ok, %{domain: domain, tld: tld}} when domain != "" -> domain <> "." <> tld
      _ -> nil
    end
  end

  @doc """
  Adds the hosts of newly verified addresses and checks every domain that is due.
  """
  def check_all(now \\ DateTime.utc_now()) do
    with {:ok, servers} <- RDAP.servers() do
      insert_missing_hosts(now)

      counts =
        now
        |> due()
        |> plan(servers)
        |> Task.async_stream(&check_group(&1, now),
          max_concurrency: @group_concurrency,
          ordered: false,
          timeout: :infinity
        )
        |> Enum.reduce(%{checked: 0, failed: 0, deferred: 0}, fn {:ok, counts}, acc ->
          Map.merge(acc, counts, fn _key, a, b -> a + b end)
        end)

      {:ok, counts}
    end
  end

  @doc """
  The ids of the given addresses that are blocked.
  """
  def blocked_ids(emails) do
    ids = Enum.map(emails, & &1.id)

    from(email in EmailDomain.blocked_emails(), where: email.id in ^ids, select: email.id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Tells each owner of a blocked address, at their other verified addresses
  that aren't blocked. Owners without one see it on the dashboard instead.
  """
  def notify_blocked(emails) do
    emails
    |> Repo.preload(user: :emails)
    |> Enum.group_by(& &1.user_id)
    |> Enum.each(fn {user_id, [%{user: user} | _] = blocked} ->
      blocked_ids = blocked_ids(user.emails)

      recipients =
        for email <- user.emails,
            Email.verified?(email),
            not MapSet.member?(blocked_ids, email.id),
            do: %{email | user: user}

      if recipients != [] do
        user
        |> Emails.email_domain_lapsed(blocked, recipients)
        |> Outbox.enqueue!(
          category: "email_domain_lapsed",
          group_key: "email-domain-lapsed:#{user_id}",
          scope_key: "user:#{user_id}"
        )
      end
    end)
  end

  @doc """
  How well the checks keep up: hosts never checked, hosts checked before that
  were already due a day ago and haven't been checked since, and hosts seen
  lapsed. Each count reads only email_domains.
  """
  def coverage_counts(now \\ DateTime.utc_now()) do
    overdue =
      from(domain in due_query(DateTime.add(now, -1, :day)),
        where: not is_nil(domain.last_checked_at)
      )

    %{
      never_checked:
        Repo.aggregate(from(domain in EmailDomain, where: is_nil(domain.last_checked_at)), :count),
      overdue: Repo.aggregate(overdue, :count),
      lapsed:
        Repo.aggregate(from(domain in EmailDomain, where: not is_nil(domain.lapsed_at)), :count)
    }
  end

  # The hosts of addresses verified since a day before the last run started,
  # read through the index on verified_at: a sequential scan of emails fires
  # PostgresAccountTableSequentialScan. The day covers a verification stamped
  # before a run read the table and committed after it. The first run reads
  # them all.
  defp insert_missing_hosts(now) do
    since = Repo.one(from(domain in EmailDomain, select: max(domain.last_checked_at)))

    hosts =
      from(email in Email,
        join: user in assoc(email, :user),
        where: is_nil(user.organization_id) and not is_nil(email.verified_at),
        distinct: true,
        select: %{
          host: EmailDomain.host(email.email),
          inserted_at: type(^now, :utc_datetime_usec),
          updated_at: type(^now, :utc_datetime_usec)
        }
      )

    hosts =
      if since do
        from(email in hosts, where: email.verified_at >= ^DateTime.add(since, -1, :day))
      else
        hosts
      end

    Repo.insert_all(EmailDomain, hosts, on_conflict: :nothing, conflict_target: :host)
  end

  # The domains due daily come first, never checked ones among them, since those
  # past a server's per-run limit wait a day.
  defp due(now) do
    expiring = DateTime.add(now, @expiry_window, :second)

    Repo.all(
      from(domain in due_query(now),
        order_by: [
          desc: is_nil(domain.expires_at) or domain.expires_at < ^expiring,
          asc_nulls_first: domain.last_checked_at,
          asc: domain.id
        ]
      )
    )
  end

  defp due_query(now) do
    daily = DateTime.add(now, -@daily, :second)
    weekly = DateTime.add(now, -@weekly, :second)
    expiring = DateTime.add(now, @expiry_window, :second)

    from(domain in EmailDomain,
      where:
        is_nil(domain.last_checked_at) or domain.last_checked_at < ^weekly or
          (domain.last_checked_at < ^daily and
             (is_nil(domain.expires_at) or domain.expires_at < ^expiring))
    )
  end

  # One lookup per registrable domain, in the order `due/1` returns them,
  # grouped by where the lookup goes. RDAP lookups are grouped by host, since a
  # registry serves several TLDs from different paths on one host.
  defp plan(domains, servers) do
    rows = Enum.group_by(domains, &registrable_domain(&1.host))

    domains
    |> Enum.map(&registrable_domain(&1.host))
    |> Enum.uniq()
    |> Enum.map(&lookup(&1, Map.fetch!(rows, &1), servers))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp lookup(nil, rows, _servers), do: {:none, {nil, rows}}

  defp lookup(registrable, rows, servers) do
    tld = registrable |> String.split(".") |> List.last()

    case Map.fetch(servers, tld) do
      {:ok, server} -> {{:rdap, URI.parse(server).host}, {registrable, rows, server}}
      :error -> {:dns, {registrable, rows}}
    end
  end

  defp check_group({:none, lookups}, now) do
    ids = for {_registrable, rows} <- lookups, row <- rows, do: row.id
    update(ids, last_checked_at: now)
    %{checked: length(ids), failed: 0}
  end

  defp check_group({{:rdap, host}, lookups}, now) do
    {lookups, deferred} = Enum.split(lookups, rdap_lookups_per_run())

    lookups
    |> Stream.with_index()
    |> Task.async_stream(
      fn {{registrable, rows, server}, index} ->
        if index > 0, do: Process.sleep(rdap_interval())
        {rows, rdap_lookup(server, registrable)}
      end,
      max_concurrency: 1,
      timeout: @rdap_timeout,
      on_timeout: :kill_task
    )
    |> Stream.with_index(1)
    |> Enum.reduce_while(%{checked: 0, failed: 0, deferred: length(deferred)}, fn
      {{:ok, {_rows, :rate_limited}}, done}, acc ->
        Logger.warning("[email_domains] #{host} rate limited the check, stopping for this run")
        {:halt, %{acc | failed: acc.failed + length(lookups) - done + 1}}

      {{:ok, {rows, {:dns, result}}}, _done}, acc ->
        {:cont, record_dns(acc, rows, result, now)}

      {{:ok, {rows, result}}, _done}, acc ->
        {:cont, record(acc, [{rows, rdap_changes(result, now)}])}

      {{:exit, _reason}, _done}, acc ->
        {:cont, %{acc | failed: acc.failed + 1}}
    end)
  end

  defp check_group({:dns, lookups}, now) do
    lookups
    |> Task.async_stream(
      fn {registrable, rows} -> {rows, dns_lookup(registrable)} end,
      max_concurrency: @dns_concurrency,
      ordered: false,
      timeout: @dns_timeout,
      on_timeout: :kill_task
    )
    |> Enum.reduce(%{checked: 0, failed: 0}, fn
      {:ok, {rows, result}}, acc ->
        record_dns(acc, rows, result, now)

      {:exit, _reason}, acc ->
        %{acc | failed: acc.failed + 1}
    end)
  end

  # A registry's RDAP server also answers 404 for names under a suffix that
  # another registry runs, such as ac.uk at Nominet, so a 404 is checked the
  # way a domain without RDAP is.
  defp rdap_lookup(server, domain) do
    case RDAP.lookup(server, domain) do
      :not_found -> {:dns, dns_lookup(domain)}
      result -> result
    end
  end

  defp record_dns(acc, rows, result, now) do
    record(acc, Enum.map(rows, &{[&1], dns_changes(&1, result, now)}))
  end

  # Records the changes for the hosts of one registrable domain, then notifies
  # once for every address they blocked. A lookup that fails isn't evidence the
  # domain is gone, so it changes nothing.
  defp record(acc, [{_rows, nil} | _]), do: %{acc | failed: acc.failed + 1}

  defp record(acc, updates) do
    rows = Enum.flat_map(updates, &elem(&1, 0))

    hosts = Enum.map(rows, & &1.host)
    blocking? = Enum.any?(updates, fn {_rows, changes} -> blocking?(changes) end)

    # In one transaction, so a notification that fails to queue rolls the
    # update back and the next run sees the address become blocked again.
    {:ok, _} =
      Repo.transaction(fn ->
        before = if blocking?, do: blocked_on(hosts), else: %{}

        Enum.each(updates, fn {rows, changes} -> update(Enum.map(rows, & &1.id), changes) end)

        if blocking? do
          hosts |> blocked_on() |> Map.drop(Map.keys(before)) |> Map.values() |> notify_blocked()
        end
      end)

    %{acc | checked: acc.checked + length(rows)}
  end

  defp blocking?(changes),
    do: Keyword.has_key?(changes, :lapsed_at) or Keyword.has_key?(changes, :registered_at)

  defp blocked_on(hosts) do
    from([email, domain: domain] in EmailDomain.blocked_emails(),
      where: domain.host in ^hosts
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp rdap_changes({:ok, info}, now) do
    [expires_at: info.expires_at, nxdomain_since: nil, last_checked_at: now] ++
      if(info.registered_at, do: [registered_at: info.registered_at], else: []) ++
      if(info.lapsed?, do: [lapsed_at: now], else: [])
  end

  defp rdap_changes(:error, _now), do: nil

  defp dns_changes(_row, :error, _now), do: nil

  defp dns_changes(_row, :exists, now) do
    [expires_at: nil, nxdomain_since: nil, last_checked_at: now]
  end

  # A domain that is about to be released is pulled from its zone, but so is
  # one whose name servers are briefly misconfigured. Two NXDOMAIN answers a
  # day apart are needed before the domain counts as lapsed.
  defp dns_changes(row, :nxdomain, now) do
    since = row.nxdomain_since || now
    confirmed? = DateTime.diff(now, since) >= @daily

    [expires_at: nil, nxdomain_since: since, last_checked_at: now] ++
      if(confirmed?, do: [lapsed_at: now], else: [])
  end

  defp update(ids, changes) do
    Repo.update_all(
      from(domain in EmailDomain, where: domain.id in ^ids),
      set: [updated_at: DateTime.utc_now()] ++ changes
    )
  end

  defp dns_lookup(domain) do
    resolver().lookup(String.to_charlist(domain))
  rescue
    error ->
      Logger.info("[email_domains] #{Exception.message(error)}")
      :error
  end

  defp resolver(), do: Application.get_env(:hexpm, :email_domain_dns_resolver, Resolver)

  defp rdap_interval(),
    do: Application.get_env(:hexpm, :email_domain_rdap_interval, @rdap_interval)

  defp rdap_lookups_per_run(),
    do: Application.get_env(:hexpm, :email_domain_rdap_lookups_per_run, @rdap_lookups_per_run)
end
