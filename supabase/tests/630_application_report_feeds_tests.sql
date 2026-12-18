-- Application report feeds (0078): Priority / Alternative events, team queues, escalation figures, reminders, Tomorrow's Work.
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

\set at    '''d0000000-0000-4000-8000-000000000da1'''
\set sirm  '''d0000000-0000-4000-8000-000000000da2'''
\set pp    '''dddddddd-1111-4000-8000-000000000001'''
\set pa    '''dddddddd-1111-4000-8000-000000000002'''
\set ph    '''dddddddd-1111-4000-8000-000000000003'''

create or replace function pg_temp.n(emp uuid, t text) returns bigint language sql as $$
  select count(*) from public.work_activities where employee_id = emp and activity_type = t and voided_at is null $$;
create or replace function pg_temp.m(k text) returns int language sql as $$
  select (public.report_metrics('application_team', public.company_today()) -> k ->> 'value')::int $$;

begin;
select pg_temp.trusted();
-- Team figures (0096) count the whole team's work of the day: measure from what is already there.
create temp table b630 as select k, coalesce((public.compute_report_metrics(:at, 'application_team', public.company_today()) -> k ->> 'value')::int, 0) v
  from unnest(array['of_new_offers', 'of_alt_offers', 'vs_deposits_confirmed', 'vs_cas_received', 'vs_visa_approvals', 'vs_visa_rejections', 'vs_visa_resubmissions']) k;
grant select on b630 to authenticated;
create or replace function pg_temp.m(k text) returns int language sql as $$
  select (public.report_metrics('application_team', public.company_today()) -> k ->> 'value')::int - coalesce((select v from b630 where b630.k = m.k), 0) $$;
insert into auth.users (id, email) values (:at, 'at@rf.test'), (:sirm, 'sirm@rf.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:at, 'application_manager', 'Asha Apps', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:sirm, 'application_manager', 'Siva SIRM', 'active', '{partners,students,applications,catalogue,tasks,reports}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:at, 'RF-01', 'application_team', 'applications', '2025-01-01', 'Active', 'standard'),
  (:sirm, 'RF-02', 'senior_international_recruitment_manager', 'recruitment', '2025-01-01', 'Active', 'standard');
select pg_temp.act_as(:at);
select pg_temp.m('ap_new_received') as rp0, pg_temp.m('ap_alt_received') as ra0, pg_temp.m('ap_new_on_hold') as hp0, pg_temp.m('ap_new_sub_pending') as sp0 \gset
select pg_temp.trusted();

\echo '== fixtures: Priority, Alternative and Priority-on-hold imported applications, a CRM application'
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, modules) values
  ('rf-a', 'RF Agency', 'RFAG', 'A', 'a@rf.test', 'Active', true, '{students,applications,documents}');
insert into public.universities (id, name, country) values ('rf-u', 'RF University', 'United Kingdom') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('rf-c', 'rf-u', 'MSc RF', 'Postgraduate', 1, 'GBP', '{Jan 2027}') on conflict do nothing;
insert into public.students (id, partner_id, first_name, last_name, email) values ('rf-s1', 'rf-a', 'Riya', 'Feed', 'riya@rf.test');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country, application_status) values
  (:pp, 'rf-s1', true, '1', 'Prio Uni', 'MBA', 'Jan 2027', 'UK', null),
  (:pa, 'rf-s1', false, null, 'Alt Uni', 'MSc', 'Jan 2027', 'UK', null),
  (:ph, 'rf-s1', false, '1', 'Hold Uni', 'MA', 'Jan 2027', 'UK', 'Pending Documents');
update public.student_university_preferences set priority = 'priority_1' where id = :ph;
select pg_temp.check((select priority from public.student_university_preferences where id = :pp) = 'priority_1'
  and (select priority from public.student_university_preferences where id = :pa) = 'other', 'existing classification: Priority 1 / Other option (Alternative)');
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values ('rf-a1', 'RF-1', 'rf-s1', 'rf-a', 'rf-u', 'rf-c', 'Jan 2027', 'Draft');

