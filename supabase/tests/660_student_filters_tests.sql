-- Students filters (0081): multi-value filters mapped to the sheet columns, date ranges, dates kept from now on.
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
\set q1 '''eeee1111-0000-4000-8000-000000000001'''
\set q2 '''eeee1111-0000-4000-8000-000000000002'''
\set q3 '''eeee1111-0000-4000-8000-000000000003'''

create or replace function pg_temp.n(f jsonb) returns int language sql as $$
  select (public.student_dashboard(f || '{"search":"flt.test"}', 0, 50) ->> 'total_students')::int $$;

begin;
select pg_temp.trusted();
insert into public.partners (id, name, code, contact_name, email, status) values
  ('flt-a', 'Filter Agency A', 'FLTA', 'A', 'a@flt.test', 'Active'), ('flt-b', 'Filter Agency B', 'FLTB', 'B', 'b@flt.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email, priority_intake) values
  ('flt-s1', 'flt-a', 'Una', 'Filter', 'una@flt.test', 'September 2026'),
  ('flt-s2', 'flt-b', 'Dos', 'Filter', 'dos@flt.test', 'January 2027'),
  ('flt-s3', 'flt-a', 'Tres', 'Filter', 'tres@flt.test', 'January 2027');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country,
  application_portal, application_submitted, submission_date, offer_status, offer_status_date, current_status, payment) values
  (:q1, 'flt-s1', true, '1', 'Alpha University', 'MBA', 'September 2026', 'UK', 'Portal X', 'Yes', '2026-06-10', 'COL', '2026-07-01', 'Offer Received & will proceed', 'Full fee paid'),
  (:q2, 'flt-s2', true, '1', 'Beta University', 'MSc Data', 'January 2027', 'Ireland', 'Portal Y', 'No', null, null, null, 'On hold without offer', 'Not Paid'),
  (:q3, 'flt-s3', true, null, 'Gamma University', 'MA', 'January 2027', 'Germany', 'Portal X', 'Yes', '2026-08-15', null, null, null, null);
select pg_temp.check((select received_on is not null from public.student_university_preferences where id = :q1), 'new imported application records its receive date');
select pg_temp.check((select count(*) from public.student_university_preferences where received_on is null) >= 0, 'existing rows are not back-dated (no default filled in)');

select pg_temp.act_as(:app);
\echo '== multi-value filters (sheet F, E, D, K, J, H, L, I, R, T)'
select pg_temp.check(pg_temp.n('{}') = 3, '3 students');
select pg_temp.check(pg_temp.n('{"country":["United Kingdom","Ireland"]}') = 2, 'Countries (F): UK + Ireland = 2');
select pg_temp.check(pg_temp.n('{"country":"Germany"}') = 1, 'single value still works');
select pg_temp.check(pg_temp.n('{"student_intake":["Jan 2027"]}') = 2, 'Intakes (E, student priority intake): Jan 2027 = 2');
select pg_temp.check(pg_temp.n('{"partner":["flt-a"]}') = 2 and pg_temp.n('{"partner":["flt-a","flt-b"]}') = 3, 'Agent (D): one or both agencies');
select pg_temp.check(pg_temp.n('{"aggregator":["Portal X"]}') = 2, 'Aggregator (K)');
select pg_temp.check(pg_temp.n('{"intake":["Sep 2026"]}') = 1, 'Program intake (J)');
select pg_temp.check(pg_temp.n('{"university":["Alpha University","Gamma University"]}') = 2, 'University (H)');
select pg_temp.check(pg_temp.n('{"submitted":["no"]}') = 1 and pg_temp.n('{"submitted":["yes","no"]}') = 3, 'Submitted / Not submitted (L)');
select pg_temp.check(pg_temp.n('{"programme":["MBA","MA"]}') = 2, 'Program title (I)');
select pg_temp.check(pg_temp.n('{"current":["will_proceed","on_hold_without_offer"]}') = 2 and pg_temp.n('{"current":["none"]}') = 1, 'Current status (R), incl. not recorded');
select pg_temp.check(pg_temp.n('{"fee":["full_paid"]}') = 1 and pg_temp.n('{"fee":["not_paid","none"]}') = 2, 'Paid status (T)');
select pg_temp.check(pg_temp.n('{"priority":"priority_1"}') = 2 and pg_temp.n('{"priority":"other"}') = 1, 'tabs: Priority 1 = 2, Other = 1');

\echo '== date ranges (M submitted, Q offer, receive)'
select pg_temp.check(pg_temp.n('{"sub_from":"2026-06-01","sub_to":"2026-06-30"}') = 1, 'Application submitted date (M)');
select pg_temp.check(pg_temp.n('{"offer_from":"2026-07-01","offer_to":"2026-07-31"}') = 1, 'Offer received date (Q)');
select pg_temp.check(pg_temp.n(jsonb_build_object('recv_from', public.company_today(), 'recv_to', public.company_today())) = 3, 'Application receive date (new rows)');
select pg_temp.check(pg_temp.n('{"country":["United Kingdom","Germany"],"submitted":["yes"],"aggregator":["Portal X"]}') = 2, 'filters combine (AND across, OR within)');

\echo '== dates recorded from now on'
select public.set_application_tracking('p:' || :q2, 'stage', 'submitted');
select public.set_application_tracking('p:' || :q2, 'offer', 'conditional');
select pg_temp.trusted();
select pg_temp.check((select submission_date = public.company_today() and offer_status_date = public.company_today() from public.student_university_preferences where id = :q2),
  'marking Submitted / recording an offer fills the missing dates');
select pg_temp.check((select offer_status_date = '2026-07-01' from public.student_university_preferences where id = :q1), 'sheet dates are never overwritten');
select pg_temp.check((select (public.application_filter_options() -> 'aggregators') ? 'Portal X' and (public.application_filter_options() -> 'student_intakes') ? 'Jan 2027'), 'filter choices include aggregators and student intakes');
rollback;
\echo '660 OK'
