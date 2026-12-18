-- 0089: role permission matrix (all seven roles), weekly-off / types-of-off configuration, detailed Daily Work Report timeline, Students priority filter.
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


\set cbo  '''d0000000-0000-4000-8000-000000000f01'''
\set sirm '''d0000000-0000-4000-8000-000000000f02'''
\set po   '''d0000000-0000-4000-8000-000000000f03'''
\set ps1  '''d0000000-0000-4000-8000-000000000f04'''
\set ps2  '''d0000000-0000-4000-8000-000000000f05'''
\set ae1  '''d0000000-0000-4000-8000-000000000f06'''
\set ae2  '''d0000000-0000-4000-8000-000000000f07'''
\set hr   '''d0000000-0000-4000-8000-000000000f08'''
\set adm  '''d0000000-0000-4000-8000-000000000f09'''

begin;
select pg_temp.trusted();
\echo '== fixtures: the seven roles (AE 2 has no reporting manager), HR, Admin'
insert into auth.users (id, email) select x::uuid, x || '@m.test' from unnest(array[:cbo, :sirm, :po, :ps1, :ps2, :ae1, :ae2, :hr, :adm]) x;
insert into public.profiles (id, role, full_name, status, permissions) values
  (:cbo, 'admin_staff', 'Cara CBO', 'active', '{partners,students,applications,tasks}'),
  (:sirm, 'application_manager', 'Sid SIRM', 'active', '{partners,students,applications,tasks}'),
  (:po, 'admin_staff', 'Pia PO', 'active', '{partners,students,applications,tasks}'),
  (:ps1, 'support_staff', 'Pat PSO1', 'active', '{partners,students,applications,tasks}'),
  (:ps2, 'support_staff', 'Pam PSO2', 'active', '{partners,students,applications,tasks}'),
  (:ae1, 'application_manager', 'Abe AE1', 'active', '{students,applications,documents,tasks}'),
  (:ae2, 'application_manager', 'Ada AE2', 'active', '{students,applications,documents,tasks}'),
  (:hr, 'admin_staff', 'Hana HR', 'active', '{hr,tasks}'),
  (:adm, 'super_admin', 'Ava Admin', 'active', null);
