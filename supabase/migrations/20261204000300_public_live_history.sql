drop policy if exists linkup_live_visibility on public.live_streams;
create policy linkup_live_visibility on public.live_streams as restrictive
  for select to authenticated
  using (status in ('live', 'ended') or creator_id = (select auth.uid()));

create index if not exists linkup_live_creator_history
  on public.live_streams (creator_id, created_at desc)
  where status = 'ended';
