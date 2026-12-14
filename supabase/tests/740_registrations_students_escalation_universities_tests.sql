-- 0053: Super Admin permanent deletion of test records. Synthetic rows only; everything rolls back.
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
-- Signed in `hours_ago` hours ago (amr timestamp), like a real Supabase session.
create or replace function pg_temp.act_as(uid text, hours_ago integer default 0) returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated',
    'amr', json_build_array(json_build_object('method', 'password', 'timestamp', extract(epoch from now() - make_interval(hours => hours_ago))::bigint)))::text, true);
  execute 'set local role authenticated';
end $$;
create or replace function pg_temp.trusted() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end $$;
\set super '''00000000-0000-0000-0000-0000000000a1'''
\set staff '''00000000-0000-0000-0000-0000000000a2'''
\set sirm '''d0000000-0000-4000-8000-000000000f02'''
\set ps1  '''d0000000-0000-4000-8000-000000000f04'''
\set ps2  '''d0000000-0000-4000-8000-000000000f05'''
\set ae1  '''d0000000-0000-4000-8000-000000000f06'''
\set reg1 '''eeeeeeee-0000-4000-8000-000000000f01'''
\set reg2 '''eeeeeeee-0000-4000-8000-000000000f02'''
\set q1   '''ffff1111-0000-4000-8000-000000000f01'''
\set q2   '''ffff1111-0000-4000-8000-000000000f02'''

begin;
select pg_temp.trusted();
\echo '== A. partner registration delete'
insert into public.partners (id, name, code, contact_name, email, status) values ('rg-p', 'Activated Partner Co', 'RGPC', 'A', 'a@rg.test', 'Active');
insert into public.partner_registrations (id, reference, company_name, status, token_hash, link_expires_at, created_by) values
  (:reg1, 'REG-DEL-1', 'Delete Me Registration', 'in_progress', 'x-del-1', now() + interval '1 day', :super),
  (:reg2, 'REG-DEL-2', 'Activated Registration', 'activated', 'x-del-2', now() + interval '1 day', :super);
update public.partner_registrations set partner_id = 'rg-p' where id = :reg2;
insert into public.registration_agreements (registration_id, status) values (:reg1, 'approved_for_countersign');
insert into public.agency_prospects (id, reference, company_name, contact_name, phone, created_by, registration_id)
values ('dddddddd-0000-4000-8000-000000000f01', 'AG-RG-1', 'Agency For Reg', 'POC', '+91 90000 00101', :super, :reg1);
select pg_temp.act_as(:staff);
select pg_temp.denied(format($q$select public.deletion_preview('partner_registration', array[%L])$q$, :reg1), 'an employee cannot preview', '%Only a Super Admin%');
select pg_temp.act_as(:super);
select pg_temp.check((select (x -> 'items' -> 0 ->> 'eligible')::boolean and (x -> 'items' -> 0 -> 'related' ->> 'Agreements')::int = 1 and x ->> 'confirm' = 'Delete Me Registration'
  from public.deletion_preview('partner_registration', array[:reg1]) x), 'preview: eligible, agreement counted, confirm phrase');
select pg_temp.check((select not (x -> 'items' -> 0 ->> 'eligible')::boolean and x -> 'items' -> 0 ->> 'blockers' like '%Activated Partner Co%'
  from public.deletion_preview('partner_registration', array[:reg2]) x), 'an activated registration is blocked (delete the client first)');
select pg_temp.denied(format($q$select public.delete_records('partner_registration', array[%L], 'nope')$q$, :reg1), 'wrong confirmation refused', 'CONFIRM:%');
select pg_temp.check((select jsonb_array_length(r -> 'deleted') = 1 from public.delete_records('partner_registration', array[:reg1], 'Delete Me Registration', false, 'aaaaaaaa-0000-4000-8000-000000000f01') r), 'registration deleted');
select pg_temp.trusted();
select pg_temp.check(not exists (select 1 from public.partner_registrations where id = :reg1) and not exists (select 1 from public.registration_agreements where registration_id = :reg1), 'registration and its agreement gone');
select pg_temp.check((select registration_id is null from public.agency_prospects where id = 'dddddddd-0000-4000-8000-000000000f01'), 'agency kept, unlinked');
select pg_temp.check(exists (select 1 from public.audit_log where action = 'record_deleted' and entity = 'partner_registration' and entity_id = :reg1), 'audited');
select pg_temp.act_as(:super);
select pg_temp.check((select (x -> 'items' -> 0 ->> 'eligible')::boolean from public.deletion_preview('agency', array['dddddddd-0000-4000-8000-000000000f01']) x), 'other kinds still work through the new entry point');

\echo '== B. students list: Priority 1 next to total'
select pg_temp.trusted();
insert into public.students (id, partner_id, first_name, last_name, email) values ('rg-s1', 'rg-p', 'Pria', 'One', 'pria@rg.test');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country, application_status, priority) values
  (:q1, 'rg-s1', true, '1', 'U One', 'MSc A', 'Jan 2027', 'UK', 'Application Submitted', 'priority_1'),
  (:q2, 'rg-s1', false, '', 'U Two', 'MSc B', 'Jan 2027', 'UK', 'Application Submitted', null);
