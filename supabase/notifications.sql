-- LinkUp Notifications / Inbox + push, for everything:
-- new status (to followers), live start (to followers), video
-- like, video comment, status like, and follow.
-- Run once in the Supabase SQL editor. Safe to re-run: it also
-- upgrades the older like/comment/follow-only table.
-- The Hono API (POST /v1/notifications/dispatch) verifies each
-- event, inserts the Inbox row and sends the FCM push.

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  actor_id uuid not null references auth.users (id) on delete cascade,
  type text not null,
  video_id uuid,
  status_id uuid,
  live_id uuid,
  comment_text text,
  is_read boolean not null default false,
  created_at timestamptz not null default now(),
  check (user_id <> actor_id)
);

-- Upgrade an existing table from the older version.
alter table public.notifications
  add column if not exists status_id uuid,
  add column if not exists live_id uuid;

alter table public.notifications
  drop constraint if exists notifications_type_check;
alter table public.notifications
  add constraint notifications_type_check check (
    type in ('like', 'comment', 'follow', 'status', 'status_like', 'live')
  );

create index if not exists notifications_inbox_idx
  on public.notifications (user_id, created_at desc);
create index if not exists notifications_unread_idx
  on public.notifications (user_id, is_read, created_at desc);

-- One notification per person per event, so liking/following again
-- after undo notifies again, but double taps and retries do not
-- spam the same notification twice.
create unique index if not exists notifications_one_like_idx
  on public.notifications (user_id, actor_id, video_id)
  where type = 'like';
create unique index if not exists notifications_one_follow_idx
  on public.notifications (user_id, actor_id)
  where type = 'follow';
create unique index if not exists notifications_one_status_idx
  on public.notifications (user_id, actor_id, status_id)
  where type = 'status';
create unique index if not exists notifications_one_status_like_idx
  on public.notifications (user_id, actor_id, status_id)
  where type = 'status_like';
create unique index if not exists notifications_one_live_idx
  on public.notifications (user_id, actor_id, live_id)
  where type = 'live';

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
-- (The API uses the service role and verifies the event first.)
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
