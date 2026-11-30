-- 0078_application_report_feeds.sql — run after 0077_log_activity_stage_a.sql
-- (Supabase SQL Editor: Save this query as "0078_application_report_feeds")
--
-- Applications Portal report feeds, Stage B (Applications Portal specification, part B; 30 Nov 2026).
-- Priority / Alternative follow the existing application priority: "Other option" (code other) is Alternative,
-- everything else (Priority 1 or not set) is a Priority application. No classification is changed.
-- * Event feeds (credited to the employee who made the change, once per application through a dedupe key):
--   Application Submitted (Priority / Alternative), offer received (Priority / Alternative), Deposit Confirmed (first
--   move to Initial or Full Fee Paid), CAS Received, Visa Received (approval), Visa Rejected, Visa Resubmission (each
--   time). Sources: tracking changes of CRM and imported applications, and CRM status changes.
-- * Team-wide figures (every Application Team report shows the team's numbers): applications received (Priority /
--   Alternative), submissions pending (not submitted, nothing done yet), on hold / pending documents, escalations
--   resolved that day and escalations currently Not Resolved.
-- * Application Team report v2 with the specification's headings; earlier reports keep their frozen figures.
-- * Reminders (working days, 07:30 IST): Priority applications on hold / pending documents (Application Team) and
--   Not Resolved escalations (assignee and raiser), once a day until submitted / dropped / resolved; both also appear
--   in Mention Tomorrow's Work.
-- Safe to run more than once.

-- =============================================================== activity types
insert into public.work_activity_types (id, label, source, description, sort) values
  ('app_submitted_priority',     'Priority application submitted',    'crm', 'You marked a Priority application Application Submitted', 30),
  ('app_submitted_alternative',  'Alternative application submitted', 'crm', 'You marked an Alternative application Application Submitted', 31),
  ('offer_received_priority',    'Offer received (Priority)',         'crm', 'You recorded an offer on a Priority application', 32),
  ('offer_received_alternative', 'Offer received (Alternative)',      'crm', 'You recorded an offer on an Alternative application', 33),
  ('visa_received',              'Visa approval (Visa Received)',     'crm', 'You moved an application''s visa status to Visa Received', 34),
  ('visa_rejected',              'Visa rejection',                    'crm', 'You moved an application''s visa status to Visa Rejected', 35),
  ('visa_resubmission',          'Visa resubmission',                 'crm', 'You moved an application''s visa status to Visa Resubmission', 36)
on conflict (id) do update set label = excluded.label, source = excluded.source, description = excluded.description, sort = excluded.sort;

-- =============================================================== Priority / Alternative
create or replace function public.application_class(p_priority text)
returns text language sql immutable set search_path = '' as $$
  select case when p_priority = 'other' then 'alternative' else 'priority' end;
$$;

