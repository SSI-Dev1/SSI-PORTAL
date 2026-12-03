-- Hierarchical assignment and escalation (0079): every direction, statuses, task escalation chain, resolution, access.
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

\set cbo  '''d0000000-0000-4000-8000-000000000e01'''
\set sirm '''d0000000-0000-4000-8000-000000000e02'''
\set po   '''d0000000-0000-4000-8000-000000000e03'''
\set ps1  '''d0000000-0000-4000-8000-000000000e04'''
\set ps2  '''d0000000-0000-4000-8000-000000000e05'''
\set ae1  '''d0000000-0000-4000-8000-000000000e06'''
\set ae2  '''d0000000-0000-4000-8000-000000000e07'''
\set hr   '''d0000000-0000-4000-8000-000000000e08'''

begin;
select pg_temp.trusted();
\echo '== fixtures: CBO > Senior IRM > PO, PSO 1, PSO 2 > AE 1 (PSO 1), AE 2 (PSO 2); HR outside'
insert into auth.users (id, email) select x::uuid, x || '@h.test' from unnest(array[:cbo, :sirm, :po, :ps1, :ps2, :ae1, :ae2, :hr]) x;
insert into public.profiles (id, role, full_name, status, permissions) values
  (:cbo, 'admin_staff', 'Cara CBO', 'active', '{partners,students,applications,tasks}'),
  (:sirm, 'application_manager', 'Sid SIRM', 'active', '{partners,students,applications,catalogue,tasks,reports}'),
  (:po, 'admin_staff', 'Pia PO', 'active', '{partners,catalogue,tasks}'),
  (:ps1, 'support_staff', 'Pat PSO1', 'active', '{partners,students,applications,catalogue,tasks}'),
  (:ps2, 'support_staff', 'Pam PSO2', 'active', '{partners,students,applications,catalogue,tasks}'),
  (:ae1, 'application_manager', 'Abe AE1', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:ae2, 'application_manager', 'Ada AE2', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:hr, 'admin_staff', 'Hana HR', 'active', '{hr,tasks}');
