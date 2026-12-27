defmodule Hexpm.Accounts.EmailDomainsTest do
  use Hexpm.DataCase, async: false

  alias Hexpm.Accounts.{Email, EmailDomain, EmailDomains}
  alias Hexpm.Accounts.EmailDomains.CheckWorker
  alias Hexpm.CronMonitor.SentryMock
  alias Hexpm.Emails.OutboxEntry

  @bootstrap_url "https://data.iana.org/rdap/dns.json"
  @com "https://rdap.verisign.com/com/v1/"

  defmodule Resolver do
    def lookup(domain) do
      case Agent.get(__MODULE__, &Map.get(&1, to_string(domain), :exists)) do
        :unreachable -> raise "resolver did not answer"
        answer -> answer
      end
    end

    def start(answers) do
      {:ok, pid} = Agent.start_link(fn -> answers end, name: __MODULE__)
      pid
    end

    def put(domain, answer), do: Agent.update(__MODULE__, &Map.put(&1, domain, answer))
  end

  setup do
    Resolver.start(%{})
    app_env(:hexpm, :email_domain_dns_resolver, Resolver)
    app_env(:hexpm, :email_domain_rdap_interval, 0)
    app_env(:hexpm, :email_domain_rdap_lookups_per_run, 1_000)
    :ok
  end

  describe "registrable_domain/1" do
    test "strips subdomains down to the public suffix" do
      assert EmailDomains.registrable_domain("example.com") == "example.com"
      assert EmailDomains.registrable_domain("mail.example.co.uk") == "example.co.uk"
    end

    test "treats private suffixes as part of the registrable domain" do
      assert EmailDomains.registrable_domain("someone.github.io") == "github.io"
    end

    test "returns nil for a host that isn't under a public suffix" do
      assert EmailDomains.registrable_domain("co.uk") == nil
      assert EmailDomains.registrable_domain("localhost") == nil
    end
  end

  describe "check_all/1" do
    test "adds the hosts of verified user addresses, not organization addresses" do
      user = insert(:user, emails: [build(:email, email: "user@example.com")])

      insert(:email,
        user: user,
        email: "user@unverified.example.net",
        verified_at: nil,
        primary: false,
        public: false,
        gravatar: false
      )

      insert(:organization,
        user: build(:user, emails: [build(:email, email: "billing@org-example.com")])
      )

      stub_rdap(%{"example.com" => {200, registered()}})

      assert {:ok, _counts} = EmailDomains.check_all()

      assert Repo.all(from(d in EmailDomain, select: d.host)) == ["example.com"]
    end

    test "adds the hosts of addresses verified since a day before the last run started" do
      insert_user("user@old.example.com")
      stub_rdap(%{"example.com" => {200, registered()}})
      first = ~U[2026-12-15 03:30:00.000000Z]
      EmailDomains.check_all(first)

      user = insert(:user, emails: [])

      insert(:email,
        user: user,
        email: "user@before.example.com",
        verified_at: DateTime.add(first, -25, :hour)
      )

      insert(:email,
        user: user,
        email: "user@day-before.example.com",
        primary: false,
        public: false,
        gravatar: false,
        verified_at: DateTime.add(first, -1, :day)
      )

      insert(:email,
        user: user,
        email: "user@after.example.com",
        primary: false,
        public: false,
        gravatar: false,
        verified_at: DateTime.add(first, 1, :hour)
      )

      EmailDomains.check_all(DateTime.add(first, 1, :day))

      assert Repo.all(from(d in EmailDomain, select: d.host, order_by: d.host)) ==
               ["after.example.com", "day-before.example.com", "old.example.com"]
    end

    test "adds the lowercased host after the last @" do
      insert_user(~s("user@example.net"@Example.COM))
      stub_rdap(%{"example.com" => {200, registered()}})

      assert {:ok, _counts} = EmailDomains.check_all()

      assert Repo.all(from(d in EmailDomain, select: d.host)) == ["example.com"]
    end

    test "records the registration and expiry dates" do
      insert_user("user@example.com")

      stub_rdap(%{
        "example.com" =>
          {200,
           registered(registration: "1997-09-15T04:00:00Z", expiration: "2030-09-14T04:00:00Z")}
      })

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 1, failed: 0}} = EmailDomains.check_all(now)

      domain = domain("example.com")
      assert domain.registered_at == ~U[1997-09-15 04:00:00.000000Z]
      assert domain.expires_at == ~U[2030-09-14 04:00:00.000000Z]
      assert domain.last_checked_at == now
      refute domain.lapsed_at
    end

    test "marks a domain in its redemption period as lapsed" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered(status: ["redemption period"])}})

      now = ~U[2026-12-15 12:00:00.000000Z]
      EmailDomains.check_all(now)

      assert domain("example.com").lapsed_at == now
    end

    test "marks a domain pending delete as lapsed" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered(status: ["Pending Delete"])}})

      now = ~U[2026-12-15 12:00:00.000000Z]
      EmailDomains.check_all(now)

      assert domain("example.com").lapsed_at == now
    end

    test "doesn't count a hold as lapsed" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered(status: ["client hold", "server hold"])}})

      EmailDomains.check_all()

      refute domain("example.com").lapsed_at
    end

    test "marks a domain the registry has no record of lapsed after NXDOMAIN on two days" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {404, ""}})
      Resolver.put("example.com", :nxdomain)

      first = ~U[2026-12-15 03:30:00.000000Z]
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(first)
      domain = domain("example.com")
      assert domain.nxdomain_since == first
      refute domain.lapsed_at

      second = DateTime.add(first, 1, :day)
      EmailDomains.check_all(second)
      assert domain("example.com").lapsed_at == second
    end

    test "doesn't mark a domain lapsed when the registry has no record of it but it resolves" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {404, ""}})

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 1, failed: 0}} = EmailDomains.check_all(now)

      domain = domain("example.com")
      refute domain.lapsed_at
      refute domain.nxdomain_since
      assert domain.last_checked_at == now
    end

    test "changes nothing when the registry has no record of a domain and the resolver doesn't answer" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {404, ""}})
      Resolver.put("example.com", :unreachable)

      assert {:ok, %{checked: 0, failed: 1}} = EmailDomains.check_all()

      domain = domain("example.com")
      refute domain.lapsed_at
      refute domain.last_checked_at
    end

    test "keeps the lapse after the domain is registered again" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered(status: ["redemption period"])}})
      lapsed = ~U[2026-12-15 12:00:00.000000Z]
      EmailDomains.check_all(lapsed)

      stub_rdap(%{"example.com" => {200, registered(registration: "2026-12-20T00:00:00Z")}})
      EmailDomains.check_all(DateTime.add(lapsed, 8, :day))

      domain = domain("example.com")
      assert domain.lapsed_at == lapsed
      assert domain.registered_at == ~U[2026-12-20 00:00:00.000000Z]
    end

    test "keeps the registration date when a later response leaves it out" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered(registration: "2025-01-01T00:00:00Z")}})
      first = ~U[2026-12-15 03:30:00.000000Z]
      EmailDomains.check_all(first)

      stub_rdap(%{"example.com" => {200, registered()}})
      EmailDomains.check_all(DateTime.add(first, 1, :day))

      assert domain("example.com").registered_at == ~U[2025-01-01 00:00:00.000000Z]
    end

    test "changes nothing when the lookup fails" do
      insert_user("user@example.com")
      insert_user("user@example.net")

      stub_rdap(%{
        "example.com" => {503, ""},
        "example.net" => {200, "not json"}
      })

      assert {:ok, %{checked: 0, failed: 2}} = EmailDomains.check_all()

      for host <- ["example.com", "example.net"] do
        domain = domain(host)
        refute domain.last_checked_at
        refute domain.lapsed_at
      end
    end

    @tag :capture_log
    test "stops asking a server that rate limits the check" do
      for n <- 1..5, do: insert_user("user@example#{n}.com")
      calls = :counters.new(1, [])

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        _url, _headers, _opts ->
          :counters.add(calls, 1, 1)
          {:ok, 429, [], ""}
      end)

      assert {:ok, %{checked: 0, failed: 5}} = EmailDomains.check_all()

      assert :counters.get(calls, 1) == 1
      assert Repo.all(from(d in EmailDomain, where: not is_nil(d.last_checked_at))) == []
    end

    test "queries one server one domain at a time with a pause in between" do
      for n <- 1..3, do: insert_user("user@example#{n}.com")
      app_env(:hexpm, :email_domain_rdap_interval, 50)
      test = self()

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        _url, _headers, _opts ->
          send(test, {:start, System.monotonic_time(:millisecond)})
          Process.sleep(10)
          send(test, {:finish, System.monotonic_time(:millisecond)})
          {:ok, 200, [], registered()}
      end)

      assert {:ok, %{checked: 3}} = EmailDomains.check_all()

      events =
        for _ <- 1..6 do
          receive do
            event -> event
          end
        end

      assert [:start, :finish, :start, :finish, :start, :finish] = Enum.map(events, &elem(&1, 0))
      times = Enum.map(events, &elem(&1, 1))

      for [finish, start] <- times |> Enum.drop(1) |> Enum.chunk_every(2, 2, :discard) do
        assert start - finish >= 50
      end
    end

    test "paces the TLDs one host serves together" do
      insert_user("user@example.com")
      insert_user("user@example.net")
      calls = :counters.new(1, [])

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        "https://rdap.verisign.com/" <> _path, _headers, _opts ->
          :counters.add(calls, 1, 1)
          {:ok, 429, [], ""}
      end)

      assert {:ok, %{checked: 0, failed: 2}} = EmailDomains.check_all()
      assert :counters.get(calls, 1) == 1
    end

    test "checks the domains that fell due first when a server has more than the per-run limit" do
      app_env(:hexpm, :email_domain_rdap_lookups_per_run, 1)
      insert(:email_domain, host: "aaa.com", last_checked_at: ~U[2026-12-01 00:00:00.000000Z])
      insert(:email_domain, host: "zzz.com")
      stub_rdap(%{"aaa.com" => {200, registered()}, "zzz.com" => {200, registered()}})

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 1, deferred: 1}} = EmailDomains.check_all(now)

      assert domain("zzz.com").last_checked_at == now
      assert domain("aaa.com").last_checked_at == ~U[2026-12-01 00:00:00.000000Z]
    end

    test "checks the domains due daily before the weekly ones when a server has more than the per-run limit" do
      app_env(:hexpm, :email_domain_rdap_lookups_per_run, 2)
      now = ~U[2026-12-15 12:00:00.000000Z]
      week_ago = DateTime.add(now, -7, :day)
      yesterday = DateTime.add(now, -1, :day)
      next_year = DateTime.add(now, 365, :day)
      tomorrow = DateTime.add(now, 1, :day)

      insert(:email_domain, host: "weekly.com", last_checked_at: week_ago, expires_at: next_year)

      insert(:email_domain,
        host: "expiring.com",
        last_checked_at: yesterday,
        expires_at: tomorrow
      )

      insert(:email_domain, host: "unknown.com", last_checked_at: yesterday)

      stub_rdap(
        Map.new(["weekly.com", "expiring.com", "unknown.com"], &{&1, {200, registered()}})
      )

      assert {:ok, %{checked: 2, deferred: 1}} = EmailDomains.check_all(now)

      assert domain("expiring.com").last_checked_at == now
      assert domain("unknown.com").last_checked_at == now
      assert domain("weekly.com").last_checked_at == week_ago
    end

    test "leaves a server's lookups beyond the per-run limit for the next run" do
      for n <- 1..3, do: insert_user("user@example#{n}.com")
      app_env(:hexpm, :email_domain_rdap_lookups_per_run, 2)
      stub_rdap(Map.new(1..3, &{"example#{&1}.com", {200, registered()}}))

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 2, deferred: 1}} = EmailDomains.check_all(now)

      assert {:ok, %{checked: 1, deferred: 0}} =
               EmailDomains.check_all(DateTime.add(now, 1, :hour))
    end

    test "looks up a registrable domain once for all its hosts" do
      insert_user("user@example.com")
      insert_user("user@mail.example.com")
      calls = :counters.new(1, [])

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        @com <> "domain/example.com", _headers, _opts ->
          :counters.add(calls, 1, 1)
          {:ok, 200, [], registered(status: ["pending delete"])}
      end)

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 2}} = EmailDomains.check_all(now)

      assert :counters.get(calls, 1) == 1
      assert domain("example.com").lapsed_at == now
      assert domain("mail.example.com").lapsed_at == now
    end

    test "sends RDAP requests through Hexpm.RDAPFinch" do
      insert_user("user@example.com")
      test = self()

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, opts ->
          send(test, {:finch, :bootstrap, opts[:finch]})
          {:ok, 200, [], bootstrap()}

        @com <> "domain/example.com", _headers, opts ->
          send(test, {:finch, :lookup, opts[:finch]})
          {:ok, 200, [], registered()}
      end)

      assert {:ok, %{checked: 1}} = EmailDomains.check_all(~U[2026-12-15 12:00:00.000000Z])
      assert_received {:finch, :bootstrap, Hexpm.RDAPFinch}
      assert_received {:finch, :lookup, Hexpm.RDAPFinch}
    end

    test "percent-encodes the domain in the lookup URL" do
      insert_user("user@ex?ample.com")
      stub_rdap(%{"ex%3Fample.com" => {200, registered(status: ["pending delete"])}})

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(now)

      assert domain("ex?ample.com").lapsed_at == now
    end

    test "follows a redirect to the server that holds the name" do
      insert_user("user@example.com")

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        @com <> "domain/example.com", _headers, _opts ->
          {:ok, 302, [{"location", "https://rdap.example.org/domain/example.com"}], ""}

        "https://rdap.example.org/domain/example.com", _headers, _opts ->
          {:ok, 200, [], registered(status: ["pending delete"])}
      end)

      now = ~U[2026-12-15 12:00:00.000000Z]
      assert {:ok, %{checked: 1, failed: 0}} = EmailDomains.check_all(now)
      assert domain("example.com").lapsed_at == now
    end

    test "changes nothing when redirects don't end" do
      insert_user("user@example.com")
      calls = :counters.new(1, [])

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        url, _headers, _opts ->
          :counters.add(calls, 1, 1)
          {:ok, 302, [{"location", url}], ""}
      end)

      assert {:ok, %{checked: 0, failed: 1}} = EmailDomains.check_all()
      assert :counters.get(calls, 1) == 4
      refute domain("example.com").last_checked_at
    end

    test "doesn't follow a redirect away from HTTPS or without a host" do
      insert_user("user@example.com")
      insert_user("user@example2.com")

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        @com <> "domain/example.com", _headers, _opts ->
          {:ok, 302, [{"location", "http://rdap.example.org/domain/example.com"}], ""}

        @com <> "domain/example2.com", _headers, _opts ->
          {:ok, 302, [{"location", "https:/domain/example2.com"}], ""}
      end)

      assert {:ok, %{checked: 0, failed: 2}} = EmailDomains.check_all()
    end

    test "asks Identity Digital for the TLDs the bootstrap file doesn't list" do
      insert_user("user@example.io")

      stub(Hexpm.HTTP.Mock, :get, fn
        @bootstrap_url, _headers, _opts ->
          {:ok, 200, [], bootstrap()}

        "https://rdap.identitydigital.services/rdap/domain/example.io", _headers, _opts ->
          {:ok, 200, [], registered(status: ["pending delete"])}
      end)

      now = ~U[2026-12-15 12:00:00.000000Z]
      EmailDomains.check_all(now)

      assert domain("example.io").lapsed_at == now
    end

    test "marks a domain without RDAP lapsed after NXDOMAIN on two days" do
      insert_user("user@example.de")
      stub_rdap(%{})
      Resolver.put("example.de", :nxdomain)

      first = ~U[2026-12-15 03:30:00.000000Z]
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(first)
      domain = domain("example.de")
      assert domain.nxdomain_since == first
      refute domain.lapsed_at

      second = DateTime.add(first, 1, :day)
      EmailDomains.check_all(second)
      domain = domain("example.de")
      assert domain.nxdomain_since == first
      assert domain.lapsed_at == second
    end

    test "starts over when a domain without RDAP resolves again" do
      insert_user("user@example.de")
      stub_rdap(%{})
      Resolver.put("example.de", :nxdomain)
      first = ~U[2026-12-15 03:30:00.000000Z]
      EmailDomains.check_all(first)

      Resolver.put("example.de", :exists)
      EmailDomains.check_all(DateTime.add(first, 1, :day))

      Resolver.put("example.de", :nxdomain)
      third = DateTime.add(first, 2, :day)
      EmailDomains.check_all(third)

      domain = domain("example.de")
      assert domain.nxdomain_since == third
      refute domain.lapsed_at
    end

    @tag :capture_log
    test "changes nothing when the resolver doesn't answer" do
      insert_user("user@example.de")
      stub_rdap(%{})
      Resolver.put("example.de", :unreachable)

      assert {:ok, %{checked: 0, failed: 1}} = EmailDomains.check_all()

      refute domain("example.de").last_checked_at
    end

    test "checks a domain weekly until it is about to expire" do
      insert_user("user@example.com")

      stub_rdap(%{
        "example.com" => {200, registered(expiration: "2026-12-30T00:00:00Z")}
      })

      first = ~U[2026-12-15 03:30:00.000000Z]
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(first)

      assert {:ok, %{checked: 0}} = EmailDomains.check_all(DateTime.add(first, 1, :day))
      assert {:ok, %{checked: 0}} = EmailDomains.check_all(DateTime.add(first, 6, :day))
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(DateTime.add(first, 7, :day))

      # Now within a week of the expiry date.
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(DateTime.add(first, 8, :day))
    end

    test "checks a domain without an expiry date daily" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered()}})

      first = ~U[2026-12-15 03:30:00.000000Z]
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(first)
      assert {:ok, %{checked: 1}} = EmailDomains.check_all(DateTime.add(first, 1, :day))
    end

    test "fails without checking anything when the bootstrap file can't be read" do
      insert_user("user@example.com")

      stub(Hexpm.HTTP.Mock, :get, fn @bootstrap_url, _headers, _opts ->
        {:ok, 503, [], ""}
      end)

      assert {:error, {:status, 503}} = EmailDomains.check_all()
      assert Repo.all(EmailDomain) == []
    end
  end

  describe "EmailDomain.blocked_emails/0" do
    test "blocks an address whose domain lapsed after it was verified" do
      email = insert_email("user@example.com", ~U[2020-01-01 00:00:00.000000Z])
      insert(:email_domain, host: "example.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      assert blocked_ids() == [email.id]
    end

    test "blocks an address whose domain was registered after it was verified" do
      email = insert_email("user@example.com", ~U[2020-01-01 00:00:00.000000Z])

      insert(:email_domain,
        host: "example.com",
        registered_at: ~U[2024-01-01 00:00:00.000000Z]
      )

      assert blocked_ids() == [email.id]
    end

    test "doesn't block an address verified after the lapse and registration" do
      insert_email("user@example.com", ~U[2026-06-01 00:00:00.000000Z])

      insert(:email_domain,
        host: "example.com",
        registered_at: ~U[2026-02-01 00:00:00.000000Z],
        lapsed_at: ~U[2026-01-01 00:00:00.000000Z]
      )

      assert blocked_ids() == []
    end

    test "uses when the address was added if it was never verified" do
      user = insert(:user, emails: [])

      email =
        insert(:email,
          user: user,
          email: "user@example.com",
          verified_at: nil,
          inserted_at: ~U[2020-01-01 00:00:00.000000Z]
        )

      insert(:email_domain, host: "example.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      assert blocked_ids() == [email.id]
    end

    test "leaves out organization addresses" do
      insert(:organization,
        user:
          build(:user,
            emails: [
              build(:email,
                email: "billing@example.com",
                verified_at: ~U[2020-01-01 00:00:00.000000Z]
              )
            ]
          )
      )

      insert(:email_domain, host: "example.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      assert blocked_ids() == []
    end

    test "matches the lowercased host after the last @" do
      email = insert_email(~s("user@example.net"@Example.COM), ~U[2020-01-01 00:00:00.000000Z])
      insert(:email_domain, host: "example.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      assert blocked_ids() == [email.id]
    end

    test "matches the whole host" do
      insert_email("user@mail.example.com", ~U[2020-01-01 00:00:00.000000Z])
      insert(:email_domain, host: "example.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      assert blocked_ids() == []
    end
  end

  describe "coverage_counts/1" do
    test "counts hosts never checked, overdue and lapsed" do
      now = ~U[2026-12-15 12:00:00.000000Z]
      insert(:email_domain, host: "never.com")
      insert(:email_domain, host: "today.com", last_checked_at: DateTime.add(now, -1, :hour))

      # Checked daily, so due 23 hours after a check: due since 2 hours ago,
      # since 23.5 hours ago, and since 25 hours ago.
      insert(:email_domain, host: "due-2h.com", last_checked_at: DateTime.add(now, -25, :hour))

      insert(:email_domain,
        host: "due-23h30m.com",
        last_checked_at: DateTime.add(now, -2790, :minute)
      )

      insert(:email_domain, host: "due-25h.com", last_checked_at: DateTime.add(now, -48, :hour))

      # Checked weekly, so due 7 days less an hour after a check: due since
      # 23.5 hours ago and since 25 hours ago.
      expires_at = DateTime.add(now, 30, :day)

      insert(:email_domain,
        host: "weekly-23h30m.com",
        last_checked_at: DateTime.add(now, -11_430, :minute),
        expires_at: expires_at
      )

      insert(:email_domain,
        host: "weekly-25h.com",
        last_checked_at: DateTime.add(now, -192, :hour),
        expires_at: expires_at
      )

      insert(:email_domain,
        host: "lapsed.com",
        last_checked_at: DateTime.add(now, -1, :hour),
        lapsed_at: ~U[2026-12-01 00:00:00.000000Z]
      )

      assert EmailDomains.coverage_counts(now) == %{
               never_checked: 1,
               overdue: 2,
               lapsed: 1
             }
    end
  end

  describe "notifications" do
    setup do
      user =
        insert(:user,
          emails: [
            build(:email,
              email: "user@example.com",
              verified_at: ~U[2020-01-01 00:00:00.000000Z]
            ),
            build(:email,
              email: "user@example.net",
              primary: false,
              public: false,
              gravatar: false
            )
          ]
        )

      %{user: user}
    end

    test "tell the owner at their other addresses when a domain lapses" do
      stub_rdap(%{
        "example.com" => {200, registered(status: ["pending delete"])},
        "example.net" => {200, registered()}
      })

      EmailDomains.check_all()

      assert [entry] = Repo.all(OutboxEntry)
      assert entry.type == "email_domain_lapsed"
      assert entry.recipients == ["user@example.net"]
    end

    test "tell the owner once" do
      stub_rdap(%{
        "example.com" => {200, registered(status: ["pending delete"])},
        "example.net" => {200, registered()}
      })

      now = ~U[2026-12-15 03:30:00.000000Z]

      EmailDomains.check_all(now)
      EmailDomains.check_all(DateTime.add(now, 1, :day))

      assert [_entry] = Repo.all(OutboxEntry)
    end

    test "tell the owner when the domain was registered again", %{user: user} do
      stub_rdap(%{
        "example.com" => {200, registered(registration: "2025-01-01T00:00:00Z")},
        "example.net" => {200, registered()}
      })

      EmailDomains.check_all()

      assert [entry] = Repo.all(OutboxEntry)
      assert entry.recipients == ["user@example.net"]
      assert entry.scope_key == "user:#{user.id}"
    end

    test "tell the owner once when several hosts of one domain lapse together" do
      user =
        insert(:user,
          emails: [
            build(:email, email: "user@example.de", verified_at: ~U[2020-01-01 00:00:00.000000Z]),
            build(:email,
              email: "user@other.example.net",
              primary: false,
              public: false,
              gravatar: false
            )
          ]
        )

      insert(:email,
        user: user,
        email: "user@mail.example.de",
        primary: false,
        public: false,
        gravatar: false,
        verified_at: ~U[2020-01-01 00:00:00.000000Z]
      )

      stub_rdap(%{"example.com" => {200, registered()}, "example.net" => {200, registered()}})
      Resolver.put("example.de", :nxdomain)
      first = ~U[2026-12-15 03:30:00.000000Z]

      EmailDomains.check_all(first)
      EmailDomains.check_all(DateTime.add(first, 1, :day))

      assert [entry] =
               Repo.all(from(e in OutboxEntry, where: e.scope_key == ^"user:#{user.id}"))

      assert entry.recipients == ["user@other.example.net"]
    end

    test "send nothing when there is no other address to send to" do
      Repo.delete_all(from(e in Email, where: e.email == "user@example.net"))
      stub_rdap(%{"example.com" => {200, registered(status: ["pending delete"])}})

      EmailDomains.check_all()

      assert domain("example.com").lapsed_at
      assert Repo.all(OutboxEntry) == []
    end

    test "notify_blocked/1 tells the owners of addresses that are already blocked" do
      insert(:email_domain, host: "example.com", lapsed_at: ~U[2026-01-01 00:00:00.000000Z])

      EmailDomain.blocked_emails() |> Repo.all() |> EmailDomains.notify_blocked()

      assert [entry] = Repo.all(OutboxEntry)
      assert entry.recipients == ["user@example.net"]
    end
  end

  describe "CheckWorker" do
    test "checks the domains" do
      insert_user("user@example.com")
      stub_rdap(%{"example.com" => {200, registered(status: ["pending delete"])}})
      expect_monitor(:ok)

      {result, log} =
        ExUnit.CaptureLog.with_log(fn -> CheckWorker.perform(%Oban.Job{}) end)

      assert result == :ok
      assert log =~ "1 hosts lapsed"
      assert domain("example.com").lapsed_at
    end

    test "returns the error when the bootstrap file can't be read" do
      stub(Hexpm.HTTP.Mock, :get, fn @bootstrap_url, _headers, _opts ->
        {:error, %Mint.TransportError{reason: :timeout}}
      end)

      expect_monitor(:error)

      assert {:error, %Mint.TransportError{}} = CheckWorker.perform(%Oban.Job{})
    end

    defp expect_monitor(status) do
      app_env(:hexpm, :sentry_impl, SentryMock)

      expect(SentryMock, :capture_check_in, fn opts ->
        assert opts[:status] == :in_progress
        assert opts[:monitor_slug] == "hexpm-email-domains"

        assert opts[:monitor_config] == [
                 schedule: [type: :crontab, value: "30 3 * * *"],
                 checkin_margin: 5,
                 timezone: "Etc/UTC"
               ]

        {:ok, "check-in-id"}
      end)

      expect(SentryMock, :capture_check_in, fn opts ->
        assert opts == [
                 check_in_id: "check-in-id",
                 status: status,
                 monitor_slug: "hexpm-email-domains"
               ]

        :ignored
      end)
    end
  end

  test "verifying an address records when" do
    user = insert(:user, emails: [])
    email = insert(:email, user: user, verified_at: nil)
    email = Repo.update!(Email.verify(email))

    assert Hexpm.Accounts.Email.verified?(email)
    assert DateTime.diff(DateTime.utc_now(), email.verified_at) < 60
  end

  defp insert_user(address) do
    insert(:user, emails: [build(:email, email: address)])
  end

  defp insert_email(address, verified_at) do
    user = insert(:user, emails: [])
    insert(:email, user: user, email: address, verified_at: verified_at)
  end

  defp blocked_ids() do
    Repo.all(from(email in EmailDomain.blocked_emails(), select: email.id))
  end

  defp domain(host), do: Repo.get_by!(EmailDomain, host: host)

  defp stub_rdap(responses) do
    stub(Hexpm.HTTP.Mock, :get, fn
      @bootstrap_url, _headers, _opts ->
        {:ok, 200, [], bootstrap()}

      @com <> "domain/" <> domain, _headers, _opts ->
        {status, body} = Map.fetch!(responses, domain)
        {:ok, status, [], body}

      "https://rdap.verisign.com/net/v1/domain/" <> domain, _headers, _opts ->
        {status, body} = Map.fetch!(responses, domain)
        {:ok, status, [], body}
    end)
  end

  defp bootstrap() do
    JSON.encode!(%{
      "services" => [
        [["com"], [@com]],
        [["net"], ["http://rdap.verisign.com/net/v1/", "https://rdap.verisign.com/net/v1/"]]
      ]
    })
  end

  defp registered(opts \\ []) do
    events =
      for {action, key} <- [registration: :registration, expiration: :expiration],
          date = opts[key],
          do: %{"eventAction" => Atom.to_string(action), "eventDate" => date}

    JSON.encode!(%{
      "objectClassName" => "domain",
      "status" => Keyword.get(opts, :status, ["active"]),
      "events" => events
    })
  end
end
