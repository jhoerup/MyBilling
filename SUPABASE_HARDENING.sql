-- GridLight Billing App - Production hardening for Supabase
-- IMPORTANT:
-- 1) Run only after confirming sync works with bootstrap schema.
-- 2) This enables RLS and blocks anon writes.
-- 3) App must send a valid Supabase user JWT (authenticated role).

-- Revoke broad write access used during bootstrap.
revoke insert, update on public.gl_server_configs from anon;
revoke insert, update on public.customer_controller_snapshots from anon;
revoke insert, update on public.partners from anon;
revoke insert, update on public.partner_customer_memberships from anon;

-- Keep authenticated role rights.
grant usage on schema public to authenticated;
grant select, insert, update on public.gl_server_configs to authenticated;
grant select, insert, update on public.customer_controller_snapshots to authenticated;
grant select, insert, update on public.partners to authenticated;
grant select, insert, update on public.partner_customer_memberships to authenticated;

-- Turn on RLS.
alter table public.gl_server_configs enable row level security;
alter table public.customer_controller_snapshots enable row level security;
alter table public.partners enable row level security;
alter table public.partner_customer_memberships enable row level security;

-- Replace policies safely.
drop policy if exists gl_server_configs_rw on public.gl_server_configs;
drop policy if exists customer_controller_snapshots_rw on public.customer_controller_snapshots;
drop policy if exists partners_rw on public.partners;
drop policy if exists partner_customer_memberships_rw on public.partner_customer_memberships;

-- Baseline policy: any authenticated user can read/write.
-- NOTE: tighten further to tenant/org scoping once auth model is defined.
create policy gl_server_configs_rw
    on public.gl_server_configs
    for all
    to authenticated
    using (auth.role() = 'authenticated')
    with check (auth.role() = 'authenticated');

create policy customer_controller_snapshots_rw
    on public.customer_controller_snapshots
    for all
    to authenticated
    using (auth.role() = 'authenticated')
    with check (auth.role() = 'authenticated');

create policy partners_rw
    on public.partners
    for all
    to authenticated
    using (auth.role() = 'authenticated')
    with check (auth.role() = 'authenticated');

create policy partner_customer_memberships_rw
    on public.partner_customer_memberships
    for all
    to authenticated
    using (auth.role() = 'authenticated')
    with check (auth.role() = 'authenticated');

-- The publishable key alone should not be able to read anything either.
-- With RLS on and no policy for anon it already gets no rows; this removes the grant as well.
revoke select on public.gl_server_configs from anon;
revoke select on public.customer_controller_snapshots from anon;
revoke select on public.partners from anon;
revoke select on public.partner_customer_memberships from anon;
