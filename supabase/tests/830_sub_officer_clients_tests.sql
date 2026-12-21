-- 0097: a Sub Officer sees their agencies at any stage in My Clients, with the students.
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


\set pso '''e0000000-0000-4000-8000-000000000c01'''
\set pso2 '''e0000000-0000-4000-8000-000000000c02'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) select x::uuid, x || '@so.test' from unnest(array[:pso, :pso2]) x;
insert into public.profiles (id, role, full_name, status, permissions) values
  (:pso, 'support_staff', 'Sia Sub', 'active', '{partner_success,students,tasks}'),
  (:pso2, 'support_staff', 'Sam Second', 'active', '{partner_success,students,tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:pso, 'SO-01', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard'),
  (:pso2, 'SO-02', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard');
insert into public.agency_prospects (id, reference, company_name, stage, sub_officer) values
  ('f0000000-0000-4000-8000-0000000000e1', 'AG-SO1', 'Early Stage Agency', 'discussion', :pso),
  ('f0000000-0000-4000-8000-0000000000e2', 'AG-SO2', 'Nobody''s Agency', 'new_prospect', null);
insert into public.students (id, partner_id, first_name, last_name, email, agency_id) values
  ('so-s1', 'agency-list', 'Esa', 'Early', 'esa@so.test', 'f0000000-0000-4000-8000-0000000000e1');

\echo '== My Clients: any stage, own Sub Officer only'
select pg_temp.act_as(:pso);
select pg_temp.check((select business_status = 'not_onboarded' and mine from public.onboarded_client_directory() where key = 'a:f0000000-0000-4000-8000-0000000000e1'),
  'the agency (stage Discussion) is in the directory as mine, not onboarded yet');
select pg_temp.check((select count(*) from public.my_clients() where key = 'a:f0000000-0000-4000-8000-0000000000e1') = 1, 'and in My Clients');
select pg_temp.check(not exists (select 1 from public.onboarded_client_directory() where key = 'a:f0000000-0000-4000-8000-0000000000e2'), 'an agency without a Sub Officer is not listed');
select pg_temp.check((select count(*) from public.my_client_students('a:f0000000-0000-4000-8000-0000000000e1') where name = 'Esa Early') = 1, 'its students are listed (Agency List link)');
select pg_temp.check(public.log_client_activity('a:f0000000-0000-4000-8000-0000000000e1', 'note', null, 'First call', null, gen_random_uuid()) is not null, 'activity can be logged on it');

\echo '== others'
select pg_temp.act_as(:pso2);
select pg_temp.check(not exists (select 1 from public.onboarded_client_directory() where key = 'a:f0000000-0000-4000-8000-0000000000e1'), 'another PSO does not see it');
select pg_temp.check((select count(*) from public.my_client_students('a:f0000000-0000-4000-8000-0000000000e1')) = 0, 'nor its students');

\echo '== once onboarded it is an onboarded client as before'
select pg_temp.trusted();
insert into public.partners (id, name, code, contact_name, email, status) values ('so-p1', 'Early Stage Agency', 'SOEA', 'A', 'e@so.test', 'Active');
update public.agency_prospects set partner_id = 'so-p1' where id = 'f0000000-0000-4000-8000-0000000000e1';
select pg_temp.act_as(:pso);
select pg_temp.check((select business_status = 'verified' and mine from public.onboarded_client_directory() where key = 'p:so-p1')
  and not exists (select 1 from public.onboarded_client_directory() where key = 'a:f0000000-0000-4000-8000-0000000000e1'), 'listed once, as the onboarded client');
select pg_temp.check((select count(*) from public.my_client_students('p:so-p1') where name = 'Esa Early') = 1, 'the student moved with it (0093)');

rollback;
\echo '830 OK'
