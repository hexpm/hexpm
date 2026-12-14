defmodule Hexpm.RepoBase.Migrations.AddReleaseDownloadBreakdownsView do
  use Ecto.Migration

  def up() do
    execute("""
    CREATE MATERIALIZED VIEW release_download_breakdowns AS
      SELECT s.package_id, s.release_id, v.view, v.downloads
      FROM (
        SELECT package_id, release_id,
          SUM(downloads) FILTER (WHERE day = CURRENT_DATE - 1) AS day,
          SUM(downloads) FILTER (WHERE day BETWEEN CURRENT_DATE - 7 AND CURRENT_DATE - 1) AS week,
          SUM(downloads) FILTER (WHERE day BETWEEN CURRENT_DATE - 90 AND CURRENT_DATE - 1) AS recent,
          SUM(downloads) AS "all"
        FROM downloads
        GROUP BY package_id, release_id
      ) AS s
      CROSS JOIN LATERAL (
        VALUES ('day', s.day), ('week', s.week), ('recent', s.recent), ('all', s."all")
      ) AS v(view, downloads)
      WHERE v.downloads IS NOT NULL
    """)

    execute("""
    CREATE UNIQUE INDEX release_download_breakdowns_release_id_view_idx
      ON release_download_breakdowns (release_id, view)
    """)
  end

  def down() do
    execute("DROP MATERIALIZED VIEW IF EXISTS release_download_breakdowns")
  end
end
