defmodule Hexpm.Emails do
  use Phoenix.Swoosh, view: HexpmWeb.EmailView

  alias HexpmWeb.EmailView.{Common, PackageSearchDisabled}
  alias Hexpm.Accounts.{Email, OptionalEmails, Organization, User}
  alias Hexpm.Repository.Package

  @coverage_fields [:covers_private, :packages, :covers_public, :public_packages]

  @doc """
  The types the builders tag their mail with. Each builder tags its mail with
  its own name, and every public function here other than `render_body`,
  which `Phoenix.Swoosh` defines, and this one is a builder.
  """
  def types() do
    for {name, _arity} <- __MODULE__.__info__(:functions),
        name not in [:render_body, :types],
        uniq: true,
        do: Atom.to_string(name)
  end

  @doc """
  `started` are the new owner organization's workload identities that publish
  the package since the change.
  """
  def owner_added(package, owners, owner, started) do
    base_email(:owner_added)
    |> email_to(owners)
    |> subject("Hex.pm - An owner was added to package #{package.name}")
    |> assign(:username, owner.username)
    |> assign(:package, package.name)
    |> assign(:started, started)
    |> render_body(:owner_add)
  end

  @doc """
  `workload_identities` are the package's own, which keep publishing it, and
  `stopped` the organization workload identities that no longer do.
  """
  def owner_removed(package, owners, owner, workload_identities, stopped) do
    base_email(:owner_removed)
    |> email_to(owners)
    |> subject("Hex.pm - An owner was removed from package #{package.name}")
    |> assign(:username, owner.username)
    |> assign(:package, package.name)
    |> assign(:workload_identities, workload_identities)
    |> assign(:stopped, stopped)
    |> assign(
      :workload_identities_url,
      HexpmWeb.EmailView.email_url(HexpmWeb.ViewHelpers.path_for_workload_identities(package))
    )
    |> render_body(:owner_remove)
  end

  def workload_identity_added(workload_identity, owners, actor) do
    workload_identity_email(:workload_identity_added, workload_identity, owners, actor)
    |> subject(
      "Hex.pm - A workload identity was added to package #{workload_identity.package.name}"
    )
    |> render_body(:workload_identity_add)
  end

  def workload_identity_removed(workload_identity, owners, actor) do
    workload_identity_email(:workload_identity_removed, workload_identity, owners, actor)
    |> subject(
      "Hex.pm - A workload identity was removed from package #{workload_identity.package.name}"
    )
    |> render_body(:workload_identity_remove)
  end

  def workload_identity_changed(previous, workload_identity, owners, actor) do
    workload_identity_email(:workload_identity_changed, workload_identity, owners, actor)
    |> subject(
      "Hex.pm - A workload identity of package #{workload_identity.package.name} was changed"
    )
    |> assign(:previous, trusted_workflows(previous))
    |> render_body(:workload_identity_change)
  end

  defp workload_identity_email(type, workload_identity, owners, actor) do
    base_email(type)
    |> email_to(owners, :workload_identity_changed)
    |> assign(:username, actor.username)
    |> assign(:package, workload_identity.package.name)
    |> assign(:current, trusted_workflows(workload_identity))
  end

  # The workflows a workload identity trusts, as the details lines show them.
  defp trusted_workflows(workload_identity) do
    %{
      repository_owner: workload_identity.repository_owner,
      repositories: Enum.map(workload_identity.repositories, & &1.name),
      workflow: workload_identity.workflow,
      environment: workload_identity.environment
    }
  end

  def organization_workload_identity_added(workload_identity, organization, actor) do
    organization_workload_identity_email(
      :organization_workload_identity_added,
      workload_identity,
      organization,
      actor
    )
    |> subject("Hex.pm - A workload identity was added to the #{organization.name} organization")
    |> render_body(:organization_workload_identity_add)
  end

  def organization_workload_identity_removed(workload_identity, organization, actor) do
    organization_workload_identity_email(
      :organization_workload_identity_removed,
      workload_identity,
      organization,
      actor
    )
    |> subject(
      "Hex.pm - A workload identity was removed from the #{organization.name} organization"
    )
    |> render_body(:organization_workload_identity_remove)
  end

  def organization_workload_identity_changed(previous, workload_identity, organization, actor) do
    organization_workload_identity_email(
      :organization_workload_identity_changed,
      workload_identity,
      organization,
      actor
    )
    |> subject(
      "Hex.pm - A workload identity of the #{organization.name} organization was changed"
    )
    |> assign(:previous, trusted_workflows(previous))
    |> assign(:previous_coverage, Map.take(previous, @coverage_fields))
    |> render_body(:organization_workload_identity_change)
  end

  defp organization_workload_identity_email(type, workload_identity, organization, actor) do
    base_email(type)
    |> email_to(organization, :workload_identity_changed)
    |> assign_organization_workload_identity(workload_identity, organization, actor)
  end

  @doc """
  Tells an owner of public packages that an organization that also owns them
  added a workload identity that publishes them.
  """
  def public_workload_identity_added(workload_identity, organization, owner, packages, actor) do
    base_email(:public_workload_identity_added)
    |> email_to(owner, :workload_identity_changed)
    |> subject(
      "Hex.pm - A workload identity of the #{organization.name} organization " <>
        "can publish #{packages_phrase(packages)}"
    )
    |> assign_organization_workload_identity(workload_identity, organization, actor)
    |> assign(:coverage, public_coverage(workload_identity, packages))
    |> assign(:public_packages_covered, packages)
    |> render_body(:public_workload_identity_add)
  end

  def public_workload_identity_removed(workload_identity, organization, owner, packages, actor) do
    base_email(:public_workload_identity_removed)
    |> email_to(owner, :workload_identity_changed)
    |> subject(
      "Hex.pm - A workload identity of the #{organization.name} organization " <>
        "can no longer publish #{packages_phrase(packages)}"
    )
    |> assign_organization_workload_identity(workload_identity, organization, actor)
    |> assign(:coverage, public_coverage(workload_identity, packages))
    |> assign(:public_packages_covered, packages)
    |> render_body(:public_workload_identity_remove)
  end

  @doc """
  Tells an owner of public packages that an organization that also owns them
  changed a workload identity that publishes some of them. `packages` has the
  names it starts publishing under `:started`, stops publishing under
  `:stopped`, and keeps publishing from changed workflows under `:kept`.
  """
  def public_workload_identity_changed(
        previous,
        workload_identity,
        organization,
        owner,
        packages,
        actor
      ) do
    started = Map.get(packages, :started, [])
    stopped = Map.get(packages, :stopped, [])
    kept = Map.get(packages, :kept, [])
    names = Enum.sort(started ++ stopped ++ kept)

    base_email(:public_workload_identity_changed)
    |> email_to(owner, :workload_identity_changed)
    |> subject(
      "Hex.pm - A workload identity of the #{organization.name} organization " <>
        "was changed for #{packages_phrase(names)}"
    )
    |> assign_organization_workload_identity(workload_identity, organization, actor)
    |> assign(:coverage, public_coverage(workload_identity, started ++ kept))
    |> assign(:previous, trusted_workflows(previous))
    |> assign(:previous_coverage, public_coverage(previous, stopped ++ kept))
    |> assign(:started, started)
    |> assign(:stopped, stopped)
    |> assign(:kept, kept)
    |> render_body(:public_workload_identity_change)
  end

  # Owners outside the organization only learn about their own packages, not
  # the workload identity's private coverage or the rest of its public list.
  defp public_coverage(workload_identity, packages) do
    %{
      covers_private: false,
      packages: [],
      covers_public: true,
      public_packages: workload_identity.public_packages && packages
    }
  end

  defp assign_organization_workload_identity(email, workload_identity, organization, actor) do
    email
    |> assign(:username, actor.username)
    |> assign(:organization, organization.name)
    |> assign(:role, workload_identity.role)
    |> assign(:current, trusted_workflows(workload_identity))
    |> assign(:coverage, Map.take(workload_identity, @coverage_fields))
  end

  def verification(user, email) do
    base_email(:verification)
    |> email_to(%{email | user: user})
    |> subject("Hex.pm - Verify your email address")
    |> assign(:username, user.username)
    |> assign(:email_address, email.email)
    |> assign(:key, email.verification_key)
    |> render_body(:verification)
  end

  def password_reset_request(user, reset) do
    base_email(:password_reset_request)
    |> email_to(%Email{email: reset.email, user: user})
    |> subject("Hex.pm - A password reset was requested for your account")
    |> assign(:username, user.username)
    |> assign(:key, reset.key)
    |> render_body(:password_reset_request)
  end

  def security_password_reset(user, reset) do
    base_email(:security_password_reset)
    |> email_to(%Email{email: reset.email, user: user})
    |> subject("Hex.pm - Your password was reset for security reasons")
    |> assign(:username, user.username)
    |> assign(:key, reset.key)
    |> render_body(:security_password_reset)
  end

  def account_deletion_request(user, request) do
    base_email(:account_deletion_request)
    |> email_to(user)
    |> subject("Hex.pm - Deletion of your account was requested")
    |> assign(:username, user.username)
    |> assign(:key, request.key)
    |> render_body(:account_deletion_request)
  end

  def account_deleted(user) do
    base_email(:account_deleted)
    |> email_to(user)
    |> subject("Hex.pm - Your account was deleted")
    |> assign(:username, user.username)
    |> render_body(:account_deleted)
  end

  def account_removed(user, packages_deleted?, reason) do
    base_email(:account_removed)
    |> email_to(user)
    |> subject("Hex.pm - Your account was removed")
    |> assign(:username, user.username)
    |> assign(:packages_deleted, packages_deleted?)
    |> assign(:reason, reason)
    |> render_body(:account_removed)
  end

  def package_removed(owners, package, reason) do
    base_email(:package_removed)
    |> email_to(owners)
    |> subject("Hex.pm - Package #{package} was removed")
    |> assign(:package, package)
    |> assign(:reason, reason)
    |> render_body(:package_removed)
  end

  def package_search_disabled(owners, package, removed?) do
    base_email(:package_search_disabled)
    |> email_to(owners)
    |> subject("Hex.pm - #{PackageSearchDisabled.subject(package, removed?)}")
    |> assign(:package, package)
    |> assign(:removed, removed?)
    |> render_body(:package_search_disabled)
  end

  def release_removed(owners, package, version, remaining, reason) do
    base_email(:release_removed)
    |> email_to(owners)
    |> subject("Hex.pm - Package #{package} v#{version} was removed")
    |> assign(:package, package)
    |> assign(:version, version)
    |> assign(:remaining, remaining)
    |> assign(:reason, reason)
    |> render_body(:release_removed)
  end

  def password_changed(user) do
    base_email(:password_changed)
    |> email_to(user)
    |> subject("Hex.pm - Your password was changed")
    |> assign(:username, user.username)
    |> render_body(:password_changed)
  end

  def tfa_enabled(user) do
    base_email(:tfa_enabled)
    |> email_to(user)
    |> subject("Hex.pm - Two-factor authentication was enabled on your account")
    |> assign(:username, user.username)
    |> render_body(:tfa_enabled)
  end

  def tfa_app_added(user, app) do
    base_email(:tfa_app_added)
    |> email_to(user)
    |> subject("Hex.pm - An authenticator app was added to your account")
    |> assign(:username, user.username)
    |> assign(:app_name, app.name)
    |> render_body(:tfa_app_added)
  end

  def tfa_app_removed(user, app) do
    base_email(:tfa_app_removed)
    |> email_to(user)
    |> subject("Hex.pm - An authenticator app was removed from your account")
    |> assign(:username, user.username)
    |> assign(:app_name, app.name)
    |> render_body(:tfa_app_removed)
  end

  def tfa_disabled(user) do
    base_email(:tfa_disabled)
    |> email_to(user)
    |> subject("Hex.pm - Two-factor authentication was disabled on your account")
    |> assign(:username, user.username)
    |> render_body(:tfa_disabled)
  end

  def tfa_rotate_recovery_codes(user) do
    base_email(:tfa_rotate_recovery_codes)
    |> email_to(user)
    |> subject("Hex.pm - Your two-factor authentication recovery codes were rotated")
    |> assign(:username, user.username)
    |> render_body(:tfa_recovery_rotated)
  end

  def key_leaked(user_or_org, key, url \\ nil) do
    base_email(:key_leaked)
    |> email_to(user_or_org)
    |> subject(
      "Hex.pm - Key #{key.name} on #{subject_account(user_or_org)} was found in a public repository and revoked"
    )
    |> assign_account(user_or_org)
    |> assign(:key_name, key.name)
    |> assign(:keys_url, HexpmWeb.EmailView.keys_url(user_or_org))
    |> assign(:found_url, safe_url(url))
    |> render_body(:key_leaked)
  end

  defp safe_url(nil), do: nil

  defp safe_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: s} when s in ["http", "https"] -> url
      _ -> nil
    end
  end

  def email_domain_lapsed(user, blocked, recipients) do
    base_email(:email_domain_lapsed)
    |> email_to(recipients)
    |> subject("Hex.pm - Password resets can no longer go to an address on your account")
    |> assign(:username, user.username)
    |> assign(:addresses, Enum.map(blocked, & &1.email))
    |> render_body(:email_domain_lapsed)
  end

  def email_added(user, new_email) do
    base_email(:email_added)
    |> email_to(user)
    |> subject("Hex.pm - A new email address was added to your account")
    |> assign(:username, user.username)
    |> assign(:new_email, new_email.email)
    |> render_body(:email_added)
  end

  def primary_email_changed(user, old_addr, new_addr) do
    base_email(:primary_email_changed)
    |> email_to(old_addr)
    |> subject("Hex.pm - Your primary email address was changed")
    |> assign(:username, user.username)
    |> assign(:old_addr, old_addr)
    |> assign(:new_addr, new_addr)
    |> render_body(:primary_email_changed)
  end

  def api_key_created(user_or_org, key) do
    base_email(:api_key_created)
    |> email_to(user_or_org, :api_keys)
    |> subject("Hex.pm - A new key was created on #{subject_account(user_or_org)}")
    |> assign_account(user_or_org)
    |> assign(:key_name, key.name)
    |> render_body(:api_key_created)
  end

  def api_key_revoked(user_or_org, key) do
    base_email(:api_key_revoked)
    |> email_to(user_or_org, :api_keys)
    |> subject("Hex.pm - A key was revoked on #{subject_account(user_or_org)}")
    |> assign_account(user_or_org)
    |> assign(:key_name, key.name)
    |> render_body(:api_key_revoked)
  end

  def api_keys_all_revoked(user_or_org) do
    base_email(:api_keys_all_revoked)
    |> email_to(user_or_org, :api_keys)
    |> subject("Hex.pm - All keys were revoked on #{subject_account(user_or_org)}")
    |> assign_account(user_or_org)
    |> render_body(:api_keys_all_revoked)
  end

  def typosquat_candidates(candidates, threshold) do
    base_email(:typosquat_candidates)
    |> email_to(Application.get_env(:hexpm, :support_email))
    |> subject("[TYPOSQUAT CANDIDATES]")
    |> assign(:candidates, candidates)
    |> assign(:threshold, threshold)
    |> render_body(:typosquat_candidates)
  end

  @doc """
  The report as support@hex.pm gets it, with a link to triage it on the admin
  dashboard. Replies go to the reporter.
  """
  def package_report(package, package_url, report, reporter, admin_url) do
    base_email(:package_report)
    |> email_to(Application.fetch_env!(:hexpm, :support_email))
    |> Swoosh.Email.reply_to({reporter.name, reporter.email})
    |> package_report_body(package, package_url, report, reporter)
    |> assign(:copy, false)
    |> assign(:admin_url, admin_url)
    |> render_body(:package_report)
  end

  @doc """
  The reporter's copy of `package_report/5`, without the admin link. Replies
  go to support@hex.pm.
  """
  def package_report_copy(package, package_url, report, reporter) do
    base_email(:package_report_copy)
    |> Swoosh.Email.to({reporter.name, reporter.email})
    |> Swoosh.Email.reply_to(Application.fetch_env!(:hexpm, :support_email))
    |> package_report_body(package, package_url, report, reporter)
    |> assign(:copy, true)
    |> assign(:admin_url, nil)
    |> render_body(:package_report)
  end

  defp package_report_body(email, package, package_url, report, reporter) do
    email
    |> subject("Hex.pm - Package #{package} was reported: #{report.summary}")
    |> assign(:package, package)
    |> assign(:package_url, package_url)
    |> assign(:reason, Hexpm.PackageReports.Report.reason_label(report.reason))
    |> assign(:summary, report.summary)
    |> assign(:description, report.description)
    |> assign(:reporter, reporter)
  end

  def organization_invite(organization, user) do
    base_email(:organization_invite)
    |> email_to(user)
    |> subject("Hex.pm - You were added to the #{organization.name} organization")
    |> assign(:organization, organization.name)
    |> assign(:username, user.username)
    |> render_body(:organization_invite)
  end

  def organization_recovery_verification(recovery) do
    base_email(:organization_recovery_verification)
    |> email_to(recovery.billing_email)
    |> subject(
      "Hex.pm - Recovery of the #{recovery.organization.name} organization was requested"
    )
    |> assign(:organization, recovery.organization.name)
    |> assign(:username, recovery.user.username)
    |> assign(:card_brand, recovery.card_brand)
    |> assign(:card_last4, recovery.card_last4)
    |> assign(:token, recovery.raw_token)
    |> assign(:expires_at, recovery.expires_at)
    |> render_body(:organization_recovery_verification)
  end

  def organization_recovery_notice(recovery, recipients) do
    base_email(:organization_recovery_notice)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - Recovery of the #{recovery.organization.name} organization was scheduled"
    )
    |> assign(:organization, recovery.organization.name)
    |> assign(:username, recovery.user.username)
    |> assign(:old_admin, recovery.old_admin && recovery.old_admin.username)
    |> assign(:completes_at, recovery.completes_at)
    |> render_body(:organization_recovery_notice)
  end

  def organization_recovery_completed(recovery, recipients) do
    base_email(:organization_recovery_completed)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - #{recovery.user.username} is now an administrator of the " <>
        "#{recovery.organization.name} organization"
    )
    |> assign(:organization, recovery.organization.name)
    |> assign(:username, recovery.user.username)
    |> assign(:old_admin, recovery.old_admin && recovery.old_admin.username)
    |> render_body(:organization_recovery_completed)
  end

  def organization_invitation(invitation) do
    base_email(:organization_invitation)
    |> email_to(invitation.email)
    |> subject("Hex.pm - You were invited to the #{invitation.organization.name} organization")
    |> assign(:organization, invitation.organization.name)
    |> assign(:role, invitation.role)
    |> assign(:token, invitation.raw_token)
    |> assign(:expires_at, invitation.expires_at)
    |> render_body(:organization_invitation)
  end

  def organization_user_invitation(invitation) do
    base_email(:organization_user_invitation)
    |> email_to(invitation.user)
    |> subject("Hex.pm - You were invited to the #{invitation.organization.name} organization")
    |> assign(:organization, invitation.organization.name)
    |> assign(:role, invitation.role)
    |> assign(:username, invitation.user.username)
    |> assign(:expires_at, invitation.expires_at)
    |> render_body(:organization_user_invitation)
  end

  def sso_identity_linked(organization, username, recipients) do
    base_email(:sso_identity_linked)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - Your account was connected to single sign-on for the #{organization} organization"
    )
    |> assign(:organization, organization)
    |> assign(:username, username)
    |> render_body(:sso_identity_linked)
  end

  def sso_identity_unlinked(
        organization,
        username,
        unlinked_by,
        locked_out?,
        login_url,
        recipients
      ) do
    base_email(:sso_identity_unlinked)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - Your account was disconnected from single sign-on for the #{organization} organization"
    )
    |> assign(:organization, organization)
    |> assign(:username, username)
    |> assign(:unlinked_by, unlinked_by)
    |> assign(:locked_out, locked_out?)
    |> assign(:login_url, login_url)
    |> render_body(:sso_identity_unlinked)
  end

  def sso_seats(organization, kind, source, recipients) do
    base_email(:sso_seats)
    |> email_to(recipients)
    |> subject("Hex.pm - #{sso_seats_subject(kind, organization)}")
    |> assign(:organization, organization)
    |> assign(:kind, kind)
    |> assign(:source, source)
    |> render_body(:sso_seats)
  end

  defp sso_seats_subject("seats_exhausted", organization),
    do: "The #{organization} organization has no seats left"

  defp sso_seats_subject("expansion_failed", organization),
    do: "The #{organization} organization couldn't add a seat"

  defp sso_seats_subject("seat_limit_unknown", organization),
    do: "The seat count of the #{organization} organization couldn't be read"

  def organization_tfa(organization, stage, recipients, suspended) do
    base_email(:organization_tfa)
    |> email_to(recipients)
    |> subject("Hex.pm - #{organization_tfa_subject(stage, organization.name)}")
    |> assign(:organization, organization)
    |> assign(:stage, stage)
    |> assign(:suspended, suspended)
    |> render_body(:organization_tfa)
  end

  defp organization_tfa_subject("scheduled", organization),
    do: "The #{organization} organization will require two-factor authentication"

  defp organization_tfa_subject("seven_days", organization),
    do: "The #{organization} organization requires two-factor authentication in 7 days"

  defp organization_tfa_subject("one_day", organization),
    do: "The #{organization} organization requires two-factor authentication within a day"

  defp organization_tfa_subject("suspended", organization),
    do:
      "Your access to the #{organization} organization is suspended until you enable " <>
        "two-factor authentication"

  defp organization_tfa_subject("summary", organization),
    do: "The #{organization} organization now requires two-factor authentication"

  def sso_enforcement_pending(organization, required_at, notice, login_url, recipients) do
    base_email(:sso_enforcement_pending)
    |> email_to(recipients)
    |> subject("Hex.pm - The #{organization} organization will require single sign-on")
    |> assign(:organization, organization)
    |> assign(:required_at, required_at)
    |> assign(:linked, notice.linked?)
    |> assign(:session_lifetime, notice.session_lifetime)
    |> assign(:keys, notice.keys)
    |> assign(:login_url, login_url)
    |> render_body(:sso_enforcement_pending)
  end

  def sso_enforcement_started(organization, session_lifetime, login_url, recipients) do
    base_email(:sso_enforcement_started)
    |> email_to(recipients)
    |> subject("Hex.pm - The #{organization} organization now requires single sign-on")
    |> assign(:organization, organization)
    |> assign(:session_lifetime, session_lifetime)
    |> assign(:login_url, login_url)
    |> render_body(:sso_enforcement_started)
  end

  def sso_keys_refused(organization, revoked, trimmed, blocked, recipients) do
    base_email(:sso_keys_refused)
    |> email_to(recipients)
    |> subject(sso_keys_refused_subject(organization, revoked ++ trimmed))
    |> assign(:organization, organization)
    |> assign(:revoked, revoked)
    |> assign(:trimmed, trimmed)
    |> assign(:blocked, blocked)
    |> render_body(:sso_keys_refused)
  end

  defp sso_keys_refused_subject(organization, []),
    do: "Hex.pm - The #{organization} organization doesn't accept personal keys"

  defp sso_keys_refused_subject(organization, [_key]),
    do: "Hex.pm - Access to the #{organization} organization was removed from your key"

  defp sso_keys_refused_subject(organization, _keys),
    do: "Hex.pm - Access to the #{organization} organization was removed from your keys"

  def sso_break_glass(organization, username, screen, recipients) do
    base_email(:sso_break_glass)
    |> email_to(recipients)
    |> subject("Hex.pm - The #{organization} organization was reached without single sign-on")
    |> assign(:organization, organization)
    |> assign(:username, username)
    |> assign(:screen, screen)
    |> render_body(:sso_break_glass)
  end

  def sso_email_mismatch(organization, username, recipients, provider_email) do
    base_email(:sso_email_mismatch)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - You signed in to the #{organization} organization with a different email address"
    )
    |> assign(:organization, organization)
    |> assign(:provider_email, provider_email)
    |> assign(:username, username)
    |> render_body(:sso_email_mismatch)
  end

  def organization_data_deletion_scheduled(organization, deletion_at, recipients) do
    base_email(:organization_data_deletion_scheduled)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - The packages of the #{organization} organization will be deleted on " <>
        Common.date(deletion_at)
    )
    |> assign(:organization, organization)
    |> assign(:deletion_at, deletion_at)
    |> assign(:billing_url, billing_url(organization))
    |> render_body(:organization_data_deletion_scheduled)
  end

  def organization_data_deletion_reminder(organization, deletion_at, days, recipients) do
    base_email(:organization_data_deletion_reminder)
    |> email_to(recipients)
    |> subject(
      "Hex.pm - The packages of the #{organization} organization will be deleted " <>
        Common.in_days(days)
    )
    |> assign(:organization, organization)
    |> assign(:deletion_at, deletion_at)
    |> assign(:days, days)
    |> assign(:billing_url, billing_url(organization))
    |> render_body(:organization_data_deletion_reminder)
  end

  def organization_data_deleted(organization, recipients) do
    base_email(:organization_data_deleted)
    |> email_to(recipients)
    |> subject("Hex.pm - The packages of the #{organization} organization were deleted")
    |> assign(:organization, organization)
    |> assign(:billing_url, billing_url(organization))
    |> render_body(:organization_data_deleted)
  end

  defp billing_url(organization) do
    HexpmWeb.EmailView.email_url("/dashboard/orgs/#{organization}/billing")
  end

  def staged_release(users, staged, event) do
    base_email(:staged_release)
    |> email_to(users, :staged_releases)
    |> subject(
      "Hex.pm - " <>
        staged_release_subject(
          event,
          staged.kind,
          "#{HexpmWeb.ViewHelpers.package_name(staged.repository.name, staged.name)} v#{staged.version}"
        )
    )
    |> assign(:staged, staged)
    |> assign(:event, event)
    |> assign(:approval_url, HexpmWeb.EmailView.staged_release_url(staged))
    |> render_body(:staged_release)
  end

  def staged_publishing_disabled(users, %Package{} = package) do
    name = HexpmWeb.ViewHelpers.package_name(package)

    base_email(:staged_publishing_disabled)
    |> email_to(users)
    |> subject("Hex.pm - Staged publishing was disabled for package #{name}")
    |> assign(:package, name)
    |> assign(
      :remaining_requirements,
      "Organization and registry policies may still require approval."
    )
    |> render_body(:staged_publishing_disabled)
  end

  def staged_publishing_disabled(users, organization) do
    base_email(:staged_publishing_disabled)
    |> email_to(users)
    |> subject(
      "Hex.pm - Staged publishing was disabled for the #{organization.name} organization"
    )
    |> assign(:package, nil)
    |> assign(:organization, organization.name)
    |> assign(
      :remaining_requirements,
      "Package and registry policies may still require approval."
    )
    |> render_body(:staged_publishing_disabled)
  end

  def package_published(owners, publisher, name, version) do
    base_email(:package_published)
    |> email_to(owners)
    |> subject("Hex.pm - Package #{name} v#{version} was published")
    |> assign(:publisher, publisher)
    |> assign(:version, version)
    |> assign(:package, name)
    |> render_body(:package_published)
  end

  def secrets_detected(recipients, name, version, findings) do
    base_email(:secrets_detected)
    |> email_to(recipients)
    |> subject("Hex.pm - Possible credentials were found in package #{name} v#{version}")
    |> assign(:package, name)
    |> assign(:version, version)
    |> assign(:findings, findings)
    |> render_body(:secrets_detected)
  end

  def announcement(receiver, subject, body) do
    base_email(:announcement)
    |> email_to(receiver)
    |> subject(subject)
    |> assign(:subject, subject)
    |> assign(:body, body)
    |> render_body(:announcement)
  end

  # Leaves out the users who turned off the `optional` email, including
  # organization admins it reaches through their organization.
  defp email_to(email, to, optional \\ nil) do
    recipients =
      to
      |> List.wrap()
      |> Enum.flat_map(&expand_organization/1)
      |> Enum.filter(&wants?(&1, optional))
      |> Enum.reject(&is_nil(recipient_email(&1)))
      |> Enum.sort_by(&recipient_email/1)
      |> Enum.uniq_by(&recipient_email/1)
      |> Enum.map(&to_recipient/1)

    Swoosh.Email.to(email, recipients)
  end

  defp wants?(_recipient, nil), do: true
  defp wants?(%User{} = user, optional), do: OptionalEmails.allowed?(user, optional)
  defp wants?({:member, user}, optional), do: OptionalEmails.allowed?(user, optional)
  defp wants?(_recipient, _optional), do: true

  defp to_recipient(email) when is_binary(email), do: email
  defp to_recipient(%Email{} = email), do: {email.user.username, email.email}
  defp to_recipient(%User{} = user), do: {user.username, User.email(user, :primary)}
  defp to_recipient({:member, user}), do: User.email(user, :primary)

  defp recipient_email(nil), do: nil
  defp recipient_email(email) when is_binary(email), do: email
  defp recipient_email(%Email{email: email}), do: email
  defp recipient_email(%User{} = user), do: User.email(user, :primary)
  defp recipient_email({:member, user}), do: User.email(user, :primary)

  defp expand_organization(email) when is_binary(email), do: [email]
  defp expand_organization(%Email{} = email), do: [email]
  defp expand_organization(%User{organization: nil} = user), do: [user]
  defp expand_organization(%User{organization: %Ecto.Association.NotLoaded{}} = user), do: [user]

  defp expand_organization(
         %User{organization: %{organization_users: %Ecto.Association.NotLoaded{}}} = user
       ) do
    [user]
  end

  # Same rule whichever side the organization arrives from. Filtering to admins
  # here without the fallback below meant an organization with no admin member
  # resolved to nobody and the mail was simply not sent.
  defp expand_organization(%User{organization: organization}),
    do: expand_organization(organization)

  defp expand_organization(%Organization{organization_users: org_users}) do
    admins = Enum.filter(org_users, &(&1.role == "admin"))
    members = if admins == [], do: org_users, else: admins
    Enum.map(members, &{:member, &1.user})
  end

  defp assign_account(email, user_or_org) do
    username = if match?(%User{}, user_or_org), do: user_or_org.username

    email
    |> assign(:username, username)
    |> assign(:account, account(user_or_org))
  end

  defp account(%User{}), do: "your Hex.pm account"
  defp account(%Organization{name: name}), do: "the #{name} organization"

  defp subject_account(%User{}), do: "your account"
  defp subject_account(%Organization{name: name}), do: "the #{name} organization"

  defp packages_phrase([name]), do: "package #{name}"
  defp packages_phrase(names), do: "packages #{Enum.join(names, ", ")}"

  defp staged_release_subject(:staged, "release", release),
    do: "Package #{release} was staged for approval"

  defp staged_release_subject(:expired, "release", release),
    do: "The staged release of package #{release} expired"

  defp staged_release_subject(:staged, "docs", release),
    do: "Documentation of package #{release} was staged for approval"

  defp staged_release_subject(:expired, "docs", release),
    do: "The staged documentation of package #{release} expired"

  # The type names the builder and labels the delivery metrics and log lines.
  defp base_email(type) do
    new()
    |> from(source())
    |> put_layout({HexpmWeb.EmailView, :layout})
    |> put_provider_option(:click_tracking, %{enable: false})
    |> put_private(:type, Atom.to_string(type))
  end

  defp source() do
    host = Application.get_env(:hexpm, :email_host) || "hex.pm"
    {"Hex.pm", "noreply@#{host}"}
  end
end