\echo '== received and queues (team-wide)'
select pg_temp.act_as(:at);
select pg_temp.check(pg_temp.m('ap_new_received') = :rp0 + 3 and pg_temp.m('ap_alt_received') = :ra0 + 1, 'received today: 3 Priority (2 imported + CRM), 1 Alternative');
select pg_temp.check(pg_temp.m('ap_new_on_hold') = :hp0 + 1, 'Priority on hold / pending documents: +1');
select pg_temp.check(pg_temp.m('ap_new_sub_pending') = :sp0 + 2, 'Priority submissions pending (untouched, not on hold): +2');
select public.log_student_activity('rf-s1', null, 'followup_done', null, 'Asked for the transcript', null, null, gen_random_uuid(), :pp);
select pg_temp.check(pg_temp.m('ap_new_sub_pending') = :sp0 + 1, 'work logged on an application takes it out of Submissions Pending');
select pg_temp.check(pg_temp.m('of_admission_followups') = 1, 'Follow-Up Done -> Admission Follow-Up +1');
select public.log_student_activity('rf-s1', null, 'offer_chase', null, 'Chased the offer', null, null, gen_random_uuid(), :pp);
select pg_temp.check(pg_temp.m('of_followups') = 1, 'Offer Chase -> Offer Follow-Ups Completed +1');

\echo '== submission, offers, deposit, CAS, visa: once per application, credited to whoever did it'
select public.set_application_tracking('p:' || :pp, 'stage', 'submitted');
select public.set_application_tracking('p:' || :pp, 'stage', 'pending');
select public.set_application_tracking('p:' || :pp, 'stage', 'submitted');
select public.set_application_tracking('p:' || :pa, 'stage', 'submitted');
select pg_temp.check(pg_temp.m('ap_new_submitted') = 1 and pg_temp.m('ap_alt_submitted') = 1, 'Priority and Alternative submissions, each once (re-submitting does not count again)');
select public.set_application_tracking('p:' || :pp, 'offer', 'conditional');
select public.set_application_tracking('p:' || :pp, 'offer', 'unconditional');
select public.set_application_tracking('p:' || :pa, 'offer', 'conditional');
select pg_temp.check(pg_temp.m('of_new_offers') = 1 and pg_temp.m('of_alt_offers') = 1, 'conditional then unconditional is one offer; Alternative offer separate');
select public.set_application_tracking('p:' || :pp, 'fee', 'initial_paid');
select public.set_application_tracking('p:' || :pp, 'fee', 'full_paid');
select pg_temp.check(pg_temp.m('vs_deposits_confirmed') = 1, 'Deposit Confirmed once (Initial then Full)');
select public.set_application_tracking('p:' || :pp, 'visa', 'cas_received');
select public.set_application_tracking('p:' || :pp, 'visa', 'resubmission');
select public.set_application_tracking('p:' || :pp, 'visa', 'rejected');
select public.set_application_tracking('p:' || :pp, 'visa', 'resubmission');
select public.set_application_tracking('p:' || :pp, 'visa', 'received');
select pg_temp.check(pg_temp.m('vs_cas_received') = 1 and pg_temp.m('vs_visa_rejections') = 1 and pg_temp.m('vs_visa_resubmissions') = 2 and pg_temp.m('vs_visa_approvals') = 1,
  'CAS Received 1, rejection 1, resubmission each time (2), approval 1');
select public.set_application_tracking('p:' || :pp, 'visa', 'cas_received');
select pg_temp.check(pg_temp.m('vs_cas_received') = 1, 'CAS Received again on the same application does not count twice');
select pg_temp.check((select employee_id = :at and report_date = public.company_today() and metadata ->> 'class' = 'priority'
  from public.work_activities where activity_type = 'app_submitted_priority' and employee_id = :at), 'feed row: who, date, class');

