drop trigger if exists linkup_set_referral_code on public.users;
drop index if exists public.users_referral_code_unique;

do $$
begin
  if (select count(*) from public.users) > 100000 then
    raise exception 'Five-digit referral codes support at most 100000 users';
  end if;
end;
$$;

with numbered_users as (
  select uid, row_number() over (order by md5(uid::text)) - 1 as code_number
  from public.users
)
update public.users as users
set referral_code = lpad(numbered_users.code_number::text, 5, '0')
from numbered_users
where users.uid = numbered_users.uid;

create unique index users_referral_code_unique
  on public.users (referral_code);

create or replace function public.linkup_set_referral_code()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  candidate text;
  start_number integer;
  attempt integer;
begin
  if tg_op = 'UPDATE' and new.referral_code is not distinct from old.referral_code then
    return new;
  end if;

  perform pg_advisory_xact_lock(721294801);

  if new.referral_code is not null and btrim(new.referral_code) <> '' then
    candidate := regexp_replace(new.referral_code, '[^0-9]', '', 'g');
    if length(candidate) <> 5 then
      raise exception 'Referral codes must contain exactly five digits';
    end if;
    if exists (
      select 1
      from public.users
      where referral_code = candidate
        and uid is distinct from new.uid
    ) then
      raise exception 'Referral code is already in use';
    end if;
    new.referral_code := candidate;
    return new;
  end if;

  start_number := floor(random() * 100000)::integer;
  for attempt in 0..99999 loop
    candidate := lpad(((start_number + attempt) % 100000)::text, 5, '0');
    if not exists (
      select 1
      from public.users
      where referral_code = candidate
        and uid is distinct from new.uid
    ) then
      new.referral_code := candidate;
      return new;
    end if;
  end loop;

  raise exception 'No five-digit referral codes remain';
end;
$$;

create trigger linkup_set_referral_code
  before insert or update of uid, referral_code
  on public.users
  for each row execute function public.linkup_set_referral_code();