select pg_temp.act_as(:super);
select pg_temp.check((select (x ->> 'applications')::int = 2 and (x ->> 'priority_1')::int = 1
  from jsonb_array_elements(public.student_dashboard('{}'::jsonb, 0, 5000) -> 'rows') x where x ->> 'id' = 'rg-s1'), 'row shows 2 total, 1 Priority 1');

\echo '== C. escalation: Application Executive reaches every PSO under the same Senior IRM'
select pg_temp.trusted();
insert into auth.users (id, email) select x::uuid, x || '@e.test' from unnest(array[:sirm, :ps1, :ps2, :ae1]) x;
insert into public.profiles (id, role, full_name, status, permissions) values
  (:sirm, 'application_manager', 'Sid SIRM', 'active', '{tasks}'), (:ps1, 'support_staff', 'Zen PSO', 'active', '{tasks}'),
  (:ps2, 'support_staff', 'Sib PSO', 'active', '{tasks}'), (:ae1, 'application_manager', 'Abe AE', 'active', '{tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id, reporting_manager_id) values
  (:sirm, 'E-02', 'senior_international_recruitment_manager', 'recruitment', '2025-01-01', 'Active', 'standard', null),
  (:ps1, 'E-04', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ps2, 'E-05', 'partner_success_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :sirm),
  (:ae1, 'E-06', 'application_team', 'applications', '2025-01-01', 'Active', 'standard', :ps1);
select pg_temp.act_as(:ae1);
select pg_temp.check(public.can_escalate_to(:ps2) and public.can_escalate_to(:ps1), 'AE can escalate to own PSO and the other PSO');
select pg_temp.check(public.can_escalate_to(:sirm), 'AE can also escalate to the Senior IRM (0089 role matrix)');
select pg_temp.act_as(:ps1);
select pg_temp.check(not public.can_escalate_to(:ps2), 'a PSO cannot escalate sideways to another PSO (assigns instead)');

\echo '== D. University Partnerships process flow'
select pg_temp.act_as(:super);
select (public.save_university_partnership(null, '{"institution_name": "Flow University", "country": "UK"}'::jsonb, 'aaaaaaaa-0000-4000-8000-000000000f11') ->> 'id') as up \gset
select pg_temp.check((select status = 'prospective' and connection_status = 'not_recorded' from public.university_partnerships where id = :'up'), 'new: Prospective, Not recorded (0092)');
select pg_temp.denied(format($q$select public.university_partnership_action(%L, 'follow_up', 'x')$q$, :'up'), 'follow-up needs a date', '%date%');
select public.university_partnership_action(:'up', 'follow_up', 'Call back', now() + interval '1 day');
select pg_temp.check((select follow_up_date is not null from public.university_partnerships where id = :'up'), 'follow-up sets the follow-up date');
select public.university_partnership_action(:'up', 'call_attempt', 'No answer');
select public.university_partnership_action(:'up', 'call_done', 'Spoke to the dean');
select pg_temp.check((select status = 'connected' and connection_status = 'connected' from public.university_partnerships where id = :'up'), 'call done: Connected');
select public.university_partnership_action(:'up', 'follow_up_done', 'Done on the call');
select pg_temp.check((select count(*) from public.university_partnership_notes where partnership_id = :'up' and kind = 'follow_up' and completed_at is not null) = 1, 'follow-up done closes the open follow-up');
select public.university_partnership_action(:'up', 'meeting', 'Kick-off', now() + interval '2 days');
select public.university_partnership_action(:'up', 'visit', null, now() + interval '3 days');
select public.university_partnership_action(:'up', 'training', 'Counsellor training', now() + interval '4 days');
select public.university_partnership_action(:'up', 'note', 'General remark');
select pg_temp.denied(format($q$select public.university_partnership_action(%L, 'note', '  ')$q$, :'up'), 'a note needs text', '%note%');
select public.university_partnership_action(:'up', 'stage', null, null, 'contract_pending');
select pg_temp.denied(format($q$select public.university_partnership_action(%L, 'stage', null, null, 'closed')$q$, :'up'), 'closing needs a reason', '%not proceeding%');
select public.university_partnership_action(:'up', 'stage', 'Agreement signed', null, 'onboarded');
select pg_temp.check((select status = 'onboarded' from public.university_partnerships where id = :'up'), 'onboarded');
select public.university_partnership_action(:'up', 'officer', 'Handing over', null, :ps1);
select pg_temp.check((select assigned_officer = :ps1 from public.university_partnerships where id = :'up'), 'officer changed');
select pg_temp.trusted();
select pg_temp.check((select string_agg(kind, ',' order by id) from public.university_partnership_notes where partnership_id = :'up')
  = 'created,follow_up,call_attempt,call_done,status,follow_up_done,meeting,visit,training,note,status,provider_linked,status,officer', 'every action is in the history (onboarding links the Education Provider)');
select pg_temp.check((select string_agg(detail ->> 'to', ',' order by id) from public.university_partnership_notes where partnership_id = :'up' and kind = 'status')
  = 'connected,contract_pending,onboarded', 'stage history kept');
select pg_temp.check(exists (select 1 from public.notifications where user_id = :ps1 and title like 'University partnership assigned to you%'), 'new officer notified');
select pg_temp.act_as(:ae1);
select pg_temp.denied(format($q$select public.university_partnership_action(%L, 'officer', null, null, %L)$q$, :'up', :ae1), 'only managers / agency access change the officer', '%Not allowed%');
rollback;
\echo '740 OK'
