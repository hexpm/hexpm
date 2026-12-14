defmodule Hexpm.Repo.Migrations.AllowNullReleaseDocLinksChecksum do
  use Ecto.Migration

  def change do
    alter table(:release_doc_links) do
      modify :checksum, :binary, null: true, from: {:binary, null: false}
    end
  end
end
