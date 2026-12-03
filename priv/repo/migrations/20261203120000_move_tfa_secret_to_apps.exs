defmodule Hexpm.Repo.Migrations.MoveTfaSecretToApps do
  use Ecto.Migration

  def up do
    execute("""
    UPDATE users
    SET tfa = tfa || jsonb_build_object(
      'apps',
      jsonb_build_array(
        jsonb_build_object(
          'id', gen_random_uuid(),
          'name', 'Authenticator app',
          'secret', tfa->'secret',
          'inserted_at', NULL
        )
      )
    )
    WHERE tfa->>'secret' IS NOT NULL AND NOT tfa ? 'apps'
    """)
  end

  def down do
    execute("""
    UPDATE users
    SET tfa = (tfa - 'apps') || jsonb_build_object('secret', tfa->'apps'->0->'secret')
    WHERE tfa IS NOT NULL AND jsonb_array_length(tfa->'apps') > 0
    """)
  end
end
