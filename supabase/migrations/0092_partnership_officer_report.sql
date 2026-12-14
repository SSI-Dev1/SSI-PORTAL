-- 0092: Partnership Officer Daily Work Report — every figure counted as the CRM Reporting Specification
-- ("Partnership Officer Daily Work Report", 14 Dec 2026) describes it.
--
-- 1. Partner Outreach and Onboarding
--   A New Partner Connected  — the first time a new agency (added or moved to the Agency List) is Connected.
--                              Adding an agency as Not connected, or a contact attempt, no longer counts.
--   B Pending (Not Recorded) — the officer's agencies whose contact status is Not recorded.
--   C Follow-ups Attempted   — contact attempts made that day (any agency, new or existing) that were not
--                              resolved the same day. Connected, a call done or a completed follow-up resolves one.
--   D Pending Follow-ups     — open follow-ups / meetings / visits due on or before the day, plus earlier
--                              attempts still unresolved (an attempt moves here the next day until it is done).
--   E Follow-ups / Calls Completed, F Meetings Fixed, H Proposals Sent, K Closed — unchanged.
--   G Visit Done             — Visit done, or a scheduled meeting / visit recorded as held (task completed).
--   I Partners Onboarded     — normal onboarding and historical onboarding; one per agency.
--   J MOU Signed             — an MOU signed that day, unless the agency was onboarded the same day.
-- 2. University Partnership: status Not Recorded / Not Connected / Connected; A–I as for agencies, plus
--   Log activity "Visit done" and a Direct / Online meeting. Closed is not a head of this report any more.
-- 3. LinkedIn Outreach: Follow-ups also count "Call done"; Not responded = attempted and not Connected (this report only).
-- A new template version (old submitted reports keep theirs). Safe to run more than once.

-- =============================================================== activity types
insert into public.work_activity_types (id, label, source, description, sort) values
  ('partner_attempt', 'Partner follow-up attempt', 'crm', 'A contact / follow-up attempt logged on an agency. Counted under Follow-ups Attempted on the day unless the same day resolves it.', 52),
  ('university_attempt', 'University call / follow-up attempt', 'crm', 'A call or follow-up attempt logged on a university partnership.', 53),
  ('university_visit', 'University visit done', 'crm', 'Visit done on a university, or a scheduled visit / meeting recorded as held.', 53)
on conflict (id) do nothing;

-- Contact attempts already logged become report lines on the day they were made (history kept as it was).
insert into public.work_activities (employee_id, designation_id, activity_type, source, entity_type, entity_id, note, occurred_at, report_date, dedupe_key)
select e.id, e.designation_id, 'partner_attempt', 'crm', 'agency', a.prospect_id::text, a.note, a.at, (a.at at time zone 'Asia/Kolkata')::date, 'agency-attempt:' || a.id
from public.agency_activities a join public.employees e on e.id = a.actor
where a.kind = 'contact_attempt'
on conflict (dedupe_key) do nothing;

-- =============================================================== university status: Not Recorded
alter table public.university_partnerships drop constraint if exists university_partnerships_connection_check;
alter table public.university_partnerships add constraint university_partnerships_connection_check
  check (connection_status = any (array['not_recorded', 'not_connected', 'connected']));
alter table public.university_partnerships alter column connection_status set default 'not_recorded';

insert into public.work_activities (employee_id, designation_id, activity_type, source, entity_type, entity_id, note, occurred_at, report_date, dedupe_key)
select e.id, e.designation_id, 'university_attempt', 'crm', 'university', n.partnership_id::text, n.note, n.at, (n.at at time zone 'Asia/Kolkata')::date, 'up-attempt:' || n.id
from public.university_partnership_notes n join public.employees e on e.id = n.author
where n.kind = 'call_attempt'
on conflict (dedupe_key) do nothing;

-- New University Contacted/Connected: once per university, the first time it is Connected (any path).
-- Unresolved call attempts on it are resolved at the same moment.
create or replace function public.track_university_connected()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.connection_status = 'connected' and (tg_op = 'INSERT' or old.connection_status is distinct from 'connected') then
    perform public.record_work_activity(public.my_employee_id(), 'university_contact', 'up-contact:' || new.id, 'university', new.id::text);
    update public.university_partnership_notes set completed_at = now(), completed_by = auth.uid()
    where partnership_id = new.id and kind = 'call_attempt' and completed_at is null;
  end if;
  return new;
