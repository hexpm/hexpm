defmodule Hexpm.Accounts.Users do
  use Hexpm.Context

  alias Hexpm.Accounts.{OptionalEmails, RecoveryCode, TFA, TFAApp, UserProvider}

  def get(username_or_email, preload \\ [])

  def get(username_or_email, preload) when is_binary(username_or_email) do
    User.get(String.downcase(username_or_email), preload)
    |> Repo.one()
  end

  def get(_, _), do: nil

  def public_get(username_or_email, preload \\ [])

  def public_get(username_or_email, preload) when is_binary(username_or_email) do
    User.public_get(String.downcase(username_or_email), preload)
    |> Repo.one()
  end

  def public_get(_, _), do: nil

  def get_by_id(id, preload \\ []) do
    Repo.get(User, id)
    |> Repo.preload(preload)
  end

  def get_by_username(username, preload \\ [])

  def get_by_username(username, preload) when is_binary(username) do
    Repo.get_by(User, username: String.downcase(username))
    |> Repo.preload(preload)
  end

  def get_by_username(_, _), do: nil

  def get_by_role(role, preload \\ [])

  def get_by_role(role, preload) when is_binary(role) do
    User.get_by_role(String.downcase(role))
    |> Repo.all()
    |> Repo.preload(preload)
  end

  def get_by_role(_, _), do: []

  def get_email(email, preload \\ [])

  def get_email(email, preload) when is_binary(email) do
    from(e in Email, where: e.email == ^String.downcase(email) and not is_nil(e.verified_at))
    |> Repo.one()
    |> Repo.preload(preload)
  end

  def get_email(_, _), do: nil

  def get_maybe_unverified_email(email, preload \\ [])

  def get_maybe_unverified_email(email, preload) when is_binary(email) do
    Repo.get_by(Email, email: String.downcase(email))
    |> Repo.preload(preload)
  end

  def get_maybe_unverified_email(_, _), do: nil

  def all_notifiable_emails() do
    User.all_notifiable_emails()
    |> Repo.all()
  end

  def all_organizations(%User{organizations: organizations}) when is_list(organizations) do
    [Organization.hexpm() | Enum.sort_by(organizations, & &1.name)]
  end

  def all_organizations(nil) do
    [Organization.hexpm()]
  end

  def add(params, audit: audit_data) do
    multi =
      Multi.new()
      |> Multi.insert(:user, User.build(params))
      |> audit_with_user(audit_data, "user.create", fn %{user: user} -> user end)
      |> audit_with_user(audit_data, "email.add", fn %{user: %{emails: [email]}} -> email end)
      |> audit_with_user(audit_data, "email.primary", fn %{user: %{emails: [email]}} ->
        {nil, email}
      end)
      |> audit_with_user(audit_data, "email.public", fn %{user: %{emails: [email]}} ->
        {nil, email}
      end)

    case Repo.transaction(multi) do
      {:ok, %{user: %{emails: [email]} = user}} ->
        :telemetry.execute([:hexpm, :accounts, :user_created], %{count: 1}, %{})

        Emails.verification(user, email)
        |> Mailer.deliver!()

        {:ok, user}

      {:error, :user, changeset, _} ->
        {:error, changeset}
    end
  end

  def delete_eligibility(user) do
    cond do
      User.organization?(user) ->
        {:error, :organization_account}

      (organizations = organizations_blocking_delete(user)) != [] ->
        {:error, {:organizations, organizations}}

      true ->
        {:ok, %{sole_owned_packages: sole_owned_packages(user)}}
    end
  end

  defp organizations_blocking_delete(user) do
    user = Repo.preload(user, organizations: :organization_users)

    user.organizations
    |> Enum.filter(fn organization ->
      members = organization.organization_users
      admins = Enum.filter(members, &(&1.role == "admin"))

      length(members) == 1 or
        (length(admins) == 1 and hd(admins).user_id == user.id)
    end)
    |> Enum.sort_by(& &1.name)
  end

  defp sole_owned_packages(user) do
    owned = from(po in PackageOwner, where: po.user_id == ^user.id, select: po.package_id)

    from(
      p in Package,
      join: po in PackageOwner,
      on: po.package_id == p.id,
      where: p.repository_id == 1 and p.id in subquery(owned),
      group_by: p.id,
      having: count(po.id) == 1,
      order_by: p.name
    )
    |> Repo.all()
  end

  def delete(user, opts) do
    audit_data = Keyword.fetch!(opts, :audit)
    notify? = Keyword.get(opts, :notify, true)
    user = Repo.preload(user, :emails)

    # The account row before its credentials, the order a password change and
    # a password reset take them in.
    multi =
      Multi.new()
      |> Multi.run(:lock, fn repo, _changes ->
        {:ok, repo.one(from(u in User, where: u.id == ^user.id, lock: "FOR NO KEY UPDATE"))}
      end)
      |> audit(audit_data, "user.delete", user)
      |> Multi.insert(:reserved_username, %ReservedUsername{name: user.username},
        on_conflict: :nothing
      )
      |> Multi.run(:archive_credentials, fn repo, _changes ->
        {:ok, Hexpm.PurgeExpiredRecords.archive_user_credentials(repo, user)}
      end)
      # Keys and OAuth tokens cascade when the user is deleted, but audit logs
      # reference both them and the user with ON DELETE SET NULL. Deleting them
      # in their own statements first keeps the cascade from hitting a foreign
      # key trigger ordering issue that can otherwise fail the deletion.
      |> Multi.delete_all(:keys, assoc(user, :keys))
      |> Multi.delete_all(
        :oauth_tokens,
        from(t in Hexpm.OAuth.Token, where: t.user_id == ^user.id)
      )
      |> Hexpm.Accounts.SSO.lock_user_removal(user)
      |> Hexpm.Accounts.OrganizationTFA.protect_account_removal(user)
      |> Hexpm.Accounts.SSO.delete_user_transactions(user)
      |> AuditLogs.scrub_user(user)
      |> Hexpm.PackageReports.notify_erasure(user)
      |> Multi.delete(:user, user, stale_error_field: :id)
      |> Hexpm.Accounts.SSO.delete_user_notifications(user)

    case Repo.transaction(multi) do
      {:ok, _} ->
        if notify? && User.email(user, :primary) do
          Emails.account_deleted(user)
          |> Mailer.deliver!()
        end

        :ok

      {:error, _operation, changeset, _changes} ->
        {:error, changeset}
    end
  end

  def delete_request(user, audit: audit_data) do
    with {:ok, _warnings} <- delete_eligibility(user) do
      user = Repo.preload(user, :emails)

      if User.email(user, :primary) do
        changeset =
          AccountDeletionRequest.changeset(
            build_assoc(user, :account_deletion_requests),
            user
          )

        result =
          Multi.new()
          |> Multi.delete_all(:existing_requests, assoc(user, :account_deletion_requests))
          |> Multi.insert(:request, changeset)
          |> audit(audit_data, "user.delete.request", user)
          |> Repo.transaction()

        case result do
          {:ok, %{request: request}} ->
            Emails.account_deletion_request(user, request)
            |> Mailer.deliver!()

            :ok

          # A concurrent request replaced the previous one first and mailed
          # its own key.
          {:error, :request, _changeset, _} ->
            :ok
        end
      else
        {:error, :no_primary_email}
      end
    end
  end

  def get_delete_request(user, key) when is_binary(key) do
    user = Repo.preload(user, :emails)
    request = Repo.get_by(AccountDeletionRequest, user_id: user.id)

    if request && AccountDeletionRequest.can_confirm?(request, user, key) do
      request
    end
  end

  def get_delete_request(_user, _key), do: nil

  def delete_confirm(user, key, audit: audit_data) do
    if get_delete_request(user, key) do
      with {:ok, _warnings} <- delete_eligibility(user) do
        delete(user, audit: audit_data)
      end
    else
      {:error, :invalid_request}
    end
  end

  def email_verification(%User{organization_id: id}, email) when not is_nil(id) do
    email
  end

  def email_verification(%User{}, %Email{verified_at: %DateTime{}} = email) do
    email
  end

  def email_verification(%User{} = user, %Email{} = email) do
    send_verification(user, email)
  end

  defp send_verification(user, email) do
    email =
      Email.verification(email)
      |> Repo.update!()

    Emails.verification(user, email)
    |> Mailer.deliver!()

    email
  end

  def update_profile(%User{organization_id: id} = user, params, audit: audit_data)
      when not is_nil(id) do
    Multi.new()
    |> Multi.update(:user, User.update_profile(user, params))
    |> audit(audit_data, "user.update", fn %{user: user} -> user end)
    |> Multi.delete_all(:delete_emails, assoc(user, :emails))
    |> insert_emails(user, params)
    |> do_update_profile(user)
  end

  def update_profile(user, params, audit: audit_data) do
    Multi.new()
    |> Multi.update(:user, User.update_profile(user, params))
    |> audit(audit_data, "user.update", fn %{user: user} -> user end)
    |> public_email_multi(user, %{"email" => params["public_email"]}, audit: audit_data)
    |> gravatar_email_multi(user, %{"email" => params["gravatar_email"]}, audit: audit_data)
    |> do_update_profile(user)
  end

  def do_update_profile(multi, user) do
    case Repo.transaction(multi) do
      {:ok, %{user: user}} ->
        {:ok, user}

      {:error, email, _, _} when email in [:public_email, :gravatar_email] ->
        {:error,
         %Ecto.Changeset{data: user, errors: [{email, {"unknown error", []}}], valid?: false}}

      {:error, email, changeset, _} when email in [:"email.0", :"email.1"] ->
        errors =
          Enum.flat_map([:public, :gravatar], fn kind ->
            if Map.get(changeset.changes, kind) do
              [{:"#{kind}_email", {"unknown error", []}}]
            else
              []
            end
          end)

        {:error, %Ecto.Changeset{data: user, errors: errors, valid?: false}}

      {:error, :user, changeset, _} ->
        {:error, changeset}
    end
  end

  defp insert_emails(multi, user, params) do
    ["public", "gravatar"]
    |> Enum.reduce(%{}, fn kind, acc ->
      email = params["#{kind}_email"]

      if email not in [nil, ""] do
        Map.update(acc, email, %{kind => true}, &Map.put(&1, kind, true))
      else
        acc
      end
    end)
    |> Enum.map(fn {email, params} -> Map.put(params, "email", email) end)
    |> Enum.with_index()
    |> Enum.reduce(multi, fn {params, index}, multi ->
      Multi.insert(
        multi,
        :"email.#{index}",
        Email.changeset(build_assoc(user, :emails), :create_for_org, params, false)
      )
    end)
  end

  def update_optional_emails(user, params, audit: audit_data) do
    old_preferences = OptionalEmails.preferences(user)
    new_preferences = OptionalEmails.normalize_preferences(params)
    changeset = User.optional_emails_changeset(user, new_preferences)

    multi =
      Multi.new()
      |> Multi.update(:user, changeset)
      |> audit(audit_data, "email.options", {old_preferences, new_preferences})

    case Repo.transaction(multi) do
      {:ok, %{user: user}} ->
        {:ok, user}

      {:error, :user, changeset, _} ->
        {:error, changeset}
    end
  end

  def update_password(%User{organization_id: id} = user, _session, _params, _revoke_keys?, _opts)
      when not is_nil(id) do
    organization_error(user, "cannot change password of organizations")
  end

  def update_password(user, session, params, revoke_keys?, audit: audit_data) do
    {sessions_query, tokens_query, org_sessions_query} =
      Hexpm.UserSessions.revoke_all_except(user, session)

    # Tokens, then sessions, then their organization access: the order revoking
    # a single session locks them in, so the two wait for each other rather
    # than deadlock.
    multi =
      Multi.new()
      |> Multi.update(:user, User.update_password(user, params))
      |> Multi.delete_all(:account_deletion_requests, assoc(user, :account_deletion_requests))
      |> Multi.update_all(:revoke_tokens, tokens_query, [])
      |> Multi.update_all(:revoke_sessions, sessions_query, [])
      |> Multi.update_all(:revoke_org_sessions, org_sessions_query, [])

    multi =
      if revoke_keys?,
        do: Multi.update_all(multi, :keys, Key.revoke_all(user), []),
        else: multi

    case Repo.transaction(audit(multi, audit_data, "password.update", nil)) do
      {:ok, %{user: user}} ->
        user
        |> Emails.password_changed()
        |> Mailer.deliver!()

        {:ok, user}

      {:error, :user, changeset, _} ->
        {:error, changeset}
    end
  end

  def tfa_add_app(user, name, secret, verification_code, audit: audit_data) do
    with true <- TFA.token_valid?(secret, verification_code) || :error,
         {:ok, app} <- TFAApp.build(name, secret) do
      multi =
        Multi.new()
        |> Multi.run(:locked_user, fn _repo, _ ->
          user = lock!(user)
          apps = if User.tfa_enabled?(user), do: user.tfa.apps, else: []

          cond do
            Enum.any?(apps, &(&1.secret == secret)) -> {:error, :already_added}
            length(apps) >= TFA.max_apps() -> {:error, :too_many_apps}
            true -> {:ok, user}
          end
        end)
        |> Multi.update(:user, fn %{locked_user: user} -> User.add_tfa_app(user, app) end)
        |> Multi.run(:tfa_notifications, fn _repo, %{user: user} ->
          {:ok, Hexpm.Accounts.OrganizationTFANotifications.cancel_obsolete!(user)}
        end)
        |> audit(audit_data, "security.tfa_app.add", fn %{user: user} -> {user, app} end)

      case Repo.transaction(multi) do
        {:ok, %{locked_user: previous, user: user}} ->
          email =
            if User.tfa_enabled?(previous),
              do: Emails.tfa_app_added(user, app),
              else: Emails.tfa_enabled(user)

          Mailer.deliver!(email)
          {:ok, user}

        {:error, _operation, reason, _} ->
          {:error, reason}
      end
    end
  end

  def tfa_remove_app(user, app_id, audit: audit_data) do
    multi =
      Multi.new()
      |> Multi.run(:locked_user, fn _repo, _ ->
        user = lock!(user)
        apps = if User.tfa_enabled?(user), do: user.tfa.apps, else: []

        case Enum.find(apps, &(&1.id == app_id)) do
          nil -> {:error, :not_found}
          _app when length(apps) == 1 -> {:error, :last_app}
          app -> {:ok, {user, app}}
        end
      end)
      |> Multi.update(:user, fn %{locked_user: {user, app}} ->
        User.remove_tfa_app(user, app.id)
      end)
      |> audit(audit_data, "security.tfa_app.remove", fn %{locked_user: {_, app}, user: user} ->
        {user, app}
      end)

    case Repo.transaction(multi) do
      {:ok, %{locked_user: {_, app}, user: user}} ->
        user
        |> Emails.tfa_app_removed(app)
        |> Mailer.deliver!()

        {:ok, user}

      {:error, _operation, reason, _} ->
        {:error, reason}
    end
  end

  def tfa_disable(user, audit: audit_data) do
    multi =
      Multi.new()
      |> Multi.run(:locked_user, fn _repo, _ ->
        user = lock!(user)

        if Hexpm.Accounts.OrganizationTFA.required_memberships(user) == [],
          do: {:ok, user},
          else: {:error, :organization_tfa_required}
      end)
      |> Multi.update(:user, fn %{locked_user: user} -> User.clear_tfa(user) end)
      |> audit(audit_data, "security.update", fn %{user: user} -> user end)

    case Repo.transaction(multi) do
      {:ok, %{user: user}} ->
        user
        |> Emails.tfa_disabled()
        |> Mailer.deliver!()

        user

      {:error, _operation, changeset, _} ->
        {:error, changeset}
    end
  end

  def tfa_rotate_recovery_codes(user, audit: audit_data) do
    multi =
      Multi.new()
      |> Multi.run(:locked_user, fn _repo, _ ->
        current = lock!(user)
        if User.tfa_enabled?(current), do: {:ok, current}, else: {:error, :not_enrolled}
      end)
      |> Multi.update(:user, fn %{locked_user: current} -> User.rotate_recovery_codes(current) end)
      |> audit(audit_data, "security.rotate_recovery_codes", fn %{user: user} -> user end)

    case Repo.transaction(multi) do
      {:ok, %{user: user}} ->
        user
        |> Emails.tfa_rotate_recovery_codes()
        |> Mailer.deliver!()

        user

      {:error, _operation, changeset, _} ->
        {:error, changeset}
    end
  end

  def verify_email(username, email, key, current_user) do
    with %User{organization_id: nil, emails: emails} = user <- get(username, :emails),
         %Email{} = email <- Enum.find(emails, &(&1.email == email)),
         true <- Email.verify?(email, key),
         :ok <- check_verifier(user, email, current_user),
         {:ok, _} <- Email.verify(email) |> Repo.update() do
      :ok
    else
      {:error, :login_required} -> {:error, :login_required}
      _ -> :error
    end
  end

  # The link reaches whoever receives mail for the address, which for an address
  # on a lapsed domain can be someone else. Only the primary address of an
  # account that has never verified it, the one a new account signs up with, can
  # be verified without logging in as its owner.
  defp check_verifier(%User{id: id}, _email, %User{id: id}), do: :ok
  defp check_verifier(_user, %Email{primary: true, verified: false}, _current_user), do: :ok
  defp check_verifier(_user, _email, _current_user), do: {:error, :login_required}

  def password_reset_init(name, audit: audit_data) do
    user = get(name, [:emails])

    if user && not User.organization?(user) do
      emails = password_reset_emails(user)

      {:ok, changes} =
        emails
        |> Enum.reduce(Multi.new(), fn email, multi ->
          changeset = PasswordReset.changeset(build_assoc(user, :password_resets), email.email)
          Multi.insert(multi, {:reset, email.email}, changeset)
        end)
        |> audit(audit_data, "password.reset.init", Enum.map(emails, & &1.email))
        |> Repo.transaction()

      for email <- emails do
        Emails.password_reset_request(user, Map.fetch!(changes, {:reset, email.email}))
        |> Mailer.deliver!()
      end

      :ok
    else
      {:error, :not_found}
    end
  end

  @doc """
  The addresses a password reset goes to: the primary address, or, when its
  domain lapsed after it was verified, every other verified address whose
  domain hasn't. The user's emails have to be loaded.
  """
  def password_reset_emails(%User{emails: emails}) do
    blocked = EmailDomains.blocked_ids(emails)
    usable = Enum.reject(emails, &MapSet.member?(blocked, &1.id))

    case Enum.find(usable, & &1.primary) do
      nil -> Enum.filter(usable, &Email.verified?/1)
      primary -> [primary]
    end
  end

  def can_reset_password?(user, key) do
    user = Repo.preload(user, [:emails, :password_resets])
    emails = user |> password_reset_emails() |> Enum.map(& &1.email)
    Enum.any?(user.password_resets, &PasswordReset.can_reset?(&1, emails, key))
  end

  def password_reset_finish(username, key, params, revoke_all_access?, audit: audit_data) do
    user = get(username)

    if user && not User.organization?(user) do
      multi =
        Multi.new()
        |> Multi.run(:user, fn _repo, _ ->
          user = user |> lock!() |> Repo.preload(:password_resets)
          if can_reset_password?(user, key), do: {:ok, user}, else: {:error, :invalid_key}
        end)
        |> Multi.merge(fn %{user: user} -> password_reset(user, params, revoke_all_access?) end)
        |> audit(audit_data, "password.reset.finish", nil)

      case Repo.transaction(multi) do
        {:ok, _} ->
          :ok

        {:error, :user, :invalid_key, _} ->
          :error

        {:error, _, changeset, _} ->
          {:error, changeset}
      end
    else
      :error
    end
  end

  defp password_reset(user, params, revoke_all_access) do
    alias Hexpm.UserSessions

    {sessions_query, tokens_query, org_sessions_query} = UserSessions.revoke_all(user)

    multi =
      Multi.new()
      |> Multi.update(:password, User.update_password_no_check(user, params))
      |> Multi.delete_all(:reset, assoc(user, :password_resets))
      |> Multi.delete_all(:account_deletion_requests, assoc(user, :account_deletion_requests))
      |> Multi.update_all(:revoke_tokens, tokens_query, [])
      |> Multi.update_all(:revoke_sessions, sessions_query, [])
      |> Multi.update_all(:revoke_org_sessions, org_sessions_query, [])

    if revoke_all_access,
      do: Multi.update_all(multi, :keys, Key.revoke_all(user), []),
      else: multi
  end

  def add_email(%User{organization_id: id} = user, _params, _opts) when not is_nil(id) do
    organization_error(user, "cannot add email to organizations")
  end

  def add_email(user, params, audit: audit_data) do
    email = build_assoc(user, :emails)

    multi =
      Multi.new()
      |> Multi.insert(:email, Email.changeset(email, :create, params))
      |> audit(audit_data, "email.add", fn %{email: email} -> email end)

    case Repo.transaction(multi) do
      {:ok, %{email: email}} ->
        user = Repo.preload(user, :emails, force: true)

        Emails.verification(user, email)
        |> Mailer.deliver!()

        Emails.email_added(user, email)
        |> Mailer.deliver!()

        {:ok, user}

      {:error, :email, changeset, _} ->
        {:error, changeset}
    end
  end

  def remove_email(%User{organization_id: id} = user, _params, _opts) when not is_nil(id) do
    organization_error(user, "cannot remove email of organizations")
  end

  def remove_email(user, params, audit: audit_data) do
    email = find_email(user, params)

    cond do
      !email ->
        {:error, :unknown_email}

      email.primary ->
        {:error, :primary}

      true ->
        {:ok, _} =
          Multi.new()
          |> Ecto.Multi.delete(:email, email)
          |> audit(audit_data, "email.remove", email)
          |> Repo.transaction()

        :ok
    end
  end

  def primary_email(%User{organization_id: id} = user, _params, _opts) when not is_nil(id) do
    organization_error(user, "cannot set email of organizations")
  end

  def primary_email(user, params, [audit: _audit_data] = opts) do
    old_primary = User.email(user, :primary)

    multi =
      Multi.new()
      |> email_flag_multi(user, params, :primary, opts)
      |> Multi.delete_all(:reset, assoc(user, :password_resets))
      |> Multi.delete_all(:account_deletion_requests, assoc(user, :account_deletion_requests))

    case Repo.transaction(multi) do
      {:ok, _} ->
        new_primary = params["email"]

        if is_binary(new_primary) and old_primary != new_primary do
          Emails.primary_email_changed(user, old_primary, new_primary)
          |> Mailer.deliver!()
        end

        :ok

      {:error, :primary_email, reason, _} ->
        {:error, reason}
    end
  end

  def gravatar_email(%User{organization_id: id} = user, _params, _opts) when not is_nil(id) do
    organization_error(user, "cannot set email of organizations")
  end

  def gravatar_email(user, params, opts) do
    multi = gravatar_email_multi(Multi.new(), user, params, opts)

    case Repo.transaction(multi) do
      {:ok, _} -> :ok
      {:error, :gravatar_email, reason, _} -> {:error, reason}
    end
  end

  defp gravatar_email_multi(multi, user, %{"email" => "none"}, opts) do
    unset_email_flag_multi(multi, user, :gravatar, opts)
  end

  defp gravatar_email_multi(multi, user, params, opts) do
    email_flag_multi(multi, user, params, :gravatar, opts)
  end

  def public_email(%User{organization_id: id} = user, _params, _opts) when not is_nil(id) do
    organization_error(user, "cannot set email of organizations")
  end

  def public_email(user, params, opts) do
    multi = public_email_multi(Multi.new(), user, params, opts)

    case Repo.transaction(multi) do
      {:ok, _} -> :ok
      {:error, :public_email, reason, _} -> {:error, reason}
    end
  end

  defp public_email_multi(multi, user, %{"email" => "none"}, opts) do
    unset_email_flag_multi(multi, user, :public, opts)
  end

  defp public_email_multi(multi, user, params, opts) do
    email_flag_multi(multi, user, params, :public, opts)
  end

  defp unset_email_flag_multi(multi, user, flag, audit: audit_data) do
    if old_email = Enum.find(user.emails, &Map.get(&1, flag)) do
      old_email_op = String.to_atom("old_#{flag}")

      multi
      |> Multi.update(old_email_op, Email.toggle_flag(old_email, flag, false))
      |> audit(audit_data, "email.#{flag}", {old_email, nil})
    else
      multi
    end
  end

  defp email_flag_multi(multi, _user, %{"email" => nil}, _flag, _opts) do
    multi
  end

  defp email_flag_multi(multi, user, params, flag, audit: audit_data) do
    new_email = find_email(user, params)
    old_email = Enum.find(user.emails, &Map.get(&1, flag))
    error_op_name = String.to_atom("#{flag}_email")

    cond do
      !new_email ->
        Multi.error(multi, error_op_name, :unknown_email)

      not Email.verified?(new_email) ->
        Multi.error(multi, error_op_name, :not_verified)

      old_email && new_email.id == old_email.id ->
        multi

      true ->
        multi =
          if old_email do
            old_email_op_name = String.to_atom("old_#{flag}")
            toggle_changeset = Email.toggle_flag(old_email, flag, false)
            Multi.update(multi, old_email_op_name, toggle_changeset)
          else
            multi
          end

        new_email_op_name = String.to_atom("new_#{flag}")

        multi
        |> Multi.update(new_email_op_name, Email.toggle_flag(new_email, flag, true))
        |> audit(audit_data, "email.#{flag}", {old_email, new_email})
    end
  end

  def resend_verify_email(user, params) do
    email = find_email(user, params)

    cond do
      !email ->
        {:error, :unknown_email}

      Email.verified?(email) and not MapSet.member?(EmailDomains.blocked_ids([email]), email.id) ->
        {:error, :already_verified}

      true ->
        send_verification(user, email)
        :ok
    end
  end

  def tfa_recover(%User{} = user, code_str) do
    Repo.transaction(fn ->
      user = lock!(user)

      with %{recovery_codes: codes} <- user.tfa,
           {:ok, %RecoveryCode{} = code} <- RecoveryCode.verify(codes, code_str) do
        user
        |> User.recovery_code_used(code)
        |> Repo.update!()
      else
        _ -> Repo.rollback(:invalid_code)
      end
    end)
  end

  def lock!(user) do
    Repo.one!(from(u in User, where: u.id == ^user.id, lock: "FOR NO KEY UPDATE"))
    |> Repo.preload(:emails)
  end

  defp find_email(user, params) do
    Enum.find(user.emails, &(&1.email == params["email"]))
  end

  defp organization_error(user, message) do
    {:error,
     %Ecto.Changeset{
       data: user,
       errors: [organization: {message, []}],
       valid?: false
     }}
  end

  def add_from_oauth_with_provider(username, full_name, email, provider, provider_uid, opts) do
    audit_data = Keyword.fetch!(opts, :audit)
    confirmed? = Keyword.get(opts, :confirmed?, true)

    multi =
      Multi.new()
      |> Multi.insert(:user, User.build_from_oauth(username, full_name, email, confirmed?))
      |> Multi.run(:user_provider, fn _repo, %{user: user} ->
        Repo.insert(UserProvider.build(user, provider, provider_uid, email))
      end)
      |> audit_with_user(audit_data, "user.create", fn %{user: user} -> user end)
      |> audit_with_user(audit_data, "email.add", fn %{user: %{emails: [email]}} -> email end)
      |> audit_with_user(audit_data, "email.primary", fn %{user: %{emails: [email]}} ->
        {nil, email}
      end)
      |> audit_with_user(audit_data, "email.public", fn %{user: %{emails: [email]}} ->
        {nil, email}
      end)
      |> audit_with_user(audit_data, "user_provider.create", fn %{user_provider: up} -> up end)

    case Repo.transaction(multi) do
      {:ok, %{user: user}} ->
        :telemetry.execute([:hexpm, :accounts, :user_created], %{count: 1}, %{})

        if not confirmed? do
          Emails.verification(user, List.first(user.emails))
          |> Mailer.deliver!()
        end

        {:ok, user}

      {:error, :user, changeset, _} ->
        {:error, changeset}

      {:error, :user_provider, changeset, _} ->
        {:error, changeset}

      {:error, _step, _value, _changes} ->
        {:error,
         %Ecto.Changeset{
           data: %User{},
           errors: [base: {"failed to create account", []}],
           valid?: false
         }}
    end
  end

  def add_password_to_user(user, params, audit: audit_data) do
    multi =
      Multi.new()
      |> Multi.update(:user, User.add_password(user, params))
      |> audit(audit_data, "password.add", nil)

    case Repo.transaction(multi) do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, :user, changeset, _} -> {:error, changeset}
    end
  end

  def remove_password_from_user(user, audit: audit_data) do
    if User.can_remove_password?(user) do
      multi =
        Multi.new()
        |> Multi.update(:user, User.remove_password(user))
        |> audit(audit_data, "password.remove", nil)

      case Repo.transaction(multi) do
        {:ok, %{user: user}} -> {:ok, user}
        {:error, :user, changeset, _} -> {:error, changeset}
      end
    else
      {:error,
       %Ecto.Changeset{
         data: user,
         errors: [password: {"cannot remove last authentication method", []}],
         valid?: false
       }}
    end
  end
end