-- One feed event for one application ('a:<CRM id>' or 'p:<imported id>'), credited once (dedupe key per application,
-- or per change for repeatable events).
create or replace function public.record_application_feed(p_emp uuid, p_record text, p_event text, p_from text, p_to text, p_repeat text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare k text := split_part(p_record, ':', 1); rid text := substr(p_record, 3); cls text; sid text; partner text; app text; t text;
begin
  if p_emp is null then return; end if;
  if k = 'a' then
    select public.application_class(a.priority), a.student_id, a.partner_id, a.id into cls, sid, partner, app from public.applications a where a.id = rid;
  elsif k = 'p' then
    select public.application_class(p.priority), p.student_id, s.partner_id into cls, sid, partner
    from public.student_university_preferences p join public.students s on s.id = p.student_id where p.id = rid::uuid;
  end if;
  if sid is null then return; end if;
  t := case p_event when 'submitted' then 'app_submitted_' || cls when 'offer' then 'offer_received_' || cls else p_event end;
  perform public.record_work_activity(p_emp, t, 'feed-' || p_event || ':' || p_record || coalesce(':' || p_repeat, ''),
    case when app is not null then 'application' else 'student' end, coalesce(app, sid), app, sid, partner, p_from, p_to, 1, null,
    jsonb_build_object('application', p_record, 'class', cls));
end $$;
revoke all on function public.record_application_feed(uuid, text, text, text, text, text) from public, anon, authenticated;

-- Tracking changes (both kinds of application): the person who changed it.
create or replace function public.application_feed_from_tracking()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.field = 'stage' and new.new_value = 'submitted' and new.old_value is distinct from 'submitted' then
    perform public.record_application_feed(new.changed_by, new.record_id, 'submitted', new.old_value, new.new_value);
  elsif new.field = 'offer' and new.new_value in ('conditional', 'unconditional') and coalesce(new.old_value, '') not in ('conditional', 'unconditional') then
    perform public.record_application_feed(new.changed_by, new.record_id, 'offer', new.old_value, new.new_value);
  elsif new.field = 'fee' and new.new_value in ('initial_paid', 'full_paid') and coalesce(new.old_value, '') not in ('initial_paid', 'full_paid') then
    perform public.record_application_feed(new.changed_by, new.record_id, 'deposit_confirmed', new.old_value, new.new_value);
  elsif new.field = 'visa' and new.new_value = 'cas_received' then
    perform public.record_application_feed(new.changed_by, new.record_id, 'cas_received', new.old_value, new.new_value);
  elsif new.field = 'visa' and new.new_value = 'received' then
    perform public.record_application_feed(new.changed_by, new.record_id, 'visa_received', new.old_value, new.new_value);
  elsif new.field = 'visa' and new.new_value = 'rejected' then
    perform public.record_application_feed(new.changed_by, new.record_id, 'visa_rejected', new.old_value, new.new_value);
  elsif new.field = 'visa' and new.new_value = 'resubmission' then
    perform public.record_application_feed(new.changed_by, new.record_id, 'visa_resubmission', new.old_value, new.new_value, new.id::text);
  end if;
  return null;
end $$;
drop trigger if exists application_tracking_log_feed on public.application_tracking_log;
create trigger application_tracking_log_feed after insert on public.application_tracking_log
  for each row execute function public.application_feed_from_tracking();

-- CRM status changes: the same events, same keys (a CRM application counts once whichever way it was recorded).
create or replace function public.application_feed_from_status()
returns trigger language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_employee_id(); r text := 'a:' || new.id;
begin
  if new.status is not distinct from old.status or me is null then return null; end if;
  if new.status = 'Submitted' then perform public.record_application_feed(me, r, 'submitted', old.status, new.status);
  elsif new.status in ('Conditional Offer', 'Unconditional Offer') and old.status not in ('Conditional Offer', 'Unconditional Offer') then
    perform public.record_application_feed(me, r, 'offer', old.status, new.status);
  elsif new.status = 'Visa Granted' then perform public.record_application_feed(me, r, 'visa_received', old.status, new.status);
  elsif new.status = 'Visa Refused' then perform public.record_application_feed(me, r, 'visa_rejected', old.status, new.status);
  end if;
  return null;
end $$;
drop trigger if exists applications_feed_status on public.applications;
create trigger applications_feed_status after update of status on public.applications
  for each row execute function public.application_feed_from_status();

-- =============================================================== team-wide figures
-- "Nothing done yet": no tracking change, logged activity, task, message or document on the application.
create or replace function public.application_untouched(p_record text)
returns boolean language sql stable security definer set search_path = '' as $$
  select not exists (select 1 from public.application_tracking_log l where l.record_id = p_record)
     and not exists (select 1 from public.student_activities x where (case when p_record like 'a:%' then x.application_id = substr(p_record, 3) else x.preference_id::text = substr(p_record, 3) end))
     and not exists (select 1 from public.tasks t where (case when p_record like 'a:%' then t.application_id = substr(p_record, 3) else t.preference_id::text = substr(p_record, 3) end))
     and not exists (select 1 from public.application_messages m where (case when p_record like 'a:%' then m.application_id = substr(p_record, 3) else m.preference_id::text = substr(p_record, 3) end))
     and not exists (select 1 from public.application_files f where f.uploaded and (case when p_record like 'a:%' then f.application_id = substr(p_record, 3) else f.preference_id::text = substr(p_record, 3) end));
$$;
revoke all on function public.application_untouched(text) from public, anon, authenticated;

-- The two queues, one definition: on hold / pending documents (imported applications marked On Hold or Pending
-- Documents, not submitted) and submissions pending (not submitted, not dropped, not on hold, nothing done yet).
create or replace function public.application_queue()
returns table (record_id text, cls text, queue text)
language sql stable security definer set search_path = '' as $$
  select r.record_id, public.application_class(r.priority),
         case when r.source = 'sheet' and (r.stage = 'on_hold' or p.stage_code = 'pending') then 'hold' else 'sub_pending' end
  from public.application_records r
  left join public.student_university_preferences p on p.id = r.preference_id
  where not coalesce(r.submitted, false) and r.stage <> 'dropped'
    and ((r.source = 'sheet' and (r.stage = 'on_hold' or p.stage_code = 'pending')) or public.application_untouched(r.record_id));
$$;
revoke all on function public.application_queue() from public, anon, authenticated;

create or replace function public.report_pending_apps(p_emp uuid, p_key text, p_date date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare want text := case when p_key like '%\_alternative' then 'alternative' else 'priority' end; n bigint := 0;
begin
  if p_key like 'apps_received_%' then
    select (select count(*) from public.applications a where (a.applied_at at time zone 'Asia/Kolkata')::date = p_date and public.application_class(a.priority) = want)
         + (select count(*) from public.student_university_preferences p where p.application_id is null
              and (p.created_at at time zone 'Asia/Kolkata')::date = p_date and public.application_class(p.priority) = want) into n;
  elsif p_key like 'apps_sub_pending_%' then
    select count(*) into n from public.application_queue() q where q.queue = 'sub_pending' and q.cls = want;
  elsif p_key like 'apps_hold_%' then
    select count(*) into n from public.application_queue() q where q.queue = 'hold' and q.cls = want;
  elsif p_key = 'apps_escalations_resolved' then
    select count(*) into n from public.tasks t
    where t.category = 'escalation' and (t.application_id is not null or t.preference_id is not null)
      and t.escalation_outcome = 'resolved' and (t.escalation_outcome_at at time zone 'Asia/Kolkata')::date = p_date;
  elsif p_key = 'apps_escalations_not_resolved' then
    select count(*) into n from public.tasks t
    where t.category = 'escalation' and (t.application_id is not null or t.preference_id is not null)
      and t.escalation_outcome = 'not_resolved' and not t.done and t.status <> 'Cancelled';
  end if;
  return jsonb_build_object('kind', 'pending', 'value', n, 'team', true);
end $$;
revoke all on function public.report_pending_apps(uuid, text, date) from public, anon, authenticated;

alter table public.report_metric_sources drop constraint if exists report_metric_sources_pending_check;
alter table public.report_metric_sources add constraint report_metric_sources_pending_check check (pending = any (array[
  'agency_attempts', 'agency_not_connected', 'agency_followups', 'linkedin_pending', 'linkedin_followups', 'linkedin_not_responded',
  'hr_leave_pending', 'hr_attendance_pending', 'hr_documents_pending', 'lead_pending', 'lead_no_response', 'lead_tasks_pending',
  'apps_received_priority', 'apps_received_alternative', 'apps_sub_pending_priority', 'apps_sub_pending_alternative',
  'apps_hold_priority', 'apps_hold_alternative', 'apps_escalations_resolved', 'apps_escalations_not_resolved']));

create or replace function public.compute_report_metrics(p_emp uuid, p_template text, p_date date)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(s.field_key,
    case when s.kind = 'activity' then (
      select jsonb_build_object('value', coalesce(sum(a.quantity), 0), 'kind', 'activity', 'activity_ids', coalesce(jsonb_agg(a.id order by a.id), '[]'))
      from public.work_activities a
      where a.employee_id = p_emp and a.report_date = p_date and a.voided_at is null and a.activity_type = any (s.activity_types))
    when s.kind = 'pending' and s.pending like 'hr\_%' then public.report_pending_hr(p_emp, s.pending, p_date)
    when s.kind = 'pending' and s.pending like 'lead\_%' then public.report_pending_leads(p_emp, s.pending, p_date)
    when s.kind = 'pending' and s.pending like 'apps\_%' then public.report_pending_apps(p_emp, s.pending, p_date)
    when s.kind = 'pending' then public.report_pending(p_emp, s.pending, p_date)
    else (
      select jsonb_build_object('value', count(*), 'kind', 'workload', 'application_ids', coalesce(jsonb_agg(ap.id order by ap.id), '[]'))
      from public.applications ap
      where ap.assigned_to = p_emp and ap.status = any (public.workload_statuses(s.workload)))
    end), '{}')
  from public.report_metric_sources s
  where s.template_id = p_template;
$$;

-- =============================================================== Application Team report v2
insert into public.report_templates (id, version, name, sections) values
('application_team', 2, 'Application Team — Daily Work Report', $j$[
 {"id":"processing","title":"Application Processing","fields":[
   {"key":"ap_new_received","label":"New Applications Received (Priority · team)","type":"count"},
   {"key":"ap_alt_received","label":"Alternative Applications Received (team)","type":"count"},
   {"key":"ap_new_submitted","label":"New Applications Processed / Submitted","type":"count"},
   {"key":"ap_alt_submitted","label":"Alternative Applications Processed / Submitted","type":"count"},
   {"key":"ap_new_sub_pending","label":"New Applications Submissions Pending (team)","type":"count"},
   {"key":"ap_alt_sub_pending","label":"Alternative Applications Submissions Pending (team)","type":"count"},
   {"key":"ap_new_on_hold","label":"New Applications on Hold / Pending Documents (team)","type":"count"},
   {"key":"ap_alt_on_hold","label":"Alternative Applications on Hold / Pending Documents (team)","type":"count"}]},
 {"id":"offers","title":"Offer Follow-Ups & Escalations","fields":[
   {"key":"of_followups","label":"Offer Follow-Ups Completed","type":"count"},
   {"key":"of_new_offers","label":"New Offers Received","type":"count"},
   {"key":"of_alt_offers","label":"Alternative Offers Received","type":"count"},
   {"key":"of_admission_followups","label":"Admission Follow-Up","type":"count"},
   {"key":"of_escalations_resolved","label":"Escalation Resolved (team)","type":"count"},
   {"key":"of_escalations_not_resolved","label":"Escalation Not Resolved (team, active)","type":"count"}]},
 {"id":"visa","title":"Visa Processing Stage","fields":[
   {"key":"vs_deposits_confirmed","label":"Deposit Confirmed","type":"count"},
   {"key":"vs_cas_received","label":"CAS Received","type":"count"},
   {"key":"vs_visa_approvals","label":"Visa Approvals","type":"count"},
   {"key":"vs_visa_rejections","label":"Visa Rejections","type":"count"},
   {"key":"vs_visa_resubmissions","label":"Visa Resubmission","type":"count"}]}
]$j$::jsonb)
on conflict (id, version) do update set sections = excluded.sections, name = excluded.name;

-- Submitted reports keep their frozen figures; open reports use the v2 figures from now on.
delete from public.report_metric_sources where template_id = 'application_team';
insert into public.report_metric_sources (template_id, field_key, kind, activity_types, workload, pending) values
  ('application_team', 'ap_new_received',          'pending',  '{}', null, 'apps_received_priority'),
  ('application_team', 'ap_alt_received',          'pending',  '{}', null, 'apps_received_alternative'),
  ('application_team', 'ap_new_submitted',         'activity', '{app_submitted_priority}', null, null),
  ('application_team', 'ap_alt_submitted',         'activity', '{app_submitted_alternative}', null, null),
  ('application_team', 'ap_new_sub_pending',       'pending',  '{}', null, 'apps_sub_pending_priority'),
  ('application_team', 'ap_alt_sub_pending',       'pending',  '{}', null, 'apps_sub_pending_alternative'),
  ('application_team', 'ap_new_on_hold',           'pending',  '{}', null, 'apps_hold_priority'),
  ('application_team', 'ap_alt_on_hold',           'pending',  '{}', null, 'apps_hold_alternative'),
  ('application_team', 'of_followups',             'activity', '{offer_followup}', null, null),
  ('application_team', 'of_new_offers',            'activity', '{offer_received_priority}', null, null),
  ('application_team', 'of_alt_offers',            'activity', '{offer_received_alternative}', null, null),
  ('application_team', 'of_admission_followups',   'activity', '{admission_followup}', null, null),
  ('application_team', 'of_escalations_resolved',  'pending',  '{}', null, 'apps_escalations_resolved'),
  ('application_team', 'of_escalations_not_resolved', 'pending', '{}', null, 'apps_escalations_not_resolved'),
  ('application_team', 'vs_deposits_confirmed',    'activity', '{deposit_confirmed}', null, null),
  ('application_team', 'vs_cas_received',          'activity', '{cas_received}', null, null),
  ('application_team', 'vs_visa_approvals',        'activity', '{visa_received}', null, null),
  ('application_team', 'vs_visa_rejections',       'activity', '{visa_rejected}', null, null),
  ('application_team', 'vs_visa_resubmissions',    'activity', '{visa_resubmission}', null, null)
on conflict (template_id, field_key) do update set kind = excluded.kind, activity_types = excluded.activity_types, workload = excluded.workload, pending = excluded.pending;

-- =============================================================== reminders
create or replace function public.application_team_members()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select p.id from public.profiles p join public.employees e on e.id = p.id
  where p.status = 'active' and coalesce(e.employment_status, 'Active') <> 'Resigned'
    and (e.designation_id = 'application_team' or 'application_team' = any (coalesce(e.additional_designations, '{}')));
$$;
revoke all on function public.application_team_members() from public, anon, authenticated;

-- Every working day 07:30 IST, once a day per person.
create or replace function public.send_application_reminders()
returns integer language plpgsql security definer set search_path = '' as $$
declare today date := public.company_today(); day_start timestamptz := (public.company_today()::timestamp at time zone 'Asia/Kolkata');
        held bigint; who uuid; r record; n integer := 0;
begin
  -- Priority applications on hold / pending documents (until submitted or dropped).
  select count(*) into held from public.application_queue() q where q.queue = 'hold' and q.cls = 'priority';
  if held > 0 then
    for who in select * from public.application_team_members() loop
      if public.is_working_day(who, today)
         and not exists (select 1 from public.notifications where user_id = who and link = 'applications' and title like 'Pending documents%' and created_at >= day_start) then
        perform public.notify(array[who], 'task', 'Pending documents · ' || held || ' Priority application' || case when held = 1 then '' else 's' end,
          'On hold / pending documents and not submitted. Follow up until submitted or dropped.', 'applications');
        n := n + 1;
      end if;
    end loop;
  end if;
  -- Escalations marked Not Resolved before today: the person handling it and the person who raised it.
  for r in
    select t.id, t.title, t.assigned_to, t.assigned_by from public.tasks t
    where t.category = 'escalation' and t.escalation_outcome = 'not_resolved' and not t.done and t.status <> 'Cancelled'
      and t.escalation_outcome_at < day_start
  loop
    for who in select unnest(array_remove(array[r.assigned_to, r.assigned_by], null)) loop
      if public.is_working_day(who, today)
         and not exists (select 1 from public.notifications where user_id = who and link = 'work/assigned' and title = 'Escalation not resolved · ' || r.title and created_at >= day_start) then
        perform public.notify(array[who], 'task', 'Escalation not resolved · ' || r.title, 'Still open. Mark it Resolved when it is done.', 'work/assigned');
        n := n + 1;
      end if;
    end loop;
  end loop;
  return n;
end $$;
revoke all on function public.send_application_reminders() from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'ssi-application-reminders';
    perform cron.schedule('ssi-application-reminders', '0 2 * * *', 'select public.send_application_reminders()');
  end if;
end $$;

-- =============================================================== Mention Tomorrow's Work: triggered reminders
-- my_pending_work (0058) is kept as it is; its Tomorrow list gains the reminders that will fire on the next working day.
do $$ begin
  if exists (select 1 from pg_proc where proname = 'my_pending_work' and pronamespace = 'public'::regnamespace)
     and not exists (select 1 from pg_proc where proname = 'my_pending_work_base' and pronamespace = 'public'::regnamespace) then
    alter function public.my_pending_work(date) rename to my_pending_work_base;
  end if;
end $$;
revoke all on function public.my_pending_work_base(date) from public, anon, authenticated;

create or replace function public.my_pending_work(p_date date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb := public.my_pending_work_base(p_date); nd date; extra jsonb := '[]'; held bigint;
begin
  if res is null then return null; end if;
  nd := coalesce((res ->> 'next_day')::date, coalesce(p_date, public.company_today()) + 1);
  if exists (select 1 from public.application_team_members() m where m = auth.uid()) then
    select count(*) into held from public.application_queue() q where q.queue = 'hold' and q.cls = 'priority';
    if held > 0 then
      extra := extra || jsonb_build_array(jsonb_build_object('title', 'Reminder · Priority applications on hold / pending documents',
        'reference', held || ' application' || case when held = 1 then '' else 's' end, 'due_date', nd, 'due_time', null, 'note', 'Follow up until submitted or dropped'));
    end if;
  end if;
  extra := extra || coalesce((select jsonb_agg(jsonb_build_object('title', 'Reminder · Escalation not resolved: ' || t.title, 'reference', t.related,
                                                                   'due_date', nd, 'due_time', null, 'note', t.escalation_outcome_note) order by t.escalation_outcome_at)
                              from public.tasks t
                              where t.category = 'escalation' and t.escalation_outcome = 'not_resolved' and not t.done and t.status <> 'Cancelled'
                                and auth.uid() in (t.assigned_to, t.assigned_by)), '[]');
  return jsonb_set(res, '{tomorrow}', coalesce(res -> 'tomorrow', '[]') || extra);
end $$;
revoke all on function public.my_pending_work(date) from public, anon;
grant execute on function public.my_pending_work(date) to authenticated;

-- =============================================================== dashboards: CAS stages in the visa counts (0077 stages)
DO $do$
DECLARE f text; body text;
BEGIN
  FOREACH f IN ARRAY array['public.app_records_stats(jsonb)', 'public.student_dashboard(jsonb, int, int)'] LOOP
    SELECT pg_get_functiondef(f::regprocedure) INTO body;
    IF position('cas_received' in body) = 0 THEN
      body := replace(body, $q$jsonb_build_object('processing', count(*) filter (where r.visa = 'processing'),$q$,
        $q$jsonb_build_object('cas_waiting', count(*) filter (where r.visa = 'cas_waiting'), 'acceptance_waiting', count(*) filter (where r.visa = 'acceptance_waiting'),
      'cas_processing', count(*) filter (where r.visa = 'cas_processing'), 'cas_received', count(*) filter (where r.visa = 'cas_received'),
      'processing', count(*) filter (where r.visa = 'processing'),$q$);
      EXECUTE body;
    END IF;
  END LOOP;
END $do$;
