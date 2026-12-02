-- 0086_catalogue_version.sql — run after 0085_report_figure_links.sql
-- (Supabase SQL Editor: Save this query as "0086_catalogue_version")
--
-- Faster loading (2 Dec 2026): the portal keeps the course catalogue (courses, intakes, blacklist — several MB) in the
-- browser and downloads it again only when its version number changes. Any insert, update or delete on those three
-- tables bumps the number (one statement-level trigger per table, so a bulk import bumps it once per statement).
-- catalogue_version() is a single-row read. Safe to run more than once.
create table if not exists public.catalogue_versions (
  id         integer primary key default 1 check (id = 1),
  version    bigint not null default 1,
  changed_at timestamptz not null default now()
);
insert into public.catalogue_versions (id) values (1) on conflict (id) do nothing;
alter table public.catalogue_versions enable row level security;
revoke all on public.catalogue_versions from public, anon, authenticated;

create or replace function public.bump_catalogue_version()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.catalogue_versions set version = version + 1, changed_at = now() where id = 1;
  return null;
end;
$$;
revoke all on function public.bump_catalogue_version() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['courses', 'course_intakes', 'blacklisted_institutions'] loop
    execute format('drop trigger if exists %I on public.%I', t || '_catalogue_version', t);
    execute format('create trigger %I after insert or update or delete or truncate on public.%I for each statement execute function public.bump_catalogue_version()',
                   t || '_catalogue_version', t);
  end loop;
end $$;

create or replace function public.catalogue_version()
returns text
language sql stable security definer set search_path = '' as $$
  select v.version::text from public.catalogue_versions v where v.id = 1 and auth.uid() is not null;
$$;
revoke all on function public.catalogue_version() from public, anon;
grant execute on function public.catalogue_version() to authenticated;
