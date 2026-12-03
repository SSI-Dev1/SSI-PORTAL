-- 0088_registrations_students_escalation_universities.sql — run after 0087_filter_options_speed.sql
-- (Supabase SQL Editor: Save this query as "0088_registrations_students_escalation_universities")
--
-- Requests of 3 Dec 2026:
-- A. Partner registrations can be permanently deleted by a Super Admin (same dry run, typed confirmation and audit
--    as the other record types). A registration already activated as a client is blocked: delete the client first.
-- B. Students list: each student's Priority 1 applications next to the total.
-- C. Escalation: an Application Executive can escalate to every Partner Success Officer under the same Senior IRM
--    (not only the one they report to). Everything else in the hierarchy is unchanged.
-- D. University Partnerships follow the process flow: connection status (Not connected / Connected), stages
--    Connected → Prospective → Contract Pending → University Onboarded → Closed, and one Log Activity with Add
--    follow-up, Follow-up done, Call attempt, Call done, Schedule work meeting / visit / training, General note,
--    Change stage and Change assigned officer. Every action is kept in the activity and stage history.
-- Safe to run more than once.

-- =============================================================== A. partner registration delete
DO $do$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'deletion_preview_v2' AND pronamespace = 'public'::regnamespace) THEN
    ALTER FUNCTION public.deletion_preview(text, text[]) RENAME TO deletion_preview_v2;
    ALTER FUNCTION public.delete_records(text, text[], text, boolean, uuid) RENAME TO delete_records_v2;
  END IF;
END $do$;
-- The renamed functions are only called through the new entry points below.
revoke all on function public.deletion_preview_v2(text, text[]) from public, anon, authenticated;
revoke all on function public.delete_records_v2(text, text[], text, boolean, uuid) from public, anon, authenticated;

