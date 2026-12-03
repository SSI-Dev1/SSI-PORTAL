-- Log Activity Stage A (0077): Offer Chase, Follow-Up Done, imported applications, visa CAS stages, escalation outcome, application desk, histories.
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

\set super '''00000000-0000-0000-0000-0000000000a1'''
\set at    '''d0000000-0000-4000-8000-000000000ca1'''
\set pso   '''d0000000-0000-4000-8000-000000000ca2'''
\set sirm  '''d0000000-0000-4000-8000-000000000ca3'''
\set po    '''d0000000-0000-4000-8000-000000000ca4'''
\set ag    '''d0000000-0000-4000-8000-000000000ca5'''
\set p1    '''cccccccc-0000-4000-8000-000000000001'''

begin;
select pg_temp.trusted();
\echo '== fixtures: Application Team, PSO, Senior IRM, Partnership Officer, an agent; a student with a CRM and an imported application'
insert into auth.users (id, email) values (:at, 'at@la.test'), (:pso, 'pso@la.test'), (:sirm, 'sirm@la.test'), (:po, 'po@la.test'), (:ag, 'ag@la.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:at, 'application_manager', 'Ann Apps', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:pso, 'support_staff', 'Sia PSO', 'active', '{partners,students,applications,catalogue,tasks}'),
  (:sirm, 'application_manager', 'Sam SIRM', 'active', '{partners,students,applications,catalogue,tasks,reports}'),
  (:po, 'admin_staff', 'Pat PO', 'active', '{partners,catalogue,tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:at, 'LA-01', 'application_team', 'applications', '2025-01-01', 'Active', 'standard'),
  (:pso, 'LA-02', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard'),
  (:sirm, 'LA-03', 'senior_international_recruitment_manager', 'recruitment', '2025-01-01', 'Active', 'standard'),
  (:po, 'LA-04', 'partnership_officer', 'partnerships', '2025-01-01', 'Active', 'standard');
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, modules) values
  ('la-a', 'LA Agency', 'LAAG', 'A', 'a@la.test', 'Active', true, '{students,applications,documents}');
insert into public.profiles (id, role, partner_id, full_name, status) values (:ag, 'partner_admin', 'la-a', 'Agent Lal', 'active');
insert into public.universities (id, name, country) values ('la-u', 'LA University', 'United Kingdom') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('la-c', 'la-u', 'MSc LA', 'Postgraduate', 1, 'GBP', '{Jan 2027}') on conflict do nothing;
insert into public.students (id, partner_id, first_name, last_name, email) values ('la-s1', 'la-a', 'Lata', 'Log', 'lata@la.test'), ('la-s2', 'la-a', 'Lal', 'Other', 'lal@la.test');
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values
  ('la-a1', 'LA-1', 'la-s1', 'la-a', 'la-u', 'la-c', 'Jan 2027', 'Submitted');
insert into public.student_university_preferences (id, student_id, is_primary, university_name, course_name, program_intake, country, application_status, visa_status) values
  (:p1, 'la-s1', true, 'Sheet Uni', 'MBA', 'Jan 2027', 'UK', 'Application Submitted', 'CAS received from university');
select pg_temp.check((select visa_code = 'cas_received' from public.student_university_preferences where id = :p1), 'sheet text "CAS received" coded as CAS Received');
select pg_temp.check(public.tracking_code('visa', 'Visa received') = 'received' and public.tracking_code('visa', 'acceptance pending') = 'acceptance_waiting'
  and public.tracking_code('visa', 'CAS processing') = 'cas_processing' and public.tracking_code('visa', 'waiting for CAS') = 'cas_waiting', 'other CAS stages; Visa Received unchanged');
select pg_temp.check(public.tracking_label('visa', 'cas_waiting') = 'CAS Waiting' and public.tracking_label('visa', 'rejected') = 'Visa Rejection', 'labels: new stages added, existing kept');

\echo '== Log Activity: existing options kept, Offer Chase and Follow-Up Done added (CRM and imported application)'
select pg_temp.act_as(:at);
select public.log_student_activity('la-s1', null, 'offer_chase', null, 'Emailed admissions about the offer', null, public.company_today(), 'cccccccc-0000-4000-8000-0000000000a1', :p1) as oc \gset
select pg_temp.check((select kind = 'offer_chase' and preference_id = :p1 and application_id is null from public.student_activities where id = :oc), 'Offer Chase on the imported application');
select pg_temp.check(public.log_student_activity('la-s1', null, 'offer_chase', null, 'Emailed admissions about the offer', null, public.company_today(), 'cccccccc-0000-4000-8000-0000000000a1', :p1) = :oc, 'retry does not log twice');
select pg_temp.check((select count(*) from public.work_activities where employee_id = :at and activity_type = 'offer_followup' and dedupe_key = 'stu-offer-fu:' || :oc) = 1, 'Offer Chase credited once as an offer follow-up');
select public.log_student_activity('la-s1', 'la-a1', 'followup_done', null, 'Called the student about pending documents', null, null, 'cccccccc-0000-4000-8000-0000000000a2') as fd \gset
select pg_temp.check((select count(*) from public.work_activities where employee_id = :at and activity_type = 'admission_followup' and dedupe_key = 'stu-followup:' || :fd) = 1, 'Follow-Up Done credited as an admission follow-up');
select pg_temp.check(public.log_student_activity('la-s1', null, 'followup_done', null, 'General case follow-up', null, null, gen_random_uuid()) is not null, 'Follow-Up Done without an application (student case)');
select pg_temp.check(public.log_student_activity('la-s1', null, 'note', null, 'Prefers January intake', null, null, gen_random_uuid()) is not null, 'Note still works');
select pg_temp.check(public.log_student_activity('la-s1', 'la-a1', 'offer_followup', 'completed', null, null, null, gen_random_uuid()) is not null, 'Offer follow-up (existing) still works');
select pg_temp.check(public.log_student_activity('la-s1', null, 'case_closed', 'withdrawn', 'Closed', null, null, gen_random_uuid(), :p1) is not null, 'Case closure on an imported application');
select pg_temp.denied($q$select public.log_student_activity('la-s1', null, 'offer_chase', null, 'x', null, null, gen_random_uuid())$q$, 'Offer Chase needs the application', '%application%');
select pg_temp.denied($q$select public.log_student_activity('la-s1', null, 'followup_done', null, '  ', null, null, gen_random_uuid())$q$, 'Follow-Up Done needs details', '%Details%');
select pg_temp.denied($q$select public.log_student_activity('la-s2', null, 'offer_chase', null, 'x', null, null, gen_random_uuid(), 'cccccccc-0000-4000-8000-000000000001')$q$, 'application of another student refused', '%does not belong%');
select pg_temp.denied($q$select public.log_student_activity('la-s1', 'la-a1', 'offer_chase', null, 'x', null, null, gen_random_uuid(), 'cccccccc-0000-4000-8000-000000000001')$q$, 'only one application', '%one application%');
select pg_temp.act_as(:po);
select pg_temp.denied($q$select public.log_student_activity('la-s1', null, 'note', null, 'x', null, null, gen_random_uuid())$q$, 'Partnership Officer (no Students / Applications) cannot log', '%Not allowed%');
select pg_temp.trusted();
select pg_temp.denied($q$update public.student_activities set note = 'changed' where id = $q$ || :oc, 'logged activity cannot be edited', '%cannot be changed%');
select pg_temp.denied($q$delete from public.student_activities where id = $q$ || :oc, 'logged activity cannot be deleted', '%cannot be deleted%');

\echo '== histories: application (with role) and student'
select pg_temp.act_as(:at);
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'logged' and title = 'Offer Chase' and actor = 'Ann Apps' and actor_role = 'Application Team'
  and note like '%Emailed admissions%') = 1, 'Offer Chase in the imported application''s Log Activity, with name and role');
