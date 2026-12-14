defmodule Hexpm.Repo.Migrations.CreateReleaseDocLinks do
  use Ecto.Migration

  def change do
    create table(:release_doc_links, primary_key: false) do
      add :release_id, references(:releases, on_delete: :delete_all), primary_key: true
      add :checksum, :binary, null: false
      add :links, :jsonb, null: false
      timestamps(type: :utc_datetime_usec)
    end
  end
end
