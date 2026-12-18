defmodule Hexpm.Repo.Migrations.RemoveEmailsVerified do
  use Ecto.Migration

  def up do
    drop index(:emails, [:email], name: :emails_email_key)

    alter table(:emails) do
      remove :verified
    end

    execute("ALTER INDEX emails_email_verified_at_key RENAME TO emails_email_key")
  end

  def down do
    execute("ALTER INDEX emails_email_key RENAME TO emails_email_verified_at_key")

    alter table(:emails) do
      add :verified, :boolean, null: false, default: false
    end

    execute("UPDATE emails SET verified = verified_at IS NOT NULL")
    create unique_index(:emails, [:email], name: :emails_email_key, where: "verified = 'true'")
  end
end
