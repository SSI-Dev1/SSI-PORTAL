-- 0092: Partnership Officer Daily Work Report counted as the specification describes. Synthetic rows only.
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

create or replace function pg_temp.m(k text) returns integer language plpgsql as $$
declare cur jsonb;
begin
  if current_user = 'authenticated' then cur := public.report_metrics('partnership_officer', public.company_today());
  else cur := public.compute_report_metrics('00000000-0000-0000-0000-0000000000f3', 'partnership_officer', public.company_today()); end if;
  return (cur -> k ->> 'value')::int;
end $$;

\set po      '''00000000-0000-0000-0000-0000000000f3'''

begin;
select pg_temp.trusted();
update public.employees set designation_id = 'partnership_officer' where id = :po;
update public.profiles set permissions = array_append(coalesce(permissions, public.role_default_permissions(role)), 'agency_outreach')
where id = :po and not ('agency_outreach' = any (coalesce(permissions, public.role_default_permissions(role))));
create temp table b as select f ->> 'key' k, pg_temp.m(f ->> 'key') v
  from public.report_templates t, jsonb_array_elements(t.sections) s, jsonb_array_elements(s -> 'fields') f
  where t.id = 'partnership_officer' and t.version = (select max(version) from public.report_templates where id = 'partnership_officer') and f ->> 'type' = 'count';
create or replace function pg_temp.d(key text) returns integer language sql as $$ select coalesce(pg_temp.m(key), 0) - coalesce((select v from b where k = key), 0) $$;
grant select on b to authenticated;

\echo '== template: the specification heads, in order'
select pg_temp.check((select string_agg(f ->> 'label', ' | ' order by so, fo)
  from public.report_templates t, jsonb_array_elements(t.sections) with ordinality s(x, so), jsonb_array_elements(x -> 'fields') with ordinality f(f, fo)
  where t.id = 'partnership_officer' and t.version = (select max(version) from public.report_templates where id = 'partnership_officer') and f ->> 'type' = 'count')
  = 'New Partner Connected | Pending (Not Recorded) | Follow-ups Attempted | Pending Follow-ups | Follow-ups / Calls Completed | Meetings Fixed | Visit Done | Proposals Sent | Partners Onboarded | MOU Signed | Closed'
 || ' | New University Contacted/Connected | Pending (Not Recorded) | Follow-ups Attempted | Pending Follow-ups | Follow-ups Completed | Meeting Fixed | Visit Done | Universities Onboarded | Training Scheduled'
 || ' | New Contacts Connected | Follow-ups | Positive Response | Closed | Pending Contacts | Not Responded | LinkedIn Follow-ups Due', 'Partner A–K, University A–I, LinkedIn A–G');

\echo '== 1. Partner Outreach'
select pg_temp.act_as(:po);
select (public.create_agency_prospect('{"company_name": "Nc Agency", "contact_status": "not_connected"}'::jsonb, gen_random_uuid()) ->> 'id') as nc \gset
select pg_temp.check(pg_temp.d('po_new_partners_contacted') = 0, 'A: added as Not connected is not a new partner connected');
select (public.create_agency_prospect('{"company_name": "Fresh Agency"}'::jsonb, gen_random_uuid()) ->> 'id') as fa \gset
select pg_temp.check(pg_temp.d('po_pending') = 1, 'B: a new agency with status Not recorded is Pending (Not Recorded)');
select public.agency_action(:'fa', 'contact_attempt', '{}'::jsonb, gen_random_uuid());
select pg_temp.check(pg_temp.d('po_followups_attempted') = 1 and pg_temp.d('po_pending') = 0, 'C: attempt +1; it is no longer Not recorded');
select public.set_agency_contact_status(:'fa', 'connected', null);
select pg_temp.check(pg_temp.d('po_followups_attempted') = 0 and pg_temp.d('po_new_partners_contacted') = 1,
  'C → A: Connected the same day takes the attempt off and counts New Partner Connected (after an attempt too)');
select public.agency_action(:'nc', 'contact_attempt', '{}'::jsonb, gen_random_uuid());
select pg_temp.check(pg_temp.d('po_followups_attempted') = 1, 'C: an attempt on any agency counts');
select public.agency_action(:'nc', 'call', '{}'::jsonb, gen_random_uuid());
select pg_temp.check(pg_temp.d('po_followups_attempted') = 0 and pg_temp.d('po_followup_calls') = 1, 'C / E: a call done after it takes the attempt off and counts as completed');
select public.agency_action(:'nc', 'contact_attempt', '{}'::jsonb, gen_random_uuid());
select pg_temp.trusted();
update public.agency_activities set at = at - interval '1 day' where prospect_id = :'nc' and kind = 'contact_attempt' and resolved_at is null;
update public.work_activities set report_date = report_date - 1 where activity_type = 'partner_attempt' and entity_id = :'nc'
  and split_part(dedupe_key, ':', 2)::bigint = (select id from public.agency_activities where prospect_id = :'nc' and kind = 'contact_attempt' and resolved_at is null);
select pg_temp.check(pg_temp.d('po_followups_attempted') = 0 and pg_temp.d('po_pending_followups') = 1, 'D: yesterday''s unresolved attempt is a pending follow-up today');
select pg_temp.act_as(:po);
select (public.agency_action(:'nc', 'schedule_meeting', jsonb_build_object('due_date', public.company_today(), 'due_time', '11:00', 'attendee', 'Owner'), gen_random_uuid()) ->> 'task_id') as mt \gset
select pg_temp.check(pg_temp.d('po_meetings_fixed') = 1 and pg_temp.d('po_pending_followups') = 2, 'F: meeting fixed; due today it is also pending');
select public.agency_action(:'nc', 'meeting', jsonb_build_object('task_id', :'mt', 'outcome', 'Held'), gen_random_uuid());
select pg_temp.check(pg_temp.d('po_visits_done') = 1 and pg_temp.d('po_pending_followups') = 1, 'G: the scheduled meeting completed as held is a Visit Done');
select public.agency_action(:'nc', 'follow_up_done', '{}'::jsonb, gen_random_uuid());
select pg_temp.check(pg_temp.d('po_pending_followups') = 0 and pg_temp.d('po_followup_calls') = 2, 'D: the follow-up done clears the carried attempt');

