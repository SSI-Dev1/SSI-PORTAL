-- Students = unique students, Applications = individual applications (acceptance tests 1, 2, 4, 5).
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

\set app '''00000000-0000-0000-0000-0000000000f4'''

begin;
select pg_temp.act_as(:app);
select (public.student_dashboard('{}', 0, 1) ->> 'total_students')::int as s0, (public.application_dashboard('{}', 0, 1) ->> 'total')::int as a0,
       (public.application_dashboard('{"priority":"priority_1"}', 0, 1) ->> 'total')::int as p0, (public.application_dashboard('{"priority":"other"}', 0, 1) ->> 'total')::int as o0,
       (public.application_dashboard('{}', 0, 1) ->> 'students')::int as u0 \gset
select pg_temp.trusted();
insert into public.partners (id, name, code, contact_name, email, status) values ('cnt-a', 'Count Agency', 'CNTA', 'A', 'a@cnt.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values ('cnt-s1', 'cnt-a', 'Multi', 'Apps', 'multi@cnt.test');
insert into public.student_university_preferences (student_id, is_primary, priority_source, university_name, course_name, program_intake, country) values
  ('cnt-s1', true, '1', 'University A', 'MBA', 'Jan 2027', 'UK'),
  ('cnt-s1', false, '1', 'University B', 'MBA', 'Jan 2027', 'UK'),
  ('cnt-s1', false, null, 'University C', 'MBA', 'Jan 2027', 'UK');
select pg_temp.act_as(:app);
select pg_temp.check((public.student_dashboard('{}', 0, 1) ->> 'total_students')::int = :s0 + 1, 'Test 1: Students +1');
select pg_temp.check((public.application_dashboard('{}', 0, 1) ->> 'total')::int = :a0 + 3, 'Test 1: Applications +3');
select pg_temp.check((select count(*) from jsonb_array_elements(public.student_dashboard('{"search":"multi@cnt.test"}', 0, 50) -> 'rows') r) = 1
  and (select (r ->> 'applications')::int from jsonb_array_elements(public.student_dashboard('{"search":"multi@cnt.test"}', 0, 50) -> 'rows') r) = 3, 'Test 1: listed once, Applications column 3');
select pg_temp.check((select count(*) from jsonb_array_elements(public.application_dashboard('{"search":"multi@cnt.test"}', 0, 50) -> 'rows') r) = 3, 'Test 1: three application rows');
select pg_temp.check((public.application_dashboard('{"priority":"priority_1"}', 0, 1) ->> 'total')::int = :p0 + 2
  and (public.application_dashboard('{"priority":"other"}', 0, 1) ->> 'total')::int = :o0 + 1, 'Test 2: Priority 1 +2, Other +1');
select pg_temp.check((public.application_dashboard('{}', 0, 1) ->> 'students')::int = :u0 + 1, 'Test 4: unique students behind the applications +1');
select pg_temp.check((public.application_dashboard('{"search":"multi@cnt.test","priority":"other"}', 0, 1) ->> 'students')::int = 1
  and (public.application_dashboard('{"search":"multi@cnt.test","priority":"priority_1"}', 0, 1) ->> 'students')::int = 1, 'Test 4: unique students follow the priority filter');
select pg_temp.check((select sum(value::int) from jsonb_each_text(public.application_dashboard('{}', 0, 1) -> 'priority'))
  = (public.application_dashboard('{}', 0, 1) ->> 'total')::int, 'All Applications = Priority 1 + Other (+ not set)');
select pg_temp.check(jsonb_array_length(public.application_dashboard('{"search":"multi@cnt.test"}', 0, 5000) -> 'rows') = (public.application_dashboard('{"search":"multi@cnt.test"}', 0, 1) ->> 'total')::int,
  'Test 5: list / export rows = the count');
-- Same filters on both pages: Students lists the student once, Applications lists every matching application.
select pg_temp.check((public.application_dashboard('{"search":"multi@cnt.test","university":["University A","University B"],"country":["United Kingdom"]}', 0, 50) ->> 'total')::int = 2
  and (public.student_dashboard('{"search":"multi@cnt.test","university":["University A","University B"],"country":["United Kingdom"]}', 0, 50) ->> 'total_students')::int = 1,
  'one filter: 2 applications on Applications, 1 student on Students');
rollback;
\echo '680 OK'
