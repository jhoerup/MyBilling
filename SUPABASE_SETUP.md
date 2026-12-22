# Supabase Setup Notes

## Current bootstrap mode

- `SUPABASE_SCHEMA.sql` creates tables and grants write access for `anon` and `authenticated`.
- This matches the current app behavior where sync uses publishable key by default.
- Good for initial migration/backfill from local SwiftData.

## Hardening mode (recommended for production)

1. Set up Supabase Auth users for app operators.
2. Provide a real JWT to the app process using environment variable:
   - `SUPABASE_ACCESS_TOKEN=<user_jwt>`
3. Run `SUPABASE_HARDENING.sql` in Supabase SQL Editor.

Effects:

- Enables RLS on all four app tables.
- Revokes `anon` insert/update.
- Allows read/write only for `authenticated`.

## Optional next step

- Replace baseline authenticated policies with tenant-scoped policies (e.g., by partner/org id) once the auth model is finalized.
