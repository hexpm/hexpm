defmodule Hexpm.Accounts.Organization do
  use Hexpm.Schema

  @derive HexpmWeb.Stale
  @derive {Phoenix.Param, key: :name}
  @month_seconds 31 * 24 * 60 * 60

  schema "organizations" do
    field :name, :string
    field :billing_active, :boolean, default: false
    field :require_staged_publishing, :boolean, default: false
    field :billing_override, :boolean
    field :billing_seats, :integer
    field :trial_end, :utc_datetime_usec
    field :tfa_required_at, :utc_datetime_usec
    field :tfa_policy_updated_at, :utc_datetime_usec
    field :tfa_policy_revision, :integer, default: 0
    field :billing_inactive_since, :utc_datetime_usec
    field :deletion_scheduled_at, :utc_datetime_usec
    field :deletion_notices, {:array, :string}, default: []
    timestamps()

    has_one :repository, Repository
    has_one :user, User
    has_many :organization_users, OrganizationUser
    has_many :users, through: [:organization_users, :user]
    has_many :keys, Key
    has_many :audit_logs, AuditLog, foreign_key: :organization_id
    has_many :policies, Hexpm.Repository.Policy
    has_one :sso_connection, Hexpm.Accounts.SSO.Connection
    has_many :sso_identities, Hexpm.Accounts.SSO.Identity
  end

  @name_regex ~r"\A[a-z0-9_]+\z"
  @roles ~w(admin write read)

  @reserved_names Enum.uniq(Hexpm.Repository.Package.reserved_names() ++ ~w(phoenix acme))

  def changeset(struct, params) do
    cast(struct, params, ~w(name)a)
    |> validate_required(~w(name)a)
    |> unique_constraint(:name)
    |> update_change(:name, &String.downcase/1)
    |> validate_length(:name, min: 3)
    |> validate_length(:name, count: :bytes, max: 63)
    |> validate_format(:name, @name_regex)
    |> validate_format(:name, ~r"\A[^_](.*[^_])?\z",
      message: "can't start or end with an underscore"
    )
    |> validate_exclusion(:name, @reserved_names)
    |> validate_name_not_reserved()
  end

  defp validate_name_not_reserved(changeset) do
    prepare_changes(changeset, fn changeset ->
      name = get_field(changeset, :name)

      if name && changeset.repo.exists?(ReservedUsername.by_name(name)) do
        add_error(changeset, :name, "has already been taken")
      else
        changeset
      end
    end)
  end

  def build_from_user(user) do
    changeset(%Organization{}, %{name: user.username})
  end

  def add_member(struct, params) do
    cast(struct, params, ~w(role)a)
    |> validate_required(~w(role)a)
    |> validate_inclusion(:role, @roles)
    |> unique_constraint(
      :user_id,
      name: "organization_users_organization_id_user_id_index",
      message: "is already member"
    )
  end

  def change_role(struct, params) do
    cast(struct, params, ~w(role)a)
    |> validate_required(~w(role)a)
    |> validate_inclusion(:role, @roles)
  end

  def access(organization, user, role) do
    from(
      ou in OrganizationUser,
      where: ou.organization_id == ^organization.id,
      where: ou.user_id == ^user.id,
      where: ou.role in ^role_or_higher(role),
      select: count() >= 1
    )
  end

  # Admins are the members an organization notice is written to, and an
  # unverified address is one we never confirmed reaches anyone.
  def all_admin_notifiable_emails(opts) do
    query =
      from(
        o in Hexpm.Accounts.Organization,
        join: ou in assoc(o, :organization_users),
        join: u in assoc(ou, :user),
        join: e in assoc(u, :emails),
        where: ou.role == "admin",
        where: not is_nil(e.verified_at) and e.primary,
        where: is_nil(u.deactivated_at),
        distinct: true,
        select: e.email
      )

    case Keyword.fetch(opts, :billing_active) do
      {:ok, billing_active} -> from(o in query, where: o.billing_active == ^billing_active)
      :error -> query
    end
  end

  def role_or_higher("read"), do: ["read", "write", "admin"]
  def role_or_higher("write"), do: ["write", "admin"]
  def role_or_higher("admin"), do: ["admin"]

  def hexpm(opts \\ []) do
    repository =
      if Keyword.get(opts, :recursive, true) do
        Repository.hexpm(recursive: false)
      else
        %Ecto.Association.NotLoaded{}
      end

    %__MODULE__{
      id: 1,
      name: "hexpm",
      billing_active: true,
      repository: repository
    }
  end

  def verify_permissions(%Organization{}, "api", _resource) do
    {:ok, nil}
  end

  def verify_permissions(%Organization{}, domain, nil)
      when domain in ~w(publish owners keys members administration) do
    {:ok, nil}
  end

  def verify_permissions(%Organization{} = organization, domain, name)
      when domain in ["publish", "owners"] and is_binary(name) do
    verify_permissions(organization, "package", name)
  end

  def verify_permissions(%Organization{} = organization, "package", name) when is_binary(name) do
    case String.split(name, "/", parts: 2) do
      [organization_name, package_name] when organization_name == organization.name ->
        case Packages.get(organization_name, package_name) do
          nil -> :error
          package -> {:ok, package}
        end

      _ ->
        :error
    end
  end

  def verify_permissions(%Organization{name: name} = organization, domain, name)
      when domain in ["repository", "docs"] do
    {:ok, organization}
  end

  def verify_permissions(%Organization{}, _domain, _resource), do: :error

  def billing_active?(%Organization{billing_active: active} = organization) do
    active or trialing?(organization)
  end

  def trialing?(%Organization{trial_end: nil}), do: false

  def trialing?(%Organization{trial_end: trial_end}) do
    DateTime.compare(trial_end, DateTime.utc_now()) == :gt
  end

  # The trial starts when the organization sets up billing. A longer trial
  # set by hand is kept.
  def start_trial(%Organization{trial_end: trial_end} = organization) do
    start = default_trial_end()

    if trial_end && DateTime.after?(trial_end, start) do
      change(organization)
    else
      change(organization, trial_end: start)
    end
  end

  defp default_trial_end() do
    DateTime.utc_now()
    |> DateTime.add(@month_seconds)
    |> to_start_of_day()
  end

  defp to_start_of_day(%DateTime{} = datetime) do
    %DateTime{datetime | hour: 0, minute: 0, second: 0}
  end
end
