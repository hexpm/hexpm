defmodule Hexpm.Repo.Migrations.IndexEmailsByVerifiedAt do
  use Ecto.Migration

  def up do
    execute("UPDATE emails SET verified_at = inserted_at WHERE verified AND verified_at IS NULL")

    create unique_index(:emails, [:email],
             name: :emails_email_verified_at_key,
             where: "verified_at IS NOT NULL"
           )
  end

  def down do
    drop index(:emails, [:email], name: :emails_email_verified_at_key)
  end
end
