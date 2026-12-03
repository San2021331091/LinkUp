alter table public.users add column if not exists referral_code text;

update public.users
set referral_code = lower(md5(uid::text))
where referral_code is null or btrim(referral_code) = '';

alter table public.users alter column referral_code set not null;

create unique index if not exists users_referral_code_unique
  on public.users (referral_code);

create or replace function public.linkup_set_referral_code()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.referral_code is null or btrim(new.referral_code) = '' then
    new.referral_code := lower(md5(new.uid::text));
  else
    new.referral_code := lower(regexp_replace(new.referral_code, '[^a-zA-Z0-9]', '', 'g'));
  end if;
  return new;
end;
$$;

drop trigger if exists linkup_set_referral_code on public.users;
create trigger linkup_set_referral_code
  before insert or update of uid, referral_code
  on public.users
  for each row execute function public.linkup_set_referral_code();
