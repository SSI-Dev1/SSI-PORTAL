-- 0096: team figures for the Application Team; every open figure lists its records.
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
\set at2 '''d0000000-0000-4000-8000-000000000fb2'''
\set po '''00000000-0000-0000-0000-0000000000f3'''
\set q1 '''ffff2222-0000-4000-8000-000000000001'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:at, 'at@tf.test'), (:at2, 'at2@tf.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:at, 'application_manager', 'Tara Team', 'active', '{students,applications,documents,catalogue,tasks}'),
  (:at2, 'application_manager', 'Tom Team', 'active', '{students,applications,documents,catalogue,tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:at, 'TF-01', 'application_team', 'applications', '2025-01-01', 'Active', 'standard'),
  (:at2, 'TF-02', 'application_team', 'applications', '2025-01-01', 'Active', 'standard');
insert into public.partners (id, name, code, contact_name, email, status) values ('tf-a', 'TF Agency', 'TFAG', 'A', 'a@tf.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values ('tf-s1', 'tf-a', 'Vina', 'Visa', 'vina@tf.test');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country, application_status) values
  (:q1, 'tf-s1', true, '1', 'Visa University', 'MSc', 'Jan 2027', 'UK', 'Application Submitted');
create temp table b as select f, coalesce((public.compute_report_metrics(:at2, 'application_team', public.company_today()) -> f ->> 'value')::int, 0) v
  from unnest(array['vs_cas_received', 'of_new_offers', 'ap_new_on_hold']) f;
grant select on b to authenticated;
create or replace function pg_temp.d(who uuid, f text) returns int language sql as $$
  select coalesce((public.compute_report_metrics(who, 'application_team', public.company_today()) -> f ->> 'value')::int, 0) - coalesce((select v from b where b.f = d.f), 0) $$;

\echo '== 1. Visa Processing Stage and Offers are team figures'
select pg_temp.check((select string_agg(field_key, ',' order by field_key) from public.report_metric_sources where template_id = 'application_team' and pending = 'team_activity')
  = 'of_alt_offers,of_new_offers,vs_cas_received,vs_deposits_confirmed,vs_visa_approvals,vs_visa_rejections,vs_visa_resubmissions', 'the seven heads are team heads');
select pg_temp.check((select bool_and(f ->> 'label' like '%(team)%') from public.report_templates t, jsonb_array_elements(t.sections) s, jsonb_array_elements(s -> 'fields') f
  where t.id = 'application_team' and t.version = (select max(version) from public.report_templates where id = 'application_team')
    and f ->> 'key' in ('of_new_offers', 'of_alt_offers', 'vs_deposits_confirmed', 'vs_cas_received', 'vs_visa_approvals', 'vs_visa_rejections', 'vs_visa_resubmissions')),
  'their labels say (team)');
select public.record_work_activity(:at, 'cas_received', 'tf-cas-1', 'student', 'tf-s1', null, 'tf-s1');
select pg_temp.check(pg_temp.d(:at2, 'vs_cas_received') = 1 and pg_temp.d(:at, 'vs_cas_received') = 1, 'CAS recorded by Tara counts on Tom''s report too (and on hers)');
select pg_temp.act_as(:at2);
select (public.report_metrics('application_team', public.company_today()) -> 'vs_cas_received') as m \gset
select pg_temp.check((:'m'::jsonb ->> 'team')::boolean and (select count(*) from public.report_activity_details(array(select jsonb_array_elements_text(:'m'::jsonb -> 'activity_ids')::bigint))
  where done_by = 'Tara Team' and student = 'Vina Visa') >= 1, 'Tom sees the line: the student and who recorded it');

\echo '== 2. On Hold / Pending Documents lists its applications (was an error)'
select pg_temp.trusted();
update public.student_university_preferences set stage_code = 'pending', pending_documents = 'Passport copy' where id = :q1;
select pg_temp.act_as(:at2);
select pg_temp.check((select count(*) from public.report_queue_details('application_team', public.company_today(), 'ap_new_on_hold') where student = 'Vina Visa' and why like '%Passport copy%') = 1,
  'the held application is listed with the missing documents');
select pg_temp.check((select count(*) from public.report_queue_details('application_team', public.company_today(), 'ap_alt_sub_pending')) >= 0, 'Submissions Pending runs too');

\echo '== 3. Partnership open figures list their records'
select pg_temp.trusted();
update public.employees set designation_id = 'partnership_officer' where id = :po;
update public.profiles set permissions = array_append(coalesce(permissions, public.role_default_permissions(role)), 'agency_outreach')
where id = :po and not ('agency_outreach' = any (coalesce(permissions, public.role_default_permissions(role))));
select pg_temp.act_as(:po);
select (public.create_agency_prospect('{"company_name": "Queue Agency"}'::jsonb, gen_random_uuid()) ->> 'id') as qa \gset
select pg_temp.check((select count(*) from public.report_queue_details('partnership_officer', public.company_today(), 'po_pending')
  where record_name = 'Queue Agency' and record_kind = 'Agency' and link = 'agencies/' || :'qa' and why like '%Not recorded%') = 1, 'Pending (Not Recorded) lists the agency with a link');
select public.agency_action(:'qa', 'follow_up', jsonb_build_object('due_date', public.company_today(), 'note', 'send rates'), gen_random_uuid());
select pg_temp.check((select count(*) from public.report_queue_details('partnership_officer', public.company_today(), 'po_pending_followups')
  where record_name = 'Queue Agency' and why like 'Follow-up due%send rates%') = 1, 'Pending Follow-ups lists the follow-up and why');
select (public.create_linkedin_prospect('{"name": "Queue Person"}'::jsonb, gen_random_uuid()) ->> 'id') as lp \gset
select pg_temp.check((select count(*) from public.report_queue_details('partnership_officer', public.company_today(), 'li_pending')
  where record_name = 'Queue Person' and record_kind = 'LinkedIn prospect') = 1, 'LinkedIn Pending Contacts lists the prospect');
select pg_temp.act_as(:at2);
select pg_temp.check((select count(*) from public.report_queue_details('partnership_officer', public.company_today(), 'po_pending', :po)) = 0,
  'someone who may not view that employee sees nothing');

rollback;
\echo '820 OK'
