defmodule HexpmWeb.Dashboard.EmailView do
  use HexpmWeb, :view
  import HexpmWeb.Dashboard.Email.Components.EmailManagementCard
  import HexpmWeb.Dashboard.Email.Components.EmailOptionsCard

  def public_email_options(user) do
    emails =
      user.emails
      |> Email.order_emails()
      |> Enum.filter(&Email.verified?/1)
      |> Enum.map(&{&1.email, &1.email})

    [{"Don't show a public email address", "none"}] ++ emails
  end

  def public_email_value(user) do
    User.email(user, :public) || "none"
  end

  def gravatar_email_options(user) do
    emails =
      user.emails
      |> Enum.filter(&Email.verified?/1)
      |> Enum.map(&{&1.email, &1.email})

    [{"Don't show an avatar", "none"}] ++ emails
  end

  def gravatar_email_value(user) do
    User.email(user, :gravatar) || "none"
  end
end
