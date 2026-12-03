-- Apply after the existing LinkUp users and videos tables.
alter table public.users add column if not exists is_banned boolean not null default false;

create or replace function public.linkup_guard_moderation_flag() returns trigger
language plpgsql set search_path = '' as $$
begin
  if current_user in ('anon', 'authenticated')
    and coalesce(auth.jwt()->'app_metadata'->>'role', '') <> 'admin' then
    if tg_op = 'INSERT' then
      if new.is_banned is true then
        raise exception 'Only admins can set is_banned' using errcode = '42501';
      end if;
    elsif new.is_banned is distinct from old.is_banned then
      raise exception 'Only admins can change is_banned' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
create trigger linkup_guard_moderation_flag before insert or update of is_banned
  on public.users for each row execute function public.linkup_guard_moderation_flag();

-- Supply insert policies for projects that already use RLS but have none for
-- these tables. Existing policies and account restrictions stay in effect.
do $$
begin
  if not exists (select 1 from pg_policies where schemaname = 'public'
    and tablename = 'users' and cmd in ('INSERT', 'ALL')) then
    create policy linkup_profile_insert on public.users for insert to authenticated
      with check (uid::text = (select auth.uid())::text and is_banned is false);
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'public'
    and tablename = 'videos' and cmd in ('INSERT', 'ALL')) then
    create policy linkup_video_insert on public.videos for insert to authenticated
      with check (
        user_id::text = (select auth.uid())::text
        and exists (select 1 from public.users
          where users.uid::text = (select auth.uid())::text and users.is_banned is not true)
      );
  end if;
end $$;

create table if not exists public.live_streams (
  id uuid primary key default gen_random_uuid(),
  creator_id uuid not null references auth.users(id) on delete cascade,
  title text not null check (char_length(trim(title)) between 1 and 100),
  cloudflare_input_id text not null,
  playback_url text not null,
  status text not null default 'starting' check (status in ('starting', 'live', 'ended')),
  created_at timestamptz not null default now(),
  ended_at timestamptz
);
create index if not exists linkup_live_recent on public.live_streams (created_at desc)
  where status = 'live';
alter table public.live_streams enable row level security;
revoke all on public.live_streams from public, anon, authenticated;
grant select (id, creator_id, title, playback_url, status, created_at)
  on public.live_streams to authenticated;
grant select, insert, update, delete on public.live_streams to service_role;
create policy linkup_live_visibility on public.live_streams as restrictive
  for select to authenticated using (status = 'live' or creator_id = (select auth.uid()));
create policy linkup_live_read on public.live_streams
  for select to authenticated using (true);

create table if not exists public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  subject text not null check (char_length(trim(subject)) between 3 and 120),
  message text not null check (char_length(trim(message)) between 10 and 4000),
  status text not null default 'open',
  created_at timestamptz not null default now()
);
create index if not exists linkup_support_recent on public.support_tickets (created_at desc);
create index if not exists linkup_support_owner on public.support_tickets (user_id, created_at desc);
alter table public.support_tickets enable row level security;
revoke all on public.support_tickets from public, anon, authenticated;
grant select, insert (user_id, subject, message, status), update (status)
  on public.support_tickets to authenticated;

do $$
declare ticket_sequence regclass;
begin
  ticket_sequence := pg_get_serial_sequence('public.support_tickets', 'id')::regclass;
  if ticket_sequence is not null then
    execute format('grant usage on sequence %s to authenticated', ticket_sequence);
  end if;
end $$;

-- Restrictive policies keep existing permissive policies from expanding access.
create policy linkup_support_visibility on public.support_tickets as restrictive
  for select to authenticated using (
    user_id::text = (select auth.uid())::text
    or (select auth.jwt()->'app_metadata'->>'role') = 'admin'
  );
create policy linkup_support_read on public.support_tickets
  for select to authenticated using (true);
create policy linkup_support_creation on public.support_tickets as restrictive
  for insert to authenticated with check (
    user_id::text = (select auth.uid())::text and status = 'open'
    and char_length(trim(subject)) between 3 and 120
    and char_length(trim(message)) between 10 and 4000
  );
create policy linkup_support_insert on public.support_tickets
  for insert to authenticated with check (true);
create policy linkup_support_status_guard on public.support_tickets as restrictive
  for update to authenticated
  using ((select auth.jwt()->'app_metadata'->>'role') = 'admin')
  with check ((select auth.jwt()->'app_metadata'->>'role') = 'admin'
    and status in ('open', 'closed'));
create policy linkup_support_update on public.support_tickets
  for update to authenticated using (true) with check (true);

-- Match the parent key type on projects that already have a ticket table.
do $$
declare ticket_key_type text;
begin
  select format_type(atttypid, atttypmod) into strict ticket_key_type
  from pg_attribute where attrelid = 'public.support_tickets'::regclass
    and attname = 'id' and not attisdropped;
  execute format('create table public.support_ticket_replies (
    id uuid primary key default gen_random_uuid(),
    ticket_id %s not null references public.support_tickets(id) on delete cascade,
    author_id uuid default auth.uid() references auth.users(id) on delete set null,
    from_admin boolean not null default coalesce(auth.jwt()->''app_metadata''->>''role'' = ''admin'', false),
    message text not null check (char_length(trim(message)) between 1 and 4000),
    created_at timestamptz not null default now()
  )', ticket_key_type);
end $$;
create index linkup_support_thread on public.support_ticket_replies (ticket_id, created_at);
alter table public.support_ticket_replies enable row level security;
revoke all on public.support_ticket_replies from public, anon, authenticated;
grant select, insert (ticket_id, message) on public.support_ticket_replies to authenticated;
create policy linkup_reply_read on public.support_ticket_replies
  for select to authenticated using (exists (
    select 1 from public.support_tickets where support_tickets.id = support_ticket_replies.ticket_id
  ));
create policy linkup_reply_send on public.support_ticket_replies
  for insert to authenticated with check (
    author_id = (select auth.uid()) and exists (
      select 1 from public.support_tickets where support_tickets.id = support_ticket_replies.ticket_id and status <> 'closed'
    )
  );

notify pgrst, 'reload schema';
