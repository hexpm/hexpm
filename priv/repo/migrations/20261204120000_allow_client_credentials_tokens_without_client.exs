defmodule Hexpm.Repo.Migrations.AllowClientCredentialsTokensWithoutClient do
  use Ecto.Migration

  # oauth_tokens is large and busy, so the constraint is added NOT VALID and
  # validated separately.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute "SET lock_timeout TO '5s'"

    execute """
    ALTER TABLE oauth_tokens
      ADD CONSTRAINT client_required_for_client_grants
      CHECK (client_id IS NOT NULL OR grant_type IN ('workload_identity', 'client_credentials'))
      NOT VALID
    """

    execute "ALTER TABLE oauth_tokens DROP CONSTRAINT client_required_unless_workload_identity"

    execute "SET lock_timeout TO DEFAULT"

    execute "ALTER TABLE oauth_tokens VALIDATE CONSTRAINT client_required_for_client_grants"
  end

  def down do
    execute "SET lock_timeout TO '5s'"

    execute """
    ALTER TABLE oauth_tokens
      ADD CONSTRAINT client_required_unless_workload_identity
      CHECK (client_id IS NOT NULL OR grant_type = 'workload_identity')
      NOT VALID
    """

    execute "ALTER TABLE oauth_tokens DROP CONSTRAINT client_required_for_client_grants"

    execute "SET lock_timeout TO DEFAULT"

    execute "ALTER TABLE oauth_tokens VALIDATE CONSTRAINT client_required_unless_workload_identity"
  end
end
