defmodule Hexpm.Repo.Migrations.DropReleaseDownloadsView do
  use Ecto.Migration

  def up do
    execute("DROP MATERIALIZED VIEW release_downloads")
  end

  def down do
    execute("""
    CREATE MATERIALIZED VIEW release_downloads (package_id, release_id, downloads) AS
      SELECT package_id, release_id, SUM(downloads)
      FROM downloads
      GROUP BY package_id, release_id
    """)

    execute("CREATE UNIQUE INDEX ON release_downloads (release_id)")
  end
end
