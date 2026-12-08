-- 0091: HR read policies compute "who can I see" once per query; same rows as can_view_employee().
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

\set boss '''e0000000-0000-4000-8000-000000000a01'''
\set mid  '''e0000000-0000-4000-8000-000000000a02'''
\set low  '''e0000000-0000-4000-8000-000000000a03'''
\set out  '''e0000000-0000-4000-8000-000000000a04'''
\set hr   '''e0000000-0000-4000-8000-000000000a05'''
\set adm  '''e0000000-0000-4000-8000-000000000a06'''
\set ptr  '''e0000000-0000-4000-8000-000000000a07'''

begin;
select pg_temp.trusted();
\echo '== fixtures: boss > mid > low (two levels), an outsider, HR, super admin, a partner login'
insert into auth.users (id, email) select x::uuid, x || '@v.test' from unnest(array[:boss, :mid, :low, :out, :hr, :adm, :ptr]) x;
insert into public.partners (id, name, code, contact_name, email, status) values ('v-a', 'V Agency', 'VAGC', 'A', 'a@v.test', 'Active');
insert into public.profiles (id, role, full_name, status, permissions, partner_id) values
  (:boss, 'admin_staff', 'Bo Boss', 'active', '{students,tasks}', null),
  (:mid, 'application_manager', 'Mi Mid', 'active', '{students,tasks}', null),
  (:low, 'application_manager', 'Lo Low', 'active', '{students,tasks}', null),
  (:out, 'support_staff', 'Ou Out', 'active', '{students,tasks}', null),
  (:hr, 'admin_staff', 'Hr Hana', 'active', '{hr,tasks}', null),
  (:adm, 'super_admin', 'Ad Admin', 'active', null, null),
  (:ptr, 'partner_admin', 'Pa Partner', 'active', null, 'v-a');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id, reporting_manager_id) values
  (:boss, 'V-01', 'hr_manager', 'hr', '2025-01-01', 'Active', 'standard', null),
  (:mid, 'V-02', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', :boss),
  (:low, 'V-03', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', :mid),
  (:out, 'V-04', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', null),
  (:hr, 'V-05', 'hr_manager', 'hr', '2025-01-01', 'Active', 'standard', null);
insert into public.work_activities (employee_id, activity_type, source, report_date, dedupe_key)
  select e, 'student_note', 'logged', current_date, 'v-test:' || e from unnest(array[:boss, :mid, :low, :out, :hr]::uuid[]) e;

create temp table fx as select unnest(array[:boss, :mid, :low, :out, :hr])::uuid as id;
grant select on fx to authenticated;
-- Rows a user sees through the policy vs. the rows can_view_employee() allows (the rule before 0091).
create or replace function pg_temp.seen(who uuid, tbl text) returns text language plpgsql as $$
declare r text; begin
  perform pg_temp.act_as(who::text);
  execute format('select coalesce(string_agg(x::text, %L order by x::text), %L) from (select distinct %s x from public.%I where %s in (select id from fx)) s',
    ',', '-', case tbl when 'employees' then 'id' else 'employee_id' end, tbl, case tbl when 'employees' then 'id' else 'employee_id' end) into r;
  return r; end $$;
create or replace function pg_temp.rule(who uuid) returns text language plpgsql as $$
declare r text; begin
  perform pg_temp.act_as(who::text);
  select coalesce(string_agg(id::text, ',' order by id::text), '-') into r from fx where public.can_view_employee(id);
  return r; end $$;

\echo '== A. no read policy still calls can_view_employee per row'
select pg_temp.check(not exists (select 1 from pg_policies where schemaname = 'public' and (qual ~ 'can_view_employee\(' or with_check ~ 'can_view_employee\(')), 'policies use the once-per-query form');
select pg_temp.check((select count(*) from pg_policies where schemaname = 'public' and qual ~ 'my_team_ids') >= 10, 'HR read policies rewritten');

\echo '== B. every user sees exactly the rows the old rule allowed (employees, work_activities)'
select pg_temp.check(pg_temp.seen(:boss, 'employees') = pg_temp.rule(:boss) and pg_temp.rule(:boss) like '%a01%a02%a03%' and pg_temp.rule(:boss) not like '%a04%', 'manager: self + whole team, two levels down, not the outsider');
select pg_temp.check(pg_temp.seen(:mid, 'employees') = pg_temp.rule(:mid) and pg_temp.rule(:mid) not like '%a01%', 'middle manager: self + report, not own manager');
select pg_temp.check(pg_temp.seen(:low, 'employees') = pg_temp.rule(:low) and pg_temp.rule(:low) = 'e0000000-0000-4000-8000-000000000a03', 'employee without a team: only self');
select pg_temp.check(pg_temp.seen(:hr, 'employees') = pg_temp.rule(:hr) and pg_temp.rule(:hr) like '%a04%', 'HR: everyone');
select pg_temp.check(pg_temp.seen(:adm, 'employees') = pg_temp.rule(:adm) and pg_temp.rule(:adm) like '%a04%', 'super admin: everyone');
select pg_temp.check(pg_temp.seen(:ptr, 'employees') = '-' and pg_temp.rule(:ptr) = '-', 'partner login: nobody');
select pg_temp.check(pg_temp.seen(:boss, 'work_activities') = pg_temp.rule(:boss), 'work activities: manager sees the same rows');
select pg_temp.check(pg_temp.seen(:low, 'work_activities') = pg_temp.rule(:low), 'work activities: employee sees own rows');
select pg_temp.check(pg_temp.seen(:out, 'work_activities') = 'e0000000-0000-4000-8000-000000000a04', 'work activities: outsider sees own rows only');
select pg_temp.check(pg_temp.seen(:ptr, 'work_activities') = '-', 'work activities: partner sees none');

\echo '== C. my_team_ids is not callable without signing in'
select pg_temp.trusted();
select pg_temp.check(not has_function_privilege('anon', 'public.my_team_ids()', 'execute'), 'anon cannot call my_team_ids');

rollback;
\echo '770 OK'
