defmodule Hexpm.Accounts.AuditLog do
  use Hexpm.Schema

  schema "audit_logs" do
    field :user_agent, :string
    field :remote_ip, :string
    field :request_id, :string
    field :action, :string
    field :params, :map
    field :user_data, :map
    field :key_data, :map

    belongs_to :user, User
    belongs_to :organization, Organization
    belongs_to :key, Key
    belongs_to :oauth_token, Hexpm.OAuth.Token

    timestamps(updated_at: false)
  end

  def build(%{user: nil} = audit_data, action, params)
      when action in ~w(password.reset.init password.reset.finish user_provider.create user.delete release.stage_expire docs.publish) do
    params = extract_params(action, params)

    {key, oauth_token} = extract_auth_credential(audit_data.auth_credential)

    %AuditLog{
      user_id: nil,
      organization_id: nil,
      user_data: nil,
      key_data: serialize_key(key),
      key: key,
      oauth_token: oauth_token,
      user_agent: Hexpm.Utils.truncate_bytes(audit_data.user_agent, 255),
      remote_ip: audit_data.remote_ip,
      request_id: Map.get(audit_data, :request_id),
      action: action,
      params: params
    }
  end

  def build(%{user: %User{id: user_id}} = audit_data, "organization.create", organization) do
    params = extract_params("organization.create", organization)

    {key, oauth_token} = extract_auth_credential(audit_data.auth_credential)

    %AuditLog{
      user_id: user_id,
      organization_id: organization.id,
      user_data: serialize_user_with_emails(audit_data.user),
      key_data: serialize_key(key),
      key: key,
      oauth_token: oauth_token,
      user_agent: Hexpm.Utils.truncate_bytes(audit_data.user_agent, 255),
      remote_ip: audit_data.remote_ip,
      request_id: Map.get(audit_data, :request_id),
      action: "organization.create",
      params: params
    }
  end

  # The organization row is gone by the time this is committed, so the entry
  # keeps its details in params and references no organization. That holds
  # however the deletion was ordered, including by the organization itself.
  def build(%{user: actor} = audit_data, "organization.delete", organization) do
    params = extract_params("organization.delete", organization)

    {key, oauth_token} = extract_auth_credential(audit_data.auth_credential)

    %AuditLog{
      user_id: actor_id(actor),
      organization_id: nil,
      user_data: actor_data(actor),
      key_data: serialize_key(key),
      key: key,
      oauth_token: oauth_token,
      user_agent: Hexpm.Utils.truncate_bytes(audit_data.user_agent, 255),
      remote_ip: audit_data.remote_ip,
      request_id: Map.get(audit_data, :request_id),
      action: "organization.delete",
      params: params
    }
  end

  def build(%{user: %User{id: user_id}} = audit_data, action, params) do
    params = extract_params(action, params)

    {key, oauth_token} = extract_auth_credential(audit_data.auth_credential)

    %AuditLog{
      user_id: user_id,
      organization_id:
        params[:organization][:id] || params[:package][:organization_id] ||
          params[:organization_id],
      user_data: serialize_user_with_emails(audit_data.user),
      key_data: serialize_key(key),
      key: key,
      oauth_token: oauth_token,
      user_agent: Hexpm.Utils.truncate_bytes(audit_data.user_agent, 255),
      remote_ip: audit_data.remote_ip,
      request_id: Map.get(audit_data, :request_id),
      action: action,
      params: params
    }
  end

  def build(%{user: %Organization{id: organization_id}} = audit_data, action, params) do
    params = extract_params(action, params)

    {key, oauth_token} = extract_auth_credential(audit_data.auth_credential)

    %AuditLog{
      user_id: nil,
      organization_id: organization_id,
      user_data: nil,
      key_data: serialize_key(key),
      key: key,
      oauth_token: oauth_token,
      user_agent: Hexpm.Utils.truncate_bytes(audit_data.user_agent, 255),
      remote_ip: audit_data.remote_ip,
      request_id: Map.get(audit_data, :request_id),
      action: action,
      params: params
    }
  end

  # An organization's workload identity acts for the organization, wherever
  # the package it publishes is.
  def build(
        %{user: %Hexpm.WorkloadIdentities.WorkloadIdentity{id: workload_identity_id}} = audit_data,
        action,
        params
      ) do
    params = extract_params(action, params)

    {key, oauth_token} = extract_auth_credential(audit_data.auth_credential)

    %AuditLog{
      user_id: nil,
      organization_id:
        audit_data.user.organization_id || params[:organization][:id] ||
          params[:package][:organization_id] || params[:organization_id],
      user_data: %{workload_identity_id: workload_identity_id, grant_type: "workload_identity"},
      key_data: serialize_key(key),
      key: key,
      oauth_token: oauth_token,
      user_agent: Hexpm.Utils.truncate_bytes(audit_data.user_agent, 255),
      remote_ip: audit_data.remote_ip,
      request_id: Map.get(audit_data, :request_id),
      action: action,
      params: params
    }
  end

  defp actor_id(%User{id: id}), do: id
  defp actor_id(_actor), do: nil

  defp actor_data(%User{} = user), do: serialize_user_with_emails(user)
  defp actor_data(_actor), do: nil

  def audit(audit_data, action, params) do
    build(audit_data, action, params)
  end

  def audit(multi, nil, _action, _fun) do
    multi
  end

  def audit(multi, audit_data, action, fun) when is_function(fun, 1) do
    Multi.merge(multi, fn data ->
      Multi.insert(
        Multi.new(),
        multi_key(multi, action),
        build(audit_data, action, fun.(data))
      )
    end)
  end

  def audit(multi, audit_data, action, params) do
    Multi.insert(
      multi,
      multi_key(multi, action),
      build(audit_data, action, params)
    )
  end

  def audit_many(multi, who, action, list, opts \\ [])

  def audit_many(multi, nil, _action, _list, _opts) do
    multi
  end

  def audit_many(multi, audit_data, action, list, opts) do
    fields = AuditLog.__schema__(:fields) -- [:id]
    extra = %{inserted_at: DateTime.utc_now()}

    entries =
      Enum.map(list, fn entry ->
        build(audit_data, action, entry)
        |> Map.take(fields)
        |> Map.merge(extra)
      end)

    Multi.insert_all(multi, multi_key(multi, action), AuditLog, entries, opts)
  end

  def audit_with_user(multi, nil, _action, _fun) do
    multi
  end

  def audit_with_user(multi, %{user: nil} = audit_data, action, fun) do
    Multi.insert(multi, multi_key(multi, action), fn %{user: user} = data ->
      build(%{audit_data | user: user}, action, fun.(data))
    end)
  end

  defp extract_params("docs.publish", {package, release}),
    do: %{package: serialize(package), release: serialize(release)}

  defp extract_params("docs.revert", {package, release}),
    do: %{package: serialize(package), release: serialize(release)}

  defp extract_params("key.generate", key), do: serialize(key)
  defp extract_params("key.remove", key), do: serialize(key)

  defp extract_params("policy.create", policy), do: serialize(policy)
  defp extract_params("policy.update", policy), do: serialize(policy)
  defp extract_params("policy.delete", policy), do: serialize(policy)

  defp extract_params("owner.add", {package, level, user}),
    do: %{package: serialize(package), level: level, user: serialize(user)}

  defp extract_params("owner.update", {package, level, user}),
    do: %{package: serialize(package), level: level, user: serialize(user)}

  defp extract_params("owner.transfer", {package, level, user}),
    do: %{package: serialize(package), level: level, user: serialize(user)}

  defp extract_params("owner.remove", {package, level, user}),
    do: %{package: serialize(package), level: level, user: serialize(user)}

  defp extract_params(action, %Hexpm.Repository.StagedRelease{} = staged)
       when action in ~w(release.stage release.approve release.reject release.stage_expire) do
    package = Hexpm.Repository.Packages.get(staged.repository, staged.name)

    %{
      package: package && serialize(package),
      organization_id:
        if(staged.repository_id == 1, do: nil, else: staged.repository.organization_id),
      staged_release: %{
        id: staged.id,
        repository: staged.repository.name,
        repository_id: staged.repository_id,
        name: staged.name,
        user_id: staged.user_id,
        organization_id: staged.organization_id,
        credential_type: staged.credential_type,
        credential_name: staged.credential_name,
        oidc_claims: staged.oidc_claims,
        outer_checksum: encode_checksum(staged.outer_checksum),
        docs_checksum: encode_checksum(staged.docs_checksum),
        expires_at: staged.expires_at,
        version: to_string(staged.version),
        kind: staged.kind,
        checksum: Hexpm.Repository.StagedRelease.checksum(staged),
        key_id: staged.key_id,
        workload_identity_id: staged.workload_identity_id
      }
    }
  end

  defp extract_params("organization.staged_publishing.configure", organization),
    do: %{
      organization: serialize(organization),
      require_staged_publishing: organization.require_staged_publishing
    }

  defp extract_params("package.staged_publishing.configure", package),
    do: %{
      package: serialize(package),
      require_staged_publishing: package.require_staged_publishing
    }

  defp extract_params("release.publish", {package, release}),
    do: %{package: serialize(package), release: serialize(release)}

  defp extract_params("release.revert", {package, release}),
    do: %{package: serialize(package), release: serialize(release)}

  defp extract_params("release.retire", {package, release}),
    do: %{package: serialize(package), release: serialize(release)}

  defp extract_params("release.unretire", {package, release}),
    do: %{package: serialize(package), release: serialize(release)}

  defp extract_params("email.add", {organization, email}),
    do: Map.merge(%{organization: serialize(organization)}, serialize(email))

  defp extract_params("email.add", email), do: serialize(email)

  defp extract_params("email.remove", {organization, email}),
    do: Map.merge(%{organization: serialize(organization)}, serialize(email))

  defp extract_params("email.remove", email), do: serialize(email)

  defp extract_params("email.primary", {old_email, new_email}),
    do: %{old_email: serialize(old_email), new_email: serialize(new_email)}

  defp extract_params("email.public", {organization, {old_email, new_email}}),
    do: %{
      organization: serialize(organization),
      old_email: serialize(old_email),
      new_email: serialize(new_email)
    }

  defp extract_params("email.public", {old_email, new_email}),
    do: %{old_email: serialize(old_email), new_email: serialize(new_email)}

  defp extract_params("email.options", {old_preferences, new_preferences}) do
    changes =
      new_preferences
      |> Enum.filter(fn {key, value} -> Map.get(old_preferences, key) != value end)
      |> Map.new()

    %{old_preferences: old_preferences, new_preferences: new_preferences, changes: changes}
  end

  defp extract_params("email.gravatar", {organization, {old_email, new_email}}),
    do: %{
      organization: serialize(organization),
      old_email: serialize(old_email),
      new_email: serialize(new_email)
    }

  defp extract_params("email.gravatar", {old_email, new_email}),
    do: %{old_email: serialize(old_email), new_email: serialize(new_email)}

  defp extract_params("user.create", user), do: serialize(user)
  defp extract_params("user.delete", user), do: serialize(user)
  defp extract_params("user.delete.request", user), do: serialize(user)
  defp extract_params("user.update", user), do: serialize(user)
  defp extract_params("security.update", user), do: serialize(user)
  defp extract_params("security.rotate_recovery_codes", user), do: serialize(user)
  defp extract_params("user_provider.create", user_provider), do: serialize(user_provider)
  defp extract_params("user_provider.delete", user_provider), do: serialize(user_provider)

  defp extract_params("workload_identity.create", workload_identity),
    do: serialize(workload_identity)

  defp extract_params("workload_identity.remove", workload_identity),
    do: serialize(workload_identity)

  defp extract_params("organization.workload_identity.add", workload_identity),
    do: serialize(workload_identity)

  defp extract_params("organization.workload_identity.remove", workload_identity),
    do: serialize(workload_identity)

  defp extract_params("workload_identity.update", {previous, workload_identity}),
    do: serialize_workload_identity_change(previous, workload_identity)

  defp extract_params("organization.workload_identity.update", {previous, workload_identity}),
    do: serialize_workload_identity_change(previous, workload_identity)

  defp extract_params("password.add", _), do: %{}
  defp extract_params("password.remove", _), do: %{}
  defp extract_params("organization.create", organization), do: serialize(organization)

  defp extract_params("organization.delete", organization), do: serialize(organization)

  defp extract_params("organization.delete_data", organization),
    do: %{organization: serialize(organization)}

  defp extract_params("organization.member.add", {organization, user}),
    do: %{organization: serialize(organization), user: serialize(user)}

  defp extract_params("organization.member.remove", {organization, user}),
    do: %{organization: serialize(organization), user: serialize(user)}

  defp extract_params("organization.member.role", {organization, user, role}),
    do: %{organization: serialize(organization), user: serialize(user), role: role}

  defp extract_params("organization.member.visibility", {organization, user, public?}),
    do: %{organization: serialize(organization), user: serialize(user), public: public?}

  defp extract_params(action, {organization, %OrganizationDomain{} = domain})
       when action in [
              "organization.domain.add",
              "organization.domain.remove",
              "organization.domain.verify",
              "organization.domain.unverify"
            ] do
    %{organization: serialize(organization), domain: domain.domain}
  end

  defp extract_params(action, {organization, %User{} = user})
       when action in ["organization.invitation.block", "organization.invitation.unblock"] do
    %{organization: serialize(organization), user: serialize(user)}
  end

  defp extract_params(action, {organization, %OrganizationInvitation{} = invitation})
       when action in [
              "organization.invitation.create",
              "organization.invitation.accept",
              "organization.invitation.decline",
              "organization.invitation.restore",
              "organization.invitation.revoke"
            ] do
    %{
      organization: serialize(organization),
      invitation:
        %{id: invitation.id, email: invitation.email, role: invitation.role}
        |> put_invitee(invitation)
    }
  end

  defp extract_params(action, {organization, params})
       when action in [
              "sso.connection.configure",
              "organization.tfa.configure",
              "organization.tfa.notification",
              "sso.connection.test",
              "sso.connection.enable",
              "sso.connection.disable",
              "sso.connection.delete",
              "sso.connection.rotation.start",
              "sso.connection.rotation.complete",
              "sso.identity.link",
              "sso.identity.unlink",
              "sso.login",
              "sso.jit.configure",
              "sso.enforcement.configure",
              "sso.break_glass",
              "sso.scim.configure",
              "sso.scim.token.generate",
              "sso.scim.token.delete",
              "sso.scim.resource.create",
              "sso.scim.resource.update",
              "sso.scim.resource.delete"
            ] do
    Map.put(params, :organization, serialize(organization))
  end

  defp extract_params("sso.enforcement.warned", {organization, user, required_at}) do
    %{
      organization: serialize(organization),
      user: serialize(user),
      required_at: required_at
    }
  end

  defp extract_params("sso.enforcement.member", {organization, user, enforcement}) do
    %{
      organization: serialize(organization),
      user: serialize(user),
      sso_enforcement: enforcement
    }
  end

  defp extract_params("sso.key.revoke", {organization, key, permissions}) do
    %{
      organization: serialize(organization),
      key: %{id: key.id, name: key.name},
      removed_permissions: Enum.map(permissions, &"#{&1.domain}:#{&1.resource}")
    }
  end

  defp extract_params("sso.key.blocked", {organization, key}) do
    %{
      organization: serialize(organization),
      key: %{id: key.id, name: key.name}
    }
  end

  defp extract_params("sso.key.notice_undeliverable", {organization, keys}) do
    %{
      organization: serialize(organization),
      revoked: keys.revoked,
      trimmed: keys.trimmed,
      blocked: keys.blocked
    }
  end

  defp extract_params("password.reset.init", nil), do: %{}
  defp extract_params("password.reset.finish", nil), do: %{}
  defp extract_params("password.update", nil), do: %{}

  defp extract_params("session.create", session), do: serialize(session)
  defp extract_params("session.revoke", session), do: serialize(session)

  defp extract_params("billing.checkout", {organization, data}),
    do: %{
      organization: serialize(organization),
      payment_source: data[:payment_source]
    }

  defp extract_params("billing.cancel", {organization, _params}),
    do: %{organization: serialize(organization)}

  defp extract_params("billing.resume", {organization, _params}),
    do: %{organization: serialize(organization)}

  defp extract_params("billing.create", {organization, params}),
    do: %{
      organization: serialize(organization),
      quantity: params["quantity"]
    }

  defp extract_params("billing.update", {organization, params}),
    do: %{
      organization: serialize(organization),
      quantity: params["quantity"]
    }

  defp extract_params("billing.change_plan", {organization, params}),
    do: %{
      organization: serialize(organization),
      plan_id: params["plan_id"]
    }

  defp extract_params("billing.pay_invoice", {organization, invoice_id}),
    do: %{
      organization: serialize(organization),
      invoice_id: invoice_id
    }

  defp serialize_user_with_emails(%User{} = user) do
    user_map = serialize(user)

    emails =
      case user.emails do
        %Ecto.Association.NotLoaded{} ->
          []

        emails ->
          Enum.map(emails, &serialize/1)
      end

    Map.put(user_map, :emails, emails)
  end

  defp serialize_key(nil), do: nil

  defp serialize_key(%Key{} = key) do
    serialize(key)
  end

  defp serialize(%Key{} = key) do
    key
    |> do_serialize()
    |> Map.put(:permissions, Enum.map(key.permissions, &serialize/1))
    |> Map.put(:user, serialize(key.user))
    |> Map.put(:organization, serialize(key.organization))
  end

  defp serialize(%Package{} = package) do
    package
    |> do_serialize()
    |> Map.put(:meta, serialize(package.meta))
  end

  defp serialize(%Release{} = release) do
    release
    |> do_serialize()
    |> Map.put(:outer_checksum, encode_checksum(release.outer_checksum))
    |> Map.put(:meta, serialize(release.meta))
    |> Map.put(:retirement, serialize(release.retirement))
  end

  defp serialize(%Hexpm.UserSession{} = session) do
    session
    |> do_serialize()
    |> Map.put(:client, serialize_if_loaded(session.client))
  end

  defp serialize(%Hexpm.OAuth.Client{} = client) do
    do_serialize(client)
  end

  defp serialize(%Hexpm.Repository.Policy{} = policy) do
    policy
    |> do_serialize()
    |> Map.update!(:repositories, &Enum.map(&1, fn rp -> serialize_repository_policy(rp) end))
  end

  defp serialize(%Hexpm.WorkloadIdentities.WorkloadIdentity{} = workload_identity) do
    workload_identity
    |> do_serialize()
    |> Map.update!(:repositories, &Enum.map(&1, fn r -> %{name: r.name, id: r.id} end))
    |> Map.put(:package, serialize_if_loaded(workload_identity.package))
    |> Map.put(:organization, serialize_if_loaded(workload_identity.organization))
  end

  defp serialize(nil), do: nil
  defp serialize(schema), do: do_serialize(schema)

  # A change records the workload identity as it is now, and under
  # `:previous` what it trusted and covered before.
  defp serialize_workload_identity_change(previous, workload_identity) do
    previous =
      previous
      |> serialize()
      |> Map.take([
        :repositories,
        :workflow,
        :environment,
        :covers_private,
        :packages,
        :covers_public,
        :public_packages
      ])

    workload_identity
    |> serialize()
    |> Map.put(:previous, previous)
  end

  defp serialize_if_loaded(%Ecto.Association.NotLoaded{}), do: nil
  defp serialize_if_loaded(assoc), do: serialize(assoc)

  defp put_invitee(params, %OrganizationInvitation{user: %User{} = user}),
    do: Map.put(params, :user, %{id: user.id, username: user.username})

  defp put_invitee(params, %OrganizationInvitation{}), do: params

  defp do_serialize(schema), do: Map.take(schema, fields(schema))

  defp encode_checksum(nil), do: nil
  defp encode_checksum(checksum), do: Base.encode16(checksum, case: :lower)

  defp serialize_repository_policy(repository_policy) do
    %{
      repository: repository_policy.repository,
      cooldown: repository_policy.cooldown,
      advisory_min_severity: repository_policy.advisory_min_severity,
      retirement_reasons: repository_policy.retirement_reasons,
      overrides: Enum.map(repository_policy.overrides, &serialize_policy_override/1)
    }
  end

  defp serialize_policy_override(override) do
    %{
      action: override.action,
      package: override.package,
      requirement: override.requirement,
      advisory_id: override.advisory_id,
      retirement_reason: override.retirement_reason,
      comment: override.comment
    }
  end

  defp fields(%Email{}), do: [:email, :primary, :public, :primary, :gravatar]
  defp fields(%Key{}), do: [:id, :name]
  defp fields(%KeyPermission{}), do: [:resource, :domain]
  defp fields(%Package{}), do: [:id, :name, :organization_id]
  defp fields(%PackageMetadata{}), do: [:description, :licenses, :links, :maintainers, :extra]
  defp fields(%Release{}), do: [:id, :version, :has_docs, :package_id]
  defp fields(%ReleaseMetadata{}), do: [:app, :build_tools, :elixir]
  defp fields(%ReleaseRetirement{}), do: [:reason, :message]
  defp fields(%Organization{}), do: [:id, :name, :public, :active, :billing_active]
  defp fields(%User{}), do: [:id, :username]

  defp fields(%Hexpm.Repository.Policy{}),
    do: [:id, :name, :visibility, :description, :repositories, :organization_id]

  defp fields(%Hexpm.UserSession{}), do: [:id, :type, :name, :client_id]
  defp fields(%Hexpm.OAuth.Client{}), do: [:id, :name]

  defp fields(%Hexpm.WorkloadIdentities.WorkloadIdentity{}),
    do: [
      :id,
      :provider,
      :issuer,
      :repository_owner,
      :repositories,
      :workflow,
      :environment,
      :role,
      :covers_private,
      :packages,
      :covers_public,
      :public_packages,
      :package_id,
      :organization_id
    ]

  defp fields(%Hexpm.Accounts.UserProvider{}),
    do: [:id, :provider, :provider_uid, :provider_email]

  defp multi_key(multi, action) do
    :"log.#{action}.#{length(Multi.to_list(multi))}"
  end

  def count_by(schema) do
    from(l in all_by(schema), select: count())
  end

  def count_by_policies(%Hexpm.Accounts.Organization{} = organization) do
    from(l in AuditLog,
      where:
        l.organization_id == ^organization.id and
          l.action in ["policy.create", "policy.update", "policy.delete"],
      group_by: fragment("? ->> 'name'", l.params),
      select: {fragment("? ->> 'name'", l.params), count()}
    )
  end

  # The package audit log is public, so the entries of a staged release only
  # show once that staged release is approved, which publishes it.
  def all_by(%Hexpm.Repository.Package{} = package) do
    from(l in AuditLog,
      as: :audit_log,
      where: fragment("(? -> 'package' ->> 'id')::integer", l.params) == ^package.id,
      where:
        l.action not in ~w(release.stage release.approve release.reject release.stage_expire) or
          exists(
            from(a in AuditLog,
              where: a.action == "release.approve",
              where: fragment("(? -> 'package' ->> 'id')::integer", a.params) == ^package.id,
              where:
                fragment(
                  "? -> 'staged_release' ->> 'id' = ? -> 'staged_release' ->> 'id'",
                  a.params,
                  parent_as(:audit_log).params
                )
            )
          )
    )
  end

  def all_by(%Hexpm.Accounts.Organization{} = organization) do
    Ecto.assoc(organization, :audit_logs)
  end

  def all_by(%Hexpm.Accounts.User{} = user) do
    Ecto.assoc(user, :audit_logs)
  end

  def all_by(%Hexpm.Repository.Policy{} = policy) do
    from(l in AuditLog,
      where:
        l.organization_id == ^policy.organization_id and
          l.action in ["policy.create", "policy.update", "policy.delete"] and
          fragment("? ->> 'name'", l.params) == ^policy.name
    )
  end

  def newest_first(query) do
    Ecto.Query.order_by(query, desc: :inserted_at)
  end

  defp extract_auth_credential(%Hexpm.Accounts.Key{} = key) do
    {key, nil}
  end

  defp extract_auth_credential(%Hexpm.OAuth.Token{} = token) do
    {nil, token}
  end

  defp extract_auth_credential(_) do
    {nil, nil}
  end
end
