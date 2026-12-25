-- Run once in the Supabase SQL editor.
-- Stores the single trained recommendation model published by the
-- GitHub Actions training workflow. The Hono API reads it with the
-- service role key and serves only the small weights JSON to the app.
-- App users get no direct table access.

create table if not exists public.recommendation_weights (
  id smallint primary key check (id = 1),
  model jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.recommendation_weights enable row level security;

revoke all on table public.recommendation_weights from anon;
revoke all on table public.recommendation_weights from authenticated;
grant all on table public.recommendation_weights to service_role;

comment on table public.recommendation_weights is
  'Single-row trained LinkUp recommendation weights published by GitHub Actions.';
