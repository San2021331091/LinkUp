-- Who liked / who viewed a video. Run once in Supabase SQL editor.
create table if not exists public.video_likes (
  video_id text not null,
  user_id text not null,
  created_at timestamptz not null default now(),
  primary key (video_id, user_id)
);
create table if not exists public.video_views (
  video_id text not null,
  user_id text not null,
  created_at timestamptz not null default now(),
  last_viewed_at timestamptz not null default now(),
  primary key (video_id, user_id)
);
create index if not exists video_likes_video_idx on public.video_likes (video_id, created_at desc);
create index if not exists video_views_video_idx on public.video_views (video_id, last_viewed_at desc);

alter table public.video_likes enable row level security;
alter table public.video_views enable row level security;

drop policy if exists "anyone signed in can see likers" on public.video_likes;
create policy "anyone signed in can see likers" on public.video_likes
  for select to authenticated using (true);
drop policy if exists "users manage own like" on public.video_likes;
create policy "users manage own like" on public.video_likes
  for all to authenticated
  using (user_id = auth.uid()::text)
  with check (user_id = auth.uid()::text);

drop policy if exists "anyone signed in can see viewers" on public.video_views;
create policy "anyone signed in can see viewers" on public.video_views
  for select to authenticated using (true);
drop policy if exists "users record own view" on public.video_views;
create policy "users record own view" on public.video_views
  for all to authenticated
  using (user_id = auth.uid()::text)
  with check (user_id = auth.uid()::text);

-- Backfill from data the app already recorded, so old videos are not empty.
insert into public.video_views (video_id, user_id, created_at, last_viewed_at)
select video_id::text, user_id::text, min(created_at), max(created_at)
from public.video_interactions
where action in ('view', 'complete', 'skip')
group by video_id, user_id
on conflict (video_id, user_id) do nothing;

insert into public.video_likes (video_id, user_id, created_at)
select video_id::text, user_id::text, min(created_at)
from public.video_interactions
where action = 'like'
group by video_id, user_id
on conflict (video_id, user_id) do nothing;

-- Shares: how many, and who shared.
alter table public.videos add column if not exists shares_count integer not null default 0;
create table if not exists public.video_shares (
  id bigint generated always as identity primary key,
  video_id text not null,
  user_id text not null,
  created_at timestamptz not null default now()
);
create index if not exists video_shares_video_idx on public.video_shares (video_id, created_at desc);
alter table public.video_shares enable row level security;
drop policy if exists "anyone signed in can see sharers" on public.video_shares;
create policy "anyone signed in can see sharers" on public.video_shares
  for select to authenticated using (true);
drop policy if exists "users record own share" on public.video_shares;
create policy "users record own share" on public.video_shares
  for insert to authenticated with check (user_id = auth.uid()::text);

insert into public.video_shares (video_id, user_id, created_at)
select video_id::text, user_id::text, created_at
from public.video_interactions where action = 'share'
  and not exists (select 1 from public.video_shares);

update public.videos v set shares_count = coalesce(s.cnt, 0)
from (select video_id, count(*) cnt from public.video_shares group by video_id) s
where v.id::text = s.video_id and v.shares_count = 0;

-- Recommendation aggregates: skips, completions, watch time.
alter table public.videos add column if not exists skip_count integer not null default 0;
alter table public.videos add column if not exists complete_count integer not null default 0;
alter table public.videos add column if not exists total_watch_seconds double precision not null default 0;
alter table public.videos add column if not exists watch_samples integer not null default 0;

create or replace function public.record_video_watch(
  p_video_id text, p_watch_seconds double precision, p_action text
) returns void language sql security definer set search_path = public as $$
  update public.videos set
    skip_count = skip_count + case when p_action = 'skip' then 1 else 0 end,
    complete_count = complete_count + case when p_action = 'complete' then 1 else 0 end,
    total_watch_seconds = total_watch_seconds + greatest(coalesce(p_watch_seconds, 0), 0),
    watch_samples = watch_samples + 1
  where id::text = p_video_id;
$$;
grant execute on function public.record_video_watch(text, double precision, text) to authenticated;

-- Backfill aggregates from logged interactions (once, when still zero).
update public.videos v set
  skip_count = coalesce(a.skips, 0),
  complete_count = coalesce(a.completes, 0),
  total_watch_seconds = coalesce(a.watch_sum, 0),
  watch_samples = coalesce(a.samples, 0)
from (
  select video_id::text as vid,
    count(*) filter (where action = 'skip') as skips,
    count(*) filter (where action = 'complete') as completes,
    sum(coalesce(watch_seconds, 0)) as watch_sum,
    count(*) filter (where watch_seconds is not null) as samples
  from public.video_interactions group by video_id
) a
where v.id::text = a.vid and v.watch_samples = 0;

notify pgrst, 'reload schema';
