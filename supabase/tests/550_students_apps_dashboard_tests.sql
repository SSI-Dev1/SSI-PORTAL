-- Students and Applications dashboards (0070): one list (CRM + spreadsheet), tracking codes, counts, filters, priority, permissions.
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
\set pso   '''00000000-0000-0000-0000-0000000000f5'''
\set viewer '''d0000000-0000-4000-8000-0000000007a1'''
\set agent '''d0000000-0000-4000-8000-0000000007a2'''

begin;
select pg_temp.trusted();
\echo '== normalisers'
select pg_temp.check(public.norm_intake('september-2026') = 'Sep 2026' and public.norm_intake('Seotember 2026') = 'Sep 2026'
  and public.norm_intake('FEBRUARY-2027') = 'Feb 2027' and public.norm_intake('octobar 2026') = 'Oct 2026' and public.norm_intake('Jan 2027') = 'Jan 2027', 'intake spellings normalised');
select pg_temp.check(public.norm_intake('Rolling') = 'Rolling' and public.norm_intake('  ') is null, 'unparseable intake kept as written');
select pg_temp.check(public.norm_country('UK') = 'United Kingdom' and public.norm_country('Georgia') = 'Georgia', 'country names normalised');
select pg_temp.check(public.tracking_code('offer', 'UCOL') = 'unconditional' and public.tracking_code('offer', 'COL') = 'conditional'
  and public.tracking_code('offer', 'offer not received yet') = 'waiting' and public.tracking_code('offer', 'offer Rejected/ineligible') = 'rejected', 'offer codes from sheet text');
select pg_temp.check(public.tracking_code('current', 'Offer Received &will proceed') = 'will_proceed' and public.tracking_code('current', 'Deferred without offer') = 'deferred_without_offer'
  and public.tracking_code('current', 'On Hold with offer') = 'on_hold_with_offer' and public.tracking_code('current', 'dropped with offer') = 'dropped_with_offer'
  and public.tracking_code('current', 'Offer not received yet') = 'offer_waiting', 'current status codes');
select pg_temp.check(public.tracking_code('fee', 'Initital fee paid') = 'initial_paid' and public.tracking_code('fee', 'Full fee paid') = 'full_paid'
  and public.tracking_code('fee', 'Not Paid') = 'not_paid' and public.tracking_code('visa', 'Visa Received') = 'received' and public.tracking_code('offer', 'something else') is null, 'fee / visa codes; unknown text not guessed');
select pg_temp.check((select string_agg(code, ',' order by sort_order) from public.application_priorities) = 'priority_1,other', 'priorities from the source: Priority 1, Other option');

\echo '== fixtures: two agencies, 3 students (one with 2 applications, one with none), CRM + sheet applications'
insert into auth.users (id, email) values (:viewer, 'viewer@dash.test'), (:agent, 'agent@dash.test');
insert into public.profiles (id, role, full_name, status, permissions) values (:viewer, 'admin_staff', 'Vera Viewer', 'active', '{tasks,students_view}');
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled) values
  ('dash-a', 'Dash Agency A', 'DSHA', 'A', 'a@dash.test', 'Active', true), ('dash-b', 'Dash Agency B', 'DSHB', 'B', 'b@dash.test', 'Active', true);
insert into public.profiles (id, role, partner_id, full_name, status) values (:agent, 'partner_admin', 'dash-a', 'Agent A', 'active');
insert into public.universities (id, name, country) values ('dash-u', 'Dash University', 'United Kingdom') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('dash-c', 'dash-u', 'MSc Dash', 'Postgraduate', 1, 'GBP', '{Jan 2027}') on conflict do nothing;
insert into public.students (id, partner_id, first_name, last_name, email, phone, passport_no, preferred_countries, preferred_intake, created_at) values
  ('dash-s1', 'dash-a', 'Asha', 'Dash', 'asha@dash.test', '+91 1', 'P1DASH', '{United Kingdom}', 'Jan 2027', now() - interval '3 day'),
  ('dash-s2', 'dash-b', 'Bala', 'Dash', 'bala@dash.test', '+91 2', 'P2DASH', '{United Kingdom}', 'Sep 2026', now() - interval '2 day'),
  ('dash-s3', 'dash-a', 'Chitra', 'Dash', 'chitra@dash.test', '+91 3', 'P3DASH', '{Germany}', 'Sep 2026', now() - interval '1 day');