\echo '== CRM application: status and tracking count once together'
update public.applications set status = 'Submitted' where id = 'rf-a1';
update public.applications set status = 'Conditional Offer' where id = 'rf-a1';
select public.set_application_tracking('a:rf-a1', 'offer', 'conditional');
select pg_temp.check(pg_temp.m('ap_new_submitted') = 2 and pg_temp.m('of_new_offers') = 2, 'CRM submission +1; offer by status and by tracking = one');

\echo '== escalations: Not Resolved (active, reminder), Resolved (team count)'
select pg_temp.trusted();
update public.employees set reporting_manager_id = :sirm where id = :at;  -- 0079: escalation goes to the reporting manager
select pg_temp.act_as(:at);
select public.create_record_task('escalation', null, null, 'Offer missing', null, :sirm, 'High', public.company_today(),
  p_reason => 'No offer after two weeks of chasing', p_preference => :ph) as e1 \gset
select pg_temp.act_as(:sirm);
select public.set_escalation_outcome(:'e1', 'not_resolved', 'University has not replied');
select pg_temp.act_as(:at);
select pg_temp.m('of_escalations_not_resolved') as nr1 \gset
select pg_temp.check(:nr1 >= 1, 'Escalation Not Resolved counts the active escalation');

\echo '== reminders (working days, once a day) and Mention Tomorrow''s Work'
select pg_temp.trusted();
update public.tasks set escalation_outcome_at = now() - interval '1 day' where id = :'e1';
select public.send_application_reminders();
select public.send_application_reminders();
select pg_temp.check((select count(*) from public.notifications where user_id = :at and title like 'Pending documents%') = case when public.is_working_day(:at, public.company_today()) then 1 else 0 end,
  'pending-documents reminder to the Application Team, once a day (working days)');
select pg_temp.check((select count(*) from public.notifications where user_id = :sirm and title = 'Escalation not resolved · Offer missing') = case when public.is_working_day(:sirm, public.company_today()) then 1 else 0 end
  and (select count(*) from public.notifications where user_id = :at and title = 'Escalation not resolved · Offer missing') = case when public.is_working_day(:at, public.company_today()) then 1 else 0 end,
  'Not Resolved reminder to the person handling it and the raiser, once a day');
select pg_temp.act_as(:at);
select pg_temp.check((select count(*) from jsonb_array_elements(public.my_pending_work() -> 'tomorrow') t where t ->> 'title' like 'Reminder · Priority applications on hold%') = 1
  and (select count(*) from jsonb_array_elements(public.my_pending_work() -> 'tomorrow') t where t ->> 'title' = 'Reminder · Escalation not resolved: Offer missing') = 1,
  'both reminders in Mention Tomorrow''s Work');
select pg_temp.act_as(:sirm);
select public.set_escalation_outcome(:'e1', 'resolved', 'Offer issued');
select pg_temp.act_as(:at);
select pg_temp.check(pg_temp.m('of_escalations_resolved') >= 1 and pg_temp.m('of_escalations_not_resolved') = :nr1 - 1, 'Resolved: team count +1, no longer Not Resolved');
select pg_temp.check((select count(*) from jsonb_array_elements(public.my_pending_work() -> 'tomorrow') t where t ->> 'title' like 'Reminder · Escalation not resolved%') = 0, 'reminder stops once resolved');
select public.set_application_tracking('p:' || :ph, 'stage', 'dropped', 'Student withdrew');
select pg_temp.check(pg_temp.m('ap_new_on_hold') = :hp0, 'dropped application leaves the on-hold queue');

\echo '== report v2 is the Application Team template; earlier versions kept'
select pg_temp.check((select max(version) from public.report_templates where id = 'application_team') >= 2 and exists (select 1 from public.report_templates where id = 'application_team' and version = 1),
  'v2 or later current (0096: v3 labels the team heads), v1 kept for submitted reports');
select pg_temp.check((public.application_dashboard('{}'::jsonb, 0, 1) -> 'visa') ? 'cas_received', 'dashboard visa counts include the CAS stages');
rollback;
\echo '630 OK'
