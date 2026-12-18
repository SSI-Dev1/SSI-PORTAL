-- 0096: Daily Work Report figures — team heads for the Application Team, and every figure explains itself.
--
-- 1. Application Team: Visa Processing Stage (Deposit Confirmed, CAS Received, Visa Approvals, Visa Rejections, Visa
--    Resubmission) and New / Alternative Offers Received are team figures: whoever in the team records the change, it
--    counts once on every team member's report (each application event is recorded once). Clicking the figure lists
--    the applications, the change and who recorded it.
-- 2. "Submissions Pending" and "On Hold / Pending Documents" opened an empty list: report_queue_details failed with
--    'column reference "cls" is ambiguous'. Fixed.
-- 3. Partnership figures that are open counters (Pending, Pending Follow-ups, Follow-ups Attempted from earlier days,
--    University Pending / Pending Follow-ups, LinkedIn Pending Contacts / Not Responded / Follow-ups Due) now list the
--    agencies, universities and prospects behind them, with the reason and a link — on your own report, or an
--    employee's report you may view.
-- Safe to run more than once.

-- =============================================================== 1. team figures
alter table public.report_metric_sources drop constraint if exists report_metric_sources_pending_check;
alter table public.report_metric_sources add constraint report_metric_sources_pending_check check (pending = any (array[
  'agency_attempts', 'agency_not_connected', 'agency_followups', 'linkedin_pending', 'linkedin_followups', 'linkedin_not_responded',
  'hr_leave_pending', 'hr_attendance_pending', 'hr_documents_pending', 'lead_pending', 'lead_no_response', 'lead_tasks_pending',
  'apps_received_priority', 'apps_received_alternative', 'apps_sub_pending_priority', 'apps_sub_pending_alternative',
  'apps_hold_priority', 'apps_hold_alternative', 'apps_escalations_resolved', 'apps_escalations_not_resolved',
  'uni_not_recorded', 'uni_followups', 'linkedin_not_connected',
  'agency_attempts_day', 'uni_attempts_day', 'agency_onboarded_day', 'agency_mou_day',
  'team_activity']));

