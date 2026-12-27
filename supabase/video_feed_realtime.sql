-- Run once in the Supabase SQL editor.
--
-- The app listens for INSERTs on public.videos only to show the
-- "N new videos" badge on the refresh button. It never inserts a new
-- post into the feed automatically; tapping refresh loads it.
-- Without this, the badge still updates on app resume / tab return
-- through a lightweight check, but not live while watching.

do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'videos'
  ) then
    alter publication supabase_realtime add table public.videos;
  end if;
end $$;
