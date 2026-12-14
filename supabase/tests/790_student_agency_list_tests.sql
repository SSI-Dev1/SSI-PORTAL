-- 0093: Add Student from the whole Agency List (held under an internal record until the agency is onboarded).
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


\set app '''e0000000-0000-4000-8000-000000000b01'''
\set ptr '''e0000000-0000-4000-8000-000000000b02'''

begin;
select pg_temp.trusted();
\echo '== fixtures: a staff member with Students (no Agency List access), a partner login, two agencies'
insert into auth.users (id, email) select x::uuid, x || '@sa.test' from unnest(array[:app, :ptr]) x;
insert into public.partners (id, name, code, contact_name, email, status) values
  ('sa-on', 'Onboarded Agency', 'SAON', 'A', 'on@sa.test', 'Active'), ('sa-own', 'Own Agency', 'SAOW', 'A', 'own@sa.test', 'Active');
insert into public.profiles (id, role, full_name, status, permissions, partner_id) values
  (:app, 'application_manager', 'Ap App', 'active', '{students,applications}', null),
  (:ptr, 'partner_admin', 'Pa Partner', 'active', null, 'sa-own');
insert into public.agency_prospects (id, reference, company_name) values
  ('f0000000-0000-4000-8000-0000000000a1', 'AG-SA1', 'Listed Agency'),
  ('f0000000-0000-4000-8000-0000000000a2', 'AG-SA2', 'Onboarded Agency');
update public.agency_prospects set partner_id = 'sa-on' where id = 'f0000000-0000-4000-8000-0000000000a2';

\echo '== A. the Agency List names for the form'
select pg_temp.act_as(:app);
select pg_temp.check(not public.agency_access(), 'this staff member has no Agency List access');
select pg_temp.check((select count(*) from public.student_agency_options() where name in ('Listed Agency', 'Onboarded Agency')) = 2
  and (select onboarded and partner_id = 'sa-on' from public.student_agency_options() where name = 'Onboarded Agency')
  and (select not onboarded and partner_id is null from public.student_agency_options() where name = 'Listed Agency'), 'staff with Students see every agency, onboarded or not');
select pg_temp.act_as(:ptr);
select pg_temp.check((select count(*) from public.student_agency_options()) = 0, 'a partner login sees no Agency List names');
select pg_temp.check(public.student_agency_name('f0000000-0000-4000-8000-0000000000a1') is null, 'nor an agency name');

\echo '== B. adding the student'
select pg_temp.act_as(:app);
insert into public.students (id, partner_id, first_name, last_name, email, agency_id) values
  ('sa-s1', 'agency-list', 'Lia', 'Listed', 'lia@sa.test', 'f0000000-0000-4000-8000-0000000000a1'),
  ('sa-s2', 'agency-list', 'Oto', 'Onboard', 'oto@sa.test', 'f0000000-0000-4000-8000-0000000000a2');
select pg_temp.check((select partner_id = 'agency-list' from public.students where id = 'sa-s1') and (select internal and not portal_enabled from public.partners where id = 'agency-list'), 'agency not onboarded: kept under the internal Agency List record with the link');
select pg_temp.check((select partner_id = 'sa-on' from public.students where id = 'sa-s2'), 'onboarded agency: filed under its partner record');
select pg_temp.check((select (x ->> 'partner_name') = 'Listed Agency' and not (x ->> 'partner_internal')::boolean
  from jsonb_array_elements(public.student_dashboard('{"search": "Lia Listed"}'::jsonb, 0, 50) -> 'rows') x where x ->> 'id' = 'sa-s1'), 'Students list shows the agency name');
select pg_temp.denied($q$insert into public.students (id, partner_id, first_name, last_name, email, agency_id) values ('sa-bad', 'agency-list', 'X', 'Y', 'x@sa.test', gen_random_uuid())$q$,
  'an unknown agency is refused', '%Agency List%');

select pg_temp.check((public.student_officers('sa-s1') ->> 'partner') = 'Listed Agency' and (public.student_officers('sa-s1') ->> 'agency_reference') = 'AG-SA1', 'profile shows the Agency List agency');
\echo '== C. partner logins cannot set the link'
select pg_temp.act_as(:ptr);
select pg_temp.check(public.partner_perm('students.add'), 'the partner may add students');
insert into public.students (id, partner_id, first_name, last_name, email, agency_id) values ('sa-p1', 'sa-own', 'Pat', 'Own', 'pat@sa.test', 'f0000000-0000-4000-8000-0000000000a1');
select pg_temp.trusted();
select pg_temp.check((select partner_id = 'sa-own' and agency_id is null from public.students where id = 'sa-p1'), 'partner''s student stays theirs, no link');

\echo '== D. onboarding moves the held students'
insert into public.partners (id, name, code, contact_name, email, status) values ('sa-new', 'Listed Agency', 'SALS', 'A', 'ls@sa.test', 'Active');
update public.agency_prospects set partner_id = 'sa-new' where id = 'f0000000-0000-4000-8000-0000000000a1';
select pg_temp.check((select partner_id = 'sa-new' and agency_id = 'f0000000-0000-4000-8000-0000000000a1' from public.students where id = 'sa-s1'), 'onboarded: the student moves to the new partner');

rollback;
\echo '790 OK'