create or replace function public.compute_report_metrics(p_emp uuid, p_template text, p_date date)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(s.field_key,
    case when s.kind = 'activity' and s.pending = 'team_activity' then (
      -- 0096: team figure — the work of anyone on the team that day.
      select jsonb_build_object('value', coalesce(sum(a.quantity), 0), 'kind', 'activity', 'team', true, 'activity_ids', coalesce(jsonb_agg(a.id order by a.id), '[]'))
      from public.work_activities a
      where a.report_date = p_date and a.voided_at is null and a.activity_type = any (s.activity_types))
    when s.kind = 'activity' and s.pending is not null then public.report_activity_filtered(p_emp, s.pending, p_date)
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

update public.report_metric_sources set pending = 'team_activity'
where template_id = 'application_team' and field_key in ('of_new_offers', 'of_alt_offers', 'vs_deposits_confirmed', 'vs_cas_received',
                                                        'vs_visa_approvals', 'vs_visa_rejections', 'vs_visa_resubmissions');

-- Labels say "(team)" like the other team heads (a new template version; submitted reports keep theirs).
insert into public.report_templates (id, version, name, sections)
select t.id, t.version + 1, t.name,
  (select jsonb_agg(jsonb_set(sec, '{fields}', (select jsonb_agg(case
       when f ->> 'key' in ('of_new_offers', 'of_alt_offers', 'vs_deposits_confirmed', 'vs_cas_received', 'vs_visa_approvals', 'vs_visa_rejections', 'vs_visa_resubmissions')
            and f ->> 'label' not like '%(team)%'
       then jsonb_set(f, '{label}', to_jsonb((f ->> 'label') || ' (team)')) else f end order by fo)
     from jsonb_array_elements(sec -> 'fields') with ordinality as x(f, fo))) order by so)
   from jsonb_array_elements(t.sections) with ordinality as y(sec, so))
from public.report_templates t
where t.id = 'application_team' and t.version = (select max(version) from public.report_templates where id = 'application_team')
  and exists (select 1 from jsonb_array_elements(t.sections) s, jsonb_array_elements(s -> 'fields') f
              where f ->> 'key' = 'vs_cas_received' and f ->> 'label' not like '%(team)%');

-- Who may see the lines behind a team figure: anyone whose report template has it.
create or replace function public.team_activity_visible(p_type text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.report_metric_sources ms
    join public.designations d on d.report_template = ms.template_id
    join public.employees e on e.id = auth.uid() and d.id = any (array[e.designation_id] || coalesce(e.additional_designations, '{}'))
    where ms.pending = 'team_activity' and p_type = any (ms.activity_types));
$$;
revoke all on function public.team_activity_visible(text) from public, anon;
grant execute on function public.team_activity_visible(text) to authenticated;

-- The lines behind a figure (0085) also say who recorded them (team figures list everyone's work).
drop function if exists public.report_activity_details(bigint[]);
create or replace function public.report_activity_details(p_ids bigint[])
returns table (activity_id bigint, occurred_at timestamptz, what text, why text, source text, student_id text, student text, student_no bigint,
               application text, from_value text, to_value text, note text, quantity integer, voided boolean,
               record_kind text, record_name text, link text, done_by text)
language sql stable security definer set search_path = '' as $$
  select a.id, a.occurred_at, coalesce(t.label, a.activity_type), t.description, a.source, s.id,
         nullif(btrim(s.first_name || ' ' || s.last_name), ''), s.student_no,
         coalesce(ap.ref || coalesce(' · ' || u.name, ''),
                  case when p.id is not null then coalesce(pu.name, p.university_name) || coalesce(' · ' || p.course_name, '')
                                                   || coalesce(' · via ' || nullif(btrim(p.application_portal), ''), '') end,
                  case when a.entity_type = 'task' then (select x.related from public.tasks x where x.id = a.entity_id) end),
         public.report_value_label(a.activity_type, a.from_status), public.report_value_label(a.activity_type, a.to_status),
         a.note, a.quantity, a.voided_at is not null,
         case a.entity_type when 'agency' then 'Agency' when 'linkedin' then 'LinkedIn prospect' when 'lead' then 'Lead' when 'student' then 'Student'
                            when 'application' then 'Application' when 'partner' then 'Partner' when 'client' then 'Client'
                            when 'university' then 'University partnership' when 'task' then 'Task' when 'leave' then 'Leave request'
                            when 'attendance_correction' then 'Attendance correction' else null end,
         coalesce(case a.entity_type
                    when 'agency' then (select coalesce(g.company_name, g.contact_name, g.reference) from public.agency_prospects g where g.id::text = a.entity_id)
                    when 'linkedin' then (select l.name from public.linkedin_prospects l where l.id::text = a.entity_id)
                    when 'lead' then (select coalesce(l.name, l.reference) from public.leads l where l.id::text = a.entity_id)
                    when 'partner' then (select o.name from public.partners o where o.id = a.entity_id)
                    when 'client' then coalesce((select o.name from public.partners o where o.id = a.partner_id),
                                                (select coalesce(g.company_name, g.contact_name) from public.agency_prospects g where 'a:' || g.id = a.entity_id))
                    when 'university' then (select x.institution_name from public.university_partnerships x where x.id::text = a.entity_id)
                    when 'task' then (select x.title from public.tasks x where x.id = a.entity_id)
                    when 'application' then ap.ref end,
                  nullif(btrim(s.first_name || ' ' || s.last_name), '')),
         case
           when a.entity_type = 'agency' and exists (select 1 from public.agency_prospects g where g.id::text = a.entity_id) then 'agencies/' || a.entity_id
           when a.entity_type = 'linkedin' and exists (select 1 from public.linkedin_prospects l where l.id::text = a.entity_id) then 'agencies/linkedin?p=' || a.entity_id
           when a.entity_type = 'lead' and exists (select 1 from public.leads l where l.id::text = a.entity_id) then 'leads?p=' || a.entity_id
           when a.entity_type = 'partner' and exists (select 1 from public.partners o where o.id = a.entity_id) then 'partners/' || a.entity_id
           when a.entity_type = 'client' then 'clients/' || a.entity_id
           when a.entity_type = 'university' and exists (select 1 from public.university_partnerships x where x.id::text = a.entity_id) then 'university-partnerships?open=' || a.entity_id
           when ap.id is not null then 'applications?open=' || ap.id
           when s.id is not null then 'students/' || s.id || case when p.id is not null then '#applications' else '' end
           when a.entity_type = 'task' then 'work/assigned'
           when a.entity_type = 'leave' then 'work/leave'
           when a.entity_type = 'attendance_correction' then 'hr/attendance-review'
         end,
         (select pr.full_name from public.profiles pr where pr.id = a.employee_id)
  from public.work_activities a
  left join public.work_activity_types t on t.id = a.activity_type
  left join public.students s on s.id = a.student_id
  left join public.applications ap on ap.id = a.application_id
  left join public.universities u on u.id = ap.university_id
  left join public.student_university_preferences p on (a.metadata ->> 'application') like 'p:%' and p.id::text = substr(a.metadata ->> 'application', 3)
  left join public.universities pu on pu.id = p.university_id
  where a.id = any (p_ids) and public.my_profile_ok() and public.is_staff()
    and (a.employee_id = auth.uid() or public.can_view_employee(a.employee_id) or public.is_super_admin()
         or public.team_activity_visible(a.activity_type))
  order by a.occurred_at, a.id;
$$;
revoke all on function public.report_activity_details(bigint[]) from public, anon;
grant execute on function public.report_activity_details(bigint[]) to authenticated;

-- =============================================================== 2 / 3. the records behind open figures
drop function if exists public.report_queue_details(text, date, text);
create or replace function public.report_queue_details(p_template text, p_date date, p_field text, p_emp uuid default null)
returns table (record_id text, student_id text, student text, student_no bigint, application text, state text, why text,
               record_kind text, record_name text, link text)
language plpgsql stable security definer set search_path = '' as $$
declare k text; v_cls text; emp uuid := coalesce(p_emp, auth.uid());
begin
  if not (public.my_profile_ok() and public.is_staff()) then return; end if;
  if emp <> auth.uid() and not (public.can_view_employee(emp) or public.is_super_admin()) then return; end if;
  select s.pending into k from public.report_metric_sources s where s.template_id = p_template and s.field_key = p_field;
  if k is null then return; end if;
  v_cls := case when k like '%\_alternative' then 'alternative' else 'priority' end;

  if k like 'apps_received_%' then
    return query
      select r.record_id, r.student_id, r.student_name, r.student_no, coalesce(r.application_ref || ' · ', '') || coalesce(r.university, '') || coalesce(' · ' || r.programme, ''),
             coalesce(public.tracking_label('stage', r.stage), r.status_label), 'Received on ' || to_char(p_date, 'DD Mon YYYY'),
             'Application'::text, r.student_name, null::text
      from public.application_records r
      left join public.applications a on r.application_id = a.id
      left join public.student_university_preferences p on r.preference_id = p.id
      where public.application_class(r.priority) = v_cls
        and ((a.id is not null and (a.applied_at at time zone 'Asia/Kolkata')::date = p_date)
             or (p.id is not null and (p.created_at at time zone 'Asia/Kolkata')::date = p_date))
      order by r.student_name;
  elsif k like 'apps_sub_pending_%' or k like 'apps_hold_%' then
    return query
      select r.record_id, r.student_id, r.student_name, r.student_no, coalesce(r.application_ref || ' · ', '') || coalesce(r.university, '') || coalesce(' · ' || r.programme, ''),
             coalesce(public.tracking_label('stage', r.stage), r.status_label),
             case when q.queue = 'hold' then 'Not submitted; on hold / pending documents' || coalesce(' — ' || r.pending_documents, '')
                  else 'Not submitted and nothing done on it yet' end,
             'Application'::text, r.student_name, null::text
      from public.application_queue() q join public.application_records r on r.record_id = q.record_id
      where q.cls = v_cls and q.queue = case when k like 'apps_hold_%' then 'hold' else 'sub_pending' end
      order by r.student_name;
  elsif k in ('apps_escalations_resolved', 'apps_escalations_not_resolved') then
    return query
      select coalesce('a:' || t.application_id, 'p:' || t.preference_id), t.student_id, nullif(btrim(s.first_name || ' ' || s.last_name), ''), s.student_no,
             t.related, case when t.done then 'Resolved' else 'Not Resolved' end,
             concat_ws(' · ', t.title, 'to ' || t.assignee, t.escalation_outcome_note),
             'Escalation'::text, nullif(btrim(s.first_name || ' ' || s.last_name), ''), null::text
      from public.tasks t left join public.students s on s.id = t.student_id
      where t.category = 'escalation' and (t.application_id is not null or t.preference_id is not null)
        and ((k = 'apps_escalations_resolved' and t.escalation_outcome = 'resolved' and (t.escalation_outcome_at at time zone 'Asia/Kolkata')::date = p_date)
             or (k = 'apps_escalations_not_resolved' and t.escalation_outcome = 'not_resolved' and not t.done and t.status <> 'Cancelled'))
      order by t.escalation_outcome_at desc;

  -- Partnership Officer / Senior IRM: agencies.
  elsif k = 'agency_not_connected' then
    return query
      select p.id::text, null::text, null::text, null::bigint, p.reference, 'Not recorded'::text,
             'Contact status still Not recorded' || coalesce(' · added ' || to_char(p.created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY'), ''),
             'Agency'::text, coalesce(p.company_name, p.contact_name, p.reference), 'agencies/' || p.id
      from public.agency_prospects p
      where p.assigned_officer = emp and p.contact_status = 'unknown' and p.stage not in ('onboarded', 'closed', 'inactive')
      order by p.company_name nulls last;
  elsif k = 'agency_attempts' then
    return query
      select a.id::text, null::text, null::text, null::bigint, p.reference, 'Attempt open'::text,
             'Contact attempt on ' || to_char(a.at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI') || ' not resolved yet' || coalesce(' — ' || a.note, ''),
             'Agency'::text, coalesce(p.company_name, p.contact_name, p.reference), 'agencies/' || p.id
      from public.agency_activities a join public.agency_prospects p on p.id = a.prospect_id
      where a.kind = 'contact_attempt' and a.resolved_at is null and a.actor = emp
      order by a.at;
  elsif k = 'agency_followups' then
    return query
      select x.rid, null::text, null::text, null::bigint, x.ref, x.st, x.why, 'Agency'::text, x.nm, x.lnk
      from (
        select t.id::text rid, p.reference ref, case t.kind when 'follow_up' then 'Follow-up' when 'meeting' then 'Meeting' else 'Visit' end || ' due' st,
               case t.kind when 'follow_up' then 'Follow-up' when 'meeting' then 'Meeting' else 'Visit' end || ' due ' || to_char(t.due_date, 'DD Mon YYYY') || coalesce(' ' || to_char(t.due_time, 'HH24:MI'), '')
                 || coalesce(' with ' || t.attendee, '') || coalesce(' — ' || t.note, '') why,
               coalesce(p.company_name, p.contact_name, p.reference) nm, 'agencies/' || p.id lnk, t.due_date d
        from public.agency_tasks t join public.agency_prospects p on p.id = t.prospect_id
        where t.status = 'open' and coalesce(t.assigned_to, t.created_by) = emp and t.due_date <= p_date
        union all
        select 'attempt:' || a.id, p.reference, 'Attempt carried over',
               'Contact attempt on ' || to_char(a.at at time zone 'Asia/Kolkata', 'DD Mon YYYY') || ' not resolved yet — follow it up' || coalesce(' (' || a.note || ')', ''),
               coalesce(p.company_name, p.contact_name, p.reference), 'agencies/' || p.id, (a.at at time zone 'Asia/Kolkata')::date
        from public.agency_activities a join public.agency_prospects p on p.id = a.prospect_id
        where a.kind = 'contact_attempt' and a.actor = emp and a.resolved_at is null and (a.at at time zone 'Asia/Kolkata')::date < p_date
      ) x order by x.d, x.nm;

  -- Universities.
  elsif k = 'uni_not_recorded' then
    return query
      select u.id::text, null::text, null::text, null::bigint, u.reference, 'Not recorded'::text,
             'Status still Not recorded' || coalesce(' · added ' || to_char(u.created_at at time zone 'Asia/Kolkata', 'DD Mon YYYY'), ''),
             'University partnership'::text, u.institution_name, 'university-partnerships?open=' || u.id
      from public.university_partnerships u
      where coalesce(u.assigned_officer, u.created_by) = emp and u.connection_status = 'not_recorded' and u.status not in ('onboarded', 'closed')
      order by u.institution_name;
  elsif k = 'uni_followups' then
    return query
      select x.rid, null::text, null::text, null::bigint, x.ref, x.st, x.why, 'University partnership'::text, x.nm, x.lnk
      from (
        select 'fu:' || n.id rid, u.reference ref, 'Follow-up due' st,
               'Follow-up due ' || to_char(n.scheduled_at at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI') || coalesce(' — ' || n.note, '') why,
               u.institution_name nm, 'university-partnerships?open=' || u.id lnk, n.scheduled_at d
        from public.university_partnership_notes n join public.university_partnerships u on u.id = n.partnership_id
        where n.kind = 'follow_up' and n.completed_at is null and n.scheduled_at is not null
          and (n.scheduled_at at time zone 'Asia/Kolkata')::date <= p_date and coalesce(u.assigned_officer, n.author) = emp
        union all
        select 'attempt:' || n.id, u.reference, 'Attempt carried over',
               'Call / follow-up attempt on ' || to_char(n.at at time zone 'Asia/Kolkata', 'DD Mon YYYY') || ' not resolved yet' || coalesce(' (' || n.note || ')', ''),
               u.institution_name, 'university-partnerships?open=' || u.id, n.at
        from public.university_partnership_notes n join public.university_partnerships u on u.id = n.partnership_id
        where n.kind = 'call_attempt' and n.author = emp and n.completed_at is null and (n.at at time zone 'Asia/Kolkata')::date < p_date
      ) x order by x.d, x.nm;

  -- LinkedIn.
  elsif k in ('linkedin_pending', 'linkedin_not_responded', 'linkedin_not_connected', 'linkedin_followups') then
    return query
      select l.id::text, null::text, null::text, null::bigint, l.company_name,
             case l.pipeline_stage when 'pending' then 'Pending' when 'not_responded' then 'Not responded' when 'positive' then 'Positive' else l.pipeline_stage end,
             case k when 'linkedin_pending' then 'Added, no follow-up attempt yet'
                    when 'linkedin_followups' then 'Follow-up due ' || to_char(l.next_follow_up, 'DD Mon YYYY')
                    else 'Attempted, not Connected yet' end
               || coalesce(' · last contact ' || to_char(l.last_contact_at at time zone 'Asia/Kolkata', 'DD Mon YYYY'), ''),
             'LinkedIn prospect'::text, l.name, 'agencies/linkedin?p=' || l.id
      from public.linkedin_prospects l
      where l.assigned_to = emp and l.status <> 'converted'
        and ((k = 'linkedin_pending' and l.pipeline_stage = 'pending')
          or (k = 'linkedin_not_responded' and l.pipeline_stage = 'not_responded')
          or (k = 'linkedin_not_connected' and l.pipeline_stage = 'not_responded' and l.contact_status <> 'connected')
          or (k = 'linkedin_followups' and l.pipeline_stage in ('pending', 'not_responded', 'positive') and l.next_follow_up is not null and l.next_follow_up <= p_date))
      order by l.name;
  end if;
end $$;
revoke all on function public.report_queue_details(text, date, text, uuid) from public, anon;
grant execute on function public.report_queue_details(text, date, text, uuid) to authenticated;
