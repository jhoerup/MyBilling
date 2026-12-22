-- GridLight Billing App - Supabase bootstrap schema
-- Run this in Supabase SQL Editor.
-- This file intentionally keeps writes open for bootstrap with publishable key.
-- For production hardening, run SUPABASE_HARDENING.sql after bootstrap.

create extension if not exists pgcrypto;

create table if not exists public.gl_server_configs (
    id uuid primary key,
    name text not null,
    services_root_url_string text not null,
    username text not null,
    is_enabled boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table if not exists public.customer_controller_snapshots (
    id uuid primary key,
    server_id uuid not null,
    server_name text not null,
    customer_id integer not null,
    customer_name text null,
    controller_count integer not null,
    module_counts_json text null,
    c_meter_count integer not null default 0,
    z_meter_count integer not null default 0,
    captured_at timestamptz not null
);

alter table public.customer_controller_snapshots
    add column if not exists c_meter_count integer not null default 0;
alter table public.customer_controller_snapshots
    add column if not exists z_meter_count integer not null default 0;

create index if not exists idx_customer_controller_snapshots_server_customer
    on public.customer_controller_snapshots (server_id, customer_id, captured_at desc);

create index if not exists idx_customer_controller_snapshots_captured_at
    on public.customer_controller_snapshots (captured_at desc);

create table if not exists public.partners (
    id uuid primary key,
    name text not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table if not exists public.partner_customer_memberships (
    id uuid primary key,
    partner_id uuid not null,
    partner_name text not null,
    server_id uuid not null,
    server_name text not null,
    customer_id integer not null,
    customer_name text null,
    valid_from timestamptz not null,
    valid_to timestamptz null
);

create index if not exists idx_partner_customer_memberships_partner
    on public.partner_customer_memberships (partner_id, valid_from desc);

-- Use app-level trust for now (publishable key + table grants).
-- If you later add Supabase Auth, replace this with strict RLS policies.
alter table public.gl_server_configs disable row level security;
alter table public.customer_controller_snapshots disable row level security;
alter table public.partners disable row level security;
alter table public.partner_customer_memberships disable row level security;

-- Allow app (publishable key / anon role) to sync data through PostgREST.
grant usage on schema public to anon, authenticated;
grant select, insert, update on public.gl_server_configs to anon, authenticated;
grant select, insert, update on public.customer_controller_snapshots to anon, authenticated;
grant select, insert, update on public.partners to anon, authenticated;
grant select, insert, update on public.partner_customer_memberships to anon, authenticated;
