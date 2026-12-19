defmodule Hexpm.Repo.Migrations.IndexEmailsForEmailDomains do
  use Ecto.Migration

  def change do
    create index(:emails, [:verified_at])
    create index(:emails, ["lower(substring(email from '[^@]*$'))"], name: :emails_host_index)
  end
end