select pg_temp.check((select count(distinct student_no) = 3 and bool_and(student_no is not null) from public.students where id like 'dash-s%'), 'new students get a student number');
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status, applied_at) values
  ('dash-a1', 'DASH-1', 'dash-s1', 'dash-a', 'dash-u', 'dash-c', 'Jan 2027', 'Conditional Offer', '2026-10-01');
insert into public.student_university_preferences (id, student_id, is_primary, priority_source, university_name, course_name, program_intake, country,
  application_submitted, submission_date, application_status, offer_status, current_status, payment, visa_status) values
  ('dddddddd-0000-4000-8000-000000000001', 'dash-s1', true, '1', 'Sheet Uni One', 'MBA', 'september-2026', 'UK', 'Yes', '2026-06-01', 'Application Submitted', 'UCOL', 'Offer Received &will proceed', 'Initital fee paid', 'Visa Received'),
  ('dddddddd-0000-4000-8000-000000000002', 'dash-s2', true, '1', 'Sheet Uni Two', 'MSc Data', 'Jan 2027', 'UK', 'Yes', '2026-07-01', 'Plan Dropped', 'COL', 'dropped with offer', 'Not Paid', null),
  ('dddddddd-0000-4000-8000-000000000003', 'dash-s2', false, null, 'Sheet Uni Three', 'MSc AI', 'Jan 2027', 'Georgia', 'No', null, 'On Hold', 'offer not received yet', 'on hold without offer', null, null),
  -- linked to the CRM application: counted once, through dash-a1
  ('dddddddd-0000-4000-8000-000000000004', 'dash-s1', false, null, 'Dash University', 'MSc Dash', 'Jan 2027', 'UK', 'Yes', '2026-10-01', 'Application Submitted', 'COL', null, null, null);
update public.student_university_preferences set application_id = 'dash-a1' where id = 'dddddddd-0000-4000-8000-000000000004';
select pg_temp.check((select offer_code = 'unconditional' and current_code = 'will_proceed' and fee_code = 'initial_paid' and visa_code = 'received' and stage_code = 'submitted' and priority = 'priority_1'
  from public.student_university_preferences where id = 'dddddddd-0000-4000-8000-000000000001'), 'sheet row coded on import; original text kept');
select pg_temp.check((select priority = 'other' from public.student_university_preferences where id = 'dddddddd-0000-4000-8000-000000000003'), 'blank priority = Other option');

\echo '== one list: CRM + unlinked sheet rows, nothing counted twice'
select pg_temp.check((select count(*) from public.application_records where student_id like 'dash-s%') = 4, '4 applications (linked sheet row not duplicated)');
select pg_temp.check((select offer = 'conditional' and submitted and stage = 'submitted' and country = 'United Kingdom' and intake = 'Jan 2027'
  from public.application_records where record_id = 'a:dash-a1'), 'CRM application: offer and stage follow its status');
select pg_temp.check((select stage = 'dropped' from public.application_records where record_id = 'p:dddddddd-0000-4000-8000-000000000002'), 'Plan Dropped = dropped');
select pg_temp.check((select stage = 'on_hold' and not submitted from public.application_records where record_id = 'p:dddddddd-0000-4000-8000-000000000003'), 'On Hold, not submitted');

\echo '== application dashboard: counts across all agencies, filters, priority'
select public.application_dashboard('{"search":"dash.test"}'::jsonb, 0, 10) as d \gset
select pg_temp.check((:'d'::jsonb ->> 'total')::int = 4 and (:'d'::jsonb ->> 'students')::int = 2 and (:'d'::jsonb ->> 'submitted')::int = 3
  and (:'d'::jsonb ->> 'on_hold')::int = 1 and (:'d'::jsonb ->> 'dropped')::int = 1 and (:'d'::jsonb ->> 'pending')::int = 0, 'totals: 4 apps (both agencies), 3 submitted, 1 on hold, 1 dropped');
