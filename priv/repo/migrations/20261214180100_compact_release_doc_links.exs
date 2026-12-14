defmodule Hexpm.Repo.Migrations.CompactReleaseDocLinks do
  use Ecto.Migration

  def up do
    execute("""
    UPDATE release_doc_links
    SET links = links - 'headings' - 'with_footer'
    WHERE links ? 'headings'
      AND NOT EXISTS (
        SELECT jsonb_object_keys(links->'headings')
        EXCEPT
        SELECT jsonb_array_elements_text(links->'with_footer')
      )
    """)
  end

  def down do
    raise Ecto.MigrationError, message: "this migration is irreversible"
  end
end