select pg_temp.check((select count(*) from public.application_activity('la-a1') where kind = 'logged' and title = 'Follow-Up Done') = 1, 'Follow-Up Done in the CRM application''s Log Activity');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'logged' and title = 'Follow-Up Done') = 0, 'each application keeps its own history');
select pg_temp.check((select count(*) from public.student_activity_history('la-s1')) = 6, 'student history: all 6 logged activities');
select pg_temp.check((select application from public.student_activity_history('la-s1') where title = 'Offer Chase') like 'Sheet Uni%'
  and (select application from public.student_activity_history('la-s1') where title = 'Follow-Up Done' and application is not null) = (select ref from public.applications where id = 'la-a1'), 'student history shows the application of each');
select pg_temp.act_as(:ag);
select pg_temp.check((select count(*) from public.student_activity_history('la-s1')) = 0, 'agents do not see logged activities');
select pg_temp.check((select count(*) from public.application_activity('la-a1') where kind = 'logged') = 0, 'nor in the application''s Log Activity');

\echo '== visa stage change recorded'
select pg_temp.act_as(:at);
-- 0082: a visa status needs a submitted application with an offer and a deposit first.
select public.set_application_tracking('p:' || :p1, 'offer', 'unconditional');
select public.set_application_tracking('p:' || :p1, 'fee', 'initial_paid');
select pg_temp.check((public.set_application_tracking('p:' || :p1, 'visa', 'received') ->> 'changed')::boolean, 'CAS Received -> Visa Received');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where title = 'Visa status changed' and from_value = 'CAS Received' and to_value = 'Visa Received') = 1, 'visa change in Log Activity, previous and new');
select public.set_application_tracking('a:la-a1', 'offer', 'conditional');
select public.set_application_tracking('a:la-a1', 'fee', 'initial_paid');
select pg_temp.check((public.set_application_tracking('a:la-a1', 'visa', 'cas_waiting') ->> 'changed')::boolean, 'CRM application accepts CAS Waiting');

