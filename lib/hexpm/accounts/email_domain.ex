defmodule Hexpm.Accounts.EmailDomain do
  use Hexpm.Schema

  schema "email_domains" do
    field :host, :string
    field :registered_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
    field :lapsed_at, :utc_datetime_usec
    field :nxdomain_since, :utc_datetime_usec
    field :last_checked_at, :utc_datetime_usec

    timestamps()
  end

  @doc "The lowercased text after the last @ of an address, in a query."
  defmacro host(email) do
    quote do
      fragment("lower(substring(? from '[^@]*$'))", unquote(email))
    end
  end

  @doc """
  Personal accounts' addresses that mail may reach someone else at: the domain
  was seen lapsed, or was registered, after the address was last verified.
  """
  def blocked_emails() do
    from(email in Email,
      join: user in assoc(email, :user),
      join: domain in __MODULE__,
      as: :domain,
      on: domain.host == host(email.email),
      where: is_nil(user.organization_id),
      where:
        domain.lapsed_at > coalesce(email.verified_at, email.inserted_at) or
          domain.registered_at > coalesce(email.verified_at, email.inserted_at)
    )
  end
end
