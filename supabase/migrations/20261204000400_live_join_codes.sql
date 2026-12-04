alter table public.live_streams
  add column if not exists join_code text;

create unique index if not exists linkup_live_join_code_unique
  on public.live_streams (join_code)
  where join_code is not null;

grant select (join_code) on public.live_streams to authenticated;
