-- 0090: staff add applications in the existing (student-sheet) format, with Direct or the aggregator.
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


\set st  '''d0000000-0000-4000-8000-000000000a71'''
\set ro  '''d0000000-0000-4000-8000-000000000a72'''
\set pt  '''d0000000-0000-4000-8000-000000000a73'''

begin;
select pg_temp.trusted();
\echo '== fixtures'
insert into auth.users (id, email) select x::uuid, x || '@ae.test' from unnest(array[:st, :ro, :pt]) x;
insert into public.partners (id, name, code, contact_name, email, status) values ('ae-a', 'AE Agency', 'AEAG', 'A', 'a@ae.test', 'Active');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:st, 'application_manager', 'Asha Apps', 'active', '{students,applications}'),
  (:ro, 'admin_staff', 'Ravi Readonly', 'active', '{tasks}');
insert into public.profiles (id, role, full_name, status, partner_id) values (:pt, 'partner_admin', 'Pat Partner', 'active', 'ae-a');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:st, 'AE-01', 'application_team', 'applications', '2025-01-01', 'Active', 'standard'),
  (:ro, 'AE-02', 'hr_manager', 'hr', '2025-01-01', 'Active', 'standard');
insert into public.students (id, partner_id, first_name, last_name, email) values ('ae-s1', 'ae-a', 'Neha', 'New', 'neha@ae.test');
insert into public.universities (id, name, country) values ('ae-u1', 'Entry University', 'United Kingdom') on conflict (id) do nothing;

\echo '== permission'
select pg_temp.act_as(:ro);
select pg_temp.denied($q$select public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, 'Direct', 'priority_1')$q$, 'without Students / Applications: refused', '%permission%');
select pg_temp.act_as(:pt);
select pg_temp.denied($q$select public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, 'Direct', 'priority_1')$q$, 'partner login: refused', '%permission%');

\echo '== add in the existing format'
select pg_temp.act_as(:st);
select pg_temp.denied($q$select public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, '', 'priority_1')$q$, 'aggregator required', '%Direct or the aggregator%');
select pg_temp.denied($q$select public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, 'Direct', null)$q$, 'priority required', '%priority%');
select pg_temp.denied($q$select public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, 'Direct', 'other', public.company_today() + 1)$q$, 'no future received date', '%future%');
select public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, 'direct', 'priority_1', null, 'aaaaaaaa-0000-4000-8000-000000000a01') as r1 \gset
select pg_temp.check(public.add_application_record('ae-s1', 'ae-u1', null, 'MBA', 'Jan 2027', null, 'direct', 'priority_1', null, 'aaaaaaaa-0000-4000-8000-000000000a01') = :'r1', 'retry: the same record');
select pg_temp.check((select source = 'sheet' and university = 'Entry University' and programme = 'MBA' and intake is not null and country = 'United Kingdom'
  and aggregator = 'Direct' and priority = 'priority_1' and stage = 'pending' and not coalesce(submitted, false) and received_on = public.company_today()
  from public.application_records where record_id = :'r1'), 'listed like the existing applications: sheet record, Direct, Priority 1, pending, received today');
select pg_temp.check((select is_primary from public.student_university_preferences where 'p:' || id = :'r1'), 'first Priority 1 becomes the primary choice');
select public.add_application_record('ae-s1', null, 'Typed College', 'MSc Data', 'Sep 2027', 'Canada', 'Global Apply Hub', 'other', public.company_today() - 3) as r2 \gset
select pg_temp.check((select aggregator = 'Global Apply Hub' and university = 'Typed College' and country = 'Canada' and priority = 'other'
  from public.application_records where record_id = :'r2'), 'a university not in the catalogue, through an aggregator, Other Option');
select pg_temp.check((select aggregators ? 'Global Apply Hub' and aggregators ? 'Direct' from (select public.application_filter_options() -> 'aggregators' as aggregators) x), 'both appear in the Aggregator filter');
select pg_temp.denied($q$select public.add_application_record('ae-s1', 'ae-u1', null, 'mba', 'January 2027', null, 'Direct', 'other')$q$, 'same student + university + course + intake refused', '%already has an application%');
select pg_temp.check((select (r ->> 'applications')::int = 2 and (r ->> 'priority_1')::int = 1 from jsonb_array_elements(public.student_dashboard('{"search":"neha@ae.test"}', 0, 5) -> 'rows') r),
  'Students: one student, 2 applications, 1 Priority 1');

\echo '== the guided workflow works on it like on the others'
select pg_temp.check((public.set_application_tracking(:'r1', 'stage', 'submitted') ->> 'changed')::boolean, 'mark Submitted');
select pg_temp.check((select submitted from public.application_records where record_id = :'r1'), 'now Submitted');

\echo '== aggregator change, history, report credit'
select public.set_application_aggregator(:'r1', 'Global Apply Hub', 'Moved to the aggregator portal');
select pg_temp.check((select aggregator from public.application_records where record_id = :'r1') = 'Global Apply Hub', 'aggregator changed');
select pg_temp.denied($q$select public.set_application_aggregator('a:x', 'Direct')$q$, 'not on CRM applications', '%student-sheet%');
select pg_temp.check((select count(*) from public.application_activity(:'r1') where title in ('Application added', 'Aggregator changed')) = 2
  and exists (select 1 from public.application_activity(:'r1') where title = 'Aggregator changed' and from_value = 'Direct' and to_value = 'Global Apply Hub'),
  'Activity History: added, and Direct -> Global Apply Hub');
select pg_temp.trusted();
select pg_temp.check((select count(*) from public.work_activities where employee_id = :st and activity_type = 'application_created' and metadata ->> 'application' in (:'r1', :'r2')) = 2,
  'Application created credited to the employee');
rollback;
\echo '760 OK'
