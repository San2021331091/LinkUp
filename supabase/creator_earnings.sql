-- LinkUp creator earnings: realistic watch-time + likes model.
-- Rate chosen by Vibe on 2026-12-25:
--   1,000 watch-minutes = Tk 20, each like = Tk 0.02,
--   payout application opens at Tk 100 (bKash / Nagad).
-- Run once in the Supabase SQL editor.

create table if not exists public.payout_applications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  amount numeric not null check (amount >= 100),
  method text not null check (method in ('bKash', 'Nagad')),
  account_number text not null,
  watch_minutes numeric not null default 0,
  total_likes bigint not null default 0,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'paid', 'rejected')),
  created_at timestamptz not null default now()
);
create index if not exists linkup_payout_recent
  on public.payout_applications (created_at desc);
create index if not exists linkup_payout_owner
  on public.payout_applications (user_id, created_at desc);
alter table public.payout_applications enable row level security;
revoke all on public.payout_applications from public, anon, authenticated;
grant select on public.payout_applications to authenticated;
drop policy if exists linkup_payout_visibility on public.payout_applications;
create policy linkup_payout_visibility on public.payout_applications
  for select to authenticated using (
    user_id::text = (select auth.uid())::text
    or (select auth.jwt()->'app_metadata'->>'role') = 'admin'
  );
-- Admin updates status (approve / paid / reject) from the admin panel.
grant update (status) on public.payout_applications to authenticated;
drop policy if exists linkup_payout_admin_update on public.payout_applications;
create policy linkup_payout_admin_update on public.payout_applications
  for update to authenticated
  using ((select auth.jwt()->'app_metadata'->>'role') = 'admin')
  with check ((select auth.jwt()->'app_metadata'->>'role') = 'admin');

-- Earnings for the signed-in creator. Watch time comes from
-- video_interactions on the creator's own videos, excluding the
-- creator watching themselves, capped per view to limit abuse.
create or replace function public.get_my_creator_earnings()
returns table (
  watch_minutes numeric,
  total_likes bigint,
  watch_earning numeric,
  likes_earning numeric,
  total_earning numeric,
  already_applied numeric,
  available_earning numeric,
  eligible boolean
)
language sql
security definer
set search_path = ''
as $$
  with mine as (
    select id, coalesce(likes_count, 0) as likes_count
    from public.videos
    where user_id::text = (select auth.uid())::text
  ),
  watch as (
    select coalesce(sum(least(greatest(i.watch_seconds, 0), 600)), 0) / 60.0
      as minutes
    from public.video_interactions i
    join mine on mine.id::text = i.video_id::text
    where i.watch_seconds is not null
      and i.user_id::text <> (select auth.uid())::text
  ),
  likes as (select coalesce(sum(likes_count), 0)::bigint as total from mine),
  applied as (
    select coalesce(sum(amount), 0) as total
    from public.payout_applications
    where user_id::text = (select auth.uid())::text
      and status in ('pending', 'approved', 'paid')
  ),
  calc as (
    select
      watch.minutes,
      likes.total,
      round((watch.minutes / 1000.0 * 20)::numeric, 2) as watch_earn,
      round((likes.total * 0.02)::numeric, 2) as likes_earn,
      applied.total as applied_total
    from watch, likes, applied
  )
  select
    round(minutes::numeric, 1),
    total,
    watch_earn,
    likes_earn,
    watch_earn + likes_earn,
    applied_total,
    greatest(watch_earn + likes_earn - applied_total, 0),
    (watch_earn + likes_earn - applied_total) >= 100
  from calc;
$$;
revoke all on function public.get_my_creator_earnings() from public, anon;
grant execute on function public.get_my_creator_earnings() to authenticated;

-- Eligible creators apply with a bKash/Nagad number. The application
-- lands in payout_applications, which the admin sees in the admin
-- panel Payments tab and pays manually.
create or replace function public.apply_for_payout(
  p_method text,
  p_account_number text
)
returns numeric
language plpgsql
security definer
set search_path = ''
as $$
declare
  earn record;
begin
  if p_method not in ('bKash', 'Nagad') then
    raise exception 'Choose bKash or Nagad.';
  end if;
  if p_account_number !~ '^01[3-9][0-9]{8}$' then
    raise exception 'Enter a valid 11-digit bKash/Nagad number.';
  end if;
  select * into earn from public.get_my_creator_earnings();
  if earn is null or not earn.eligible then
    raise exception 'You need at least Tk 100 available earnings to apply.';
  end if;
  insert into public.payout_applications
    (user_id, amount, method, account_number, watch_minutes, total_likes)
  values
    ((select auth.uid()), earn.available_earning, p_method,
     p_account_number, earn.watch_minutes, earn.total_likes);
  return earn.available_earning;
end;
$$;
revoke all on function public.apply_for_payout(text, text) from public, anon;
grant execute on function public.apply_for_payout(text, text) to authenticated;

notify pgrst, 'reload schema';
