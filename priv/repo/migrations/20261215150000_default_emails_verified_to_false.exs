defmodule Hexpm.Repo.Migrations.DefaultEmailsVerifiedToFalse do
  use Ecto.Migration

  def change do
    execute(
      "ALTER TABLE emails ALTER COLUMN verified SET DEFAULT false",
      "ALTER TABLE emails ALTER COLUMN verified DROP DEFAULT"
    )
  end
end
