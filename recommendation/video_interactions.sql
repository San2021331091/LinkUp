-- Run once in the Supabase SQL editor.
-- Stores view/like events used to train the PyTorch recommendation
-- model (train_recommendation.py). The app already inserts into this
-- table best-effort; until it exists those inserts are ignored.

create table if not exists public.video_interactions (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  video_id uuid not null,
  action text not null check (action in ('view', 'like', 'comment', 'share', 'skip', 'complete')),
  watch_seconds numeric,
  created_at timestamptz not null default now()
);

create index if not exists video_interactions_user_idx
  on public.video_interactions (user_id, created_at desc);
create index if not exists video_interactions_video_idx
  on public.video_interactions (video_id, created_at desc);

alter table public.video_interactions enable row level security;

-- Users can log and read only their own interactions.
-- Training exports use the service role / SQL editor, not the app key.
drop policy if exists "insert own interactions" on public.video_interactions;
create policy "insert own interactions"
  on public.video_interactions for insert
  to authenticated
  with check (auth.uid() = user_id);

drop policy if exists "read own interactions" on public.video_interactions;
create policy "read own interactions"
  on public.video_interactions for select
  to authenticated
  using (auth.uid() = user_id);
