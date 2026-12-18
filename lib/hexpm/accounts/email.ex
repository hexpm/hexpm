defmodule Hexpm.Accounts.Email do
  use Hexpm.Schema

  @derive HexpmWeb.Stale

  # Deliberately loose: one @ with something on each side, and no whitespace
  # or control characters anywhere.
  @format ~r/\A[^[:space:][:cntrl:]@]+@[^[:space:][:cntrl:]@]+\z/

  schema "emails" do
    field :email, :string
    field :verified, :boolean, default: false
    field :verified_at, :utc_datetime_usec
    field :primary, :boolean, default: false
    field :public, :boolean, default: false
    field :gravatar, :boolean, default: false
    field :verification_key_hash, :binary, redact: true
    field :verification_key, :string, virtual: true, redact: true
    field :verification_expiry, :utc_datetime_usec

    belongs_to :user, User

    timestamps()
  end

  def format(), do: @format

  def changeset(email, type, params, verified? \\ not Application.get_env(:hexpm, :user_confirm))

  def changeset(email, :first, params, verified?) do
    changeset(email, :create, params, verified?)
    |> put_change(:primary, true)
    |> put_change(:public, true)
  end

  def changeset(email, :create, params, verified?) do
    cast(email, params, ~w(email)a)
    |> validate_confirmation(:email, message: "does not match email")
    |> downcase_and_validate_email()
    |> validate_verified_email_exists(:email, message: "already in use")
    |> put_change(:verified, verified?)
    |> put_change(:verified_at, if(verified?, do: DateTime.utc_now()))
    |> put_verification_key()
  end

  def changeset(email, :create_for_org, params, false) do
    cast(email, params, ~w(email public gravatar)a)
    |> downcase_and_validate_email()
    |> put_change(:verified, false)
  end

  def verification(email) do
    email
    |> change()
    |> put_verification_key()
  end

  def verified?(%__MODULE__{verified_at: verified_at}), do: not is_nil(verified_at)

  def verify?(nil, _key), do: false

  def verify?(email, key) do
    key_hash = email.verification_key_hash

    valid_key? =
      is_binary(key_hash) and is_binary(key) and Plug.Crypto.secure_compare(key_hash, hash(key))

    within_time? = Hexpm.Utils.within_last_day?(email.verification_expiry)
    valid_key? and within_time?
  end

  def verify(email) do
    change(email, %{
      verified: true,
      verified_at: DateTime.utc_now(),
      verification_key_hash: nil,
      verification_expiry: nil
    })
    |> unique_constraint(:email, name: "emails_email_key", message: "already in use")
    |> unique_constraint(:email, name: "emails_email_verified_at_key", message: "already in use")
  end

  def update_email(email, new_address) do
    change(email, %{email: new_address})
    |> downcase_and_validate_email()
  end

  def toggle_flag(email, flag, value) do
    change(email, %{flag => value})
  end

  def order_emails(emails) do
    Enum.sort_by(emails, &[not &1.primary, not &1.public, not verified?(&1), -&1.id])
  end

  defp put_verification_key(changeset) do
    key = Auth.gen_key()

    changeset
    |> put_change(:verification_key, key)
    |> put_change(:verification_key_hash, hash(key))
    |> put_change(:verification_expiry, DateTime.utc_now())
  end

  defp hash(key), do: :crypto.hash(:sha256, key)

  defp downcase_and_validate_email(changeset) do
    changeset
    |> validate_required(~w(email)a)
    |> update_change(:email, &String.downcase/1)
    |> validate_length(:email, count: :bytes, max: 255)
    |> validate_format(:email, @format)
    |> validate_domain_not_blocked()
    |> unique_constraint(:email, name: "emails_email_key")
    |> unique_constraint(:email, name: "emails_email_verified_at_key")
    |> unique_constraint(:email, name: "emails_email_user_key")
  end

  defp validate_domain_not_blocked(changeset) do
    prepare_changes(changeset, fn changeset ->
      email = get_change(changeset, :email)

      if email && changeset.repo.exists?(BlockedEmailDomain.by_email(email)) do
        add_error(changeset, :email, "uses a blocked domain")
      else
        changeset
      end
    end)
  end
end
