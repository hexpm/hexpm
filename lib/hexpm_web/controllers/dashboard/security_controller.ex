defmodule HexpmWeb.Dashboard.SecurityController do
  use HexpmWeb, :controller
  alias Hexpm.Accounts.{TFA, User, Users, UserProviders}
  alias HexpmWeb.Plugs.ContentSecurityPolicy

  plug :requires_login
  plug HexpmWeb.Plugs.Sudo

  def index(conn, params) do
    user = conn.assigns.current_user
    conn = put_tfa_return(conn, user, params["return"])
    tfa_error = params["tfa_error"]
    show_modal = params["show_tfa_modal"]
    tfa_secret = get_session(conn, :tfa_setup_secret)

    cond do
      # TFA error - reopen modal with error
      tfa_error == "invalid_code" and tfa_secret ->
        conn
        |> assign(:show_tfa_modal, true)
        |> assign(:tfa_error, "invalid_code")
        |> assign(:tfa_secret, tfa_secret)
        |> render_index(User.update_password(user, %{}))

      # User clicked "Enable" OR "Add authenticator app" - show modal for setup
      show_modal == "true" and tfa_secret ->
        conn
        |> assign(:show_tfa_modal, true)
        |> assign(:tfa_error, nil)
        |> assign(:tfa_secret, tfa_secret)
        |> render_index(User.update_password(user, %{}))

      # Normal case
      true ->
        conn
        |> assign(:show_tfa_modal, false)
        |> assign(:tfa_error, nil)
        |> assign(:tfa_secret, nil)
        |> render_index(User.update_password(user, %{}))
    end
  end

  def enable_tfa(conn, _params) do
    # Generate secret and store in session (not in DB)
    # TFA will only be enabled after user verifies the code
    secret = TFA.generate_secret()

    message =
      if User.tfa_enabled?(conn.assigns.current_user),
        do: "Please scan the QR code with the authenticator app you want to add.",
        else: "Please scan the QR code to complete two-factor authentication setup."

    conn
    |> put_session(:tfa_setup_secret, secret)
    |> put_flash(:info, message)
    |> redirect(to: ~p"/dashboard/security?show_tfa_modal=true")
  end

  def disable_tfa(conn, _params) do
    case Users.tfa_disable(conn.assigns.current_user, audit: audit_data(conn)) do
      %User{} ->
        conn
        |> delete_session(:tfa_setup_secret)
        |> put_flash(:info, "Two factor authentication has been disabled.")
        |> redirect(to: ~p"/dashboard/security")

      {:error, :organization_tfa_required} ->
        conn
        |> put_flash(
          :error,
          "You can't disable 2FA while an organization requires it, including during its transition."
        )
        |> redirect(to: ~p"/dashboard/security")
    end
  end

  def recovery_codes(conn, _params) do
    user = conn.assigns.current_user

    if User.tfa_enabled?(user) do
      render(conn, "recovery_codes.html",
        title: "Dashboard - Recovery codes",
        container: "container page dashboard",
        codes: user.tfa.recovery_codes
      )
    else
      conn
      |> put_flash(:error, "Enable two-factor authentication to get recovery codes.")
      |> redirect(to: ~p"/dashboard/security")
    end
  end

  def rotate_recovery_codes(conn, _params) do
    user = conn.assigns.current_user

    case Users.tfa_rotate_recovery_codes(user, audit: audit_data(conn)) do
      %User{} ->
        conn
        |> put_flash(:info, "New two-factor recovery codes successfully generated.")
        |> redirect(to: ~p"/dashboard/security/recovery-codes")

      {:error, _} ->
        conn
        |> put_flash(:error, "Enable two-factor authentication before generating recovery codes.")
        |> redirect(to: ~p"/dashboard/security")
    end
  end

  def verify_tfa_code(conn, %{"verification_code" => verification_code} = params) do
    user = conn.assigns.current_user
    secret = get_session(conn, :tfa_setup_secret)

    if secret do
      case Users.tfa_add_app(user, params["name"], secret, verification_code,
             audit: audit_data(conn)
           ) do
        {:ok, _user} ->
          return_to = get_session(conn, :tfa_return_to) || ~p"/dashboard/security"

          message =
            if User.tfa_enabled?(user),
              do: "Authenticator app has been added.",
              else: "Two-factor authentication has been enabled."

          conn
          |> delete_session(:tfa_return_to)
          |> delete_session(:tfa_setup_secret)
          |> put_flash(:info, message)
          |> redirect(to: return_to)

        :error ->
          conn
          |> put_flash(:error, "Your verification code was incorrect. Please try again.")
          |> redirect(to: ~p"/dashboard/security?tfa_error=invalid_code")

        {:error, :too_many_apps} ->
          conn
          |> delete_session(:tfa_setup_secret)
          |> put_flash(
            :error,
            "You can't add more than #{TFA.max_apps()} authenticator apps. Remove one before adding another."
          )
          |> redirect(to: ~p"/dashboard/security")

        {:error, %Ecto.Changeset{} = changeset} ->
          errors = HexpmWeb.ControllerHelpers.translate_errors(changeset)

          conn
          |> put_status(400)
          |> assign(:show_tfa_modal, true)
          |> assign(:tfa_error, "invalid_name")
          |> assign(:tfa_name, params["name"])
          |> assign(:tfa_name_error, Map.get(errors, :name, "is invalid"))
          |> assign(:tfa_secret, secret)
          |> render_index(User.update_password(user, %{}))
      end
    else
      conn
      |> put_flash(:error, "Two-factor authentication setup has not been started.")
      |> redirect(to: ~p"/dashboard/security")
    end
  end

  def remove_tfa_app(conn, %{"id" => id}) do
    case Users.tfa_remove_app(conn.assigns.current_user, id, audit: audit_data(conn)) do
      {:ok, _user} ->
        conn
        |> put_flash(:info, "Authenticator app has been removed.")
        |> redirect(to: ~p"/dashboard/security")

      {:error, :last_app} ->
        conn
        |> put_flash(
          :error,
          "You can't remove your only authenticator app. Disable two-factor authentication instead."
        )
        |> redirect(to: ~p"/dashboard/security")

      {:error, :not_found} ->
        conn
        |> put_flash(:error, "Authenticator app not found.")
        |> redirect(to: ~p"/dashboard/security")
    end
  end

  def change_password(conn, params) do
    user = conn.assigns.current_user
    session = conn.assigns.current_session
    revoke_keys? = get_in(params, ["user", "revoke_keys"]) == "yes"
    audit = audit_data(conn)

    case Users.update_password(user, session, params["user"], revoke_keys?, audit: audit) do
      {:ok, _user} ->
        breached? = Hexpm.Pwned.password_breached?(params["user"]["password"])

        conn
        |> put_flash(:info, "Your password has been updated.")
        |> maybe_put_flash(breached?)
        |> redirect(to: ~p"/dashboard/security")

      {:error, changeset} ->
        conn
        |> put_status(400)
        |> render_index(changeset)
    end
  end

  def connect_github(conn, _params) do
    conn
    |> put_session("provider_link", %{
      "at" => NaiveDateTime.utc_now() |> NaiveDateTime.to_iso8601(),
      "provider" => "github"
    })
    |> redirect(to: ~p"/auth/github")
  end

  def disconnect_github(conn, _params) do
    user = Hexpm.Repo.preload(conn.assigns.current_user, :user_providers)

    case UserProviders.get_for_user(user, "github") do
      nil ->
        conn
        |> put_flash(:error, "GitHub account is not connected.")
        |> redirect(to: ~p"/dashboard/security")

      user_provider ->
        if User.can_remove_provider?(user, "github") do
          case UserProviders.delete(user_provider, audit: audit_data(conn)) do
            :ok ->
              conn
              |> put_flash(:info, "GitHub account disconnected successfully.")
              |> redirect(to: ~p"/dashboard/security")

            {:error, _changeset} ->
              conn
              |> put_flash(:error, "Failed to disconnect GitHub account.")
              |> redirect(to: ~p"/dashboard/security")
          end
        else
          conn
          |> put_flash(:error, "Cannot disconnect GitHub account. Please add a password first.")
          |> redirect(to: ~p"/dashboard/security")
        end
    end
  end

  def add_password(conn, %{"user" => params}) do
    user = conn.assigns.current_user

    case Users.add_password_to_user(user, params, audit: audit_data(conn)) do
      {:ok, _user} ->
        breached? = Hexpm.Pwned.password_breached?(params["password"])

        conn
        |> put_flash(:info, "Password added successfully.")
        |> maybe_put_flash(breached?)
        |> redirect(to: ~p"/dashboard/security")

      {:error, changeset} ->
        conn
        |> put_status(400)
        |> assign(:add_password_changeset, changeset)
        |> render_index(User.update_password(user, %{}))
    end
  end

  def remove_password(conn, _params) do
    user = Hexpm.Repo.preload(conn.assigns.current_user, :user_providers)

    case Users.remove_password_from_user(user, audit: audit_data(conn)) do
      {:ok, _user} ->
        conn
        |> put_flash(:info, "Password removed successfully.")
        |> redirect(to: ~p"/dashboard/security")

      {:error, changeset} ->
        errors = HexpmWeb.ControllerHelpers.translate_errors(changeset)
        error_message = errors |> Map.values() |> List.flatten() |> Enum.join(", ")

        conn
        |> put_flash(:error, "Failed to remove password: #{error_message}")
        |> redirect(to: ~p"/dashboard/security")
    end
  end

  defp render_index(conn, password_changeset) do
    user = conn.assigns.current_user

    add_password_changeset =
      conn.assigns[:add_password_changeset] ||
        if user.password do
          User.update_password(user, %{})
        else
          User.add_password(user, %{})
        end

    conn
    |> allow_github_form_action(user)
    |> render(
      "index.html",
      title: "Dashboard - Security",
      container: "container page dashboard",
      password_changeset: password_changeset,
      add_password_changeset: add_password_changeset
    )
  end

  defp allow_github_form_action(conn, user) do
    if UserProviders.has_provider?(user, "github") do
      conn
    else
      ContentSecurityPolicy.allow_form_action(conn, "https://github.com/login/oauth/authorize")
    end
  end

  # A page that requires 2FA links here with itself as `return`, and enabling
  # 2FA sends the user back there.
  defp put_tfa_return(conn, user, return) do
    path = safe_return_path(return)

    if path && not User.tfa_enabled?(user),
      do: put_session(conn, :tfa_return_to, path),
      else: conn
  end

  defp maybe_put_flash(conn, false), do: conn

  defp maybe_put_flash(conn, true) do
    put_flash(conn, :raw_error, password_breached_message())
  end
end
