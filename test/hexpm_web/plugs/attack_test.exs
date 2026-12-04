defmodule HexpmWeb.Plugs.AttackTest do
  use ExUnit.Case
  import Plug.{Conn, Test}
  import Hexpm.{Factory, TestHelpers}
  alias HexpmWeb.{Plugs.Attack, RateLimitPubSub}

  defmodule Hello do
    # need to use Phoenix.Controller because RateLimit.Plug uses ErrorView
    # which in turn requires `plug :accepts`
    use Phoenix.Controller, formats: [json: "View"]

    plug :accepts, ~w(json)
    plug HexpmWeb.Plugs.CDNRequest
    plug HexpmWeb.Plugs.Attack

    def index(conn, _params) do
      send_resp(conn, 200, "Hello, World!")
    end
  end

  @cdn_secret "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hexpm.RepoBase)
    PlugAttack.Storage.Ets.clean(HexpmWeb.Plugs.Attack.Storage)
    %{user: insert(:user)}
  end

  describe "throttle" do
    test "allows unauthenticated requests when limit is not exceeded" do
      conn = request_ip({0, 0, 0, 0})
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-limit") == ["100"]
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["99"]
    end

    test "allows authenticated requests when limit is not exceeded", %{user: user} do
      conn = request_user(user)
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-limit") == ["500"]
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["499"]
    end

    test "broadcasts user rate limits", %{user: user} do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, {:user, user.id}, time})
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, {:user, -1}, time})
      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} = Attack.user_throttle(user.id, time: time)
      assert data[:limit] == 500
      assert data[:remaining] == 498
    end

    test "broadcasts ip rate limits" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, {:ip, {3, 3, 3, 3}}, time})
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, {:ip, {4, 4, 4, 4}}, time})
      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} = Attack.ip_throttle({3, 3, 3, 3}, time: time)
      assert data[:limit] == 100
      assert data[:remaining] == 98
    end

    test "broadcasts readme ip rate limits" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)

      Phoenix.PubSub.broadcast!(
        Hexpm.PubSub,
        "ratelimit",
        {:throttle, {:readme_ip, {6, 6, 6, 6}}, time}
      )

      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} = Attack.readme_ip_throttle({6, 6, 6, 6}, time: time)
      assert data[:limit] == 100
      assert data[:remaining] == 98
      assert {:allow, {:throttle, data}} = Attack.ip_throttle({6, 6, 6, 6}, time: time)
      assert data[:remaining] == 99
    end

    test "broadcasts workload identity lookup limits", %{user: user} do
      time = System.system_time(:millisecond)
      key = {:workload_identity_lookup, user.id}
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, key, time})
      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_lookup_throttle(user.id, time: time)

      assert data[:limit] == 20
      assert data[:remaining] == 18
    end

    test "broadcasts and bounds diff generation rate limits" do
      align_to_throttle_bucket()
      identity = {:ip, {5, 5, 5, 5}}
      time = System.system_time(:millisecond)

      Phoenix.PubSub.broadcast!(
        Hexpm.PubSub,
        "ratelimit",
        {:throttle, {:diff, identity}, time}
      )

      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} = Attack.diff_throttle(identity, time: time)
      assert data[:limit] == 20
      assert data[:remaining] == 18

      for _ <- 1..18 do
        assert {:allow, _data} = Attack.diff_throttle(identity, time: time)
      end

      assert {:block, _data} = Attack.diff_throttle(identity, time: time)
    end

    test "bounds short URL rate limits per pod" do
      align_to_throttle_bucket(10 * 60_000)
      ip = {7, 7, 7, 7}
      time = System.system_time(:millisecond)

      assert {:allow, {:throttle, data}} = Attack.short_url_ip_throttle(ip, time: time)
      assert data[:limit] == 30
      assert data[:remaining] == 29

      for _ <- 1..29 do
        assert {:allow, _data} = Attack.short_url_ip_throttle(ip, time: time)
      end

      assert {:block, _data} = Attack.short_url_ip_throttle(ip, time: time)
      assert {:allow, _data} = Attack.short_url_ip_throttle({8, 8, 8, 8}, time: time)
    end

    test "ignores a broadcast for a key it doesn't know" do
      pid = Process.whereis(RateLimitPubSub)
      time = System.system_time(:millisecond)
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, {:unknown, 1}, time})
      :sys.get_state(RateLimitPubSub)

      assert Process.whereis(RateLimitPubSub) == pid
      assert Process.alive?(pid)
    end

    test "broadcasts SSO rate limits" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)
      ip = {6, 6, 6, 6}
      organization_id = 123
      user_id = 456

      for key <- [
            {:sso_start_ip, ip},
            {:sso_start_organization, organization_id, ip},
            {:sso_start_user, user_id, organization_id},
            {:sso_callback_ip, ip}
          ] do
        Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, key, time})
      end

      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, start_data}} =
               Attack.sso_start_ip_throttle(ip, time: time)

      assert {:allow, {:throttle, organization_data}} =
               Attack.sso_start_organization_throttle(organization_id, ip, time: time)

      assert {:allow, {:throttle, user_data}} =
               Attack.sso_start_user_throttle(user_id, organization_id, time: time)

      assert {:allow, {:throttle, callback_data}} =
               Attack.sso_callback_ip_throttle(ip, time: time)

      assert start_data[:remaining] == 298
      assert organization_data[:remaining] == 18
      assert user_data[:remaining] == 18
      assert callback_data[:remaining] == 48
    end

    test "broadcasts and bounds workload identity mint rate limits" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)
      key = {:github_repository, "8888"}

      Phoenix.PubSub.broadcast!(
        Hexpm.PubSub,
        "ratelimit",
        {:throttle, {:workload_identity_mint, key}, time}
      )

      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_mint_throttle(key, time: time)

      assert data[:limit] == 30
      assert data[:remaining] == 28

      for _ <- 1..28 do
        assert {:allow, _data} = Attack.workload_identity_mint_throttle(key, time: time)
      end

      assert {:block, _data} = Attack.workload_identity_mint_throttle(key, time: time)
    end

    test "halts requests when ip limit is exceeded" do
      align_to_throttle_bucket()

      Enum.each(99..0//-1, fn i ->
        conn = request_ip({1, 1, 1, 1})
        assert conn.status == 200
        assert get_resp_header(conn, "x-ratelimit-remaining") == ["#{i}"]
      end)

      conn = request_ip({1, 1, 1, 1})
      assert conn.status == 429

      assert conn.resp_body ==
               JSON.encode!(%{status: 429, message: "API rate limit exceeded for IP 1.1.1.1"})
    end

    test "halts requests when user limit is exceeded", %{user: user} do
      align_to_throttle_bucket()

      Enum.each(499..0//-1, fn i ->
        conn = request_user(user)
        assert conn.status == 200
        assert get_resp_header(conn, "x-ratelimit-remaining") == ["#{i}"]
      end)

      conn = request_user(user)
      assert conn.status == 429

      assert conn.resp_body ==
               JSON.encode!(%{
                 status: 429,
                 message: "API rate limit exceeded for user #{user.id}"
               })
    end

    test "gives workload identity mints their own address limit" do
      align_to_throttle_bucket()

      conn = request_workload_identity_mint({3, 3, 3, 3})
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-limit") == ["1000"]
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["999"]

      assert get_resp_header(request_ip({3, 3, 3, 3}), "x-ratelimit-remaining") == ["99"]
    end

    test "halts workload identity mints when their address limit is exceeded" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)

      for _ <- 1..1_000 do
        Attack.workload_identity_mint_ip_throttle({6, 6, 6, 6}, time: time)
      end

      conn = request_workload_identity_mint({6, 6, 6, 6})
      assert conn.status == 429

      assert conn.resp_body ==
               JSON.encode!(%{status: 429, message: "API rate limit exceeded for IP 6.6.6.6"})

      assert request_workload_identity_mint({7, 7, 7, 7}).status == 200
    end

    test "broadcasts workload identity mint address limits" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)
      key = {:workload_identity_mint_ip, {9, 9, 9, 9}}
      Phoenix.PubSub.broadcast!(Hexpm.PubSub, "ratelimit", {:throttle, key, time})
      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_mint_ip_throttle({9, 9, 9, 9}, time: time)

      assert data[:limit] == 1_000
      assert data[:remaining] == 998
    end

    test "halts requests when workload identity limit is exceeded" do
      align_to_throttle_bucket()
      workload_identity = %{id: 7}

      Enum.each(499..0//-1, fn i ->
        conn = request_workload_identity(workload_identity)
        assert conn.status == 200
        assert get_resp_header(conn, "x-ratelimit-remaining") == ["#{i}"]
      end)

      conn = request_workload_identity(workload_identity)
      assert conn.status == 429

      assert conn.resp_body ==
               JSON.encode!(%{
                 status: 429,
                 message: "API rate limit exceeded for workload identity 7"
               })

      assert request_ip({5, 5, 5, 5}).status == 200
    end

    test "broadcasts workload identity rate limits" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)

      Phoenix.PubSub.broadcast!(
        Hexpm.PubSub,
        "ratelimit",
        {:throttle, {:workload_identity, 8}, time}
      )

      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} = Attack.workload_identity_throttle(8, time: time)
      assert data[:remaining] == 498
    end

    test "doesn't apply the ip limit to the OIDC audience" do
      conn =
        conn(:get, "/api/oidc/audience")
        |> Map.put(:remote_ip, {4, 4, 4, 4})
        |> assign(:current_user, nil)
        |> assign(:current_organization, nil)
        |> Hello.call(:index)

      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-remaining") == []
    end

    test "classifies a path as the router matches it, decoded and without empty segments",
         %{user: user} do
      mint = %{"grant_type" => "urn:ietf:params:oauth:grant-type:jwt-bearer"}

      for {{method, path, params, assigns, limit}, i} <-
            Enum.with_index([
              {:get, "/%61pi/users/me", nil, [], ["100"]},
              {:get, "http://www.example.com//api/users/me", nil, [], ["100"]},
              {:get, "/%61pi/users/me", nil, [current_user: user], ["500"]},
              {:post, "/%61pi/oauth/%74oken", mint, [], ["1000"]},
              {:get, "/api/oidc/%61udience", nil, [], []},
              {:get, "/%73cim/v2/Users", nil, [scim_connection: %{id: 1}], ["500"]}
            ]) do
        conn =
          conn(method, path, params)
          |> Map.put(:remote_ip, {11, 0, 0, i})
          |> merge_assigns([current_user: nil, current_organization: nil] ++ assigns)
          |> Hello.call(:index)

        assert conn.status == 200
        assert get_resp_header(conn, "x-ratelimit-limit") == limit, "#{method} #{path}"
      end
    end

    test "allows requests again when limit expired" do
      conn = request_ip({2, 2, 2, 2})
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["99"]

      PlugAttack.Storage.Ets.clean(HexpmWeb.Plugs.Attack.Storage)

      conn = request_ip({2, 2, 2, 2})
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["99"]
    end

    test "doesn't limit requests from 127.0.0.1" do
      conn = request_ip({127, 0, 0, 1})
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-remaining") == []
    end

    test "doesn't limit requests from CDN" do
      Hexpm.BlockAddress.reload()
      conn = request_ip({127, 0, 0, 255})
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-remaining") == []
    end

    test "limits and blocks CDN requests without the CDN request secret" do
      put_cdn_secret()
      insert(:block_address, ip: "127.0.0.254")
      Hexpm.BlockAddress.reload()

      for headers <- [[], [{"x-hexpm-cdn-secret", "wrong"}]] do
        conn = request_ip({127, 0, 0, 255}, headers)
        assert conn.status == 200
        assert [_remaining] = get_resp_header(conn, "x-ratelimit-remaining")

        conn = request_ip({127, 0, 0, 254}, headers)
        assert conn.status == 403
      end
    end

    test "doesn't limit requests from CDN with the CDN request secret" do
      put_cdn_secret()
      Hexpm.BlockAddress.reload()

      conn = request_ip({127, 0, 0, 255}, [{"x-hexpm-cdn-secret", @cdn_secret}])
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-remaining") == []
    end

    test "limits requests with the CDN request secret from other addresses" do
      put_cdn_secret()

      conn = request_ip({12, 0, 0, 1}, [{"x-hexpm-cdn-secret", @cdn_secret}])
      assert get_resp_header(conn, "x-ratelimit-remaining") == ["99"]
    end

    test "doesn't limit requests to the GitHub secret scanning endpoint" do
      Enum.each(1..150, fn _ ->
        conn = request_path("/api/github/secret-scanning", {8, 8, 8, 8})
        assert conn.status == 200
        assert get_resp_header(conn, "x-ratelimit-remaining") == []
      end)
    end

    test "doesn't limit requests from service accounts", %{user: user} do
      Hexpm.BlockAddress.reload()
      user = Hexpm.Repo.update!(Ecto.Changeset.change(user, service: true))

      conn = request_user(user)
      assert conn.status == 200
      assert get_resp_header(conn, "x-ratelimit-remaining") == []
    end
  end

  describe "block addresses" do
    test "allows requests from IPs that are not blocked" do
      conn = request_ip({0, 0, 0, 0})
      assert conn.status == 200
      assert conn.resp_body == "Hello, World!"
    end

    test "halts requests from IPs that are blocked" do
      insert(:block_address, ip: "10.1.1.1")
      Hexpm.BlockAddress.reload()

      conn = request_ip({10, 1, 1, 1})
      assert conn.status == 403
      assert conn.resp_body == JSON.encode!(%{status: 403, message: "Blocked"})
    end

    test "halts requests from IPs that are blocked outside of /api" do
      insert(:block_address, ip: "10.1.1.1")
      Hexpm.BlockAddress.reload()

      conn = %{request_ip({10, 1, 1, 1}) | request_path: "/"}
      assert conn.status == 403
      assert conn.resp_body == JSON.encode!(%{status: 403, message: "Blocked"})
    end

    test "halts requests from IP masks that are blocked" do
      insert(:block_address, ip: "10.1.1.0/24")
      Hexpm.BlockAddress.reload()

      conn = request_ip({10, 1, 1, 1})
      assert conn.status == 403
      assert conn.resp_body == JSON.encode!(%{status: 403, message: "Blocked"})

      conn = request_ip({10, 1, 1, 127})
      assert conn.status == 403
      assert conn.resp_body == JSON.encode!(%{status: 403, message: "Blocked"})

      conn = request_ip({10, 1, 1, 255})
      assert conn.status == 403
      assert conn.resp_body == JSON.encode!(%{status: 403, message: "Blocked"})

      conn = request_ip({10, 1, 2, 0})
      assert conn.status == 200

      conn = request_ip({10, 1, 0, 0})
      assert conn.status == 200
    end

    test "allows requests again when the IP is unblocked" do
      blocked_address = insert(:block_address, ip: "20.2.2.2")
      Hexpm.BlockAddress.reload()

      conn = request_ip({20, 2, 2, 2})
      assert conn.status == 403
      assert conn.resp_body == JSON.encode!(%{status: 403, message: "Blocked"})

      Hexpm.Repo.delete!(blocked_address)
      Hexpm.BlockAddress.reload()

      conn = request_ip({20, 2, 2, 2})
      assert conn.status == 200
      assert conn.resp_body == "Hello, World!"
    end
  end

  describe "check_authentication/1" do
    test "refuses an address after 100 refused credentials a minute" do
      align_to_throttle_bucket()
      ip = {30, 3, 3, 3}

      for _ <- 1..100 do
        assert :ok = Attack.check_authentication(auth_conn(ip))
        Attack.authentication_failure_ip_throttle(ip)
      end

      assert :ok = Attack.check_authentication(auth_conn(ip))
      assert {:block, _data} = Attack.authentication_failure_ip_throttle(ip)
      assert {:error, :authentication_rate_limited} = Attack.check_authentication(auth_conn(ip))
    end

    test "refuses blocked addresses" do
      insert(:block_address, ip: "30.4.4.4")
      Hexpm.BlockAddress.reload()

      assert {:error, :blocked} = Attack.check_authentication(auth_conn({30, 4, 4, 4}))
    end

    test "doesn't refuse the CDN or 127.0.0.1" do
      Hexpm.BlockAddress.reload()

      for ip <- [{127, 0, 0, 255}, {127, 0, 0, 1}] do
        for _ <- 1..101, do: Attack.authentication_failure_ip_throttle(ip)
        assert :ok = Attack.check_authentication(auth_conn(ip))
      end
    end

    test "refuses the CDN without the CDN request secret" do
      put_cdn_secret()
      align_to_throttle_bucket()
      insert(:block_address, ip: "127.0.0.254")
      Hexpm.BlockAddress.reload()

      for _ <- 1..101, do: Attack.authentication_failure_ip_throttle({127, 0, 0, 255})

      assert {:error, :authentication_rate_limited} =
               Attack.check_authentication(auth_conn({127, 0, 0, 255}))

      assert {:error, :blocked} = Attack.check_authentication(auth_conn({127, 0, 0, 254}))

      headers = [{"x-hexpm-cdn-secret", @cdn_secret}]
      assert :ok = Attack.check_authentication(auth_conn({127, 0, 0, 255}, headers))
      assert :ok = Attack.check_authentication(auth_conn({127, 0, 0, 254}, headers))
    end

    test "broadcasts refused credentials and not checks" do
      Phoenix.PubSub.subscribe(Hexpm.PubSub, "ratelimit")

      Attack.check_authentication(auth_conn({30, 6, 6, 6}))
      refute_receive {:throttle, {:authentication_failure_ip, _ip}, _time}

      Attack.authentication_failure_ip_throttle({30, 6, 6, 6})
      assert_receive {:throttle, {:authentication_failure_ip, {30, 6, 6, 6}}, _time}
    end

    test "counts broadcast refusals" do
      align_to_throttle_bucket()
      time = System.system_time(:millisecond)

      Phoenix.PubSub.broadcast!(
        Hexpm.PubSub,
        "ratelimit",
        {:throttle, {:authentication_failure_ip, {30, 7, 7, 7}}, time}
      )

      :sys.get_state(RateLimitPubSub)

      assert {:allow, {:throttle, data}} =
               Attack.authentication_failure_ip_throttle({30, 7, 7, 7}, time: time, increment: 0)

      assert data[:remaining] == 99
    end
  end

  describe "login ip throttle" do
    test "allows login requests when limit is not exceeded" do
      result = HexpmWeb.Plugs.Attack.login_ip_throttle({1, 1, 1, 1})
      assert {:allow, _data} = result
    end

    test "blocks login requests when IP limit is exceeded" do
      time = System.system_time(:millisecond)

      # Exhaust IP limit (10 attempts per 15 minutes)
      Enum.each(1..10, fn _ ->
        HexpmWeb.Plugs.Attack.login_ip_throttle({2, 2, 2, 2}, time: time)
      end)

      result = HexpmWeb.Plugs.Attack.login_ip_throttle({2, 2, 2, 2}, time: time)
      assert {:block, _data} = result
    end
  end

  describe "database storage" do
    # Cleaning the table each pod keeps in memory stands in for the next attempt
    # reaching another pod, or a pod started since.
    for {throttle, subject, limit} <- [
          {:login_ip_throttle, {40, 0, 0, 1}, 10},
          {:tfa_ip_throttle, {40, 0, 0, 2}, 20},
          {:tfa_user_throttle, 401, 5},
          {:device_verification_ip_throttle, {40, 0, 0, 3}, 30},
          {:device_verification_user_throttle, 402, 10},
          {:account_delete_request_throttle, 403, 3},
          {:sudo_password_throttle, 404, 5},
          {:sudo_tfa_throttle, 405, 5}
        ] do
      test "#{throttle} keeps its count across pods" do
        throttle = unquote(throttle)
        subject = unquote(Macro.escape(subject))
        time = System.system_time(:millisecond)

        for _ <- 1..unquote(limit) do
          assert {:allow, _data} = apply(Attack, throttle, [subject, [time: time]])
        end

        PlugAttack.Storage.Ets.clean(HexpmWeb.Plugs.Attack.Storage)

        assert {:block, _data} = apply(Attack, throttle, [subject, [time: time]])
      end
    end

    test "reads a count without adding to it" do
      time = System.system_time(:millisecond)
      Attack.login_ip_throttle({40, 0, 0, 4}, time: time)

      assert {:allow, {:throttle, data}} =
               Attack.login_ip_throttle({40, 0, 0, 4}, time: time, increment: 0)

      assert data[:remaining] == 9

      assert {:allow, {:throttle, data}} =
               Attack.login_ip_throttle({40, 0, 0, 5}, time: time, increment: 0)

      assert data[:remaining] == 10
      assert [%Hexpm.RateLimit{count: 1}] = Hexpm.Repo.all(Hexpm.RateLimit)
    end

    test "starts a new count in the next window" do
      time = System.system_time(:millisecond)

      for _ <- 1..10, do: Attack.login_ip_throttle({40, 0, 0, 6}, time: time)
      assert {:block, _data} = Attack.login_ip_throttle({40, 0, 0, 6}, time: time)

      assert {:allow, {:throttle, data}} =
               Attack.login_ip_throttle({40, 0, 0, 6}, time: time + 15 * 60_000)

      assert data[:remaining] == 9
    end

    test "keys a count by name, subject and window" do
      time = System.system_time(:millisecond)
      Attack.login_ip_throttle({0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}, time: time)
      Attack.tfa_user_throttle(406, time: time)

      keys = Hexpm.Repo.all(Hexpm.RateLimit) |> Enum.map(& &1.key) |> Enum.sort()

      assert keys == [
               "login_ip:2001:db8::1:#{div(time, 15 * 60_000)}",
               "tfa_user:406:#{div(time, 10 * 60_000)}"
             ]
    end

    test "counts the uses of a Varsel token id until the token expires" do
      expires_at = System.system_time(:second) + 60

      assert Attack.varsel_jti("used-jti", expires_at) == 1
      assert Attack.varsel_jti("used-jti", expires_at) == 2
      assert Attack.varsel_jti("fresh-jti", expires_at) == 1

      assert Hexpm.Repo.get(Hexpm.RateLimit, "varsel_jti:used-jti").expires_at ==
               DateTime.from_unix!(expires_at * 1_000_000, :microsecond)
    end
  end

  describe "workload identity GitHub throttle" do
    test "allows 100 GitHub calls an hour and counts each call", %{user: user} do
      time = System.system_time(:millisecond)

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_github_throttle(user.id, 60, time: time)

      assert data[:limit] == 100
      assert data[:remaining] == 40

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_github_throttle(user.id, 40, time: time)

      assert data[:remaining] == 0

      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 1, time: time)
    end

    test "blocks a lookup whose calls would pass the limit", %{user: user} do
      time = System.system_time(:millisecond)

      assert {:allow, _data} = Attack.workload_identity_github_throttle(user.id, 99, time: time)
      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 2, time: time)
    end

    test "keeps each user's calls apart", %{user: user} do
      other = insert(:user)
      time = System.system_time(:millisecond)

      assert {:allow, _data} = Attack.workload_identity_github_throttle(user.id, 100, time: time)
      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 1, time: time)
      assert {:allow, _data} = Attack.workload_identity_github_throttle(other.id, 1, time: time)
    end

    test "always allows a lookup without GitHub calls", %{user: user} do
      time = System.system_time(:millisecond)

      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 101, time: time)
      assert {:allow, nil} = Attack.workload_identity_github_throttle(user.id, 0, time: time)
    end

    test "starts a new count in the next hour", %{user: user} do
      time = System.system_time(:millisecond)

      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 101, time: time)

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_github_throttle(user.id, 1, time: time + 60 * 60_000)

      assert data[:remaining] == 99
    end

    test "doesn't charge a lookup that's refused", %{user: user} do
      time = System.system_time(:millisecond)

      assert {:allow, _data} = Attack.workload_identity_github_throttle(user.id, 60, time: time)
      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 51, time: time)

      assert {:allow, {:throttle, data}} =
               Attack.workload_identity_github_throttle(user.id, 1, time: time)

      assert data[:remaining] == 39
    end

    test "keeps its count across pods", %{user: user} do
      time = System.system_time(:millisecond)

      assert {:allow, _data} = Attack.workload_identity_github_throttle(user.id, 100, time: time)

      PlugAttack.Storage.Ets.clean(HexpmWeb.Plugs.Attack.Storage)

      assert {:block, _data} = Attack.workload_identity_github_throttle(user.id, 1, time: time)

      assert [%Hexpm.RateLimit{key: key, count: 100}] = Hexpm.Repo.all(Hexpm.RateLimit)
      assert key == "workload_identity_github:#{user.id}:#{div(time, 60 * 60_000)}"
    end
  end

  describe "tfa throttle" do
    test "allows 2FA requests when limit is not exceeded" do
      result = HexpmWeb.Plugs.Attack.tfa_ip_throttle({5, 5, 5, 5})
      assert {:allow, _data} = result

      result = HexpmWeb.Plugs.Attack.tfa_user_throttle(123)
      assert {:allow, _data} = result
    end

    test "blocks 2FA requests when the user limit is exceeded" do
      time = System.system_time(:millisecond)

      # Exhaust user limit (5 attempts per 10 minutes)
      Enum.each(1..5, fn _ ->
        HexpmWeb.Plugs.Attack.tfa_user_throttle(456, time: time)
      end)

      result = HexpmWeb.Plugs.Attack.tfa_user_throttle(456, time: time)
      assert {:block, _data} = result
    end

    test "blocks 2FA requests when IP limit is exceeded" do
      time = System.system_time(:millisecond)

      # Exhaust IP limit (20 attempts per 15 minutes)
      Enum.each(1..20, fn _ ->
        HexpmWeb.Plugs.Attack.tfa_ip_throttle({7, 7, 7, 7}, time: time)
      end)

      result = HexpmWeb.Plugs.Attack.tfa_ip_throttle({7, 7, 7, 7}, time: time)
      assert {:block, _data} = result
    end

    test "different users have independent limits" do
      time = System.system_time(:millisecond)

      # Exhaust limit for the first user
      Enum.each(1..5, fn _ ->
        HexpmWeb.Plugs.Attack.tfa_user_throttle(111, time: time)
      end)

      # First user should be blocked
      result1 = HexpmWeb.Plugs.Attack.tfa_user_throttle(111, time: time)
      assert {:block, _data} = result1

      # Second user should still work
      result2 = HexpmWeb.Plugs.Attack.tfa_user_throttle(222, time: time)
      assert {:allow, _data} = result2
    end
  end

  defp put_cdn_secret() do
    Application.put_env(:hexpm, :cdn_request_secret, @cdn_secret)
    on_exit(fn -> Application.delete_env(:hexpm, :cdn_request_secret) end)
  end

  defp auth_conn(remote_ip, headers \\ []) do
    %{conn(:get, "/api/") | remote_ip: remote_ip, req_headers: headers}
    |> HexpmWeb.Plugs.CDNRequest.call([])
  end

  defp request_ip(remote_ip, headers \\ []) do
    request_path("/api/", remote_ip, headers)
  end

  defp request_path(path, remote_ip, headers \\ []) do
    %{conn(:get, path) | req_headers: headers}
    |> Map.put(:remote_ip, remote_ip)
    |> assign(:current_user, nil)
    |> assign(:current_organization, nil)
    |> Hello.call(:index)
  end

  defp request_workload_identity_mint(remote_ip) do
    conn(:post, "/api/oauth/token", %{
      "grant_type" => "urn:ietf:params:oauth:grant-type:jwt-bearer"
    })
    |> Map.put(:remote_ip, remote_ip)
    |> assign(:current_user, nil)
    |> assign(:current_organization, nil)
    |> Hello.call(:index)
  end

  defp request_workload_identity(workload_identity) do
    conn(:get, "/api/")
    |> Map.put(:remote_ip, {5, 5, 5, 5})
    |> assign(:current_user, nil)
    |> assign(:current_organization, nil)
    |> assign(:workload_identity, workload_identity)
    |> Hello.call(:index)
  end

  defp request_user(user) do
    conn(:get, "/api/")
    |> Map.put(:remote_ip, {10, 0, 0, 1})
    |> assign(:current_user, user)
    |> assign(:current_organization, nil)
    |> Hello.call(:index)
  end
end
