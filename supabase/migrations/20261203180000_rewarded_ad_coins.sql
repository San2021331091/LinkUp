-- Rewarded AdMob views earn 5 coins per 1,000 verified completions.
-- Each coin is worth ৳0.01; every 200 completed ads therefore credits ৳0.01
-- to the existing wallet, whose withdrawal minimum is ৳100 (10,000 coins).
create table if not exists public.rewarded_ad_coin_accounts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  verified_ad_views bigint not null default 0 check (verified_ad_views >= 0),
  earned_coins bigint not null default 0 check (earned_coins >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.rewarded_ad_coin_claims (
  transaction_id text primary key check (char_length(transaction_id) between 8 and 256),
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

alter table public.rewarded_ad_coin_accounts enable row level security;
alter table public.rewarded_ad_coin_claims enable row level security;
revoke all on public.rewarded_ad_coin_accounts from public, anon, authenticated;
revoke all on public.rewarded_ad_coin_claims from public, anon, authenticated;
grant select on public.rewarded_ad_coin_accounts to authenticated;

drop policy if exists rewarded_ad_coin_accounts_owner_read
  on public.rewarded_ad_coin_accounts;
create policy rewarded_ad_coin_accounts_owner_read
  on public.rewarded_ad_coin_accounts for select to authenticated
  using (user_id = (select auth.uid()));

create or replace function public.get_my_rewarded_ad_coins()
returns table (verified_ad_views bigint, earned_coins bigint)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    coalesce(account.verified_ad_views, 0)::bigint,
    coalesce(account.earned_coins, 0)::bigint
  from (select (select auth.uid()) as user_id) as viewer
  left join public.rewarded_ad_coin_accounts as account
    on account.user_id = viewer.user_id;
$$;

revoke all on function public.get_my_rewarded_ad_coins() from public, anon;
grant execute on function public.get_my_rewarded_ad_coins() to authenticated;

create or replace function public.record_verified_rewarded_ad(
  p_user_id uuid,
  p_transaction_id text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  previous_views bigint;
  previous_coins bigint;
  current_views bigint;
  current_coins bigint;
  existing_user_id uuid;
begin
  if p_user_id is null
    or p_transaction_id is null
    or char_length(p_transaction_id) < 8
    or char_length(p_transaction_id) > 256 then
    raise exception 'Rewarded ad transaction details are invalid';
  end if;

  insert into public.rewarded_ad_coin_accounts (user_id)
  values (p_user_id)
  on conflict (user_id) do nothing;

  insert into public.rewarded_ad_coin_claims (transaction_id, user_id)
  values (p_transaction_id, p_user_id)
  on conflict (transaction_id) do nothing;

  if not found then
    select claims.user_id
      into existing_user_id
      from public.rewarded_ad_coin_claims as claims
      where claims.transaction_id = p_transaction_id;
    if existing_user_id is distinct from p_user_id then
      raise exception 'Rewarded ad transaction belongs to another user';
    end if;
    select account.earned_coins
      into current_coins
      from public.rewarded_ad_coin_accounts as account
      where account.user_id = p_user_id;
    return coalesce(current_coins, 0);
  end if;

  select account.verified_ad_views, account.earned_coins
    into previous_views, previous_coins
    from public.rewarded_ad_coin_accounts as account
    where account.user_id = p_user_id
    for update;

  current_views := previous_views + 1;
  current_coins := (current_views * 5) / 1000;

  update public.rewarded_ad_coin_accounts
    set verified_ad_views = current_views,
        earned_coins = current_coins,
        updated_at = now()
    where user_id = p_user_id;

  -- Credit every newly earned coin as ৳0.01 in the existing wallet. The
  -- existing request_my_withdrawal RPC can then reserve and pay this balance.
  if current_coins > previous_coins then
    perform public.credit_ad_reward(
      p_user_id,
      p_transaction_id,
      ((current_coins - previous_coins)::numeric * 0.01)
    );
  end if;

  return current_coins;
end;
$$;

revoke all on function public.record_verified_rewarded_ad(uuid, text)
  from public, anon, authenticated;
grant execute on function public.record_verified_rewarded_ad(uuid, text)
  to service_role;

notify pgrst, 'reload schema';