end $$;
drop trigger if exists university_partnerships_connected_work on public.university_partnerships;
create trigger university_partnerships_connected_work after insert or update of connection_status on public.university_partnerships
  for each row execute function public.track_university_connected();

-- =============================================================== function patches
do $$
declare src text; out text;
begin
  -- A. Agencies: New Partner Connected only on the first Connected of a new agency; Connected resolves open attempts.
  src := pg_get_functiondef('public.set_agency_contact_status(uuid, text, text)'::regprocedure);
  out := replace(src, 'fresh := case when reversal then false else public.agency_first_outreach(p_id) end;',
    'fresh := case when reversal then false else public.agency_first_outreach(p_id) end;
  -- 0092: New Partner Connected = a new agency (added / moved to the Agency List) Connected for the first time.
  fresh := not reversal and p_status = ''connected'' and a.first_connected_at is null and (a.source in (''manual'', ''linkedin'') or a.stage = ''new_prospect'');
  if p_status = ''connected'' and not reversal then
    update public.agency_activities set resolved_at = now() where prospect_id = p_id and kind = ''contact_attempt'' and resolved_at is null;
  end if;');
  if out = src and src !~ '0092: New Partner Connected' then raise exception '0092: set_agency_contact_status not patched'; end if;
  if src !~ '0092' then execute out; end if;

  src := pg_get_functiondef('public.create_agency_prospect(jsonb, uuid)'::regprocedure);
  out := replace(src, 'if st <> ''unknown'' then perform public.agency_work(public.my_employee_id(), ''partner_contact''',
                      'if st = ''connected'' then perform public.agency_work(public.my_employee_id(), ''partner_contact''');
  if out = src and src !~ 'if st = ''connected'' then perform public.agency_work' then raise exception '0092: create_agency_prospect not patched'; end if;
  if src !~ '0092' then execute out; end if;

  -- C / G. A contact attempt is a report line; a meeting recorded as held (completing the scheduled task) is a visit done.
  src := pg_get_functiondef('public.agency_action(uuid, text, jsonb, uuid)'::regprocedure);
  out := replace(src, 'null;   -- stays open; counted as an open attempt until resolved',
                      'perform public.agency_work(me, ''partner_attempt'', ''agency-attempt:'' || rid, p_id, note);   -- 0092: Follow-ups Attempted');
  out := replace(out, 'done := public.agency_complete_task(p_id, array[''meeting''], tid, rid, case when tid is null then public.company_today() end);',
                      'done := public.agency_complete_task(p_id, array[''meeting''], tid, rid, case when tid is null then public.company_today() end);
    if done is not null then perform public.agency_work(me, ''partner_visit'', ''agency-visit:'' || rid, p_id, note); end if;   -- 0092: Visit Done');
  if out !~ 'agency-attempt' or out !~ 'if done is not null then perform public.agency_work' then raise exception '0092: agency_action not patched'; end if;
  if src !~ '0092' then execute out; end if;

  -- I. Historical onboarding counts as Partners Onboarded for the officer who completes it (once per agency).
  src := pg_get_functiondef('public.complete_historical_onboarding(uuid, text, text, bigint, boolean, date, text, text, uuid)'::regprocedure);
  out := replace(src, 'perform set_config(''ssi.historical_reconciliation'', '''', true);',
    'perform set_config(''ssi.historical_reconciliation'', '''', true);
  if not already then perform public.agency_work(public.my_employee_id(), ''partner_onboarded'', ''agency-onboarded:'' || p_id, p_id, coalesce(a.company_name, a.reference)); end if;   -- 0092');
  if out = src and src !~ 'agency-onboarded' then raise exception '0092: complete_historical_onboarding not patched'; end if;
  if src !~ '0092' then execute out; end if;

  -- Universities: no "contacted" credit for an attempt, a stage or an edit — the trigger above counts the first Connected.
  src := pg_get_functiondef('public.save_university_partnership(uuid, jsonb, uuid)'::regprocedure);
  out := replace(src, 'if st <> ''prospective'' then perform public.record_work_activity(me, ''university_contact'', ''up-contact:'' || rid, ''university'', rid::text); end if;', '');
  out := replace(out, 'cs not in (''not_connected'', ''connected'')', 'cs not in (''not_recorded'', ''not_connected'', ''connected'')');
  out := replace(out, 'coalesce(cs, case when st = ''prospective'' then ''not_connected'' else ''connected'' end)', 'coalesce(cs, case when st = ''prospective'' then ''not_recorded'' else ''connected'' end)');
  if out ~ 'university_contact' or out !~ 'not_recorded'', ''not_connected' or out !~ 'then ''not_recorded'' else' then raise exception '0092: save_university_partnership not patched'; end if;
  if src !~ '0092' then execute out; end if;

  src := pg_get_functiondef('public.log_university_activity(uuid, text, text, timestamp with time zone, uuid)'::regprocedure);
  out := replace(src, 'perform public.record_work_activity(public.my_employee_id(), ''university_contact'', ''up-contact:'' || p_id, ''university'', p_id::text);', '');
  if out ~ 'university_contact' then raise exception '0092: log_university_activity not patched'; end if;
  if src !~ '0092' then execute out; end if;

  -- E / G. Completing a scheduled follow-up counts as a follow-up completed; a scheduled visit or meeting as a visit done.
  src := pg_get_functiondef('public.complete_university_activity(bigint, text)'::regprocedure);
  out := replace(src, 'where id = p_note_id;',
    'where id = p_note_id;
  if n.kind = ''follow_up'' then   -- 0092: Follow-ups Completed / Visit Done
    perform public.record_work_activity(public.my_employee_id(), ''university_followup'', ''up-fu-done:'' || n.id, ''university'', n.partnership_id::text);
    update public.university_partnership_notes set completed_at = now(), completed_by = auth.uid()
    where partnership_id = n.partnership_id and kind = ''call_attempt'' and completed_at is null;
  elsif n.kind in (''visit'', ''meeting'') then
    perform public.record_work_activity(public.my_employee_id(), ''university_visit'', ''up-visit:'' || n.id, ''university'', n.partnership_id::text);
  end if;
  update public.university_partnerships set follow_up_date = (select (min(x.scheduled_at) at time zone ''Asia/Kolkata'')::date from public.university_partnership_notes x
    where x.partnership_id = n.partnership_id and x.kind = ''follow_up'' and x.completed_at is null)
  where id = n.partnership_id and n.kind = ''follow_up'';');
  if out = src and src !~ 'up-fu-done' then raise exception '0092: complete_university_activity not patched'; end if;
  if src !~ '0092' then execute out; end if;

  -- A report keeps the figures of its own template version: a draft started on an older version saves without the new
  -- heads (and a head no longer in the template, e.g. University Closed, is not sent to the new version).
  src := pg_get_functiondef('public.save_daily_report(text, date, jsonb, jsonb, jsonb, boolean, timestamp with time zone, uuid)'::regprocedure);
  out := replace(src, 'v_details := public.compute_report_metrics(me, t.id, p_date);',
    'v_details := public.compute_report_metrics(me, t.id, p_date);
  v_details := (select coalesce(jsonb_object_agg(x.k, x.v), ''{}'') from jsonb_each(v_details) x(k, v)   -- 0092: only this version''s heads
                where exists (select 1 from jsonb_array_elements(t.sections) s, jsonb_array_elements(s -> ''fields'') f where f ->> ''key'' = x.k and f ->> ''type'' = ''count''));');
  if out = src and src !~ '0092' then raise exception '0092: save_daily_report not patched'; end if;
  if src !~ '0092' then execute out; end if;

  -- LinkedIn B. "Call done" counts like a follow-up done.
  src := pg_get_functiondef('public.log_linkedin_activity(uuid, text, text, date, uuid)'::regprocedure);
  out := replace(src, 'if p_kind not in (''follow_up'', ''note'', ''follow_up_date'')', 'if p_kind not in (''follow_up'', ''call_done'', ''note'', ''follow_up_date'')');
  out := replace(out, 'p_kind = ''follow_up''', 'p_kind in (''follow_up'', ''call_done'')');
  if out ~ 'p_kind = ''follow_up''' or out !~ 'call_done' then raise exception '0092: log_linkedin_activity not patched'; end if;
  if src !~ '0092' then execute out; end if;
end $$;

-- =============================================================== university Log Activity (process flow)
create or replace function public.university_partnership_action(p_id uuid, p_action text, p_note text default null, p_scheduled timestamptz default null,
                                                                p_value text default null, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; nid bigint; me uuid := auth.uid(); emp uuid := public.my_employee_id(); n text := nullif(btrim(coalesce(p_note, '')), '');
        fu record; officer uuid; label text;
begin
  if not public.agency_access() then raise exception 'Not allowed to manage university partnerships'; end if;
  if coalesce(p_action, '') not in ('follow_up', 'follow_up_done', 'call_attempt', 'call_done', 'meeting', 'visit', 'visit_done', 'training', 'note', 'stage', 'officer', 'connection') then
    raise exception 'Choose the activity';
  end if;
  if char_length(coalesce(n, '')) > 4000 then raise exception 'The note is too long (up to 4000 characters)'; end if;
  if p_request is not null then
    select id into nid from public.university_partnership_notes where request_key = p_request;
    if nid is not null then return jsonb_build_object('id', nid, 'duplicate', true); end if;
  end if;
  select * into r from public.university_partnerships where id = p_id for update;
  if r.id is null then raise exception 'Not found'; end if;

  if p_action in ('follow_up', 'meeting', 'visit', 'training') then
    if p_scheduled is null then raise exception 'Choose the date and time'; end if;
    if p_action = 'meeting' and nullif(p_value, '') is not null and p_value not in ('direct', 'online') then raise exception 'Choose Direct or Online'; end if;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, scheduled_at, request_key)
    values (p_id, p_action, n, jsonb_strip_nulls(jsonb_build_object('status', r.status, 'mode', case when p_action = 'meeting' then nullif(p_value, '') end)),
            me, p_scheduled, p_request) returning id into nid;
    if p_action = 'follow_up' then
      update public.university_partnerships set follow_up_date = (p_scheduled at time zone 'Asia/Kolkata')::date, updated_by = me, updated_at = now() where id = p_id;
    end if;
    if p_action = 'meeting' then perform public.record_work_activity(emp, 'university_meeting', 'up-meeting:' || p_id || ':' || nid, 'university', p_id::text); end if;
    if p_action = 'training' then perform public.record_work_activity(emp, 'university_training', 'up-training:' || p_id || ':' || nid, 'university', p_id::text); end if;
    if r.assigned_officer is not null and r.assigned_officer is distinct from me then
      label := case p_action when 'follow_up' then 'Follow-up' when 'meeting' then 'Work meeting' when 'visit' then 'Visit' else 'Training' end;
      perform public.notify(array[r.assigned_officer], 'partner', label || ' scheduled · ' || r.institution_name,
        concat_ws(' · ', r.reference, to_char(p_scheduled at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI'), 'by ' || (select full_name from public.profiles where id = me)),
        'university-partnerships?open=' || p_id);
    end if;
  elsif p_action = 'follow_up_done' then
    select * into fu from public.university_partnership_notes
    where partnership_id = p_id and kind = 'follow_up' and scheduled_at is not null and completed_at is null order by scheduled_at limit 1 for update;
    if fu.id is not null then
      update public.university_partnership_notes set completed_at = now(), completed_by = me, detail = detail || jsonb_build_object('outcome', n) where id = fu.id;
    end if;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, request_key)
    values (p_id, 'follow_up_done', n, jsonb_build_object('follow_up', fu.id), me, p_request) returning id into nid;
    update public.university_partnerships set follow_up_date = (select (min(x.scheduled_at) at time zone 'Asia/Kolkata')::date from public.university_partnership_notes x
        where x.partnership_id = p_id and x.kind = 'follow_up' and x.completed_at is null), updated_by = me, updated_at = now() where id = p_id;
    update public.university_partnership_notes set completed_at = now(), completed_by = me
    where partnership_id = p_id and kind = 'call_attempt' and completed_at is null;
    perform public.record_work_activity(emp, 'university_followup', 'up-fu:' || nid, 'university', p_id::text);
  elsif p_action in ('call_attempt', 'call_done', 'note', 'visit_done') then
    if n is null and p_action = 'note' then raise exception 'Write the note'; end if;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, request_key)
    values (p_id, p_action, n, jsonb_build_object('status', r.status), me, p_request) returning id into nid;
    if p_action = 'call_done' then
      update public.university_partnership_notes set completed_at = now(), completed_by = me
      where partnership_id = p_id and kind = 'call_attempt' and completed_at is null;
      update public.university_partnerships set connection_status = 'connected',
        status = case when status = 'prospective' then 'connected' else status end, updated_by = me, updated_at = now() where id = p_id;
      if r.status = 'prospective' then
        insert into public.university_partnership_notes (partnership_id, kind, detail, author) values (p_id, 'status', jsonb_build_object('from', r.status, 'to', 'connected'), me);
      end if;
      perform public.record_work_activity(emp, 'university_followup', 'up-fu:' || nid, 'university', p_id::text);
    else
      update public.university_partnerships set updated_by = me, updated_at = now() where id = p_id;
    end if;
    if p_action = 'call_attempt' then perform public.record_work_activity(emp, 'university_attempt', 'up-attempt:' || nid, 'university', p_id::text); end if;
    if p_action = 'visit_done' then perform public.record_work_activity(emp, 'university_visit', 'up-visit:' || nid, 'university', p_id::text); end if;
  elsif p_action = 'connection' then
    if coalesce(p_value, '') not in ('not_recorded', 'not_connected', 'connected') then raise exception 'Choose Connected, Not connected or Not recorded'; end if;
    update public.university_partnerships set connection_status = p_value,
      status = case when p_value = 'connected' and status = 'prospective' then 'connected' else status end, updated_by = me, updated_at = now() where id = p_id;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, request_key)
    values (p_id, 'connection', n, jsonb_build_object('from', r.connection_status, 'to', p_value), me, p_request) returning id into nid;
  elsif p_action = 'stage' then
    if coalesce(p_value, '') not in ('connected', 'prospective', 'contract_pending', 'onboarded', 'closed') then raise exception 'Choose the stage'; end if;
    if p_value = r.status then raise exception 'It is already at this stage'; end if;
    if p_value = 'onboarded' and r.university_id is null and nullif(btrim(coalesce(r.country, '')), '') is null then
      raise exception 'Enter the country (Edit) before marking it University Onboarded — it is added to Education Providers.';
    end if;
    if p_value = 'closed' and n is null then raise exception 'Write why it is not proceeding'; end if;
    update public.university_partnerships set status = p_value,
      connection_status = case when p_value in ('connected', 'contract_pending', 'onboarded') then 'connected' else connection_status end,
      updated_by = me, updated_at = now() where id = p_id;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, request_key)
    values (p_id, 'status', n, jsonb_build_object('from', r.status, 'to', p_value), me, p_request) returning id into nid;
    if p_value = 'onboarded' then perform public.record_work_activity(emp, 'university_onboarded', 'up-onboarded:' || p_id, 'university', p_id::text); end if;
    if p_value = 'closed' then perform public.record_work_activity(emp, 'university_closed', 'up-closed:' || p_id, 'university', p_id::text); end if;
  else -- officer
    if not public.agency_manager() then raise exception 'Only a manager can change the assigned officer'; end if;
    officer := nullif(p_value, '')::uuid;
    if officer is null or not exists (select 1 from public.profiles x where x.id = officer and x.status = 'active' and x.role = any (public.staff_roles())) then
      raise exception 'Choose an active staff member';
    end if;
    if officer = r.assigned_officer then raise exception 'Already assigned to this officer'; end if;
    update public.university_partnerships set assigned_officer = officer, updated_by = me, updated_at = now() where id = p_id;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, request_key)
    values (p_id, 'officer', n, jsonb_build_object('from', r.assigned_officer, 'to', officer), me, p_request) returning id into nid;
    if officer <> me then
      perform public.notify(array[officer], 'partner', 'University partnership assigned to you · ' || r.institution_name,
        concat_ws(' · ', r.reference, 'by ' || (select full_name from public.profiles where id = me)), 'university-partnerships?open=' || p_id);
    end if;
  end if;
  return jsonb_build_object('id', nid, 'duplicate', false);
end $$;
revoke all on function public.university_partnership_action(uuid, text, text, timestamptz, text, uuid) from public, anon;
grant execute on function public.university_partnership_action(uuid, text, text, timestamptz, text, uuid) to authenticated;

-- =============================================================== counting
-- Day-scoped heads that need more than "activities of this type on the day" (source kind stays 'activity', so
-- the figure reads as work done that day; the lines behind it are the activities themselves).
create or replace function public.report_activity_filtered(p_emp uuid, p_key text, p_date date)
returns jsonb language sql stable security definer set search_path = '' as $$
  with a as (
    select w.id, w.quantity from public.work_activities w
    where w.employee_id = p_emp and w.report_date = p_date and w.voided_at is null and (
      -- C: attempts made on the day and not resolved the same day.
      (p_key = 'agency_attempts_day' and w.activity_type = 'partner_attempt' and not exists (
        select 1 from public.agency_activities x where x.id = nullif(split_part(w.dedupe_key, ':', 2), '')::bigint
          and x.resolved_at is not null and (x.resolved_at at time zone 'Asia/Kolkata')::date <= p_date))
      or (p_key = 'uni_attempts_day' and w.activity_type = 'university_attempt' and not exists (
        select 1 from public.university_partnership_notes x where x.id = nullif(split_part(w.dedupe_key, ':', 2), '')::bigint
          and x.completed_at is not null and (x.completed_at at time zone 'Asia/Kolkata')::date <= p_date))
      -- I: one per agency (the partner record and the agency onboarding are the same partner).
      or (p_key = 'agency_onboarded_day' and w.activity_type = 'partner_onboarded' and w.id = (
        select min(y.id) from public.work_activities y
        where y.employee_id = p_emp and y.report_date = p_date and y.voided_at is null and y.activity_type = 'partner_onboarded'
          and coalesce((select ap.id::text from public.agency_prospects ap where y.entity_type = 'partner' and ap.partner_id = y.entity_id limit 1), y.entity_id)
            = coalesce((select ap.id::text from public.agency_prospects ap where w.entity_type = 'partner' and ap.partner_id = w.entity_id limit 1), w.entity_id)))
      -- J: MOU signed that day, unless the agency was onboarded the same day.
      or (p_key = 'agency_mou_day' and w.activity_type = 'mou_signed' and not exists (
        select 1 from public.work_activities o where o.activity_type = 'partner_onboarded' and o.report_date = p_date and o.voided_at is null
          and o.entity_id in (w.entity_id, (select ap.partner_id from public.agency_prospects ap where ap.id::text = w.entity_id)))))
  )
  select jsonb_build_object('value', coalesce(sum(quantity), 0), 'kind', 'activity', 'activity_ids', coalesce(jsonb_agg(id order by id), '[]')) from a;
$$;
revoke all on function public.report_activity_filtered(uuid, text, date) from public, anon;

create or replace function public.report_pending(p_emp uuid, p_key text, p_date date)
returns jsonb language sql stable security definer set search_path = '' as $$
  with ids as (
    select a.prospect_id::text as id from public.agency_activities a join public.agency_prospects p on p.id = a.prospect_id
      where p_key = 'agency_attempts' and a.kind = 'contact_attempt' and a.resolved_at is null and a.actor = p_emp
    union all
    -- B: Pending (Not Recorded).
    select p.id::text from public.agency_prospects p
      where p_key = 'agency_not_connected' and p.assigned_officer = p_emp and p.contact_status = 'unknown'
        and p.stage not in ('onboarded', 'closed', 'inactive')
    union all
    -- D: open follow-ups / meetings / visits due, and attempts from earlier days not resolved yet.
    select t.id::text from public.agency_tasks t
      where p_key = 'agency_followups' and t.status = 'open' and coalesce(t.assigned_to, t.created_by) = p_emp and t.due_date <= p_date
    union all
    select 'attempt:' || a.id from public.agency_activities a
      where p_key = 'agency_followups' and a.kind = 'contact_attempt' and a.actor = p_emp and a.resolved_at is null
        and (a.at at time zone 'Asia/Kolkata')::date < p_date
    union all
    select u.id::text from public.university_partnerships u
      where p_key = 'uni_not_recorded' and coalesce(u.assigned_officer, u.created_by) = p_emp and u.connection_status = 'not_recorded'
        and u.status not in ('onboarded', 'closed')
    union all
    select 'fu:' || n.id from public.university_partnership_notes n join public.university_partnerships u on u.id = n.partnership_id
      where p_key = 'uni_followups' and n.kind = 'follow_up' and n.completed_at is null and n.scheduled_at is not null
        and (n.scheduled_at at time zone 'Asia/Kolkata')::date <= p_date and coalesce(u.assigned_officer, n.author) = p_emp
    union all
    select 'attempt:' || n.id from public.university_partnership_notes n
      where p_key = 'uni_followups' and n.kind = 'call_attempt' and n.author = p_emp and n.completed_at is null
        and (n.at at time zone 'Asia/Kolkata')::date < p_date
    union all
    -- Pending contacts: not attempted yet (current stage Pending).
    select l.id::text from public.linkedin_prospects l
      where p_key = 'linkedin_pending' and l.assigned_to = p_emp and l.status <> 'converted' and l.pipeline_stage = 'pending'
    union all
    -- Not responded: attempted, no response yet (current stage).
    select l.id::text from public.linkedin_prospects l
      where p_key = 'linkedin_not_responded' and l.assigned_to = p_emp and l.status <> 'converted' and l.pipeline_stage = 'not_responded'
    union all
    -- Partnership Officer F (0092): attempted and not Connected yet.
    select l.id::text from public.linkedin_prospects l
      where p_key = 'linkedin_not_connected' and l.assigned_to = p_emp and l.status <> 'converted' and l.pipeline_stage = 'not_responded'
        and l.contact_status <> 'connected'
    union all
    select l.id::text from public.linkedin_prospects l
      where p_key = 'linkedin_followups' and l.assigned_to = p_emp and l.status <> 'converted' and l.pipeline_stage in ('pending', 'not_responded', 'positive')
        and l.next_follow_up is not null and l.next_follow_up <= p_date
  )
  select jsonb_build_object('value', count(*), 'kind', 'pending', 'pending', p_key, 'ids', coalesce(jsonb_agg(id), '[]')) from ids;
$$;

alter table public.report_metric_sources drop constraint if exists report_metric_sources_pending_check;
alter table public.report_metric_sources add constraint report_metric_sources_pending_check check (pending = any (array[
  'agency_attempts', 'agency_not_connected', 'agency_followups', 'linkedin_pending', 'linkedin_followups', 'linkedin_not_responded',
  'hr_leave_pending', 'hr_attendance_pending', 'hr_documents_pending', 'lead_pending', 'lead_no_response', 'lead_tasks_pending',
  'apps_received_priority', 'apps_received_alternative', 'apps_sub_pending_priority', 'apps_sub_pending_alternative',
  'apps_hold_priority', 'apps_hold_alternative', 'apps_escalations_resolved', 'apps_escalations_not_resolved',
  'uni_not_recorded', 'uni_followups', 'linkedin_not_connected',
  'agency_attempts_day', 'uni_attempts_day', 'agency_onboarded_day', 'agency_mou_day']));

create or replace function public.compute_report_metrics(p_emp uuid, p_template text, p_date date)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(s.field_key,
    case when s.kind = 'activity' and s.pending is not null then public.report_activity_filtered(p_emp, s.pending, p_date)
    when s.kind = 'activity' then (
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

-- =============================================================== template (the specification's heads, in its order)
insert into public.report_templates (id, version, name, sections)
select 'partnership_officer', (select max(version) + 1 from public.report_templates where id = 'partnership_officer'), 'Partnership Officer — Daily Work Report', $t$[
 {"id":"outreach","title":"Partner Outreach & Onboarding","fields":[
   {"key":"po_new_partners_contacted","type":"count","label":"New Partner Connected"},
   {"key":"po_pending","type":"count","label":"Pending (Not Recorded)"},
   {"key":"po_followups_attempted","type":"count","label":"Follow-ups Attempted"},
   {"key":"po_pending_followups","type":"count","label":"Pending Follow-ups"},
   {"key":"po_followup_calls","type":"count","label":"Follow-ups / Calls Completed"},
   {"key":"po_meetings_fixed","type":"count","label":"Meetings Fixed"},
   {"key":"po_visits_done","type":"count","label":"Visit Done"},
   {"key":"po_proposals_sent","type":"count","label":"Proposals Sent"},
   {"key":"po_partners_onboarded","type":"count","label":"Partners Onboarded"},
   {"key":"po_mous_signed","type":"count","label":"MOU Signed"},
   {"key":"po_closed","type":"count","label":"Closed"}]},
 {"id":"universities","title":"University Partnership","fields":[
   {"key":"up_new_universities_contacted","type":"count","label":"New University Contacted/Connected"},
   {"key":"up_pending","type":"count","label":"Pending (Not Recorded)"},
   {"key":"up_followups_attempted","type":"count","label":"Follow-ups Attempted"},
   {"key":"up_pending_followups","type":"count","label":"Pending Follow-ups"},
   {"key":"up_followups","type":"count","label":"Follow-ups Completed"},
   {"key":"up_meetings_fixed","type":"count","label":"Meeting Fixed"},
   {"key":"up_visits_done","type":"count","label":"Visit Done"},
   {"key":"up_partnerships_onboarded","type":"count","label":"Universities Onboarded"},
   {"key":"up_training_sessions_fixed","type":"count","label":"Training Scheduled"}]},
 {"id":"linkedin","title":"LinkedIn Outreach","fields":[
   {"key":"li_new_connections","type":"count","label":"New Contacts Connected"},
   {"key":"li_followup_messages","type":"count","label":"Follow-ups"},
   {"key":"li_positive_responses","type":"count","label":"Positive Response"},
   {"key":"li_closed","type":"count","label":"Closed"},
   {"key":"li_pending","type":"count","label":"Pending Contacts"},
   {"key":"li_not_responded","type":"count","label":"Not Responded"},
   {"key":"li_pending_followups","type":"count","label":"LinkedIn Follow-ups Due"}]},
 {"id":"summary","title":"Key Updates","fields":[
   {"key":"achievements","type":"text","label":"Today's Achievements"},
   {"key":"pending_followups","type":"text","label":"Pending Follow-ups"},
   {"key":"tomorrow_plan","type":"text","label":"Tomorrow's Plan"},
   {"key":"support_required","type":"text","label":"Support Required"}]}
]$t$::jsonb
where not exists (select 1 from public.report_templates t, jsonb_array_elements(t.sections) s, jsonb_array_elements(s -> 'fields') f
                  where t.id = 'partnership_officer' and f ->> 'key' = 'up_visits_done');

insert into public.report_metric_sources (template_id, field_key, kind, activity_types, workload, pending) values
  ('partnership_officer', 'po_new_partners_contacted', 'activity', '{partner_contact}', null, null),
  ('partnership_officer', 'po_pending', 'pending', '{}', null, 'agency_not_connected'),
  ('partnership_officer', 'po_followups_attempted', 'activity', '{partner_attempt}', null, 'agency_attempts_day'),
  ('partnership_officer', 'po_pending_followups', 'pending', '{}', null, 'agency_followups'),
  ('partnership_officer', 'po_followup_calls', 'activity', '{partner_call}', null, null),
  ('partnership_officer', 'po_meetings_fixed', 'activity', '{partner_meeting}', null, null),
  ('partnership_officer', 'po_visits_done', 'activity', '{partner_visit}', null, null),
  ('partnership_officer', 'po_proposals_sent', 'activity', '{proposal}', null, null),
  ('partnership_officer', 'po_partners_onboarded', 'activity', '{partner_onboarded}', null, 'agency_onboarded_day'),
  ('partnership_officer', 'po_mous_signed', 'activity', '{mou_signed}', null, 'agency_mou_day'),
  ('partnership_officer', 'po_closed', 'activity', '{partner_closed}', null, null),
  ('partnership_officer', 'up_new_universities_contacted', 'activity', '{university_contact}', null, null),
  ('partnership_officer', 'up_pending', 'pending', '{}', null, 'uni_not_recorded'),
  ('partnership_officer', 'up_followups_attempted', 'activity', '{university_attempt}', null, 'uni_attempts_day'),
  ('partnership_officer', 'up_pending_followups', 'pending', '{}', null, 'uni_followups'),
  ('partnership_officer', 'up_followups', 'activity', '{university_followup}', null, null),
  ('partnership_officer', 'up_meetings_fixed', 'activity', '{university_meeting}', null, null),
  ('partnership_officer', 'up_visits_done', 'activity', '{university_visit}', null, null),
  ('partnership_officer', 'up_partnerships_onboarded', 'activity', '{university_onboarded}', null, null),
  ('partnership_officer', 'up_training_sessions_fixed', 'activity', '{university_training}', null, null),
  ('partnership_officer', 'li_not_responded', 'pending', '{}', null, 'linkedin_not_connected')
on conflict (template_id, field_key) do update set kind = excluded.kind, activity_types = excluded.activity_types, workload = excluded.workload, pending = excluded.pending;
