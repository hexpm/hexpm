## Organization single sign-on

Single sign-on (SSO) makes your organization's members authenticate through your identity provider, Okta or Microsoft Entra, before they can reach the organization on Hex.pm. Members still log in to Hex.pm with their own account. SSO adds a second step that gives them access to the organization for a period you choose.

SSO is available to organizations Hex.pm has turned it on for. To set it up you need administrator access to the organization and to your provider, and everyone who'll use SSO needs a Hex.pm account.

### Create the application in your provider

Open **SSO** on the organization dashboard and copy the **Redirect URI**.

**Okta.** In the Admin Console, open **Applications**, select **Applications**, and create an app integration:

1. Choose **OIDC - OpenID Connect** and **Web Application**, with the **Authorization Code** grant type.
2. Add the Redirect URI as the sign-in redirect URI, exactly as shown.
3. Assign the people or groups who'll use SSO, save, and copy the **Client ID** and **Client secret**.

The issuer is your Okta organization URL, `https://{yourOktaDomain}`, not a custom authorization server such as `/oauth2/default`.

**Microsoft Entra.** In the Entra admin center:

1. Under **App registrations**, select **New registration**, choose **Accounts in this organizational directory only**, and add the Redirect URI on the **Web** platform.
2. Copy the **Application (client) ID** and **Directory (tenant) ID** from the **Overview** page.
3. Under **Certificates & secrets**, add a client secret and copy its **Value**. Note when it expires.
4. Under **Manifest**, add `{"name": "email"}` and `{"name": "xms_edov"}` to `optionalClaims.idToken`. [Just-in-time membership](#just-in-time-membership) needs them.
5. Under **Enterprise applications**, open the application, set **Assignment required** to **Yes**, and assign the people or groups who'll use SSO.

The issuer is `https://login.microsoftonline.com/{tenant-id}/v2.0`. The `common` and `organizations` issuers don't work.

### Connect Hex.pm

On the **SSO** dashboard:

1. Enter the issuer URL. If your issuer is on a custom domain, contact [support@hex.pm](mailto:support@hex.pm) before configuring it.
2. Enter the client ID and secret and select **Save configuration**.
3. Select **Test connection** and sign in to your provider. The administrator who saved the configuration has to run the test.
4. Select **Enable SSO login**.

The dashboard then shows the organization's login URL. Send it to your members.

To let members start from the Okta dashboard as well, set the Okta application's **Login initiated by** to **Either Okta or App**, and its **Initiate login URI** to the one the SSO dashboard shows once SSO login is enabled.

### Members link their accounts

A member opens the organization's login URL, logs in to Hex.pm if they aren't already, authenticates with your provider, and confirms the link to their Hex.pm account. From then on, opening the login URL, or any organization page that needs SSO, takes them through your provider.

The account has to be a member of the organization first. To have your provider add members for you, use just-in-time membership or provisioning.

### Verified domains

Just-in-time membership and provisioning only add accounts by addresses on domains the organization has verified, so verify your domains before turning either on. Under **Verified domains**, add the domain, publish the TXT record shown there, and select **Verify**. Each subdomain is verified separately. Keep the record published: Hex.pm rechecks it daily and removes the verification when it's gone.

### Just-in-time membership

With just-in-time membership on, a Hex.pm account that isn't a member joins the organization the first time it signs in through your provider, if the provider reports a verified email address on one of your [verified domains](#verified-domains) and the account meets the organization's two-factor requirement. It joins with the role you choose. Turn it on under **Just-in-time membership** on the SSO dashboard, and choose what happens when the seats run out: add a seat, or refuse.

It doesn't create Hex.pm accounts. A member you remove on Hex.pm is admitted again at their next login, so remove them in your provider too.

### Provisioning (SCIM)

Provisioning lets your provider add and remove members as you assign and unassign them.

1. Under **Provisioning (SCIM)** on the SSO dashboard, choose the role and what happens when the seats run out, then generate the token. It's shown once.
2. Create a second application in your provider for provisioning:
    * **Okta:** add **SCIM 2.0 Test App (OAuth Bearer Token)** from the catalog. Under **Provisioning**, enter the SCIM base URL and token, enable the operations you want under **To App**, and assign the same people as the login application.
    * **Entra:** under **Enterprise applications**, create a non-gallery application (**Integrate any other application you don't find in the gallery**). Under **Provisioning**, choose **Automatic** and enter the SCIM base URL and token. If your users' principal names aren't their email addresses, map `userName` from `mail` before you turn provisioning on. Turn provisioning on with the scope set to assigned users and groups, and assign the same people or groups under **Users and groups**.

Hex.pm matches each person by `userName`. An account with that address verified, on one of your verified domains, joins as a member, or is refused until it meets the organization's two-factor requirement; any other address gets an invitation. Unassigning or deactivating someone removes them from the organization, except the organization's last member or last administrator who can still reach it. A member you remove by hand on Hex.pm is added again on the next sync unless you unassign them in your provider too.

### Require SSO

Enforcement is set on the SSO dashboard:

* **Optional**, the default: members can use SSO, but don't have to.
* **Pilot**: only the members you turn **Require SSO** on for need it.
* **Required**: every member needs it, from a date you pick, except members you exempt.

Hex.pm emails members who haven't linked their account before the date. Before you can choose required, at least one administrator has to have linked their account or be exempt, and meet the organization's two-factor requirement, including a scheduled one.

Under enforcement, the browser, the Hex CLI and other OAuth clients need a current SSO authentication. Hex v2.6.0 and later asks you to authenticate in a browser when it lapses. You choose how long one lasts, from one hour to thirty days. Organization keys and organization workload identities aren't affected, so CI keeps working.

Personal keys are allowed by default and work without SSO authentication. If you block them, requests made with the personal keys of members enforcement applies to are refused for the organization. Once required mode takes effect, the keys' permissions for the organization are also removed, permanently. A pilot refuses only the piloted members' keys and removes nothing. Before you choose required, check the list of affected keys on the SSO dashboard.

Through break-glass access, administrators can always reach the billing and SSO settings, and members can always leave the organization, so an expired client secret or a provider outage can be fixed.

### Removing a member

Removing a member on Hex.pm ends their access, though their Hex CLI and other OAuth clients can keep fetching packages and documentation for up to thirty minutes. Deactivating someone in your provider removes them on Hex.pm if provisioning is on. Without provisioning, it only matters under enforcement, and takes effect when their current SSO authentication expires. Exempt members and personal keys you allow aren't affected, so remove the member on Hex.pm too. With just-in-time membership or provisioning on, also unassign them in your provider, or they're added again.

### Managing SSO

**Disable, unlink or remove.** **Disable SSO login** stops SSO logins, ends every organization access session and suspends enforcement, so members reach the organization with their Hex.pm login alone until you enable it again. Provisioning keeps running until you delete its token. Under **Linked accounts** you can unlink a member, which ends their current organization access; the list also shows when each member last used SSO. **Remove SSO configuration** deletes the connection and every link, and needs SSO login disabled first.

**The provisioning token.** It isn't tied to a person, so enforcement doesn't apply to it, and it keeps working after the administrator who generated it leaves. Delete it under **Provisioning (SCIM)** to stop it; changing the issuer or client ID also revokes it. Every change it makes is recorded in the audit log with the IP address it came from.

**Access that doesn't go through your provider.** Under required mode, the organization can still be reached through exemptions (an exempt member's personal keys work even when you block them), organization keys and workload identities, personal keys you allow, break-glass and the provisioning token. A private package's page also gives out a signed link to its readme, which anyone holding it can open for thirty minutes.

**Break-glass.** Each use is recorded in the audit log, and reaching billing or the SSO settings this way emails the administrators, at most once an hour per member. From the break-glass SSO screen you can turn enforcement off, but you can't change exemptions.

**A lapsed subscription.** Enforcement stays as it is, and members can still authenticate. You can still rotate the client secret, test the connection, change enforcement, unlink accounts, disable SSO login, remove the configuration and turn provisioning off, and provisioning keeps working. Saving a configuration, enabling SSO login, changing the just-in-time membership or provisioning settings and generating a token need an active subscription.

### Rotate the client secret

Create a new secret in your provider and keep the old one active. On the SSO dashboard, enter it under **Client secret rotation**, select **Save replacement**, then **Test replacement**, then **Complete rotation**. Then delete the old secret in your provider.

### Troubleshooting

**Recent failures** on the SSO dashboard shows each failure with an error code.

* **The configuration can't be saved:** check that the issuer is exact and that its discovery document is reachable over HTTPS.
* **The provider rejects the callback:** the redirect URI in your provider doesn't match the one on the SSO dashboard.
* **Entra reports an issuer mismatch:** use the tenant issuer, not `common` or `organizations`.
* **Just-in-time membership refuses Entra users with `provider_email_unverified`:** add the `email` and `xms_edov` optional claims, and check that the address is on a domain verified in your tenant.
* **The connection test fails:** run it as the administrator who saved the configuration. If they aren't available, disable SSO login if it's enabled, have another administrator save the configuration again (leaving the secret blank keeps it), then test and enable it.
* **Account linking says the account isn't a member:** add the account to the organization, or check that just-in-time membership covers the address's domain.
* **The login says you're logged in as the wrong account:** the provider identity is linked to another Hex.pm account. Log in as that account, or ask an administrator to unlink it.
* **Entra provisioning returns 409 for existing members after you changed the `userName` mapping:** Entra is still updating the records it created under the old mapping.

    1. Let one provisioning cycle finish with the new mapping.
    2. Revoke the invitations sent to the old addresses under **Pending invitations** on the **Members** page, and remove any account that joined through one of them other than the person's existing account.
    3. Reset Entra's links to the old records with Microsoft Graph. The **Restart provisioning** button keeps them. Send `POST https://graph.microsoft.com/v1.0/servicePrincipals/{object-id}/synchronization/jobs/{job-id}/restart` with the body `{"criteria": {"resetScope": "Full"}}`, using the **Object ID** from the provisioning application's **Overview** page. `GET https://graph.microsoft.com/v1.0/servicePrincipals/{object-id}/synchronization/jobs` lists the job ID.

Don't send client secrets or tokens to support. The error code, organization name and approximate time are enough.
