-- Guided application workflow (0082): stage order, prompts, automatic Current Status, deferral, re-application.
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
\set w1 '''eeee2222-0000-4000-8000-000000000001'''
\set w2 '''eeee2222-0000-4000-8000-000000000002'''

create or replace function pg_temp.wf(rec text, act text, val text default null, note text default null, fu date default null, docs text default null)
returns void language sql as $$ select public.set_application_workflow(rec, act, val, note, fu, docs) $$;
create or replace function pg_temp.st(id uuid) returns text language sql as $$
  select concat_ws('|', coalesce(application_submitted, '-'), coalesce(stage_code, '-'), coalesce(offer_code, '-'), coalesce(fee_code, '-'),
                   coalesce(visa_code, '-'), coalesce(current_code, '-'), coalesce(refund_status, '-'), deferred::text)
  from public.student_university_preferences where id = $1 $$;

begin;
select pg_temp.trusted();
insert into public.partners (id, name, code, contact_name, email, status) values ('wf-a', 'WF Agency', 'WFAG', 'A', 'a@wf.test', 'Active');
insert into public.students (id, partner_id, first_name, last_name, email) values ('wf-s1', 'wf-a', 'Wanda', 'Flow', 'wanda@wf.test');
insert into public.student_university_preferences (id, student_id, is_primary, university_name, course_name, program_intake, country) values
  (:w1, 'wf-s1', true, 'Flow University', 'MBA', 'Jan 2027', 'UK'),
  (:w2, 'wf-s1', false, 'Second University', 'MSc', 'Jan 2027', 'UK');
select pg_temp.act_as(:app);
\set r1 '''p:eeee2222-0000-4000-8000-000000000001'''
\set r2 '''p:eeee2222-0000-4000-8000-000000000002'''

\echo '== stages open in order'
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'status', 'pending', null, current_date + 3, 'Passport')$q$, 'Stage 2 needs Stage 1', '%Submitted or Not Submitted first%');
select pg_temp.wf(:r1, 'submitted', 'no');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'status', 'offer_waiting')$q$, 'Offer Waiting only when submitted', '%submitted application%');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'status', 'pending', null, current_date + 3)$q$, 'Pending needs documents', '%pending documents%');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'status', 'pending', null, null, 'Passport')$q$, 'Pending needs follow-up date', '%follow-up%');
select pg_temp.wf(:r1, 'status', 'pending', null, public.company_today() + 3, 'Passport, IELTS');
select pg_temp.check((select pending_documents = 'Passport, IELTS' and follow_up_date = public.company_today() + 3 from public.student_university_preferences where id = :w1), 'Not Submitted → Pending: documents and follow-up kept');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'offer', 'unconditional')$q$, 'Stage 3 needs Offer Waiting', '%Offer Waiting first%');
select pg_temp.denied($q$select public.set_application_tracking('p:eeee2222-0000-4000-8000-000000000001', 'offer', 'conditional')$q$, 'server blocks direct offer too', '%Submitted before%');
select pg_temp.denied($q$select public.set_application_tracking('p:eeee2222-0000-4000-8000-000000000001', 'current', 'will_proceed')$q$, 'Current Status cannot be set by hand', '%automatically%');
select pg_temp.wf(:r1, 'submitted', 'yes');
select pg_temp.wf(:r1, 'status', 'offer_waiting');
select pg_temp.check(pg_temp.st(:w1) = 'Yes|submitted|waiting|-|-|offer_waiting|-|false', 'Submitted → Offer Waiting: current status Offer Waiting');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'fee', 'initial_paid')$q$, 'Stage 4 needs an offer', '%Conditional or Unconditional%');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'offer', 'conditional', null, current_date + 5)$q$, 'COL needs pending documents', '%pending documents%');
select pg_temp.wf(:r1, 'offer', 'conditional', null, public.company_today() + 5, 'Final transcript');
select pg_temp.check(pg_temp.st(:w1) = 'Yes|submitted|conditional|-|-|will_proceed|-|false'
  and (select offer_status_date = public.company_today() from public.student_university_preferences where id = :w1), 'COL: Offer Received & Will Proceed, offer date recorded');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'visa', 'cas_waiting')$q$, 'Stage 5 needs a deposit', '%deposit%');
