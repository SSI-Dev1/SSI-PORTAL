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

\set at '''d0000000-0000-4000-8000-000000000fa1'''
\set other '''d0000000-0000-4000-8000-000000000fa2'''
\set q1 '''ffff1111-0000-4000-8000-000000000001'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:at, 'at@rd.test'), (:other, 'other@rd.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:at, 'application_manager', 'Rita Report', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:other, 'application_manager', 'Otto Other', 'active', '{students,applications,documents,catalogue,tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:at, 'RD-01', 'application_team', 'applications', '2025-01-01', 'Active', 'standard'),
  (:other, 'RD-02', 'application_team', 'applications', '2025-01-01', 'Active', 'standard');
insert into public.partners (id, name, code, contact_name, email, status) values ('rd-a', 'RD Agency', 'RDAG', 'A', 'a@rd.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values ('rd-s1', 'rd-a', 'Reena', 'Detail', 'reena@rd.test');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country, application_status) values
  (:q1, 'rd-s1', true, '1', 'Detail University', 'MSc Data', 'Jan 2027', 'UK', 'Application Submitted');

select pg_temp.act_as(:at);
select public.set_application_tracking('p:' || :q1, 'offer', 'conditional');
select (public.report_metrics('application_team', public.company_today()) -> 'of_new_offers' -> 'activity_ids') as ids \gset
select pg_temp.check((select count(*) from public.report_activity_details(array(select jsonb_array_elements_text(:'ids'::jsonb)::bigint))
  where student = 'Reena Detail' and application = 'Detail University · MSc Data' and to_value = 'Conditional Offer' and why like '%Priority application%') = 1,
  'New Offers Received: student, application, change and reason');
select pg_temp.check((select count(*) from public.report_queue_details('application_team', public.company_today(), 'ap_new_received') where student = 'Reena Detail' and why like 'Received on%') = 1,
  'team figure (received today) lists the application');
select pg_temp.check((select count(*) from public.report_queue_details('application_team', public.company_today(), 'of_followups')) = 0, 'activity figures are not queues');

select pg_temp.act_as(:other);
select pg_temp.check((select count(*) from public.report_activity_details(array(select jsonb_array_elements_text(:'ids'::jsonb)::bigint)) where done_by = 'Rita Report') = 1
  and (public.report_metrics('application_team', public.company_today()) -> 'of_new_offers' ->> 'value')::int >= 1,
  'New Offers Received is a team figure (0096): another team member sees it on their report, with who recorded it');
select pg_temp.check((select count(*) from public.report_activity_details(array(select id from public.work_activities where employee_id = :at and activity_type not in
  (select unnest(activity_types) from public.report_metric_sources where pending = 'team_activity')))) = 0,
  'another employee (not a manager) still cannot read someone else''s own activities');
rollback;
\echo '700 OK'
