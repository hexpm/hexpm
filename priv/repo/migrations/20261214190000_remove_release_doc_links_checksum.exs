defmodule Hexpm.Repo.Migrations.RemoveReleaseDocLinksChecksum do
  use Ecto.Migration

  def change do
    alter table(:release_doc_links) do
      remove :checksum, :binary
    end
  end
end
