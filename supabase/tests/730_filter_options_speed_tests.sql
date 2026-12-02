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
\set at '''d0000000-0000-4000-8000-000000000fd1'''
\set q1 '''ffff1111-0000-4000-8000-000000000021'''
begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:at, 'fo@fo.test');
insert into public.profiles (id, role, full_name, status, permissions) values (:at, 'application_manager', 'Fay Options', 'active', '{students,applications}');
insert into public.partners (id, name, code, contact_name, email, status) values ('fo-a', 'FO Agency', 'FOAG', 'A', 'a@fo.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email, preferred_intake) values ('fo-s1', 'fo-a', 'Finn', 'Opt', 'finn@fo.test', 'Sep 2027');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country, application_status, application_portal) values
  (:q1, 'fo-s1', true, '1', 'Options University', 'MSc Filters', 'Jan 2027', 'UK', 'Application Submitted', 'Adventus');
select pg_temp.act_as(:at);
select public.application_filter_options() as fo \gset
select pg_temp.check((:'fo'::jsonb ->> 'universities')::jsonb ? 'Options University', 'universities listed');
select pg_temp.check((:'fo'::jsonb ->> 'programmes')::jsonb ? 'MSc Filters', 'programmes listed');
select pg_temp.check((:'fo'::jsonb ->> 'aggregators')::jsonb ? 'Adventus', 'aggregators listed');
select pg_temp.check((:'fo'::jsonb ->> 'intakes')::jsonb ? 'Jan 2027', 'intakes listed');
select pg_temp.check((:'fo'::jsonb ->> 'student_intakes')::jsonb ? 'Sep 2027', 'student intakes listed');
select pg_temp.check((:'fo'::jsonb ->> 'statuses')::jsonb ? 'Application Submitted', 'statuses listed');
select pg_temp.check(exists (select 1 from jsonb_array_elements(:'fo'::jsonb -> 'agents') a where a ->> 'id' = 'fo-a' and a ->> 'name' = 'FO Agency'), 'agents listed');
select pg_temp.check(:'fo'::jsonb ? 'countries' and :'fo'::jsonb ? 'priorities', 'all keys present');
reset role;
set local role anon;
select pg_temp.denied($$ select public.application_filter_options() $$, 'anon cannot read filter options');
rollback;
\echo '730 OK'
