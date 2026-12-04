## Organization two-factor authentication

An organization can require every member to enable two-factor authentication (2FA) on their account.

### Scheduling enforcement

An administrator with 2FA enabled on their own account can configure the policy on the Members page. Choose immediate enforcement or a transition of 1 to 30 days. The transition defaults to 14 days. The page displays the deadline in UTC. Enforcement is off until an administrator schedules it.

Existing members retain access during the transition. After the deadline, a member without 2FA loses access to the organization. Their membership, role, package ownership, and billed seat remain. Enabling 2FA restores access immediately.

You can edit the deadline during the transition. After enforcement starts, disable the policy before scheduling another transition.

Administrators can see each member's 2FA enrollment status on the Members page and in authenticated member API responses. Other members can't see this information. The statuses are enrollment pending, enrollment overdue, and 2FA enabled.

### Credentials and automation

The requirement applies to the account. Once 2FA is enabled, browser sessions, Hex client sessions, and personal keys reach the organization again without further steps. Credentials the organization owns aren't affected by the policy. Access to other organizations follows their own policies.

API writes made with a `mix hex.user auth` session continue to require a one-time code, as they do for every account.

### Invitations and admission

Administrators can invite users who haven't enabled 2FA. Once a policy is scheduled, enrollment is required before accepting an invitation or creating membership through SSO. Invitation acceptance returns the user to enrollment without consuming the invitation or allocating a seat. Returning to acceptance rechecks the invitation, the current policy, and available seats.

### Recovery and leaving

Recovery codes and account security settings remain accessible. You can't disable account 2FA while any organization requires it, including during a transition. Replacing an authenticator keeps the existing credentials until the new authenticator has been verified.

You can leave an organization while suspended. Removing members, demoting administrators, and deleting accounts must preserve an eligible administrator. An eligible administrator has 2FA enabled and meets any SSO requirement that applies.

### Separate SSO requirements

When an organization enforces both SSO and 2FA, its members must satisfy both. SSO exemptions and its setting allowing personal keys don't override the 2FA policy.

Hex clients display "2FA enrollment required" or "SSO authentication required", with the affected organization names. When both are missing, both appear. The client opens one browser page that completes whichever requirements are outstanding, then refreshes permissions and resumes fetching. Using an expired request, signing in as another account, or revoking the target session doesn't grant access.

### Notifications

Scheduling a transition emails the members who haven't enabled 2FA. They get reminders seven days and one day before the deadline, unless the transition is too short for that reminder. Immediate enforcement sends no transition notice. After the deadline, members without 2FA get a suspension notice, and administrators get a summary that lists the suspended members.

Notification deduplication uses the policy revision, recipient, and stage. Policy changes, enrollment, and membership removal cancel obsolete queued notices. Notices already being delivered may still arrive. Policy changes and queued notifications are recorded in the audit log. Enforcement doesn't wait for a notification to be delivered or for a background job to run.

### Download authorization

CDN validators verify access tokens offline. A token issued before the deadline can keep reaching the organization until it expires, normally 30 minutes after issue, plus the verifier's 60-second tolerance. Tokens issued after the deadline don't carry the organization for members without 2FA.

Repository API-key authorization can remain cached for 600 seconds after a successful check. Denials are cached for 10 seconds; server errors for five seconds.
