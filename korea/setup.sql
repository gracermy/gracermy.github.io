-- Korea Trip planner: shared choices for the whole group.
-- Run this once in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- It uses the same Supabase project as the finance app and the advent
-- calendar but touches none of their tables. Safe to re-run.
--
-- 👉 FIRST RUN ONLY: change 'CHANGE-ME' on the line marked CHANGE ME to the
--    trip password you'll give the group (case-insensitive). Do that in the
--    Supabase editor only, don't save your real password back into this file
--    (this repo is public). Re-running this file never changes an existing
--    password. To change it later, run on its own:
--      update public.korea_secret
--      set pass_hash = encode(extensions.digest(lower(trim('new password')), 'sha256'), 'hex');
--
-- How it's protected: the tables are locked (no direct access with the
-- public key). Anyone can READ the plan through korea_pull (it's the same
-- list of places the page already shows). CHANGING it goes through
-- korea_put, which checks the trip password first. Only the password's
-- SHA-256 hash is stored.

-- One row per choice, e.g. "pick:d4:am" -> "s-seongsu-cafe",
-- "mode:d5" -> "trip-gapyeong", "visited:s-gyeongbok" -> true.
-- A null value means "back to the default".
create table if not exists public.korea_kv (
  key        text primary key,
  value      jsonb,
  updated_at timestamptz not null default clock_timestamp()
);
create index if not exists korea_kv_updated_at on public.korea_kv (updated_at);
alter table public.korea_kv enable row level security;
revoke all on public.korea_kv from anon, authenticated;

create table if not exists public.korea_secret (
  id        int primary key default 1 check (id = 1),
  pass_hash text not null
);
alter table public.korea_secret enable row level security;
revoke all on public.korea_secret from anon, authenticated;

insert into public.korea_secret (id, pass_hash)
values (1, encode(extensions.digest(lower(trim('CHANGE-ME')), 'sha256'), 'hex'))   -- CHANGE ME
on conflict (id) do nothing;

-- Internal: does this password match?
create or replace function public.korea_ok(p_pass text)
returns boolean
language sql stable security definer
set search_path = public, extensions
as $$
  select exists (
    select 1 from korea_secret
    where pass_hash = encode(digest(lower(trim(coalesce(p_pass, ''))), 'sha256'), 'hex')
  );
$$;
revoke all on function public.korea_ok(text) from public, anon, authenticated;

-- Used by the password box.
create or replace function public.korea_check(p_pass text)
returns boolean
language sql stable security definer
set search_path = public
as $$ select korea_ok(p_pass); $$;

-- Everything that changed since a moment in time (null = everything).
create or replace function public.korea_pull(p_since timestamptz default null)
returns table (key text, value jsonb, updated_at timestamptz)
language sql stable security definer
set search_path = public
as $$
  select k.key, k.value, k.updated_at from korea_kv k
  where p_since is null or k.updated_at > p_since
  order by k.updated_at;
$$;

-- Save several choices at once: p_changes is {"key": value, ...}.
create or replace function public.korea_put(p_pass text, p_changes jsonb)
returns timestamptz
language plpgsql volatile security definer
set search_path = public
as $$
declare
  t timestamptz := clock_timestamp();
  r record;
begin
  if not korea_ok(p_pass) then raise exception 'wrong password' using errcode = '28P01'; end if;
  if jsonb_typeof(p_changes) <> 'object' then raise exception 'bad changes'; end if;
  if (select count(*) from jsonb_object_keys(p_changes)) > 200 then raise exception 'too many'; end if;
  for r in select * from jsonb_each(p_changes) loop
    if r.key !~ '^(pick|mode|visited):[A-Za-z0-9:_-]{1,80}$' then raise exception 'bad key'; end if;
    if octet_length(r.value::text) > 200 then raise exception 'too big'; end if;
    insert into korea_kv (key, value, updated_at)
    values (r.key, case when r.value = 'null'::jsonb then null else r.value end, t)
    on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  end loop;
  return t;
end;
$$;

grant execute on function public.korea_check(text) to anon, authenticated;
grant execute on function public.korea_pull(timestamptz) to anon, authenticated;
grant execute on function public.korea_put(text, jsonb) to anon, authenticated;