\echo '== hierarchy (0079): Application Executive escalates to their PSO or a Partnership Officer under the same Senior IRM'
select pg_temp.trusted();
update public.employees set reporting_manager_id = :pso where id = :at;
update public.employees set reporting_manager_id = :sirm where id in (:pso, :po);
select pg_temp.act_as(:at);
-- 0089 role matrix: an Application Executive escalates to the PSOs and Partnership Officers (level 1) and the Senior IRM (level 2).
select pg_temp.check(exists (select 1 from public.record_task_people(p_preference => :p1) where kind = 'escalate' and id = :pso and level = 1)
  and exists (select 1 from public.record_task_people(p_preference => :p1) where kind = 'escalate' and id = :po and level = 1)
  and exists (select 1 from public.record_task_people(p_preference => :p1) where kind = 'escalate' and id = :sirm and level = 2),
  'escalate list: PSO and Partnership Officer, then the Senior IRM');
select pg_temp.check(not exists (select 1 from public.record_task_people(p_preference => :p1) where kind = 'assign'), 'an Application Executive has no one to assign to');
select public.create_record_task('escalation', null, null, 'Offer still not issued', null, :pso, 'High', public.company_today(), p_reason => 'University silent for three weeks after chase', p_preference => :p1) as e1 \gset
select pg_temp.denied($q$select public.create_record_task('escalation', null, 'la-a1', 'X title', null, 'd0000000-0000-4000-8000-000000000ca1', 'High', public.company_today(), p_reason => 'a long enough reason here')$q$, 'escalating to yourself refused', '%cannot escalate%');
select pg_temp.act_as(:pso);
select public.create_record_task('task', null, 'la-a1', 'Collect bank statement', null, :at, 'Normal', public.company_today(), p_request => gen_random_uuid()) as t1 \gset
select pg_temp.check((select assigned_to = :at and status = 'Assigned' from public.tasks where id = :'t1'), 'PSO assigns down to their Application Executive');

\echo '== escalation outcome: Not Resolved stays open, Resolved completes and credits'
select pg_temp.act_as(:po);
select pg_temp.denied($q$select public.set_escalation_outcome('$q$ || :'e1' || $q$', 'resolved')$q$, 'only the people involved', '%cannot update%');
select pg_temp.act_as(:pso);
select pg_temp.denied($q$select public.set_escalation_outcome('$q$ || :'e1' || $q$', 'not_resolved', 'no')$q$, 'Not Resolved needs a reason', '%why%');
select public.set_escalation_outcome(:'e1', 'not_resolved', 'Waiting for the university to reply');
select pg_temp.check((select escalation_outcome = 'not_resolved' and not done and status = 'In Progress' and escalation_outcome_by = :pso from public.tasks where id = :'e1'), 'Not Resolved: open, who and when recorded');
select pg_temp.check((select count(*) from public.work_activities where activity_type = 'escalation_resolved' and entity_id = :'e1') = 0, 'not counted as resolved');
select public.set_escalation_outcome(:'e1', 'resolved', 'University issued the offer');
select pg_temp.check((select escalation_outcome = 'resolved' and done and status = 'Resolved' from public.tasks where id = :'e1'), 'Resolved: closed as Resolved');
select pg_temp.check((select count(*) from public.work_activities where employee_id = :pso and activity_type = 'escalation_resolved' and entity_id = :'e1') = 1, 'Escalation resolved credited once to the PSO');
select public.set_escalation_outcome(:'e1', 'resolved', 'again');
select pg_temp.check((select count(*) from public.work_activities where activity_type = 'escalation_resolved' and entity_id = :'e1') = 1, 'no double count');
select pg_temp.act_as(:at);
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where title = 'Escalated' and to_value = 'Sia PSO') = 1
  and (select count(*) from public.application_activity('p:' || :p1) where title = 'Escalation not resolved' and note like '%Waiting for the university%' and actor = 'Sia PSO') = 1
  and (select count(*) from public.application_activity('p:' || :p1) where title = 'Escalation resolved' and actor_role = 'Partner Success Officer') = 1,
  'escalated, not resolved, resolved — all in Log Activity with who and role');
select public.update_assignment_progress(:'t1', 'Completed', 100, 'done');
select pg_temp.check((select escalation_outcome is null from public.tasks where id = :'t1'), 'ordinary tasks get no escalation outcome');

rollback;
\echo '620 OK'
