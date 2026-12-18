defmodule Hexpm.Repo.Migrations.CreateEmailDomains do
  use Ecto.Migration

  def up do
    create table(:email_domains) do
      add :host, :text, null: false
      add :registered_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec
      add :lapsed_at, :utc_datetime_usec
      add :nxdomain_since, :utc_datetime_usec
      add :last_checked_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:email_domains, [:host])

    alter table(:emails) do
      add :verified_at, :utc_datetime_usec
    end

    execute("UPDATE emails SET verified_at = inserted_at WHERE verified")
  end

  def down do
    alter table(:emails) do
      remove :verified_at
    end

    drop table(:email_domains)
  end
end
