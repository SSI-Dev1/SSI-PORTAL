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
\set at '''d0000000-0000-4000-8000-000000000fb1'''
\set other '''d0000000-0000-4000-8000-000000000fb2'''
\set q1 '''ffff1111-0000-4000-8000-000000000011'''
\set ag '''ffff2222-0000-4000-8000-000000000011'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:at, 'at@rl.test'), (:other, 'other@rl.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:at, 'application_manager', 'Rita Link', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:other, 'application_manager', 'Otto Link', 'active', '{students,applications,documents,catalogue,tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:at, 'RL-01', 'application_team', 'applications', '2025-01-01', 'Active', 'standard'),
  (:other, 'RL-02', 'application_team', 'applications', '2025-01-01', 'Active', 'standard');
insert into public.partners (id, name, code, contact_name, email, status) values ('rl-a', 'RL Agency', 'RLAG', 'A', 'a@rl.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values ('rl-s1', 'rl-a', 'Lina', 'Link', 'lina@rl.test');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country, application_status, application_portal) values
  (:q1, 'rl-s1', true, '1', 'Link University', 'MSc AI', 'Jan 2027', 'UK', 'Application Submitted', 'Adventus');
insert into public.agency_prospects (id, reference, company_name) values (:ag, 'AG-RL-1', 'Bright Futures Agency');

select pg_temp.act_as(:at);
select public.set_application_tracking('p:' || :q1, 'offer', 'conditional');
select (public.report_metrics('application_team', public.company_today()) -> 'of_new_offers' -> 'activity_ids') as ids \gset
select pg_temp.check((select count(*) from public.report_activity_details(array(select jsonb_array_elements_text(:'ids'::jsonb)::bigint))
  where record_name = 'Lina Link' and application = 'Link University · MSc AI · via Adventus' and link = 'students/rl-s1#applications') = 1,
  'imported application: student name, aggregator (application portal) and a link to the student''s applications');

select pg_temp.trusted();
insert into public.work_activities (employee_id, activity_type, source, entity_type, entity_id, partner_id, report_date, dedupe_key, occurred_at)
select :at, (select activity_type from public.work_activities where employee_id = :at limit 1), 'crm', x.et, x.eid, x.pid, public.company_today(), 'rl-' || x.et || '-' || x.eid, now()
from (values ('agency', :ag::text, null), ('partner', 'rl-a', 'rl-a'), ('client', 'p:rl-a', 'rl-a'), ('agency', 'gone', null)) x(et, eid, pid);
select array_agg(id order by id)::text as ids2 from public.work_activities where dedupe_key like 'rl-%' \gset
select pg_temp.act_as(:at);
select pg_temp.check((select count(*) from public.report_activity_details(:'ids2'::bigint[]) where record_kind = 'Agency' and record_name = 'Bright Futures Agency' and link = 'agencies/' || :ag) = 1, 'agency: name and link');
select pg_temp.check((select count(*) from public.report_activity_details(:'ids2'::bigint[]) where record_kind = 'Partner' and record_name = 'RL Agency' and link = 'partners/rl-a') = 1, 'partner: name and link');
select pg_temp.check((select count(*) from public.report_activity_details(:'ids2'::bigint[]) where record_kind = 'Client' and record_name = 'RL Agency' and link = 'clients/p:rl-a') = 1, 'client: name and link');
select pg_temp.check((select count(*) from public.report_activity_details(:'ids2'::bigint[]) where record_kind = 'Agency' and link is null) = 1, 'deleted record: no broken link');

select pg_temp.act_as(:other);
select pg_temp.check((select count(*) from public.report_activity_details(:'ids2'::bigint[])) = 0, 'another employee cannot read the links');
rollback;
\echo '710 OK'
