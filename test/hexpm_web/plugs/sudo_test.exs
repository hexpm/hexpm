defmodule HexpmWeb.Plugs.SudoTest do
  use HexpmWeb.ConnCase, async: false

  alias HexpmWeb.Plugs.Sudo

  describe "sudo_active?/1" do
    test "returns false with no timestamp" do
      conn = build_conn() |> Plug.Test.init_test_session(%{})
      refute Sudo.sudo_active?(conn)
    end

    test "returns true with recent timestamp" do
      timestamp = NaiveDateTime.utc_now() |> NaiveDateTime.to_iso8601()
      conn = build_conn() |> Plug.Test.init_test_session(%{"sudo_authenticated_at" => timestamp})
      assert Sudo.sudo_active?(conn)
    end

    test "returns false with expired timestamp (>1 hour)" do
      timestamp =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-3601, :second)
        |> NaiveDateTime.to_iso8601()

      conn = build_conn() |> Plug.Test.init_test_session(%{"sudo_authenticated_at" => timestamp})
      refute Sudo.sudo_active?(conn)
    end

    test "returns false with invalid timestamp" do
      conn = build_conn() |> Plug.Test.init_test_session(%{"sudo_authenticated_at" => "invalid"})
      refute Sudo.sudo_active?(conn)
    end
  end

  describe "set_sudo_authenticated/1" do
    test "sets timestamp in session" do
      conn =
        build_conn()
        |> Plug.Test.init_test_session(%{})
        |> Sudo.set_sudo_authenticated()

      timestamp = get_session(conn, "sudo_authenticated_at")
      assert timestamp
      assert {:ok, _datetime} = NaiveDateTime.from_iso8601(timestamp)
    end

    test "drops an earlier confirmation" do
      conn =
        build_conn()
        |> Plug.Test.init_test_session(%{})
        |> Sudo.set_sudo_confirmed()
        |> Sudo.set_sudo_authenticated()

      assert Sudo.sudo_active?(conn)
      refute Sudo.sudo_confirmed?(conn)
    end
  end

  describe "confirmed: true" do
    test "redirects a session that only has the sudo granted on login and sets the flag" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user, sudo_confirmed: false)
        |> fetch_flash()
        |> Sudo.call(confirmed: true)

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
      assert get_session(conn, "sudo_force") == true
    end

    test "passes a session confirmed on the sudo page" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user, sudo: false)
        |> Sudo.set_sudo_confirmed()
        |> Sudo.call(confirmed: true)

      refute conn.halted
    end

    test "redirects once the confirmation is older than the sudo window" do
      user = insert(:user)
      expired = NaiveDateTime.add(NaiveDateTime.utc_now(), -3601, :second)

      conn =
        build_conn()
        |> test_login(user, sudo_at: expired)
        |> fetch_flash()
        |> Sudo.call(confirmed: true)

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
    end
  end

  describe "call/2" do
    test "allows GET request when sudo active" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> Sudo.call([])

      refute conn.halted
    end

    test "allows request when sudo is disabled" do
      app_env(:hexpm, :sudo, false)
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user, sudo: false)
        |> Sudo.call([])

      refute conn.halted
      refute Sudo.sudo_active?(conn)
    end

    test "redirects GET to /sudo when not active" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user, sudo: false)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
      assert get_session(conn, "sudo_return_to") == "/"
    end

    test "stores return path in session for GET requests" do
      user = insert(:user)

      conn =
        build_conn(:get, "/dashboard/security")
        |> test_login(user, sudo: false)
        |> fetch_flash()
        |> Sudo.call([])

      assert get_session(conn, "sudo_return_to") == "/dashboard/security"
    end

    test "does not store a return path for POST requests without a referer" do
      user = insert(:user)

      conn =
        build_conn(:post, "/dashboard/security/verify-tfa-code", %{})
        |> test_login(user, sudo: false)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
      refute get_session(conn, "sudo_return_to")
    end

    test "stores the referer path for POST requests" do
      user = insert(:user)

      conn =
        build_conn(:post, "/oauth/authorize", %{})
        |> put_req_header(
          "referer",
          "https://hex.pm/oauth/authorize?client_id=abc&redirect_uri=https%3A%2F%2Fexample.com%2Fcb"
        )
        |> test_login(user, sudo: false)
        |> fetch_flash()
        |> Sudo.call([])

      assert redirected_to(conn) == "/sudo"

      assert get_session(conn, "sudo_return_to") ==
               "/oauth/authorize?client_id=abc&redirect_uri=https%3A%2F%2Fexample.com%2Fcb"
    end

    test "ignores a referer whose path would leave the site" do
      user = insert(:user)

      conn =
        build_conn(:post, "/oauth/authorize", %{})
        |> put_req_header("referer", "https://hex.pm//evil.com")
        |> test_login(user, sudo: false)
        |> fetch_flash()
        |> Sudo.call([])

      assert redirected_to(conn) == "/sudo"
      refute get_session(conn, "sudo_return_to")
    end

    test "stale-but-active sudo + force: halts and redirects, sets flag; same sudo passes default mode" do
      user = insert(:user)
      stale_sudo_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -10, :minute)

      conn =
        build_conn()
        |> test_login(user, sudo_at: stale_sudo_at)
        |> fetch_flash()
        |> Sudo.call(force: true)

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
      assert get_session(conn, "sudo_force") == true

      conn2 =
        build_conn()
        |> test_login(user, sudo_at: stale_sudo_at)
        |> Sudo.call([])

      refute conn2.halted
    end

    test "fresh sudo + force: not halted" do
      user = insert(:user)

      conn =
        build_conn()
        |> test_login(user)
        |> Sudo.call(force: true)

      refute conn.halted
    end

    test "non-GET with valid form token, stale sudo, force: not halted" do
      user = insert(:user)
      path = "/dashboard/delete-account"
      token = Sudo.generate_form_token(user.id, "POST", path)
      stale_sudo_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -10, :minute)

      conn =
        build_conn(:post, path, %{"_sudo_token" => token})
        |> test_login(user, sudo_at: stale_sudo_at)
        |> Plug.Conn.assign(:current_user, user)
        |> Sudo.call(force: true)

      refute conn.halted
    end

    test "default mode redirect does not set sudo_force flag" do
      user = insert(:user)
      expired_sudo_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -3601, :second)

      conn =
        build_conn()
        |> test_login(user, sudo_at: expired_sudo_at)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
      assert get_session(conn, "sudo_force") == nil
    end
  end

  describe "form token" do
    test "allows POST with valid form token when sudo expired" do
      user = insert(:user)

      token =
        Sudo.generate_form_token(user.id, "POST", "/dashboard/security/change-password",
          signed_at: signed_during_sudo()
        )

      conn =
        build_conn(:post, "/dashboard/security/change-password", %{
          "_sudo_token" => token
        })
        |> test_login(user, sudo_at: expired_sudo_at())
        |> Plug.Conn.assign(:current_user, user)
        |> Sudo.call([])

      refute conn.halted
    end

    test "rejects form token signed after sudo expired" do
      user = insert(:user)

      token =
        Sudo.generate_form_token(user.id, "POST", "/dashboard/security/change-password")

      conn =
        build_conn(:post, "/dashboard/security/change-password", %{"_sudo_token" => token})
        |> test_login(user, sudo_at: expired_sudo_at())
        |> Plug.Conn.assign(:current_user, user)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
      assert redirected_to(conn) == "/sudo"
    end

    test "rejects form token signed at the moment sudo expired" do
      user = insert(:user)
      sudo_at = expired_sudo_at()

      token =
        Sudo.generate_form_token(user.id, "POST", "/dashboard/security/change-password",
          signed_at: NaiveDateTime.add(sudo_at, 60, :minute)
        )

      conn =
        build_conn(:post, "/dashboard/security/change-password", %{"_sudo_token" => token})
        |> test_login(user, sudo_at: sudo_at)
        |> Plug.Conn.assign(:current_user, user)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
    end

    test "rejects form token without a sudo session" do
      user = insert(:user)

      token =
        Sudo.generate_form_token(user.id, "POST", "/dashboard/security/change-password")

      conn =
        build_conn(:post, "/dashboard/security/change-password", %{"_sudo_token" => token})
        |> test_login(user, sudo: false)
        |> Plug.Conn.assign(:current_user, user)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
    end

    test "rejects form token for wrong path" do
      user = insert(:user)

      token =
        Sudo.generate_form_token(user.id, "POST", "/dashboard/security/change-password",
          signed_at: signed_during_sudo()
        )

      conn =
        build_conn(:post, "/dashboard/security/disable-tfa", %{"_sudo_token" => token})
        |> test_login(user, sudo_at: expired_sudo_at())
        |> Plug.Conn.assign(:current_user, user)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
    end

    test "rejects form token for wrong user" do
      user1 = insert(:user)
      user2 = insert(:user)

      token =
        Sudo.generate_form_token(user1.id, "POST", "/dashboard/security/change-password",
          signed_at: signed_during_sudo()
        )

      conn =
        build_conn(:post, "/dashboard/security/change-password", %{"_sudo_token" => token})
        |> test_login(user2, sudo_at: expired_sudo_at())
        |> Plug.Conn.assign(:current_user, user2)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
    end

    test "rejects form token for wrong method" do
      user = insert(:user)

      token =
        Sudo.generate_form_token(user.id, "POST", "/dashboard/keys",
          signed_at: signed_during_sudo()
        )

      conn =
        build_conn(:delete, "/dashboard/keys", %{"_sudo_token" => token})
        |> test_login(user, sudo_at: expired_sudo_at())
        |> Plug.Conn.assign(:current_user, user)
        |> fetch_flash()
        |> Sudo.call([])

      assert conn.halted
    end
  end

  defp expired_sudo_at, do: NaiveDateTime.add(NaiveDateTime.utc_now(), -61, :minute)

  defp signed_during_sudo, do: NaiveDateTime.add(NaiveDateTime.utc_now(), -59, :minute)
end