insert into public.designations (id, name, department_id) values ('chief_business_officer', 'Chief Business Officer', 'management') on conflict (id) do nothing;
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id, reporting_manager_id) values
  (:cbo, 'M-01', 'chief_business_officer', 'management', '2025-01-01', 'Active', 'standard', null),
  (:sirm, 'M-02', 'senior_international_recruitment_manager', 'recruitment', '2025-01-01', 'Active', 'standard', :cbo),
  (:po, 'M-03', 'partnership_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ps1, 'M-04', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ps2, 'M-05', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ae1, 'M-06', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', :ps1),
  (:ae2, 'M-07', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', null),
  (:hr, 'M-08', 'hr_manager', 'hr', '2025-01-01', 'Active', 'standard', null);
insert into public.partners (id, name, code, contact_name, email, status) values ('m-a', 'M Agency', 'MAGC', 'A', 'a@m.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values
  ('m-s1', 'm-a', 'Pia', 'Onlyone', 'p1only@m.test'), ('m-s2', 'm-a', 'Otto', 'Other', 'other@m.test'),
  ('m-s3', 'm-a', 'Bo', 'Both', 'both@m.test'), ('m-s4', 'm-a', 'Mo', 'Many', 'many@m.test');
insert into public.student_university_preferences (student_id, is_primary, priority_source, university_name, course_name, program_intake, country) values
  ('m-s1', true, '1', 'University A', 'MBA', 'Jan 2027', 'UK'),
  ('m-s2', true, null, 'University B', 'MSc', 'Jan 2027', 'UK'),
  ('m-s3', true, '1', 'University A', 'MBA', 'Jan 2027', 'UK'),
  ('m-s3', false, null, 'University C', 'MSc', 'Jan 2027', 'UK'),
  ('m-s4', true, '1', 'University A', 'MBA', 'Jan 2027', 'UK'),
  ('m-s4', false, '1', 'University B', 'MBA', 'Jan 2027', 'UK'),
  ('m-s4', false, '1', 'University C', 'MBA', 'Jan 2027', 'UK');

create temp table fx as select unnest(array[:cbo, :sirm, :po, :ps1, :ps2, :ae1, :ae2, :hr, :adm])::uuid as id;
grant select on fx to authenticated;
create or replace function pg_temp.people(who uuid, k text) returns text language plpgsql as $$
declare r text; begin perform pg_temp.act_as(who::text); select string_agg(full_name, ',' order by level nulls first, full_name) into r from public.my_task_people() where kind = k and id in (select id from fx); return coalesce(r, '-'); end $$;
create or replace function pg_temp.rec_people(who uuid, k text) returns text language plpgsql as $$
declare r text; begin perform pg_temp.act_as(who::text); select string_agg(full_name, ',' order by level nulls first, full_name) into r from public.record_task_people('m-s1') where kind = k and id in (select id from fx); return coalesce(r, '-'); end $$;

\echo '== A. permission matrix: each of the seven roles sees exactly its recipients (Work Assignment and every record)'
select pg_temp.check(pg_temp.people(:cbo, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pat PSO1,Pia PO,Sid SIRM' and pg_temp.people(:cbo, 'escalate') = '-', 'CBO: assign SIRM, PO, PSO 1, PSO 2, AE 1, AE 2; no escalation');
select pg_temp.check(pg_temp.people(:sirm, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pat PSO1,Pia PO' and pg_temp.people(:sirm, 'escalate') = 'Cara CBO', 'Senior IRM: assign PO, PSO 1, PSO 2, AE 1, AE 2; escalate CBO');
select pg_temp.check(pg_temp.people(:po, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pat PSO1' and pg_temp.people(:po, 'escalate') = 'Sid SIRM,Cara CBO', 'Partnership Officer: assign PSO 1, PSO 2, AE 1, AE 2; escalate SIRM, CBO');
select pg_temp.check(pg_temp.people(:ps1, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pia PO' and pg_temp.people(:ps1, 'escalate') = 'Sid SIRM,Cara CBO', 'PSO 1: assign PO, PSO 2, AE 1, AE 2; escalate SIRM, CBO');
select pg_temp.check(pg_temp.people(:ps2, 'assign') = 'Abe AE1,Ada AE2,Pat PSO1,Pia PO' and pg_temp.people(:ps2, 'escalate') = 'Sid SIRM,Cara CBO', 'PSO 2: assign PO, PSO 1, AE 1, AE 2; escalate SIRM, CBO');
select pg_temp.check(pg_temp.people(:ae1, 'assign') = '-' and pg_temp.people(:ae1, 'escalate') = 'Pam PSO2,Pat PSO1,Pia PO,Sid SIRM,Cara CBO', 'AE 1: no assign; escalate PO, PSO 1, PSO 2, SIRM, CBO');
select pg_temp.check(pg_temp.people(:ae2, 'assign') = '-' and pg_temp.people(:ae2, 'escalate') = 'Pam PSO2,Pat PSO1,Pia PO,Sid SIRM,Cara CBO', 'AE 2 (no reporting manager set): same five');
select pg_temp.check(pg_temp.rec_people(:ps2, 'assign') = 'Abe AE1,Ada AE2,Pat PSO1,Pia PO' and pg_temp.rec_people(:ae1, 'escalate') = 'Pam PSO2,Pat PSO1,Pia PO,Sid SIRM,Cara CBO'
  and pg_temp.rec_people(:ae1, 'assign') = '-', 'the same lists on a student record');
select pg_temp.check(pg_temp.people(:hr, 'assign') = '-' and pg_temp.people(:hr, 'escalate') = '-', 'HR (outside the matrix): reporting-line rules, nobody here');

\echo '== A. backend refuses anything outside the matrix'
select pg_temp.act_as(:ae1);
select pg_temp.denied($q$select public.create_record_task('task', 'm-s1', null, 'AE assigns', null, 'd0000000-0000-4000-8000-000000000f07', 'Normal', public.company_today())$q$, 'AE cannot assign', '%cannot assign%');
select pg_temp.denied($q$select public.save_assignment(null, 'AE assigns work', null, 'd0000000-0000-4000-8000-000000000f07', 'Normal', now() + interval '2 days')$q$, 'AE cannot use Work Assignment either', '%cannot assign%');
select pg_temp.denied($q$select public.create_record_task('escalation', 'm-s1', null, 'To AE', null, 'd0000000-0000-4000-8000-000000000f07', 'High', public.company_today(), p_reason => 'sideways to another AE')$q$, 'AE cannot escalate to an AE', '%cannot escalate%');
select pg_temp.act_as(:po);
select pg_temp.denied($q$select public.create_record_task('task', 'm-s1', null, 'PO to SIRM', null, 'd0000000-0000-4000-8000-000000000f02', 'Normal', public.company_today())$q$, 'PO cannot assign upward', '%cannot assign%');
select pg_temp.act_as(:sirm);
select pg_temp.denied($q$select public.create_record_task('escalation', 'm-s1', null, 'Down', null, 'd0000000-0000-4000-8000-000000000f03', 'High', public.company_today(), p_reason => 'escalating to a junior is wrong')$q$, 'SIRM cannot escalate down', '%cannot escalate%');
select pg_temp.act_as(:ps1);
select pg_temp.denied($q$select public.create_record_task('task', 'm-s1', null, 'Self', null, 'd0000000-0000-4000-8000-000000000f04', 'Normal', public.company_today())$q$, 'PSO cannot assign to self', '%cannot assign%');

\echo '== A. the workflow: PSO 1 -> PSO 2 assign; AE 2 -> CBO escalation; task, notification, history, case, visibility'
select public.create_record_task('task', 'm-s3', null, 'Check Bo''s documents', 'Passport missing', :ps2, 'High', public.company_today() + 2, p_notes => 'Call the agent first') as t1 \gset
select pg_temp.trusted();
select pg_temp.check((select assigned_to = :ps2 and assigned_by = :ps1 and student_id = 'm-s3' and category = 'task' and notes = 'Call the agent first' from public.tasks where id = :'t1'), 'task in PSO 2''s queue, linked to the student');
select pg_temp.check(exists (select 1 from public.notifications where user_id = :ps2 and title = 'New task: Check Bo''s documents'), 'PSO 2 notified in the portal');
select pg_temp.check(exists (select 1 from public.task_events where task_id = :'t1' and action = 'created' and actor = :ps1), 'history: who assigned, when');
select pg_temp.act_as(:ps2);
select pg_temp.check((public.record_task_case('m-s3') ->> 'responsible_name') = 'Pam PSO2' and (public.record_task_case('m-s3') ->> 'student_name') = 'Bo Both'
  and (public.record_task_case('m-s3') ->> 'student_ref') like 'STU%', 'case: student, Student ID, current responsible employee');
select pg_temp.act_as(:ae2);
select public.create_record_task('escalation', 'm-s3', null, 'University blocked', 'Portal down', :cbo, 'High', public.company_today() + 1, p_reason => 'University portal refuses the upload for a week') as t2 \gset
select pg_temp.act_as(:cbo);
select pg_temp.check((select count(*) from public.tasks where id in (:'t1', :'t2')) = 2, 'CBO sees all assigned work (not a Super Admin)');
select pg_temp.check((select escalation_reason like 'University portal%' and assigned_by = :ae2 from public.tasks where id = :'t2'), 'escalation reason and who escalated kept');
select pg_temp.act_as(:ae1);
select pg_temp.check((select count(*) from public.tasks where id in (:'t1', :'t2')) = 0, 'an AE does not see other people''s work');

\echo '== B. weekly off: Admin only, effective dates keep history, most specific rule wins'
-- A Saturday at least a week ahead that no earlier test made a Saturday off (70_hr_tests keeps one).
select public.company_today() as today, (select min(d)::date from generate_series(public.company_today() + 7, public.company_today() + 70, interval '1 day') d
  where extract(isodow from d) = 6 and not exists (select 1 from public.work_calendar w where w.work_date = d::date)) as sat \gset
select (:'sat'::date - 28) as past_sat, (:'sat'::date + 1) as sun \gset
select pg_temp.check(public.is_working_day(:ae1, :'sat') and public.is_working_day(:ae1, :'past_sat') and not public.is_working_day(:ae1, :'sun'), 'before: Standard shift works Saturdays, Sunday off');
select pg_temp.act_as(:hr);
select pg_temp.denied($q$select public.save_weekly_off_rule(null, 'company', null, '{6,7}', public.company_today())$q$, 'HR cannot change the leave configuration', '%Only Admin%');
select pg_temp.denied($q$select public.save_leave_type(null, 'Comp Off', true, 5, false, null, 'upfront', true, true)$q$, 'HR cannot add types of off', '%Only Admin%');
select pg_temp.act_as(:adm);
select public.save_weekly_off_rule(null, 'company', null, '{7,6}', :'today') as r1 \gset
select pg_temp.check((select off_days = '{6,7}' and effective_to is null from public.weekly_off_rules where id = :'r1'), 'company rule saved (Saturday + Sunday)');
select pg_temp.check(not public.is_working_day(:ae1, :'sat') and public.is_working_day(:ae1, :'past_sat'), 'future Saturday off; past Saturday unchanged (history kept)');
select pg_temp.check((select code from public.attendance_calendar(:ae1, :'sat', :'sat')) = 'WO'
  and (select lop + absent from public.attendance_calendar(:ae1, :'sat', :'sat')) = 0, 'attendance shows Weekly off, no absence or LOP');
select pg_temp.check((select code from public.attendance_calendar(:ae1, :'past_sat', :'past_sat')) <> 'WO', 'a past Saturday is not turned into a weekly off');
select pg_temp.denied(format($q$select public.save_weekly_off_rule(%L, 'company', null, '{7}', %L)$q$, :'r1', :'today'), 'a rule in force cannot be rewritten', '%already in force%');
select pg_temp.denied(format($q$select public.save_weekly_off_rule(null, 'employee', %L, '{5}', %L)$q$, :ae1, :'past_sat'), 'backdating needs a reason', '%reason%');
select public.save_weekly_off_rule(null, 'employee', :ae1, '{5,7}', :'past_sat', 'Agreed Friday off for Abe since last month') as r2 \gset
select pg_temp.check(public.is_working_day(:ae1, :'sat') and not public.is_working_day(:ae1, (:'sat'::date - 1)) and not public.is_working_day(:ae2, :'sat'),
  'employee rule beats the company rule (Saturday works, Friday off); others keep the company rule');
select public.save_weekly_off_rule(null, 'company', null, '{7}', :'sat') as r3 \gset
select pg_temp.check((select effective_to = :'sat'::date - 1 from public.weekly_off_rules where id = :'r1'), 'a new company rule ends the previous one the day before');
select pg_temp.check(public.is_working_day(:ae2, :'sat'), 'from the new date Saturday is working again');
select public.end_weekly_off_rule(:'r3');
select pg_temp.check(not exists (select 1 from public.weekly_off_rules where id = :'r3') and (select effective_to is null from public.weekly_off_rules where id = :'r1'),
  'a rule not yet in force is removed; the rule it replaced runs on again');
select public.end_weekly_off_rule(:'r2', :'today');
select pg_temp.check((select effective_to = :'today'::date from public.weekly_off_rules where id = :'r2') and public.is_working_day(:ae1, (:'sat'::date - 1))
  and not public.is_working_day(:ae1, :'sat') and not public.is_working_day(:ae1, (:'past_sat'::date + 6)),
  'deactivating ends the employee rule today: the company rule applies after, past Fridays stay off');
select pg_temp.trusted();
select pg_temp.check((select count(*) from public.audit_log where entity = 'weekly_off_rules') >= 4, 'every weekly-off change is in the audit log');

\echo '== B. types of off'
select pg_temp.act_as(:adm);
select public.save_leave_type(null, 'Compensatory Off', true, 5, false, null, 'upfront', true, true, 'For weekend work') as lt \gset
select pg_temp.check((select name = 'Compensatory Off' and paid and annual_days = 5 and active from public.leave_types where id = :'lt'), 'new type of off added');
select public.save_leave_type(:'lt', 'Compensatory Off', true, 6, false, null, 'upfront', true, false, 'For weekend work');
select pg_temp.check((select annual_days = 6 and not active from public.leave_types where id = :'lt'), 'edited and deactivated');
select pg_temp.denied($q$select public.save_leave_type(null, 'compensatory off', false, 0, false, null, 'upfront', true, true)$q$, 'no duplicate names', '%already exists%');
select pg_temp.trusted();
insert into public.leave_requests (employee_id, leave_type, start_date, end_date, days, status) values (:ae1, :'lt', :'past_sat', :'past_sat', 1, 'Approved');
select pg_temp.act_as(:adm);
select pg_temp.denied(format($q$select public.save_leave_type(%L, 'Compensatory Off', false, 0, false, null, 'upfront', true, true)$q$, :'lt'), 'paid / LOP fixed once leave was taken', '%cannot change%');
select pg_temp.check((select code from public.attendance_calendar(:ae1, :'past_sat', :'past_sat')) = 'PL'
  and (select paid_leave from public.attendance_calendar(:ae1, :'past_sat', :'past_sat')) = 1, 'the new paid type counts as paid leave in attendance');

\echo '== C. Daily Work Report timeline: who, when, which student, what'
select pg_temp.act_as(:ae1);
select id as pref from public.student_university_preferences where student_id = 'm-s3' and is_primary \gset
select public.log_student_activity('m-s3', null, 'offer_chase', null, 'Chased the unconditional offer', null, null, 'aaaaaaaa-0000-4000-8000-0000000007a1', :'pref'::uuid);
select public.log_student_activity('m-s3', null, 'note', null, 'Student prefers January intake', null, null, 'aaaaaaaa-0000-4000-8000-0000000007a2', null);
select pg_temp.check((select count(*) from public.my_work_timeline(public.company_today()) t
  where t.employee_name = 'Abe AE1' and t.student_name = 'Bo Both' and t.student_no is not null and t.activity_option = 'Offer Chase'
    and t.university = 'University A' and t.course = 'MBA' and t.note = 'Chased the unconditional offer' and t.link = 'students/m-s3#applications') = 1,
  'Offer Chase: employee, student, Student ID, university, course, Log Activity option, details, link');
select pg_temp.check((select count(*) from public.my_work_timeline(public.company_today()) t
  where t.activity_type = 'student_note' and t.activity_option = 'Note' and t.student_name = 'Bo Both' and t.note = 'Student prefers January intake') = 1, 'Note added is recorded too');
select pg_temp.act_as(:ae2);
select pg_temp.check((select count(*) from public.my_work_timeline(public.company_today()) t where t.activity_type = 'task_escalated' and t.student_name = 'Bo Both'
  and t.details like '%University blocked%Escalation%University portal%') = 1, 'escalation in the timeline with the student and the reason');
select pg_temp.check((select count(*) from public.my_work_timeline(public.company_today(), :ae1)) = 0, 'a colleague cannot read someone else''s timeline');
select pg_temp.act_as(:hr);
select pg_temp.check((select count(*) from public.my_work_timeline(public.company_today(), :ae1)) = 2, 'HR reads it');
select pg_temp.trusted();
update public.students set status = 'Inactive' where id = 'm-s3';
select pg_temp.check(not exists (select 1 from public.work_activities where activity_type = 'student_status' and student_id = 'm-s3'), 'a change made outside an employee session is not attributed');

\echo '== D. Students priority filter: unique students per priority; counts unchanged'
select pg_temp.act_as(:ps1);
create temp table pr as select
  (select count(*) from jsonb_array_elements(public.student_dashboard('{"search":"@m.test"}', 0, 100) -> 'rows')) as all_rows,
  (public.student_dashboard('{"search":"@m.test"}', 0, 100) ->> 'total_students')::int as all_total,
  (select string_agg(x ->> 'name', ',' order by x ->> 'name') from jsonb_array_elements(public.student_dashboard('{"search":"@m.test","priority":"priority_1"}', 0, 100) -> 'rows') x) as p1_names,
  (public.student_dashboard('{"search":"@m.test","priority":"priority_1"}', 0, 100) ->> 'total_students')::int as p1_total,
  (select string_agg(x ->> 'name', ',' order by x ->> 'name') from jsonb_array_elements(public.student_dashboard('{"search":"@m.test","priority":"other"}', 0, 100) -> 'rows') x) as o_names,
  (public.student_dashboard('{"search":"@m.test","priority":"other"}', 0, 100) ->> 'total_students')::int as o_total,
  (public.application_dashboard('{"search":"@m.test"}', 0, 1) ->> 'total')::int as apps,
  (public.application_dashboard('{"search":"@m.test","priority":"priority_1"}', 0, 1) ->> 'total')::int as p1_apps,
  (public.application_dashboard('{"search":"@m.test","priority":"other"}', 0, 1) ->> 'total')::int as o_apps;
select pg_temp.check((select all_rows = 4 and all_total = 4 from pr), 'All Priorities: 4 unique students, no duplicates');
select pg_temp.check((select p1_names = 'Bo Both,Mo Many,Pia Onlyone' and p1_total = 3 from pr), 'Priority 1: only-P1, both, and three-P1 student — each once');
select pg_temp.check((select o_names = 'Bo Both,Otto Other' and o_total = 2 from pr), 'Other Option: only-Other and both — each once');
select pg_temp.check((select apps = 7 and p1_apps = 5 and o_apps = 2 from pr), 'Applications still count every application (7 = 5 P1 + 2 Other)');
select pg_temp.check((select (x ->> 'applications')::int = 3 and (x ->> 'priority_1')::int = 3 from jsonb_array_elements(public.student_dashboard('{"search":"many@m.test","priority":"priority_1"}', 0, 10) -> 'rows') x),
  'a student with three P1 applications: one row, applications kept (3)');
rollback;
\echo '750 OK'