-- The CBO designation exists live (added in HR); here for the test.
insert into public.designations (id, name, department_id) values ('chief_business_officer', 'Chief Business Officer', 'management') on conflict (id) do nothing;
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id, reporting_manager_id) values
  (:cbo, 'H-01', 'chief_business_officer', 'management', '2025-01-01', 'Active', 'standard', null),
  (:sirm, 'H-02', 'senior_international_recruitment_manager', 'recruitment', '2025-01-01', 'Active', 'standard', :cbo),
  (:po, 'H-03', 'partnership_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ps1, 'H-04', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ps2, 'H-05', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ae1, 'H-06', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', :ps1),
  (:ae2, 'H-07', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', :ps2),
  (:hr, 'H-08', 'hr_manager', 'hr', '2025-01-01', 'Active', 'standard', null);
insert into public.partners (id, name, code, contact_name, email, status) values ('h-a', 'H Agency', 'HAGC', 'A', 'a@h.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values ('h-s1', 'h-a', 'Hira', 'Hier', 'hira@h.test');
create temp table fx as select unnest(array[:cbo, :sirm, :po, :ps1, :ps2, :ae1, :ae2, :hr])::uuid as id;
grant select on fx to authenticated;
create or replace function pg_temp.people(who uuid, k text) returns text language plpgsql as $$
declare r text; begin perform pg_temp.act_as(who::text); select string_agg(full_name, ',' order by level nulls first, full_name) into r from public.my_task_people() where kind = k and id in (select id from fx); return coalesce(r, '-'); end $$;

\echo '== who can assign / escalate (0089: role permission matrix)'
select pg_temp.check(pg_temp.people(:cbo, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pat PSO1,Pia PO,Sid SIRM' and pg_temp.people(:cbo, 'escalate') = '-', 'CBO: assigns to all six; nothing above');
select pg_temp.check(pg_temp.people(:sirm, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pat PSO1,Pia PO' and pg_temp.people(:sirm, 'escalate') = 'Cara CBO', 'Senior IRM: assigns to PO, PSOs, AEs; escalates to CBO');
select pg_temp.check(pg_temp.people(:po, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pat PSO1' and pg_temp.people(:po, 'escalate') = 'Sid SIRM,Cara CBO', 'Partnership Officer: assigns to PSOs and AEs; escalates to Senior IRM, CBO');
select pg_temp.check(pg_temp.people(:ps1, 'assign') = 'Abe AE1,Ada AE2,Pam PSO2,Pia PO' and pg_temp.people(:ps1, 'escalate') = 'Sid SIRM,Cara CBO', 'PSO 1: assigns to PO, PSO 2, AEs; escalates to Senior IRM, CBO');
select pg_temp.check(pg_temp.people(:ae1, 'assign') = '-' and pg_temp.people(:ae1, 'escalate') = 'Pam PSO2,Pat PSO1,Pia PO,Sid SIRM,Cara CBO', 'AE 1: no assign; escalates to PO, PSOs, Senior IRM, CBO');
select pg_temp.check(pg_temp.people(:hr, 'assign') = '-', 'HR (outside the matrix) assigns to nobody by default');
select pg_temp.trusted();

\echo '== backend refuses every other direction'
select pg_temp.act_as(:ae1);
select pg_temp.denied($q$select public.create_record_task('task', 'h-s1', null, 'AE assigns', null, 'd0000000-0000-4000-8000-000000000e07', 'Normal', public.company_today())$q$, 'AE cannot assign (even to the other AE)', '%cannot assign%');
select pg_temp.act_as(:ps1);
select pg_temp.denied($q$select public.create_record_task('task', 'h-s1', null, 'Upward assign', null, 'd0000000-0000-4000-8000-000000000e02', 'Normal', public.company_today())$q$, 'assign upward', '%cannot assign%');
select pg_temp.denied($q$select public.create_record_task('task', 'h-s1', null, 'Self', null, 'd0000000-0000-4000-8000-000000000e04', 'Normal', public.company_today())$q$, 'self-assignment', '%cannot assign%');
select pg_temp.denied($q$select public.create_record_task('escalation', 'h-s1', null, 'Down esc', null, 'd0000000-0000-4000-8000-000000000e06', 'High', public.company_today(), p_reason => 'escalating to a junior is wrong')$q$, 'escalate to a junior', '%cannot escalate%');
select pg_temp.denied($q$select public.create_record_task('escalation', 'h-s1', null, 'Sideways', null, 'd0000000-0000-4000-8000-000000000e05', 'High', public.company_today(), p_reason => 'escalating sideways to a PSO is wrong')$q$, 'PSO cannot escalate sideways', '%cannot escalate%');
select pg_temp.denied($q$select public.save_assignment(null, 'Upward work', null, 'd0000000-0000-4000-8000-000000000e01', 'Normal', now() + interval '2 days')$q$, 'Work Assignment: upward refused too', '%cannot assign%');
select pg_temp.act_as(:po);
select pg_temp.denied($q$select public.save_assignment(null, 'PO to SIRM', null, 'd0000000-0000-4000-8000-000000000e02', 'Normal', now() + interval '2 days')$q$, 'Partnership Officer cannot assign to the Senior IRM', '%cannot assign%');

\echo '== the journey: PSO assigns to AE; AE accepts, escalates; PSO escalates; Senior IRM escalates; CBO resolves'
select pg_temp.act_as(:ps1);
select public.create_record_task('task', 'h-s1', null, 'Finish Hira''s application', 'Upload and submit', :ae1, 'High', public.company_today() + 3, p_notes => 'Use the new SOP', p_request => 'eeeeeeee-0000-4000-8000-000000000001') as t \gset
select pg_temp.check(public.create_record_task('task', 'h-s1', null, 'Finish Hira''s application', 'Upload and submit', :ae1, 'High', public.company_today() + 3, p_notes => 'Use the new SOP', p_request => 'eeeeeeee-0000-4000-8000-000000000001') = :'t', 'retry: no duplicate task');
select pg_temp.check((select status = 'Assigned' and assigned_by = :ps1 and assigned_to = :ae1 and student_id = 'h-s1' and priority = 'High' and notes = 'Use the new SOP' from public.tasks where id = :'t'), 'Assigned, with who, record, priority and notes');
select pg_temp.trusted();
select pg_temp.check(exists (select 1 from public.notifications where user_id = :ae1 and title like 'New task:%'), 'AE notified');
select pg_temp.act_as(:ae1);
select public.update_assignment_progress(:'t', 'Accepted', null, null);
select pg_temp.check((select status = 'Accepted' and accepted_at is not null from public.tasks where id = :'t'), 'AE accepts');
select public.update_assignment_progress(:'t', 'In Progress', 30, 'Started the form');
select pg_temp.denied(format($q$select public.update_assignment_progress(%L, 'Pending', 30, null)$q$, :'t'), 'Pending needs why', '%pending%');
select pg_temp.denied(format($q$select public.escalate_task(%L, %L, 'University portal blocks', 'x')$q$, :'t', :ps1), 'escalation needs details', '%detail%');
select pg_temp.denied(format($q$select public.escalate_task(%L, %L, 'University portal blocks the upload', 'Portal rejects every PDF since Monday')$q$, :'t', :ae2), 'AE cannot escalate to another AE', '%cannot escalate%');
select public.escalate_task(:'t', :ps1, 'University portal blocks the upload', 'Portal rejects every PDF since Monday', 'Tried three browsers', 'eeeeeeee-0000-4000-8000-000000000002') as e1 \gset
select pg_temp.check(public.escalate_task(:'t', :ps1, 'University portal blocks the upload', 'Portal rejects every PDF since Monday', 'Tried three browsers', 'eeeeeeee-0000-4000-8000-000000000002') = :'e1', 'retry: one escalation');
select pg_temp.denied(format($q$select public.escalate_task(%L, %L, 'Again and again please', 'Second escalation of the same work')$q$, :'t', :po), 'already escalated: no second one', '%already escalated%');
select pg_temp.check((select status = 'Escalated' and not done from public.tasks where id = :'t'), 'original task kept open as Escalated (not completed)');
select pg_temp.check((select category = 'escalation' and assigned_to = :ps1 and parent_task_id = :'t' and root_task_id = :'t' and escalation_reason like 'University portal%'
  and description like 'Portal rejects%' and notes = 'Tried three browsers' and student_id = 'h-s1' from public.tasks where id = :'e1'), 'escalation linked to the task and the student, reason, details, notes');
select pg_temp.denied(format($q$select public.update_assignment_progress(%L, 'Completed', 100, null)$q$, :'t'), 'escalated work cannot be completed until resolved', '%escalated%');

select pg_temp.act_as(:ps1);
select public.update_assignment_progress(:'e1', 'Accepted', null, null);
select pg_temp.check((select status = 'Accepted' from public.tasks where id = :'e1'), 'PSO acknowledges the escalation');
select public.escalate_task(:'e1', :sirm, 'Needs the university relationship', 'Portal issue is on the university side; needs the Senior IRM') as e2 \gset
select pg_temp.act_as(:sirm);
select public.escalate_task(:'e2', :cbo, 'Contract-level problem with the university', 'University says our agreement must be renewed first') as e3 \gset
select pg_temp.act_as(:cbo);
select pg_temp.denied(format($q$select public.escalate_task(%L, %L, 'Nobody above me exists', 'There is no level above the CBO')$q$, :'e3', :sirm), 'CBO cannot escalate further', '%cannot escalate%');
select pg_temp.check((select count(*) from public.task_chain(:'e3')) = 4 and (select count(*) from public.task_chain(:'e3') where current_owner) = 1
  and (select assigned_to from public.task_chain(:'e3') where current_owner) = 'Cara CBO', 'chain: task + 3 escalations; the CBO holds it now');
select public.set_escalation_outcome(:'e3', 'resolved', 'Agreement renewed; university re-opened the portal');
select pg_temp.check((select count(*) from public.tasks where id in (:'e1', :'e2', :'e3') and status = 'Resolved' and done and resolution_note like '%Agreement renewed%') = 3,
  'whole chain Resolved with the resolution');
select pg_temp.check((select status = 'In Progress' and not done and resolution_note like '%Agreement renewed%' from public.tasks where id = :'t'), 'original work back In Progress with the resolution');
select pg_temp.check((select count(*) from public.work_activities where activity_type = 'escalation_resolved' and entity_id in (:'e1', :'e2', :'e3')) = 1, 'Escalation resolved credited once (the CBO)');
select pg_temp.trusted();
select pg_temp.check((select count(distinct user_id) from public.notifications where title like 'Escalation resolved:%' and user_id in (:ae1, :ps1, :sirm)) = 3, 'AE, PSO and Senior IRM told the resolution');
select pg_temp.act_as(:ae1);
select pg_temp.check((select count(*) from public.task_chain(:'t')) = 4 and (select resolution from public.task_chain(:'t') where id = :'e3') like 'Agreement renewed%', 'the original employee sees the whole chain and the final resolution');
select public.update_assignment_progress(:'t', 'Completed', 100, 'Submitted after the portal re-opened');
select pg_temp.check((select status = 'Completed' and done from public.tasks where id = :'t'), 'AE completes the work');
select pg_temp.check((select string_agg(action, ',' order by id) from public.task_events where task_id = :'t') = 'created,accepted,progress,escalated,progress,completed', 'full task history');
select pg_temp.act_as(:ae2);
select pg_temp.check((select count(*) from public.tasks where id = :'t') = 0, 'another AE cannot see the task');
select pg_temp.denied(format($q$select * from public.task_chain(%L)$q$, :'t'), 'nor its chain', '%cannot see%');
select pg_temp.denied(format($q$select public.update_assignment_progress(%L, 'In Progress', 10, null)$q$, :'t'), 'nor change it', '%cannot update%');
select pg_temp.act_as(:hr);
select pg_temp.check((select count(*) from public.task_chain(:'t')) = 4, 'HR (admin review) sees every chain');

\echo '== escalation from a record also follows the hierarchy; old statuses are mapped'
select pg_temp.trusted();
insert into public.tasks (kind, title, assigned_to, assigned_by, priority, due, status, progress, done) values
  ('assignment', 'Legacy open', :ae1, :ps1, 'Normal', now() + interval '1 day', 'Not Started', 0, false),
  ('assignment', 'Legacy hold', :ae1, :ps1, 'Normal', now() + interval '1 day', 'On Hold', 0, false);
select pg_temp.check((select status from public.tasks where title = 'Legacy open') = 'Assigned' and (select status from public.tasks where title = 'Legacy hold') = 'Pending', 'Not Started -> Assigned, On Hold -> Pending');
rollback;
\echo '640 OK'
