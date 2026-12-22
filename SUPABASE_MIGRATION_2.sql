-- GridLight Billing App - Migration 2
-- Run once in the Supabase SQL Editor. Safe to run again.
--
-- Adds what the app needs for:
--   1) Deletions that are shared between devices (sync_tombstones)
--   2) Newest-change-wins for partner memberships (updated_at)
--   3) Showing how many meters were placed by estimate (estimated_meter_count)
--
-- The app keeps working before this has been run, but until then:
--   - a row deleted on one device is only hidden on that device
--   - membership changes and meter estimates are synced without the new columns

-- 1) Deletion markers --------------------------------------------------------
-- A row here means: the row with this id in table_name is deleted on every device.
-- The original row is left in its table and is simply ignored by the app.
create table if not exists public.sync_tombstones (
    id uuid primary key,
    table_name text not null,
    deleted_at timestamptz not null default now()
);

create index if not exists sync_tombstones_deleted_at_idx
    on public.sync_tombstones (deleted_at);

-- 2) Change time on memberships ----------------------------------------------
alter table public.partner_customer_memberships
    add column if not exists updated_at timestamptz null;

-- 3) Estimated meters on snapshots -------------------------------------------
alter table public.customer_controller_snapshots
    add column if not exists estimated_meter_count integer null;

-- Access ---------------------------------------------------------------------
-- Same rule as the other tables after SUPABASE_HARDENING.sql:
-- only signed-in users can read and write.
grant select, insert, update on public.sync_tombstones to authenticated;

alter table public.sync_tombstones enable row level security;

drop policy if exists sync_tombstones_rw on public.sync_tombstones;
create policy sync_tombstones_rw
    on public.sync_tombstones
    for all
    to authenticated
    using (auth.role() = 'authenticated')
    with check (auth.role() = 'authenticated');

-- Only if you have NOT run SUPABASE_HARDENING.sql and still sync with the publishable key
-- alone (bootstrap mode), uncomment these two lines so that mode keeps working:
-- alter table public.sync_tombstones disable row level security;
-- grant select, insert, update on public.sync_tombstones to anon;

-- Make PostgREST pick up the new table and columns immediately.
notify pgrst, 'reload schema';
