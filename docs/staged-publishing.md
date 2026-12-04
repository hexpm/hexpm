# Staged publishing

How staged publishing works for package owners is documented at <https://hex.pm/docs/publish#staged-publishing>. This page covers what an operator configures.

## Rollout

Staged publishing follows the Workload Identity rollout flag, `HEXPM_WORKLOAD_IDENTITY_MODE`. In `beta`, `HEXPM_WORKLOAD_IDENTITY_BETA_USERS` and `HEXPM_WORKLOAD_IDENTITY_BETA_ORGANIZATIONS` select who gets it: public packages follow their owners and private packages follow their organization. Package and organization settings take effect only where the flag is on. Packages that existed before staged publishing keep direct publishing unless an owner turns approval on or their organization requires it; public packages created afterwards require it by default.

## Storage

Staged package and documentation tarballs are stored in the repo bucket under `staged/` and served with private, non-cacheable responses. The CDN origin identity must be denied access to this prefix, and backups must exclude it.

Approval, rejection, restaging and expiry each enqueue cleanup of the staged artifacts. Staged releases expire after seven days, and a periodic worker removes them. S3 lifecycle rules expire remaining current objects after 14 days and noncurrent versions after one day; lifecycle deletion is asynchronous.

Deploy the hexpm-ops storage rules and backup exclusion before staged publishing reaches an environment where the Workload Identity flag is on.

Development and test use the local and memory repo stores.

## Emergency publishing mode

Set `HEXPM_FORCE_STAGED_PUBLISHING=true` to require approval with fresh 2FA for every public package release and documentation published with an API key, an organization key's OAuth exchange or a workload identity. This applies regardless of package settings and the rollout flag. None of these credentials can revert public releases or documentation. Private repositories keep their package and organization settings, and OAuth publishing with an OTP stays direct.

The website shows a banner while the mode is on. It uses the same `staged/` prefix and retention rules, and it doesn't remove existing owners or memberships.