create or replace function public.deletion_preview(p_kind text, p_ids text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare out jsonb := '[]'; i text; blockers text[]; related jsonb; kept jsonb; r record;
begin
  if p_kind <> 'partner_registration' then return public.deletion_preview_v2(p_kind, p_ids); end if;
  if not public.is_super_admin() then raise exception 'Only a Super Admin can permanently delete records'; end if;
  if coalesce(cardinality(p_ids), 0) = 0 then raise exception 'Select at least one record'; end if;
  if cardinality(p_ids) > 100 then raise exception 'Delete at most 100 records at a time'; end if;
  foreach i in array (select array_agg(distinct x) from unnest(p_ids) x) loop
    blockers := '{}';
    select g.*, o.name as partner_name into r from public.partner_registrations g left join public.partners o on o.id = g.partner_id where g.id::text = i;
    if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
    if r.partner_id is not null or r.status = 'activated' then
      blockers := blockers || format('Already activated as the client "%s". Delete the client in Clients & Branches first, or keep this registration.', coalesce(r.partner_name, r.company_name));
    end if;
    related := jsonb_build_object(
      'Form revisions', (select count(*) from public.partner_registration_revisions where registration_id = r.id),
      'Registration history', (select count(*) from public.partner_registration_events where registration_id = r.id),
      'Uploaded document records', (select count(*) from public.partner_registration_files where registration_id = r.id),
      'Agreements', (select count(*) from public.registration_agreements where registration_id = r.id),
      'Agreement files', (select count(*) from public.registration_agreement_files where registration_id = r.id));
    kept := jsonb_build_object('Agency records (unlinked)', (select count(*) from public.agency_prospects where registration_id = r.id));
    out := out || jsonb_build_object('id', i, 'exists', true, 'name', coalesce(r.company_name, r.reference), 'reference', r.reference, 'type', p_kind,
      'related', related, 'kept', kept, 'affected', 1 + coalesce((select sum(v::bigint) from jsonb_each_text(related) x(k, v)), 0),
      'blockers', to_jsonb(blockers), 'eligible', cardinality(blockers) = 0);
  end loop;
  return jsonb_build_object('kind', p_kind, 'items', out, 'count', jsonb_array_length(out),
    'eligible', (select count(*) from jsonb_array_elements(out) x where (x ->> 'eligible')::boolean),
    'confirm', case when jsonb_array_length(out) = 1 then out -> 0 ->> 'name' else 'DELETE ' || jsonb_array_length(out) end);
end $$;
revoke all on function public.deletion_preview(text, text[]) from public, anon;
grant execute on function public.deletion_preview(text, text[]) to authenticated;

create or replace function public.delete_records(p_kind text, p_ids text[], p_confirm text, p_include_logins boolean default false, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare pv jsonb; it jsonb; done jsonb := '[]'; skipped jsonb := '[]'; i text; me uuid := auth.uid();
begin
  if p_kind <> 'partner_registration' then return public.delete_records_v2(p_kind, p_ids, p_confirm, p_include_logins, p_request); end if;
  if not public.is_super_admin() then raise exception 'Only a Super Admin can permanently delete records'; end if;
  if not public.recent_sign_in(12) then
    raise exception 'REAUTH: For your security, sign out and sign in again before permanently deleting records (your last sign-in was more than 12 hours ago).';
  end if;
  if p_request is not null and exists (select 1 from public.audit_log where action = 'record_deleted' and changes ->> 'request' = p_request::text) then
    return jsonb_build_object('repeated', true, 'deleted', (select jsonb_agg(entity_id) from public.audit_log where action = 'record_deleted' and changes ->> 'request' = p_request::text), 'skipped', '[]'::jsonb);
  end if;
  pv := public.deletion_preview(p_kind, p_ids);
  if btrim(coalesce(p_confirm, '')) is distinct from btrim(pv ->> 'confirm') then
    raise exception 'CONFIRM: Type % exactly to confirm.', pv ->> 'confirm';
  end if;
  for it in select * from jsonb_array_elements(pv -> 'items') loop
    i := it ->> 'id';
    if not (it ->> 'eligible')::boolean then
      skipped := skipped || jsonb_build_object('id', i, 'name', it ->> 'name', 'reasons', it -> 'blockers');
      continue;
    end if;
    delete from public.partner_registrations where id::text = i;  -- revisions, events, files, agreements cascade; agencies keep the record unlinked
    insert into public.audit_log (actor_id, actor_role, action, entity, entity_id, partner_id, changes)
    values (me, 'super_admin', 'record_deleted', p_kind, i, null,
            jsonb_build_object('name', it ->> 'name', 'reference', it ->> 'reference', 'related', it -> 'related', 'kept', it -> 'kept', 'request', p_request));
    done := done || jsonb_build_object('id', i, 'name', it ->> 'name');
  end loop;
  return jsonb_build_object('deleted', done, 'skipped', skipped);
end $$;
revoke all on function public.delete_records(text, text[], text, boolean, uuid) from public, anon;
grant execute on function public.delete_records(text, text[], text, boolean, uuid) to authenticated;

-- =============================================================== B. Students list: Priority 1 next to the total
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.student_dashboard(jsonb, int, int)'::regprocedure) INTO body;
  IF position('p1_count' in body) = 0 THEN
    body := replace(body, $q$(select count(*) from allrec r where r.student_id = m.id) as app_count,$q$,
      $q$(select count(*) from allrec r where r.student_id = m.id) as app_count,
           (select count(*) from allrec r where r.student_id = m.id and r.priority = 'priority_1') as p1_count,$q$);
    body := replace(body, $q$'applications', p.app_count,$q$, $q$'applications', p.app_count, 'priority_1', p.p1_count,$q$);
    IF position('p1_count' in body) = 0 OR position($q$'priority_1', p.p1_count$q$ in body) = 0 THEN
      RAISE EXCEPTION 'student_dashboard was not patched as expected';
    END IF;
    EXECUTE body;
  END IF;
END $do$;

-- =============================================================== C. escalation: every PSO under the same Senior IRM
create or replace function public.escalation_chain()
returns table (id uuid, level integer)
language sql stable security definer set search_path = '' as $$
  with me as (select e.id, e.reporting_manager_id as mgr, e.designation_id, e.additional_designations from public.employees e where e.id = auth.uid()),
  up as (select m.reporting_manager_id as grand from public.employees m join me on m.id = me.mgr),
  app_exec as (select exists (select 1 from me where me.designation_id = 'application_team' or 'application_team' = any (coalesce(me.additional_designations, '{}'))) as v),
  c as (
    select me.mgr as id, 1 as level from me where me.mgr is not null
    union all
    -- Application Executive: every Partner Success Officer under the same Senior IRM (3 Dec 2026).
    select e.id, 1 from public.employees e, me, up, app_exec
    where app_exec.v and up.grand is not null and e.reporting_manager_id = up.grand
      and (e.designation_id = 'partner_success_officer' or 'partner_success_officer' = any (coalesce(e.additional_designations, '{}')))
    union all
    select e.id, 2 from public.employees e, me, up, app_exec
    where app_exec.v and up.grand is not null and e.reporting_manager_id = up.grand
      and (e.designation_id = 'partnership_officer' or 'partnership_officer' = any (coalesce(e.additional_designations, '{}')))
  )
  select c.id, min(c.level)::int from c
  join public.profiles p on p.id = c.id and p.status = 'active' and p.role = any (public.staff_roles())
  left join public.employees e on e.id = c.id
  where c.id <> auth.uid() and coalesce(e.employment_status, 'Active') <> 'Resigned'
  group by c.id;
$$;

-- =============================================================== D. University Partnerships process flow
alter table public.university_partnerships add column if not exists connection_status text not null default 'not_connected';
alter table public.university_partnerships drop constraint if exists university_partnerships_connection_check;
alter table public.university_partnerships add constraint university_partnerships_connection_check check (connection_status in ('not_connected', 'connected'));

alter table public.university_partnerships drop constraint if exists university_partnerships_status_check;
update public.university_partnerships set
  connection_status = case when status in ('contacted', 'in_discussion', 'meeting_fixed', 'agreement_sent', 'onboarded') then 'connected' else connection_status end,
  status = case status when 'prospect' then 'prospective' when 'contacted' then 'connected' when 'in_discussion' then 'connected'
                       when 'meeting_fixed' then 'connected' when 'agreement_sent' then 'contract_pending' else status end
where status in ('prospect', 'contacted', 'in_discussion', 'meeting_fixed', 'agreement_sent');
alter table public.university_partnerships alter column status set default 'prospective';
-- Anything that still writes a previous status (an older screen, an import) is mapped to the new stage.
create or replace function public.university_partnership_stage_words()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.status in ('contacted', 'in_discussion', 'meeting_fixed', 'agreement_sent') then new.connection_status := 'connected'; end if;
  new.status := case new.status when 'prospect' then 'prospective' when 'contacted' then 'connected' when 'in_discussion' then 'connected'
                                when 'meeting_fixed' then 'connected' when 'agreement_sent' then 'contract_pending' else new.status end;
  return new;
end $$;
drop trigger if exists university_partnerships_stage_words on public.university_partnerships;
create trigger university_partnerships_stage_words before insert or update of status on public.university_partnerships
  for each row execute function public.university_partnership_stage_words();
alter table public.university_partnerships add constraint university_partnerships_status_check
  check (status in ('connected', 'prospective', 'contract_pending', 'onboarded', 'closed'));

create or replace function public.save_university_partnership(p_id uuid, p jsonb, p_request uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; rid uuid := p_id; ref text; st text; cs text; em text; me uuid := public.my_employee_id(); nm text; old_status text; extra text;
begin
  if not public.agency_access() then raise exception 'Not allowed to manage university partnerships'; end if;
  nm := public.agency_clean(p, 'institution_name', 200);
  st := coalesce(nullif(p ->> 'status', ''), 'prospective');
  -- Older screens still send the previous statuses: map them to the new stages.
  st := case st when 'prospect' then 'prospective' when 'contacted' then 'connected' when 'in_discussion' then 'connected'
                when 'meeting_fixed' then 'connected' when 'agreement_sent' then 'contract_pending' else st end;
  if st not in ('connected', 'prospective', 'contract_pending', 'onboarded', 'closed') then raise exception 'Unknown stage'; end if;
  cs := nullif(p ->> 'connection_status', '');
  if cs is not null and cs not in ('not_connected', 'connected') then raise exception 'Unknown connection status'; end if;
  em := lower(public.agency_clean(p, 'email', 200));
  if em is not null and em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email address, or leave it empty'; end if;
  if nullif(p ->> 'university_id', '') is not null and not exists (select 1 from public.universities where id = p ->> 'university_id') then
    raise exception 'Unknown Education Provider';
  end if;
  extra := public.agency_clean(p, 'note', 4000);
  if rid is null then
    if p_request is null then raise exception 'A request id is required'; end if;
    select id into rid from public.university_partnerships where request_key = p_request;
    if rid is not null then return jsonb_build_object('id', rid, 'duplicate', true); end if;
    if nm is null or char_length(nm) < 2 then raise exception 'MISSING: Enter the university / institution name'; end if;
    loop
      ref := public.agency_ref('UP');
      exit when not exists (select 1 from public.university_partnerships where reference = ref);
    end loop;
    insert into public.university_partnerships (reference, institution_name, university_id, country, city, contact_person, designation, email, phone, website,
      status, connection_status, assigned_officer, follow_up_date, notes, created_by, updated_by, request_key)
    values (ref, nm, nullif(p ->> 'university_id', ''), public.agency_clean(p, 'country', 80), public.agency_clean(p, 'city', 80), public.agency_clean(p, 'contact_person', 120),
      public.agency_clean(p, 'designation', 120), em, public.agency_clean(p, 'phone', 40), public.agency_clean(p, 'website', 300), st,
      coalesce(cs, case when st = 'prospective' then 'not_connected' else 'connected' end),
      coalesce(case when public.agency_manager() then nullif(p ->> 'assigned_officer', '')::uuid end, auth.uid()),
      nullif(p ->> 'follow_up_date', '')::date, public.agency_clean(p, 'notes', 8000), auth.uid(), auth.uid(), p_request)
    returning id into rid;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author) values (rid, 'created', extra, jsonb_build_object('status', st), auth.uid());
    old_status := 'prospective';
  else
    select * into r from public.university_partnerships where id = rid for update;
    if r.id is null then raise exception 'Not found'; end if;
    old_status := r.status;
    update public.university_partnerships set
      institution_name = coalesce(case when p ? 'institution_name' then nm end, institution_name),
      university_id = case when p ? 'university_id' then nullif(p ->> 'university_id', '') else university_id end,
      country = case when p ? 'country' then public.agency_clean(p, 'country', 80) else country end,
      city = case when p ? 'city' then public.agency_clean(p, 'city', 80) else city end,
      contact_person = case when p ? 'contact_person' then public.agency_clean(p, 'contact_person', 120) else contact_person end,
      designation = case when p ? 'designation' then public.agency_clean(p, 'designation', 120) else designation end,
      email = case when p ? 'email' then em else email end,
      phone = case when p ? 'phone' then public.agency_clean(p, 'phone', 40) else phone end,
      website = case when p ? 'website' then public.agency_clean(p, 'website', 300) else website end,
      status = st,
      connection_status = coalesce(cs, connection_status),
      assigned_officer = case when p ? 'assigned_officer' and public.agency_manager() then nullif(p ->> 'assigned_officer', '')::uuid else assigned_officer end,
      follow_up_date = case when p ? 'follow_up_date' then nullif(p ->> 'follow_up_date', '')::date else follow_up_date end,
      notes = case when p ? 'notes' then public.agency_clean(p, 'notes', 8000) else notes end,
      updated_by = auth.uid(), updated_at = now()
    where id = rid;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author)
    values (rid, case when old_status <> st then 'status' else 'edited' end, extra, jsonb_build_object('from', old_status, 'to', st), auth.uid());
  end if;
  if st <> 'prospective' then perform public.record_work_activity(me, 'university_contact', 'up-contact:' || rid, 'university', rid::text); end if;
  if st = 'onboarded' then perform public.record_work_activity(me, 'university_onboarded', 'up-onboarded:' || rid, 'university', rid::text); end if;
  if st = 'closed' then perform public.record_work_activity(me, 'university_closed', 'up-closed:' || rid, 'university', rid::text); end if;
  return jsonb_build_object('id', rid, 'duplicate', false);
end $$;
revoke all on function public.save_university_partnership(uuid, jsonb, uuid) from public, anon;
grant execute on function public.save_university_partnership(uuid, jsonb, uuid) to authenticated;

-- One entry point for the Log Activity of the process flow. Scheduled actions need a date; Follow-up done closes the
-- earliest open follow-up; Call done marks the university Connected; stage and officer changes are kept as history.
create or replace function public.university_partnership_action(p_id uuid, p_action text, p_note text default null, p_scheduled timestamptz default null,
                                                                p_value text default null, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; nid bigint; me uuid := auth.uid(); emp uuid := public.my_employee_id(); n text := nullif(btrim(coalesce(p_note, '')), '');
        fu record; officer uuid; label text;
begin
  if not public.agency_access() then raise exception 'Not allowed to manage university partnerships'; end if;
  if coalesce(p_action, '') not in ('follow_up', 'follow_up_done', 'call_attempt', 'call_done', 'meeting', 'visit', 'training', 'note', 'stage', 'officer', 'connection') then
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
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, scheduled_at, request_key)
    values (p_id, p_action, n, jsonb_build_object('status', r.status), me, p_scheduled, p_request) returning id into nid;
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
    perform public.record_work_activity(emp, 'university_followup', 'up-fu:' || nid, 'university', p_id::text);
  elsif p_action in ('call_attempt', 'call_done', 'note') then
    if n is null and p_action = 'note' then raise exception 'Write the note'; end if;
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, request_key)
    values (p_id, p_action, n, jsonb_build_object('status', r.status), me, p_request) returning id into nid;
    if p_action = 'call_done' then
      update public.university_partnerships set connection_status = 'connected',
        status = case when status = 'prospective' then 'connected' else status end, updated_by = me, updated_at = now() where id = p_id;
      if r.status = 'prospective' then
        insert into public.university_partnership_notes (partnership_id, kind, detail, author) values (p_id, 'status', jsonb_build_object('from', r.status, 'to', 'connected'), me);
      end if;
    else
      update public.university_partnerships set updated_by = me, updated_at = now() where id = p_id;
    end if;
    if p_action in ('call_attempt', 'call_done') then
      perform public.record_work_activity(emp, 'university_contact', 'up-contact:' || p_id, 'university', p_id::text);
    end if;
  elsif p_action = 'connection' then
    if coalesce(p_value, '') not in ('not_connected', 'connected') then raise exception 'Choose Connected or Not connected'; end if;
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
    if p_value <> 'prospective' then perform public.record_work_activity(emp, 'university_contact', 'up-contact:' || p_id, 'university', p_id::text); end if;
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
