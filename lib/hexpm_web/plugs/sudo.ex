defmodule HexpmWeb.Plugs.Sudo do
  @moduledoc """
  Plug that enforces sudo mode for sensitive operations.

  Sudo mode requires users to re-authenticate when accessing sensitive dashboard pages.
  The authentication duration is configured via `:hexpm, :sudo_timeout` and is
  automatically granted on login.

  On GET requests where sudo is active, a signed form token is stored in
  `conn.assigns.sudo_form_token`. Forms on sudo-protected pages should include
  this as a hidden field. On non-GET requests, the plug accepts either active
  sudo or a valid form token, so form submissions work even if sudo expires
  between page load and form submit.

  Pass `force: true` to require a fresh authentication (`:hexpm, :sudo_force_timeout`)
  regardless of the rolling sudo window — used for destructive pages like account
  deletion. The signed form token still covers non-GET submissions.

  Pass `confirmed: true` to require a verification made on the sudo page since
  login, within `:hexpm, :sudo_timeout`. The sudo granted on login doesn't
  count — used for the admin dashboard.

  Usage in controllers:
      plug HexpmWeb.Plugs.Sudo
      plug HexpmWeb.Plugs.Sudo, force: true
      plug HexpmWeb.Plugs.Sudo, confirmed: true
  """

  use HexpmWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  @behaviour Plug

  @token_salt "sudo_form_token"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, opts) do
    mode = mode(opts)

    cond do
      disabled?() ->
        conn

      # The sudo timestamp is the moderator's.
      Map.get(conn.assigns, :impersonator) ->
        if conn.method in ~w(GET HEAD),
          do: conn,
          else: HexpmWeb.Plugs.Impersonation.refuse(conn)

      sudo_satisfied?(conn, mode) ->
        conn

      conn.method != "GET" and valid_form_token?(conn) ->
        conn

      true ->
        return_to =
          if conn.method == "GET" do
            full_request_path(conn)
          else
            referer_path(conn)
          end

        conn
        |> put_force_flag(mode != :active)
        |> redirect_to_sudo(return_to)
        |> halt()
    end
  end

  @spec mode(keyword()) :: :active | :fresh | :confirmed
  defp mode(opts) do
    cond do
      Keyword.get(opts, :force, false) -> :fresh
      Keyword.get(opts, :confirmed, false) -> :confirmed
      true -> :active
    end
  end

  @spec sudo_satisfied?(Plug.Conn.t(), :active | :fresh | :confirmed) :: boolean()
  defp sudo_satisfied?(conn, :active), do: sudo_active?(conn)
  defp sudo_satisfied?(conn, :fresh), do: sudo_fresh?(conn)
  defp sudo_satisfied?(conn, :confirmed), do: sudo_confirmed?(conn)

  @spec put_force_flag(Plug.Conn.t(), boolean()) :: Plug.Conn.t()
  defp put_force_flag(conn, true), do: put_session(conn, "sudo_force", true)
  defp put_force_flag(conn, false), do: conn

  @doc """
  Redirects to the sudo verification page with a return URL.

  This can be used directly in controllers when manual sudo checks are needed:

      if not Sudo.sudo_active?(conn) do
        Sudo.redirect_to_sudo(conn, ~p"/some/path")
      end
  """
  @spec redirect_to_sudo(Plug.Conn.t(), String.t() | nil) :: Plug.Conn.t()
  def redirect_to_sudo(conn, return_to) do
    conn =
      if return_to do
        put_session(conn, "sudo_return_to", return_to)
      else
        conn
      end

    redirect(conn, to: ~p"/sudo")
  end

  @spec full_request_path(Plug.Conn.t()) :: String.t()
  defp full_request_path(conn) do
    case conn.query_string do
      "" -> conn.request_path
      qs -> conn.request_path <> "?" <> qs
    end
  end

  # A form submission can't be replayed after verifying, so the page the form
  # was on is where the person can try again.
  @spec referer_path(Plug.Conn.t()) :: String.t() | nil
  defp referer_path(conn) do
    with [referer | _] <- get_req_header(conn, "referer"),
         %URI{path: path, query: query} when is_binary(path) <- URI.parse(referer) do
      HexpmWeb.ControllerHelpers.safe_return_path(if(query, do: path <> "?" <> query, else: path))
    else
      _ -> nil
    end
  end

  @spec sudo_active?(Plug.Conn.t()) :: boolean()
  def sudo_active?(conn) do
    authenticated_within?(conn, sudo_timeout())
  end

  @spec sudo_fresh?(Plug.Conn.t()) :: boolean()
  def sudo_fresh?(conn) do
    authenticated_within?(conn, sudo_force_timeout())
  end

  @spec sudo_confirmed?(Plug.Conn.t()) :: boolean()
  def sudo_confirmed?(conn) do
    authenticated_within?(conn, sudo_timeout(), "sudo_confirmed_at")
  end

  @spec authenticated_within?(Plug.Conn.t(), Duration.t(), String.t()) :: boolean()
  defp authenticated_within?(conn, duration, key \\ "sudo_authenticated_at") do
    case authenticated_at(conn, key) do
      nil ->
        false

      authenticated_at ->
        expires_at = NaiveDateTime.shift(authenticated_at, duration)
        NaiveDateTime.compare(NaiveDateTime.utc_now(), expires_at) == :lt
    end
  end

  @spec authenticated_at(Plug.Conn.t(), String.t()) :: NaiveDateTime.t() | nil
  defp authenticated_at(conn, key) do
    with timestamp_string when is_binary(timestamp_string) <- get_session(conn, key),
         {:ok, authenticated_at} <- NaiveDateTime.from_iso8601(timestamp_string) do
      authenticated_at
    else
      _ -> nil
    end
  end

  @spec sudo_timeout() :: Duration.t()
  defp sudo_timeout do
    Application.fetch_env!(:hexpm, :sudo_timeout)
  end

  # The form token only has to survive the gap between rendering a sudo-gated
  # page and submitting it, so it's only accepted when it was signed inside the
  # session's sudo window and it expires a sudo window after signing. Without a
  # bound any old copy of that page's HTML carries a token that works forever.
  @spec sudo_timeout_seconds() :: non_neg_integer()
  defp sudo_timeout_seconds do
    now = NaiveDateTime.utc_now()
    NaiveDateTime.diff(NaiveDateTime.shift(now, sudo_timeout()), now)
  end

  @spec disabled?() :: boolean()
  defp disabled? do
    Application.get_env(:hexpm, :sudo, true) == false
  end

  @spec sudo_force_timeout() :: Duration.t()
  defp sudo_force_timeout do
    Application.fetch_env!(:hexpm, :sudo_force_timeout)
  end

  @spec set_sudo_authenticated(Plug.Conn.t()) :: Plug.Conn.t()
  def set_sudo_authenticated(conn) do
    conn
    |> put_session("sudo_authenticated_at", now())
    |> delete_session("sudo_confirmed_at")
  end

  @doc """
  Records a verification made on the sudo page, which also satisfies
  `confirmed: true`.
  """
  @spec set_sudo_confirmed(Plug.Conn.t()) :: Plug.Conn.t()
  def set_sudo_confirmed(conn) do
    conn
    |> put_session("sudo_authenticated_at", now())
    |> put_session("sudo_confirmed_at", now())
  end

  defp now(), do: NaiveDateTime.utc_now() |> NaiveDateTime.to_iso8601()

  @doc """
  Generates a signed sudo form token for the given method and action.

  The token binds to the current user, the HTTP method, and the form action path,
  so it can only be used for the specific endpoint the form targets. It also
  carries the time it was signed, and the plug only accepts it when that time
  falls inside the session's sudo window.

  ## Options

    * `:signed_at` - the signing time as a UTC `NaiveDateTime`, defaults to now
  """
  @spec generate_form_token(integer(), String.t(), String.t(), keyword()) :: String.t()
  def generate_form_token(user_id, method, action, opts \\ []) do
    signed_at =
      opts
      |> Keyword.get_lazy(:signed_at, &NaiveDateTime.utc_now/0)
      |> DateTime.from_naive!("Etc/UTC")

    Phoenix.Token.sign(
      HexpmWeb.Endpoint,
      @token_salt,
      {user_id, method, action, DateTime.to_unix(signed_at, :microsecond)},
      signed_at: DateTime.to_unix(signed_at)
    )
  end

  @spec valid_form_token?(Plug.Conn.t()) :: boolean()
  defp valid_form_token?(conn) do
    case conn.params["_sudo_token"] do
      token when is_binary(token) ->
        case Phoenix.Token.verify(HexpmWeb.Endpoint, @token_salt, token,
               max_age: sudo_timeout_seconds()
             ) do
          {:ok, {user_id, method, action, signed_at}} ->
            user_id == conn.assigns.current_user.id and
              method == conn.method and
              action == conn.request_path and
              signed_during_sudo?(conn, signed_at)

          _ ->
            false
        end

      _ ->
        false
    end
  end

  @spec signed_during_sudo?(Plug.Conn.t(), integer()) :: boolean()
  defp signed_during_sudo?(conn, signed_at) do
    case authenticated_at(conn, "sudo_authenticated_at") do
      nil ->
        false

      authenticated_at ->
        signed_at =
          signed_at |> DateTime.from_unix!(:microsecond) |> DateTime.to_naive()

        expires_at = NaiveDateTime.shift(authenticated_at, sudo_timeout())

        NaiveDateTime.compare(signed_at, authenticated_at) != :lt and
          NaiveDateTime.compare(signed_at, expires_at) == :lt
    end
  end
end