select pg_temp.wf(:r1, 'fee', 'not_paid');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'visa', 'cas_waiting')$q$, 'Not Paid keeps Stage 5 closed', '%deposit%');
select pg_temp.wf(:r1, 'fee', 'initial_paid');
select pg_temp.wf(:r1, 'visa', 'cas_received');
select pg_temp.check(pg_temp.st(:w1) = 'Yes|submitted|conditional|initial_paid|cas_received|cas_received|-|false', 'visa stage becomes the Current Status');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'refund', 'yes')$q$, 'Refund only after a rejected visa', '%rejected visa%');
select pg_temp.wf(:r1, 'visa', 'rejected');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'refund', 'no')$q$, 'Refund No needs follow-up', '%follow-up%');
select pg_temp.wf(:r1, 'refund', 'no', 'University processing', public.company_today() + 7);
select pg_temp.check(pg_temp.st(:w1) like '%|rejected|visa_rejected|pending|false', 'refund pending with follow-up');
select pg_temp.wf(:r1, 'refund', 'yes');
select pg_temp.check(pg_temp.st(:w1) like '%|rejected|refund_completed|completed|false', 'Refund Completed');

\echo '== re-application: university change resets a rejected visa; intake change defers'
select pg_temp.wf(:r1, 'university', 'Other University');
select pg_temp.check(pg_temp.st(:w1) like '%|processing|visa_processing|-|false' and (select university_name from public.student_university_preferences where id = :w1) = 'Other University',
  'new university: Visa Processing again');
select pg_temp.wf(:r1, 'visa', 'rejected');
select pg_temp.wf(:r1, 'intake', 'Sep 2027');
select pg_temp.check(pg_temp.st(:w1) like '%|processing|deferred_with_offer|-|true' and (select deferred_intakes = '{Jan 2027}' from public.student_university_preferences where id = :w1),
  'intake change with an offer: Deferred With Offer, badge kept, old intake logged, visa back to processing');
select pg_temp.wf(:r1, 'visa', 'submitted');
select pg_temp.check(pg_temp.st(:w1) like '%|submitted|visa_submitted|-|true', 'Current Status moves on; Deferred badge stays');
select pg_temp.wf(:r1, 'hold', null, 'Student asked to pause', public.company_today() + 10);
select pg_temp.check(pg_temp.st(:w1) like '%|on_hold|%|on_hold_with_offer|%', 'hold with an offer');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000001', 'drop', null, 'no')$q$, 'drop needs a reason', '%reason%');
select pg_temp.wf(:r1, 'drop', null, 'Student chose another country');
select pg_temp.check(pg_temp.st(:w1) like '%|dropped|%|dropped_with_offer|%', 'drop with an offer');

\echo '== without an offer'
select pg_temp.wf(:r2, 'submitted', 'yes');
select pg_temp.wf(:r2, 'status', 'offer_waiting');
select pg_temp.wf(:r2, 'intake', 'May 2027');
select pg_temp.check(pg_temp.st(:w2) like '%|deferred_without_offer|-|true', 'intake change without an offer: Deferred Without Offer');
select pg_temp.denied($q$select pg_temp.wf('p:eeee2222-0000-4000-8000-000000000002', 'hold')$q$, 'hold needs a follow-up date', '%follow-up%');
select pg_temp.wf(:r2, 'hold', null, null, public.company_today() + 2);
select pg_temp.check(pg_temp.st(:w2) like '%|on_hold_without_offer|%', 'hold without an offer');
select pg_temp.wf(:r2, 'status', 'offer_waiting');
select pg_temp.wf(:r2, 'offer', 'rejected', 'Ineligible: grades below requirement');
select pg_temp.check(pg_temp.st(:w2) like '%|rejected|-|-|rejected|%', 'Offer Rejected / Ineligible with reason');
select pg_temp.wf(:r2, 'drop', null, 'No other option for the student');
select pg_temp.check(pg_temp.st(:w2) like '%|dropped_without_offer|%', 'drop without an offer');

\echo '== history, filters'
select pg_temp.check((select count(*) from public.application_activity(:r1) where title = 'Intake changed (deferred)' and from_value = 'Jan 2027') = 1
  and (select count(*) from public.application_activity(:r1) where title = 'Refund updated') = 2
  and (select count(*) from public.application_activity(:r1) where title = 'Follow-up date set') >= 3, 'every step in Log Activity');
select pg_temp.check((public.application_dashboard('{"deferred":"yes","search":"wanda@wf.test"}', 0, 10) ->> 'total')::int = 2, 'Deferred filter');
select pg_temp.denied($q$select pg_temp.wf('a:x', 'submitted', 'yes')$q$, 'CRM applications follow their status', '%CRM%');
rollback;
\echo '670 OK'
