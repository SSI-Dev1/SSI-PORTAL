-- Final spec Stage D (0073): assign / escalate on providers, university partnerships, leads; Admin delete; university activity; onboarded -> provider.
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
\set app   '''00000000-0000-0000-0000-0000000000f4'''
\set po    '''d0000000-0000-4000-8000-00000000aaa1'''
\set mgr   '''d0000000-0000-4000-8000-00000000aaa2'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:po, 'po@d.test'), (:mgr, 'mgr@d.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:po, 'admin_staff', 'Paul PO', 'active', (select default_permissions from public.designations where id = 'partnership_officer')),
  (:mgr, 'admin_staff', 'Mona Manager', 'active', (select default_permissions from public.designations where id = 'senior_international_recruitment_manager'));
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id, reporting_manager_id) values
  (:mgr, 'SSI-D02', 'senior_international_recruitment_manager', 'partnerships', '2025-01-01', 'Active', 'standard', null),
  (:po, 'SSI-D01', 'partnership_officer', 'partnerships', '2025-01-01', 'Active', 'standard', :mgr);
insert into public.universities (id, name, country) values ('d-uni', 'Delta University', 'United Kingdom');
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('d-crs', 'd-uni', 'MSc Delta', 'Postgraduate', 1, 'GBP', '{Jan 2027}');
insert into public.universities (id, name, country) values ('d-used', 'Used University', 'United Kingdom');
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('d-used-c', 'd-used', 'MSc Used', 'Postgraduate', 1, 'GBP', '{Jan 2027}');
insert into public.students (id, partner_id, first_name, last_name, email) values ('d-s1', 'direct', 'Dee', 'Student', 'dee@d.test');
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values ('d-a1', 'D-1', 'd-s1', 'direct', 'd-used', 'd-used-c', 'Jan 2027', 'Draft');

\echo '== Education Provider: escalate (PO -> Senior IRM) creates a linked task'
select pg_temp.act_as(:po);
select pg_temp.check(public.record_task_context(p_university => 'd-uni') ->> 'kind' = 'university', 'provider context for Partnership Officer');
select pg_temp.check(exists (select 1 from public.record_task_people(p_university => 'd-uni') where kind = 'escalate' and id = :mgr::uuid), 'Senior IRM offered as escalation');
select public.create_record_task('escalation', null, null, 'Commission terms unclear', 'Provider asks for new rates', :mgr::uuid, 'High', public.company_today() + 1,
  'see email', 'Rates differ from the signed agreement', 'aaaaaaaa-0000-4000-8000-0000000000d1', p_university => 'd-uni') as t1 \gset
select pg_temp.check((select university_id = 'd-uni' and category = 'escalation' and assigned_to = :mgr::uuid from public.tasks where id = :'t1'), 'task linked to the provider');
select pg_temp.check(public.create_record_task('escalation', null, null, 'Commission terms unclear', null, :mgr::uuid, 'High', public.company_today() + 1,
  null, 'Rates differ from the signed agreement', 'aaaaaaaa-0000-4000-8000-0000000000d1', p_university => 'd-uni') = :'t1', 'retry: same task');
select pg_temp.act_as(:app);
select pg_temp.check(public.record_task_context(p_university => 'd-uni') is null, 'Application Team: no provider assign / escalate');

\echo '== University Partnership: activity, schedule, onboarded -> provider'
select pg_temp.act_as(:po);
select (public.save_university_partnership(null, '{"institution_name":"Epsilon College","country":"UK","city":"Leeds","contact_person":"Eva","email":"eva@eps.test","status":"in_discussion"}'::jsonb,
  'aaaaaaaa-0000-4000-8000-0000000000d2') ->> 'id') as up \gset
select public.save_university_partnership_extra(:'up', '1 College Road, Leeds', 'Undergraduate and PG recruitment');
select pg_temp.check((select address = '1 College Road, Leeds' and partnership_details like 'Undergraduate%' from public.university_partnerships where id = :'up'), 'address and partnership details saved');
select public.log_university_activity(:'up', 'meeting', 'Campus meeting with admissions', now() + interval '2 day', 'aaaaaaaa-0000-4000-8000-0000000000d3') as n1 \gset
select pg_temp.check(public.log_university_activity(:'up', 'meeting', 'Campus meeting with admissions', now() + interval '2 day', 'aaaaaaaa-0000-4000-8000-0000000000d3') = :n1, 'retry: one activity');
select public.log_university_activity(:'up', 'call', 'Called the international office');
select pg_temp.denied($q$select public.log_university_activity('$q$ || :'up' || $q$', 'follow_up', 'Chase', null)$q$, 'a follow-up needs a date', '%scheduled%');
select public.complete_university_activity(:n1, 'Agreed the pathway');
select pg_temp.check((select completed_at is not null and detail ->> 'outcome' = 'Agreed the pathway' from public.university_partnership_notes where id = :n1), 'activity completed with outcome');
select pg_temp.check(public.record_task_context(p_partnership => :'up'::uuid) ->> 'owner_id' = :po, 'assign / escalate on the partnership; Paul is the officer');
select public.save_university_partnership(:'up', '{"status":"onboarded"}'::jsonb, null);
select pg_temp.check((select u.name = 'Epsilon College' and u.country = 'United Kingdom' and u.city = 'Leeds' from public.university_partnerships x join public.universities u on u.id = x.university_id where x.id = :'up'),
  'onboarded: now an Education Provider with name, country and city');
select pg_temp.check((select count(*) from public.university_partnership_notes where partnership_id = :'up' and kind = 'provider_linked') = 1, 'history says so');
select public.save_university_partnership(:'up', '{"status":"onboarded","notes":"still onboarded"}'::jsonb, null);
select pg_temp.check((select count(*) from public.universities where name = 'Epsilon College') = 1, 'saving again creates no second provider');
select (public.save_university_partnership(null, '{"institution_name":"Delta University","country":"United Kingdom","status":"onboarded"}'::jsonb,
  'aaaaaaaa-0000-4000-8000-0000000000d4') ->> 'id') as up2 \gset
select pg_temp.check((select university_id = 'd-uni' from public.university_partnerships where id = :'up2'), 'same name + country: linked to the existing provider');
select pg_temp.check((select count(*) from public.universities where name = 'Delta University') = 1, '...no duplicate');

\echo '== Admin delete: providers and leads'
select pg_temp.act_as(:po);
select pg_temp.denied($q$select public.deletion_preview('provider', array['d-uni'])$q$, 'Partnership Officer cannot delete providers', '%Super Admin%');
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('provider', array['d-used']) -> 'items' -> 0 ->> 'eligible')::boolean is false, 'provider with applications is protected');
select pg_temp.check((public.deletion_preview('provider', array['d-uni']) -> 'items' -> 0 -> 'related' ->> 'Courses')::int = 1, 'preview lists its courses');
select pg_temp.check((public.deletion_preview('agency', array[gen_random_uuid()::text]) ->> 'kind') = 'agency', 'existing kinds still work');
select pg_temp.trusted();
insert into public.leads (id, reference, name, assigned_to, created_by) values ('dddddddd-0000-4000-8000-00000000ddd1', 'LD-D-1', 'Lena Lead', :mgr, :mgr);
select pg_temp.act_as(:mgr);
select pg_temp.check(public.record_task_context(p_lead => 'dddddddd-0000-4000-8000-00000000ddd1') ->> 'kind' = 'lead', 'Senior IRM: assign / escalate on a lead');
select pg_temp.denied($q$select public.deletion_preview('lead', array['dddddddd-0000-4000-8000-00000000ddd1'])$q$, 'Senior IRM cannot delete leads', '%Super Admin%');
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('lead', array['dddddddd-0000-4000-8000-00000000ddd1']) -> 'items' -> 0 ->> 'eligible')::boolean, 'Admin may delete the lead');
rollback;

\echo '== sidebar: item order inside a section (own row only)'
begin;
select pg_temp.act_as('d0000000-0000-4000-8000-0000000003e1');
select pg_temp.check((public.save_sidebar_items('client', 'students', array['applications', 'students', 'applications', 'bad path!']) -> '__items' -> 'client' -> 'students') = '["applications", "students"]'::jsonb, 'saved once each, invalid ids dropped');
select pg_temp.check((public.save_sidebar_items('client', 'students', array[]::text[]) -> '__items' -> 'client' -> 'students') is null, 'reset removes it');
select pg_temp.denied($q$select public.save_sidebar_items('Client!', 'x', array['a'])$q$, 'unknown navigation refused', '%Unknown navigation%');
rollback;
