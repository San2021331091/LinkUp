-- Let users remove only their own ended live-history entries.
grant delete on public.live_streams to authenticated;
drop policy if exists linkup_live_delete_own_history on public.live_streams;
create policy linkup_live_delete_own_history on public.live_streams
  for delete to authenticated
  using (
    creator_id = (select auth.uid())
    and status = 'ended'
  );

-- Keep withdrawal records private to their owner and the configured admins.
do $$
begin
  if to_regclass('public.withdrawal_requests') is not null then
    execute 'alter table public.withdrawal_requests enable row level security';
    execute 'grant select on public.withdrawal_requests to authenticated';
    execute 'drop policy if exists linkup_withdrawal_visibility on public.withdrawal_requests';
    execute $policy$
      create policy linkup_withdrawal_visibility
        on public.withdrawal_requests as restrictive for select to authenticated
        using (
          user_id::text = (select auth.uid())::text
          or (select auth.jwt()->'app_metadata'->>'role') = 'admin'
        )
    $policy$;
    execute 'drop policy if exists linkup_withdrawal_owner_admin_read on public.withdrawal_requests';
    execute $policy$
      create policy linkup_withdrawal_owner_admin_read
        on public.withdrawal_requests for select to authenticated
        using (
          user_id::text = (select auth.uid())::text
          or (select auth.jwt()->'app_metadata'->>'role') = 'admin'
        )
    $policy$;
  end if;
end $$;

notify pgrst, 'reload schema';