\echo '== Partners Onboarded once per agency; MOU Signed off when onboarded the same day'
select pg_temp.trusted();
insert into public.partners (id, name, code, contact_name, email, status) values ('po-r-p', 'Fresh Agency', 'FRSH', 'A', 'fresh@r.test', 'Active');
update public.agency_prospects set partner_id = 'po-r-p' where id = :'fa';
select public.record_work_activity(:po, 'mou_signed', 'mou-signed:test-1', 'agency', :'fa');
select public.record_work_activity(:po, 'mou_signed', 'mou-signed:test-2', 'agency', :'nc');
select pg_temp.check(pg_temp.d('po_mous_signed') = 2, 'J: MOU signed counts');
select public.record_work_activity(:po, 'partner_onboarded', 'partner:po-r-p', 'partner', 'po-r-p');
select public.record_work_activity(:po, 'partner_onboarded', 'agency-onboarded:' || :'fa', 'agency', :'fa');
select pg_temp.check(pg_temp.d('po_partners_onboarded') = 1 and pg_temp.d('po_mous_signed') = 1,
  'I: partner record + agency onboarding = one partner onboarded; J: that agency''s MOU is taken off');

\echo '== 2. University Partnership'
select pg_temp.act_as(:po);
select (public.save_university_partnership(null, '{"institution_name": "Report University", "country": "UK"}'::jsonb, gen_random_uuid()) ->> 'id') as up \gset
select pg_temp.check((select connection_status = 'not_recorded' from public.university_partnerships where id = :'up') and pg_temp.d('up_pending') = 1,
  'B: a new university starts Not recorded and is Pending (Not Recorded)');
select public.university_partnership_action(:'up', 'connection', null, null, 'not_connected');
select pg_temp.check(pg_temp.d('up_pending') = 0, 'B: Not connected is no longer Not recorded');
select public.university_partnership_action(:'up', 'call_attempt', 'No answer');
select pg_temp.check(pg_temp.d('up_followups_attempted') = 1 and pg_temp.d('up_new_universities_contacted') = 0, 'C: attempt +1; an attempt is not a connection');
select public.university_partnership_action(:'up', 'call_done', 'Spoke to the dean');
select pg_temp.check(pg_temp.d('up_followups_attempted') = 0 and pg_temp.d('up_new_universities_contacted') = 1 and pg_temp.d('up_followups') = 1,
  'C → A: connected the same day: attempt off, New University Connected +1, call done is a follow-up completed');
select public.university_partnership_action(:'up', 'connection', null, null, 'not_connected');
select public.university_partnership_action(:'up', 'connection', null, null, 'connected');
select pg_temp.check(pg_temp.d('up_new_universities_contacted') = 1, 'A: once per university');
select pg_temp.denied(format($q$select public.university_partnership_action(%L, 'meeting', null, now() + interval '1 day', 'phone')$q$, :'up'), 'meeting mode is Direct or Online', '%Direct or Online%');
select public.university_partnership_action(:'up', 'meeting', null, now() + interval '1 day', 'online');
select pg_temp.check(pg_temp.d('up_meetings_fixed') = 1 and (select detail ->> 'mode' = 'online' from public.university_partnership_notes where partnership_id = :'up' and kind = 'meeting'),
  'F: meeting scheduled (Online) is a meeting fixed');
select public.university_partnership_action(:'up', 'visit_done', 'Campus visit');
select pg_temp.check(pg_temp.d('up_visits_done') = 1, 'G: Log activity Visit done');
select (public.university_partnership_action(:'up', 'visit', null, now() + interval '2 hours') ->> 'id')::bigint as vis \gset
select public.complete_university_activity(:vis, 'Went well');
select pg_temp.check(pg_temp.d('up_visits_done') = 2, 'G: a scheduled visit completed is a visit done');
select (public.university_partnership_action(:'up', 'follow_up', null, now()) ->> 'id')::bigint as fu \gset
select pg_temp.check(pg_temp.d('up_pending_followups') = 1, 'D: a follow-up due today is pending');
select public.complete_university_activity(:fu, null);
select pg_temp.check(pg_temp.d('up_pending_followups') = 0 and pg_temp.d('up_followups') = 2, 'D / E: completed — off pending, +1 completed');
select public.university_partnership_action(:'up', 'training', null, now() + interval '3 days');
select pg_temp.check(pg_temp.d('up_training_sessions_fixed') = 1, 'I: training scheduled');

\echo '== 3. LinkedIn: Call done is a follow-up'
select (public.create_linkedin_prospect('{"name": "Call Person"}'::jsonb, gen_random_uuid()) ->> 'id') as lp \gset
select public.log_linkedin_activity(:'lp', 'call_done', 'Called', null, gen_random_uuid());
select pg_temp.check(pg_temp.d('li_followup_messages') = 1 and pg_temp.d('li_not_responded') = 1 and pg_temp.d('li_pending') = 0,
  'B: Call done counts as a follow-up; E → F: attempted, not connected');
select public.set_linkedin_contact_status(:'lp', 'connected', null, gen_random_uuid());
select pg_temp.check(pg_temp.d('li_not_responded') = 0 and pg_temp.d('li_new_connections') = 1, 'F: Connected is no longer Not responded; A +1');

rollback;
\echo '780 OK'
