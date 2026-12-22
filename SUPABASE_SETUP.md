# Supabase Setup Notes

## Files

| File | Purpose |
| --- | --- |
| `SUPABASE_SCHEMA.sql` | Creates the four tables. Bootstrap mode: the publishable key can read and write. |
| `SUPABASE_HARDENING.sql` | Turns on row level security. Only signed-in users can read and write. |
| `SUPABASE_MIGRATION_2.sql` | Adds shared deletions, change times on memberships and the estimated-meter column. |

Run them in that order in the Supabase SQL Editor. All three are safe to run again.

## Signing in

After hardening, the publishable key alone can neither read nor write. Sync needs a signed-in user.

1. In the Supabase dashboard, create a user for each operator under **Authentication › Users**.
2. Turn off public sign-ups under **Authentication › Sign In / Providers**. The policies allow every
   signed-in user to read and write, so anyone who could register would get full access.
3. In the app, open **Setup › Supabase sync** and sign in with e-mail and password.

The session is stored in the Keychain and renewed automatically. If it can no longer be renewed,
the app signs out and shows a warning next to the refresh button.

For automated runs the environment variable `SUPABASE_ACCESS_TOKEN=<user_jwt>` still works and
takes precedence over the signed-in user.

## How sync works

- **Pull, then push.** Every round reads all tables and then writes all local rows. If any table
  cannot be read completely, nothing is merged and nothing is pushed in that round.
- **Newest change wins** for servers, partners and memberships, based on `updated_at`.
- **Deletions** are stored as rows in `sync_tombstones`. The deleted row itself stays in its table
  and is ignored by the app, so a deletion can be undone by removing its tombstone row.
- **Before `SUPABASE_MIGRATION_2.sql` has been run** the app still syncs, without the new columns,
  and a deleted row is only hidden on the device where it was deleted.

## Optional next step

- Replace the baseline policies with policies scoped to an allowlist of users or an organisation.