select pg_temp.check((:'d'::jsonb #>> '{offer,received}')::int = 3 and (:'d'::jsonb #>> '{offer,unconditional}')::int = 1 and (:'d'::jsonb #>> '{offer,waiting}')::int = 1
  and (:'d'::jsonb #>> '{fee,initial_paid}')::int = 1 and (:'d'::jsonb #>> '{visa,received}')::int = 1 and (:'d'::jsonb #>> '{current,will_proceed}')::int = 1, 'offer / fee / visa / current analytics');
select pg_temp.check((:'d'::jsonb #>> '{priority,priority_1}')::int = 2 and (:'d'::jsonb #>> '{priority,other}')::int = 1 and (:'d'::jsonb #>> '{priority,none}')::int = 1, 'priority distribution (CRM application not set)');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","priority":"priority_1"}', 0, 10) ->> 'total')::int = 2, 'priority filter changes the totals');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","priority":"priority_1"}', 0, 10) #>> '{priority,other}')::int = 1, '...and the distribution still shows every priority');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","country":"Georgia"}', 0, 10) ->> 'total')::int = 1, 'country filter');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","intake":"Sep 2026"}', 0, 10) ->> 'total')::int = 1, 'intake filter on normalised intake');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","partner":"dash-b"}', 0, 10) ->> 'total')::int = 2, 'agent filter');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","university":"Dash University","programme":"MSc Dash"}', 0, 10) ->> 'total')::int = 1, 'university + programme filter');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","status":"dropped"}', 0, 10) ->> 'total')::int = 1, 'status filter');
select pg_temp.check((public.application_dashboard('{"search":"dash.test","from":"2026-06-15","to":"2026-12-31"}', 0, 10) ->> 'total')::int = 2, 'application date range');
select pg_temp.check((public.application_dashboard('{"search":"P2DASH"}', 0, 10) ->> 'total')::int = 2, 'search by passport');
select pg_temp.check((select jsonb_array_length(public.application_dashboard('{"search":"dash.test"}', 1, 2) -> 'rows')) = 2, 'pagination');

\echo '== student dashboard: unique students'
select public.student_dashboard('{"search":"dash.test"}'::jsonb, 0, 10) as s \gset
select pg_temp.check((:'s'::jsonb ->> 'total_students')::int = 3, '3 students (one without applications), never one per application');
select pg_temp.check((:'s'::jsonb #>> '{stats,applications}')::int = 4 and (:'s'::jsonb #>> '{stats,submitted}')::int = 3, 'application cards count applications');
select pg_temp.check((select (r ->> 'applications')::int = 2 and r ->> 'offer' = 'unconditional' and r ->> 'partner_name' = 'Dash Agency A'
  from jsonb_array_elements(:'s'::jsonb -> 'rows') r where r ->> 'id' = 'dash-s1'), 'student row: 2 applications, Priority 1 application status shown');
select pg_temp.check((public.student_dashboard('{"search":"dash.test","submitted":"yes"}', 0, 10) ->> 'total_students')::int = 2, 'Application Submitted filter');
select pg_temp.check((public.student_dashboard('{"search":"dash.test","country":"Germany"}', 0, 10) ->> 'total_students')::int = 1, 'student without applications matched by destination');
select pg_temp.check((public.student_dashboard('{"search":"dash.test","priority":"other"}', 0, 10) ->> 'total_students')::int = 1, 'priority filter on students');

\echo '== tracking updates and permissions'
select pg_temp.act_as(:app);
-- 0082: the order is enforced (an offer needs a submitted application; a visa status needs a deposit).
select pg_temp.denied($q$select public.set_application_tracking('p:dddddddd-0000-4000-8000-000000000003', 'offer', 'conditional')$q$, 'no offer on a not-submitted application', '%Submitted before%');
select pg_temp.check((public.set_application_tracking('p:dddddddd-0000-4000-8000-000000000001', 'offer', 'conditional') ->> 'changed')::boolean, 'Applications team updates a sheet row');
select pg_temp.check(public.set_application_tracking('a:dash-a1', 'priority', 'priority_1') is not null, '...and a CRM application priority');
select pg_temp.denied($q$select public.set_application_tracking('a:dash-a1', 'visa', 'processing')$q$, 'no visa status before the deposit', '%deposit%');
select pg_temp.check(public.set_application_tracking('a:dash-a1', 'fee', 'initial_paid') is not null, '...its deposit');
select pg_temp.check(public.set_application_tracking('a:dash-a1', 'visa', 'processing') is not null, '...and its visa status');
select pg_temp.check(not (public.set_application_tracking('a:dash-a1', 'visa', 'processing') ->> 'changed')::boolean, 'repeat = no change, no second history row');
select pg_temp.denied($q$select public.set_application_tracking('a:dash-a1', 'visa', 'approved-ish')$q$, 'unknown value', '%Unknown value%');
select pg_temp.denied($q$select public.set_application_tracking('a:dash-a1', 'stage', 'dropped')$q$, 'CRM stage follows status', '%follows its status%');
select pg_temp.trusted();
select pg_temp.check((select offer_code = 'conditional' and offer_status = 'Conditional Offer' from public.student_university_preferences where id = 'dddddddd-0000-4000-8000-000000000001'), 'sheet row: code and text updated together');
select pg_temp.check((select count(*) from public.application_tracking_log where record_id in ('a:dash-a1', 'p:dddddddd-0000-4000-8000-000000000001')) = 4, '4 history rows');
select pg_temp.check((select visa = 'processing' and priority = 'priority_1' from public.application_records where record_id = 'a:dash-a1'), 'counts follow the update');
update public.student_university_preferences set current_status = 'Deferred with offer' where id = 'dddddddd-0000-4000-8000-000000000003';
select pg_temp.check((select current_code = 'deferred_with_offer' from public.student_university_preferences where id = 'dddddddd-0000-4000-8000-000000000003'), 'text change (re-import) recodes');

select pg_temp.act_as(:viewer);
select pg_temp.check((public.application_dashboard('{"search":"dash.test"}', 0, 10) ->> 'total')::int = 4, 'read-only Students (students_view) sees the dashboard');
select pg_temp.denied($q$select public.set_application_tracking('a:dash-a1', 'visa', 'received')$q$, 'read-only cannot update', '%permission%');
select pg_temp.act_as(:pso);
select pg_temp.check((public.student_dashboard('{"search":"dash.test"}', 0, 10) ->> 'total_students')::int = 3, 'Partner Success sees the students dashboard');
select pg_temp.act_as(:agent);
select pg_temp.check((public.application_dashboard('{}', 0, 50) ->> 'total')::int = 1, 'agent: only its own CRM application (no other agency, no internal sheet rows)');
select pg_temp.check((public.student_dashboard('{}', 0, 50) ->> 'total_students')::int = 2, 'agent: only its own 2 students');
select pg_temp.check((select bool_and(r ->> 'id' in ('dash-s1', 'dash-s3')) from jsonb_array_elements(public.student_dashboard('{}', 0, 50) -> 'rows') r), '...dash-s1 and dash-s3');
select pg_temp.denied($q$select public.set_application_tracking('a:dash-a1', 'visa', 'received')$q$, 'agent cannot update tracking', '%permission%');
select pg_temp.check((select count(*) from public.application_tracking_log) = 0, 'agent cannot read tracking history');
select pg_temp.denied($q$select public.save_application_priority('urgent', 'Urgent')$q$, 'only Super Admin edits priorities', '%Super Admin%');
select pg_temp.act_as(:super);
select public.save_application_priority('urgent', 'Urgent', 5, true);
select pg_temp.check((public.application_filter_options() -> 'priorities' -> 0 ->> 'code') = 'urgent', 'Super Admin adds a priority category');
select pg_temp.check((public.application_filter_options() -> 'countries') ? 'Georgia', 'filter options from the records');
rollback;
