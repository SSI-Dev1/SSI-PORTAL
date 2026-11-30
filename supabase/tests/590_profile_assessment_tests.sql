-- Final spec Stage E (0074): Profile Assessment — optional fields, activity, documents, move to Applications without duplicate students.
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
\set ag    '''d0000000-0000-4000-8000-00000000bbb1'''
\set none  '''d0000000-0000-4000-8000-00000000bbb2'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:ag, 'ag@e.test'), (:none, 'none@e.test');
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, modules) values
  ('e-ag', 'Echo Agency', 'ECHO', 'E', 'e@e.test', 'Active', true, '{students,applications,assessments,documents}');
insert into public.profiles (id, role, partner_id, full_name, status) values (:ag, 'partner_admin', 'e-ag', 'Echo Admin', 'active');
insert into public.profiles (id, role, full_name, status, permissions) values (:none, 'support_staff', 'No Access', 'active', '{tasks}');
insert into public.universities (id, name, country) values ('e-uni', 'Echo University', 'United Kingdom') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('e-crs', 'e-uni', 'MSc Echo', 'Postgraduate', 1, 'GBP', '{Jan 2027}') on conflict do nothing;
update public.profiles set permissions = null where id = :app;

\echo '== all fields optional'
select pg_temp.act_as(:app);
select (public.save_profile_assessment(null, '{}'::jsonb, 'eeeeeeee-0000-4000-8000-00000000e001') ->> 'id') as a0 \gset
select pg_temp.check((select status = 'Pending' and partner_id = 'direct' and student_id is null and course_id is null and reference like 'PA-%' from public.assessments where id = :'a0'),
  'an empty assessment is saved (Direct, no student, no course)');
select pg_temp.check((public.save_profile_assessment(null, '{}'::jsonb, 'eeeeeeee-0000-4000-8000-00000000e001') ->> 'id') = :'a0', 'retry: same assessment');
select (public.save_profile_assessment(null, '{"profile":{"firstName":"Ezra","lastName":"Echo","email":"Ezra@Echo.test","passportNo":"EP123","preferredCountries":["United Kingdom"],"unknownKey":"x"},"course_id":"e-crs","notes":"Strong profile"}'::jsonb,
  'eeeeeeee-0000-4000-8000-00000000e002') ->> 'id') as a1 \gset
select pg_temp.check((select profile ->> 'firstName' = 'Ezra' and not (profile ? 'unknownKey') and university_id = 'e-uni' from public.assessments where id = :'a1'), 'profile saved, unknown fields dropped, provider from the course');

\echo '== activity log'
select public.log_assessment_activity(:'a1', 'call', 'Discussed the course options', null, 'eeeeeeee-0000-4000-8000-00000000e003') as n1 \gset
select pg_temp.check(public.log_assessment_activity(:'a1', 'call', 'again', null, 'eeeeeeee-0000-4000-8000-00000000e003') = :n1, 'retry: one activity');
select pg_temp.act_as(:super);
update public.assessments set status = 'Eligible', notes = 'Meets entry' where id = :'a1';
select pg_temp.act_as(:app);
select pg_temp.check((select count(*) from public.assessment_activities where assessment_id = :'a1' and kind = 'status' and detail ->> 'to' = 'Eligible') = 1, 'status change in the history');

\echo '== document before the student exists'
select public.create_assessment_file(:'a1', 'Passport', 'Passport', null, 'passport.pdf', 100, 'application/pdf', 'eeeeeeee-0000-4000-8000-00000000e004') as f1 \gset
select pg_temp.check((:'f1'::jsonb ->> 'path') like 'assessment/%', 'stored under the assessment');
insert into storage.objects (bucket_id, name) values ('application-files', :'f1'::jsonb ->> 'path');
select public.finish_application_file((:'f1'::jsonb ->> 'id')::uuid);
select pg_temp.check((select count(*) from public.application_files where assessment_id = :'a1' and uploaded) = 1, 'staff see the assessment document');

\echo '== assign / escalate context'
select pg_temp.check(public.record_task_context(p_assessment => :'a1') ->> 'label' like '%Ezra Echo%', 'task label uses the profile name');

\echo '== move to Applications: student created once'
select pg_temp.denied($q$select public.move_assessment_to_student('$q$ || :'a0' || $q$')$q$, 'empty assessment cannot become a student', '%first name, last name and email%');
select public.move_assessment_to_student(:'a1') as m1 \gset
select pg_temp.check((:'m1'::jsonb ->> 'created')::boolean, 'student created');
select pg_temp.check((select first_name = 'Ezra' and email = 'ezra@echo.test' and passport_no = 'EP123' and partner_id = 'direct' from public.students where id = :'m1'::jsonb ->> 'student_id'), 'student has the profile');
select pg_temp.check((public.move_assessment_to_student(:'a1') ->> 'student_id') = :'m1'::jsonb ->> 'student_id', 'moving again: same student');
select (public.save_profile_assessment(null, '{"profile":{"firstName":"E","lastName":"Duplicate","email":"x@y.test","passportNo":"ep123"}}'::jsonb, null) ->> 'id') as a2 \gset
select pg_temp.check((public.move_assessment_to_student(:'a2') ->> 'student_id') = :'m1'::jsonb ->> 'student_id' and not (public.move_assessment_to_student(:'a2') ->> 'created')::boolean,
  'same passport (any case): linked to the existing student, no duplicate');
select pg_temp.check((select count(*) from public.students where upper(passport_no) = 'EP123') = 1, 'one student with that passport');
select pg_temp.trusted();
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values ('e-app', 'E-1', :'m1'::jsonb ->> 'student_id', 'direct', 'e-uni', 'e-crs', 'Jan 2027', 'Draft');
select pg_temp.act_as(:app);
select public.link_assessment_application(:'a1', 'e-app');
select pg_temp.check((select application_id = 'e-app' and moved_at is not null from public.assessments where id = :'a1'), 'assessment linked to the application (kept)');
select pg_temp.check((select application_id = 'e-app' from public.application_files where id = (:'f1'::jsonb ->> 'id')::uuid), 'its document is now an application document');
select pg_temp.denied($q$select public.link_assessment_application('$q$ || :'a0' || $q$', 'e-app')$q$, 'an application of another student is refused', '%not for the assessment%');

\echo '== agents: own organisation; no access for others'
select pg_temp.act_as(:ag);
select (public.save_profile_assessment(null, '{"profile":{"firstName":"Agent"},"partner_id":"direct"}'::jsonb, null) ->> 'id') as a3 \gset
select pg_temp.check((select partner_id = 'e-ag' from public.assessments where id = :'a3'), 'agent assessment belongs to the agent (partner_id ignored)');
select pg_temp.check(not public.can_access_assessment(:'a1'), 'agent cannot open SSI assessments');
select pg_temp.act_as(:none);
select pg_temp.denied($q$select public.save_profile_assessment(null, '{}'::jsonb, null)$q$, 'staff without Students / Assessments refused', '%access%');
rollback;
