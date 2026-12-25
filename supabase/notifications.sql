-- LinkUp Notifications / Inbox (TikTok-style).
-- Run once in the Supabase SQL editor.
-- The app writes a row when someone likes your video, comments on
-- your video, or follows you. Until this table exists those writes
-- are best-effort and silently ignored, and the Inbox stays empty.

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  actor_id uuid not null references auth.users (id) on delete cascade,
  type text not null check (type in ('like', 'comment', 'follow')),
  video_id uuid,
  comment_text text,
  is_read boolean not null default false,
  created_at timestamptz not null default now(),
  check (user_id <> actor_id)
);

create index if not exists notifications_inbox_idx
  on public.notifications (user_id, created_at desc);
create index if not exists notifications_unread_idx
  on public.notifications (user_id, is_read, created_at desc);

-- One like notification per person per video, one follow
-- notification per person. Unliking/unfollowing deletes the row
-- from the app, so liking/following again notifies again.
create unique index if not exists notifications_one_like_idx
  on public.notifications (user_id, actor_id, video_id)
  where type = 'like';
create unique index if not exists notifications_one_follow_idx
  on public.notifications (user_id, actor_id)
  where type = 'follow';

alter table public.notifications enable row level security;
revoke all on public.notifications from public, anon, authenticated;
grant select, insert, delete on public.notifications to authenticated;
grant update (is_read) on public.notifications to authenticated;

-- You only ever see your own inbox.
drop policy if exists notifications_read_own on public.notifications;
create policy notifications_read_own on public.notifications
  for select to authenticated
  using (user_id = (select auth.uid()));

-- You can only create notifications as yourself, for someone else.
drop policy if exists notifications_create_as_actor on public.notifications;
create policy notifications_create_as_actor on public.notifications
  for insert to authenticated
  with check (
    actor_id = (select auth.uid())
    and user_id <> (select auth.uid())
  );

-- Marking read: only your own inbox rows.
drop policy if exists notifications_mark_read_own on public.notifications;
create policy notifications_mark_read_own on public.notifications
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- Unlike/unfollow removes the notification you created.
drop policy if exists notifications_delete_as_actor on public.notifications;
create policy notifications_delete_as_actor on public.notifications
  for delete to authenticated
  using (actor_id = (select auth.uid()));

-- Live unread badge in the app.
do $$
begin
  alter publication supabase_realtime add table public.notifications;
exception
  when duplicate_object then null;
end $$;

notify pgrst, 'reload schema';
