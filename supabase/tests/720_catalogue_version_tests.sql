-- Report figures explain themselves (0084): record, change and reason behind each count.
\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned
set client_min_messages = notice;

create or replace function pg_temp.check(ok boolean, msg text) returns void language plpgsql as $$
begin
  if not coalesce(ok, false) then raise exception 'FAIL: %', msg using errcode = 'TF001'; end if;
  raise notice 'pass: %', msg;
end $$;
create or replace function pg_temp.denied(stmt text, msg text, pattern text default '') returns void language plpgsql as $$
begin
  begin
    execute stmt;
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    if pattern <> '' and sqlerrm not like pattern then raise exception 'FAIL: % — wrong error: %', msg, sqlerrm using errcode = 'TF001'; end if;
    raise notice 'pass: % (rejected: %)', msg, sqlerrm;
    return;
  end;
  raise exception 'FAIL: % — statement was allowed', msg using errcode = 'TF001';
end $$;
create or replace function pg_temp.act_as(uid text) returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated',
    'iat', extract(epoch from clock_timestamp())::bigint + 1)::text, true);
  execute 'set local role authenticated';
end $$;
create or replace function pg_temp.trusted() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end $$;
\set u1 '''d0000000-0000-4000-8000-000000000fc1'''
begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:u1, 'cv@cv.test');
insert into public.profiles (id, role, full_name, status, permissions) values (:u1, 'application_manager', 'Cara Version', 'active', '{students,applications,catalogue}');
select pg_temp.act_as(:u1);
select public.catalogue_version() as v0 \gset
select pg_temp.trusted();
insert into public.universities (id, name, country) values ('ucv', 'CV University', 'UK') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('ccv', 'ucv', 'MSc CV', 'Postgraduate', 20000, 'GBP', '{Sep 2026}');
select pg_temp.act_as(:u1);
select public.catalogue_version() as v1 \gset
select pg_temp.check(:'v1'::bigint > :'v0'::bigint, 'adding a course changes the catalogue version');
select pg_temp.trusted();
update public.courses set name = 'MSc CV 2' where id = 'ccv';
select pg_temp.act_as(:u1);
select pg_temp.check(public.catalogue_version()::bigint > :'v1'::bigint, 'editing a course changes the catalogue version');
select public.catalogue_version() as v2 \gset
select pg_temp.trusted();
delete from public.courses where id = 'ccv';
select pg_temp.act_as(:u1);
select pg_temp.check(public.catalogue_version()::bigint > :'v2'::bigint, 'deleting a course changes the catalogue version');
select pg_temp.check(public.catalogue_version() = public.catalogue_version(), 'reading does not change it');
reset role;
set local role anon;
select pg_temp.denied($$ select public.catalogue_version() $$, 'anon cannot read the catalogue version');
reset role;
select pg_temp.denied($$ set local role authenticated; select * from public.catalogue_versions $$, 'the version table is not readable directly');
rollback;
\echo '720 OK'
