## Account Recovery Policy

This document describes how you can regain access to your Hex account, and what the Hex team does when you can't.

### Recovering access yourself

#### Lost password

Request a reset link on the [password reset page](/password/reset). The link goes to your primary email address and is valid for up to 24 hours. If Hex finds that the domain of your primary address expired or was registered again after you last verified the address, the link goes to your other verified addresses whose domains haven't, and if there are none, no link is sent. Resetting your password signs out all your sessions, and you can choose to revoke your API keys at the same time.

If your account is linked to GitHub you can sign in with GitHub instead. If you have enabled two-factor authentication, it is still required after signing in with a password or with GitHub.

#### Lost authenticator app

Sign in and choose to use a recovery code instead of a code from your authenticator app. You received ten recovery codes when you enabled two-factor authentication, and each code can be used once. After signing in, set up a new authenticator app and generate new recovery codes on your [security settings](/dashboard/security).

#### Lost access to your email address

If you can still sign in, add a new email address and make it your primary address in your [email settings](/dashboard/email). Password reset links go to your primary email address, so keep it current. If Hex finds that the domain of one of your addresses expired or was registered again after you last verified the address, your email settings mark the address, and it won't receive password resets until you verify it again. Only do that if you still own the domain.

### When you can't recover access yourself

The Hex team doesn't restore access to accounts. We won't disable two-factor authentication, reset a password, or change the email addresses of an account on request, whatever proof is offered, including identity documents. Accounts on Hex can publish packages that other people install, and any manual recovery process could also be used by someone pretending to be you. This applies to requests made under the [Privacy Policy](/policies/privacy) too.

If you have permanently lost access to your account:

1. Create a new account with a different email address. An address that is verified on the old account can't be verified on another account.
2. Ask another owner at the full level of each of your packages to add your new account as an owner and remove the old one. If you were the only owner at the full level, follow [If you lost access to your account](/policies/package-transfer#if-you-lost-access-to-your-account) in the Package Transfer Policy.
3. Ask an administrator of each organization you were a member of to add your new account and remove the old one.

The releases published by the old account stay as they are.

### Avoiding a lockout

Store your recovery codes somewhere other than the device that runs your authenticator app. Link your GitHub account in your [security settings](/dashboard/security) so you can sign in without your password. Add a second verified email address on a different domain, so a password reset can still reach you if Hex finds that the domain of your primary address expired. Add a second owner at the full level to the packages you maintain, and a second administrator to your organizations, so someone else can add your new account if you lose access.

### Changes

This is a living document and may be updated from time to time. Please refer to the [git history](https://github.com/hexpm/hexpm/blob/main/lib/hexpm_web/templates/policy/account_recovery.html.md) for this document to view the changes.
