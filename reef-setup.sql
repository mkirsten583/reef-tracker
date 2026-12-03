-- Reef Test Tracker: run once in Supabase > SQL Editor (safe to run again).
-- Use the same Supabase project and the same sign-in user as the other Browser Tools ("Browser Tools").
-- Each signed-in user can only see and change their own rows. There are no files, so no storage bucket.

-- The reef data: one row per user and document ("main"). `data` is everything (readings, doses,
-- water changes, settings, deleted ids); `rev` goes up on every save so two devices cannot
-- silently overwrite each other.
create table if not exists public.reef_docs (
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  key         text not null,
  data        jsonb not null,
  rev         integer not null default 1,
  updated_at  timestamptz not null default now(),
  primary key (user_id, key)
);

alter table public.reef_docs enable row level security;
drop policy if exists "own reef data" on public.reef_docs;
create policy "own reef data" on public.reef_docs
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

revoke all on public.reef_docs from anon;
grant select, insert, update, delete on public.reef_docs to authenticated;

-- A safety net inside the database: the first version of each day is kept for 30 days, so a bad
-- save can be rolled back even without a backup. Read-only for the user; written only by the trigger.
create table if not exists public.reef_history (
  user_id   uuid not null references auth.users(id) on delete cascade,
  key       text not null,
  day       date not null,
  rev       integer not null,
  data      jsonb not null,
  saved_at  timestamptz not null default now(),
  primary key (user_id, key, day)
);

alter table public.reef_history enable row level security;
drop policy if exists "own reef history" on public.reef_history;
create policy "own reef history" on public.reef_history
  for select to authenticated
  using (user_id = (select auth.uid()));

revoke all on public.reef_history from anon;
revoke all on public.reef_history from authenticated;
grant select on public.reef_history to authenticated;

create or replace function public.keep_reef_history() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.reef_history (user_id, key, day, rev, data)
  values (old.user_id, old.key, (now() at time zone 'Australia/Brisbane')::date, old.rev, old.data)
  on conflict (user_id, key, day) do nothing;
  delete from public.reef_history
   where user_id = old.user_id and key = old.key
     and day < (now() at time zone 'Australia/Brisbane')::date - 30;
  return new;
end $$;

drop trigger if exists reef_docs_history on public.reef_docs;
create trigger reef_docs_history before update on public.reef_docs
  for each row execute function public.keep_reef_history();

-- To roll the reef data back to the start of an earlier day (run by hand in the SQL Editor):
--   select day, rev, jsonb_array_length(data -> 'readings') as readings from public.reef_history order by day desc;
--   update public.reef_docs set data = (select data from public.reef_history where day = '2026-12-03' and key = 'main'),
--          rev = rev + 1 where key = 'main';
