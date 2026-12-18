defmodule HexpmWeb.EmailVerificationController do
  use HexpmWeb, :controller

  def show(conn, _params) do
    render_show(conn)
  end

  def create(conn, %{"username" => username, "email" => email_address} = params) do
    if HexpmWeb.Captcha.verify(params["h-captcha-response"]) do
      if user = Users.get_by_username(username, [:emails]) do
        if email = Enum.find(user.emails, &(&1.email == email_address)) do
          Users.email_verification(user, email)
        end
      end

      conn
      |> put_flash(
        :info,
        "If this email exists in our database and is not already verified, you will receive a verification link at informed email: #{email_address}."
      )
      |> redirect(to: ~p"/")
    else
      conn
      |> put_status(400)
      |> put_flash(:error, "Oops, something went wrong!")
      |> render_show("Please complete the captcha to send verification email")
    end
  end

  def verify(conn, %{"username" => username, "email" => email, "key" => key} = params) do
    case Users.verify_email(username, email, key, conn.assigns.current_user) do
      :ok ->
        conn
        |> put_flash(:info, "Your email #{email} has been verified.")
        |> redirect(to: ~p"/")

      {:error, :login_required} when is_nil(conn.assigns.current_user) ->
        return_path = ~p"/email/verify?#{Map.take(params, ["username", "email", "key"])}"

        conn
        |> put_flash(:info, "Log in to verify your email #{email}.")
        |> redirect(to: ~p"/login?return=#{return_path}")

      {:error, :login_required} ->
        conn
        |> put_flash(:error, "Log in as #{username} to verify the email #{email}.")
        |> redirect(to: ~p"/")

      :error ->
        conn
        |> put_flash(:error, "Your email #{email} failed to verify.")
        |> redirect(to: ~p"/")
    end
  end

  defp render_show(conn, captcha_error \\ nil) do
    render(
      conn,
      "show.html",
      title: "Verify email",
      captcha_error: captcha_error
    )
  end
end
