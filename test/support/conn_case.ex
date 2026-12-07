defmodule HexpmWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  imports other functionality to make it easier
  to build and query models.

  Finally, if the test case interacts with the database,
  it cannot be async. For this reason, every test runs
  inside a transaction which is reset at the beginning
  of the test unless the test case is marked as async.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # Import conveniences for testing with connections
      alias Hexpm.{Fake, Repo}
      alias HexpmWeb.Router.Helpers, as: Routes

      import Ecto
      import Ecto.Query, only: [from: 2]
      import Plug.Conn
      import Phoenix.ConnTest
      import Mox
      import Hexpm.{Factory, TestHelpers}
      import unquote(__MODULE__)

      # The default endpoint for testing
      @endpoint HexpmWeb.Endpoint

      use HexpmWeb, :verified_routes
    end
  end

  setup do
    Process.put(Hexpm.LogLines, true)
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hexpm.RepoBase)
    Hexpm.Store.Memory.checkout()

    # Safe default for the shared audit-log card (rendered on the audit-log and
    # organization audit-log pages), which calls Hexpm.Geo.lookup_country/1.
    # Tests that assert on resolved locations override this stub.
    Mox.stub(Hexpm.Geo.Mock, :lookup_country, fn _ip -> nil end)

    test_pid = self()

    on_exit(fn ->
      case HexpmWeb.ApiSpecValidation.take_failures(test_pid) do
        [] ->
          :ok

        failures ->
          raise ExUnit.AssertionError,
            message:
              "API responses don't match HexpmWeb.ApiSpec:\n\n" <> Enum.join(failures, "\n\n")
      end
    end)

    :ok
  end

  @spec test_login(Plug.Conn.t(), Hexpm.Accounts.User.t(), keyword()) :: Plug.Conn.t()
  def test_login(conn, user, opts \\ []) do
    alias Hexpm.UserSessions

    sudo = Keyword.get(opts, :sudo, true)
    sudo_at = Keyword.get(opts, :sudo_at)
    sudo_confirmed = Keyword.get(opts, :sudo_confirmed, true)
    audit_data = test_audit_data(user)

    {:ok, _session, session_token} =
      UserSessions.create_browser_session(user, name: "Test Browser Session", audit: audit_data)

    session_data = %{"session_token" => Base.encode64(session_token)}

    sudo_at = sudo_at || (sudo && NaiveDateTime.utc_now())
    sudo_keys = ["sudo_authenticated_at" | List.wrap(sudo_confirmed && "sudo_confirmed_at")]

    session_data =
      if sudo_at do
        Enum.reduce(sudo_keys, session_data, &Map.put(&2, &1, NaiveDateTime.to_iso8601(sudo_at)))
      else
        session_data
      end

    Plug.Test.init_test_session(conn, session_data)
  end

  @doc """
  Signs `conn` in the way the Hex client does after `mix hex.user auth`, with
  the TOTP code OAuth writes need. The user needs two-factor authentication.
  """
  @spec test_oauth_login(Plug.Conn.t(), Hexpm.Accounts.User.t(), [String.t()]) :: Plug.Conn.t()
  def test_oauth_login(conn, user, scopes \\ ["api"]) do
    client = Hexpm.Factory.insert(:oauth_client)
    session = Hexpm.Factory.insert(:oauth_session, user: user, client_id: client.client_id)

    {:ok, token} =
      Hexpm.OAuth.Tokens.create_and_insert_for_user(
        user,
        client.client_id,
        scopes,
        "urn:ietf:params:oauth:grant-type:device_code",
        "test",
        user_session_id: session.id
      )

    conn
    |> Plug.Conn.put_req_header("authorization", "Bearer #{token.access_token}")
    |> Plug.Conn.put_req_header(
      "x-hex-otp",
      Hexpm.Accounts.TFA.time_based_token(hd(user.tfa.apps).secret)
    )
  end

  def test_audit_data(user) do
    %{
      user: user,
      auth_credential: nil,
      user_agent: "TEST",
      remote_ip: "127.0.0.1"
    }
  end

  def json_post(conn, path, params) do
    conn
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Phoenix.ConnTest.dispatch(HexpmWeb.Endpoint, :post, path, JSON.encode!(params))
  end

  def mock_captcha_success(_context \\ %{}) do
    mock_captcha(true)
    :ok
  end

  def mock_captcha_failure(_context \\ %{}) do
    mock_captcha(false)
    :ok
  end

  def mock_captcha(success) do
    Mox.expect(
      Hexpm.HTTP.Mock,
      :post,
      fn "https://hcaptcha.com/siteverify", headers, params ->
        assert headers == [{"content-type", "application/x-www-form-urlencoded"}]
        assert params == %{response: "captcha", secret: "secret"}
        {:ok, 200, [{"content-type", "application/json"}], %{"success" => success}}
      end
    )
  end

  def mock_github_auth_success(conn, uid, email, opts \\ []) do
    name = Keyword.get(opts, :name, "Test User")
    nickname = Keyword.get(opts, :nickname, "testuser")
    email_verified = Keyword.get(opts, :email_verified, true)

    auth = %Ueberauth.Auth{
      provider: :github,
      uid: uid,
      info: %Ueberauth.Auth.Info{
        email: email,
        name: name,
        nickname: nickname
      },
      credentials: %Ueberauth.Auth.Credentials{},
      extra: %Ueberauth.Auth.Extra{
        raw_info: %{
          user: %{
            "login" => nickname,
            "email" => nil,
            "emails" => [%{"email" => email, "primary" => true, "verified" => email_verified}]
          }
        }
      }
    }

    conn
    |> Plug.Test.init_test_session(%{})
    |> Phoenix.Controller.fetch_flash()
    |> Plug.Conn.fetch_query_params()
    |> Plug.Conn.assign(:ueberauth_auth, auth)
    |> Plug.Conn.assign(:current_user, nil)
    |> Plug.Conn.assign(:current_organization, nil)
    |> Plug.Conn.assign(:user_agent, "TEST")
  end

  def mock_github_auth_failure(conn) do
    failure = %Ueberauth.Failure{
      errors: [
        %Ueberauth.Failure.Error{
          message: "Authentication failed",
          message_key: "auth_failed"
        }
      ],
      provider: :github,
      strategy: Ueberauth.Strategy.Github
    }

    conn
    |> Plug.Test.init_test_session(%{})
    |> Phoenix.Controller.fetch_flash()
    |> Plug.Conn.fetch_query_params()
    |> Plug.Conn.assign(:ueberauth_failure, failure)
  end
end
