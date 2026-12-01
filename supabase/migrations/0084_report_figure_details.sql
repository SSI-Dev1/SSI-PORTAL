-- 0084_report_figure_details.sql — run after 0083_breakdown_filters.sql
-- (Supabase SQL Editor: Save this query as "0084_report_figure_details")
--
-- My Daily Work Report: every figure explains itself (1 Dec 2026).
-- * report_activity_details(ids): for the activities behind a figure (also a submitted report's frozen ids) — when,
--   what was done, why it counts, which student and which application (CRM reference or the imported application's
--   university / programme), the change from → to in readable words, and the note.
-- * report_queue_details(template, date, field): the applications behind a team figure of the Application Team
--   report (received, submissions pending, on hold / pending documents, escalations) — current state, so it matches
--   the figure while the report is open.
-- Read-only; own report, or an employee the caller may view (managers, HR, Super Admin).
-- Safe to run more than once.

create or replace function public.report_value_label(p_type text, p_value text)
returns text language sql stable set search_path = '' as $$
  select case when p_value is null then null else coalesce(
    case when p_type like 'offer_received%' then public.tracking_label('offer', p_value)
         when p_type = 'deposit_confirmed' then public.tracking_label('fee', p_value)
         when p_type like 'visa%' or p_type = 'cas_received' then public.tracking_label('visa', p_value)
         when p_type like 'app_submitted%' then public.tracking_label('stage', p_value) end,
    public.tracking_label('offer', p_value), public.tracking_label('current', p_value), p_value) end;
$$;

create or replace function public.report_activity_details(p_ids bigint[])
returns table (activity_id bigint, occurred_at timestamptz, what text, why text, source text, student_id text, student text, student_no bigint,
               application text, from_value text, to_value text, note text, quantity integer, voided boolean)
language sql stable security definer set search_path = '' as $$
  select a.id, a.occurred_at, coalesce(t.label, a.activity_type), t.description, a.source, s.id,
         nullif(btrim(s.first_name || ' ' || s.last_name), ''), s.student_no,
         coalesce(ap.ref || coalesce(' · ' || u.name, ''),
                  case when p.id is not null then coalesce(pu.name, p.university_name) || coalesce(' · ' || p.course_name, '') end,
                  case when a.entity_type = 'task' then (select x.related from public.tasks x where x.id = a.entity_id) end),
         public.report_value_label(a.activity_type, a.from_status), public.report_value_label(a.activity_type, a.to_status),
         a.note, a.quantity, a.voided_at is not null
  from public.work_activities a
  left join public.work_activity_types t on t.id = a.activity_type
  left join public.students s on s.id = a.student_id
  left join public.applications ap on ap.id = a.application_id
  left join public.universities u on u.id = ap.university_id
  left join public.student_university_preferences p on (a.metadata ->> 'application') like 'p:%' and p.id::text = substr(a.metadata ->> 'application', 3)
  left join public.universities pu on pu.id = p.university_id
  where a.id = any (p_ids) and public.my_profile_ok() and public.is_staff()
    and (a.employee_id = auth.uid() or public.can_view_employee(a.employee_id) or public.is_super_admin())
  order by a.occurred_at, a.id;
$$;
revoke all on function public.report_activity_details(bigint[]) from public, anon;
grant execute on function public.report_activity_details(bigint[]) to authenticated;

create or replace function public.report_queue_details(p_template text, p_date date, p_field text)
returns table (record_id text, student_id text, student text, student_no bigint, application text, state text, why text)
language plpgsql stable security definer set search_path = '' as $$
declare k text; cls text;
begin
  if not (public.my_profile_ok() and public.is_staff()) then return; end if;
  select s.pending into k from public.report_metric_sources s where s.template_id = p_template and s.field_key = p_field;
  if k is null or k not like 'apps\_%' then return; end if;
  cls := case when k like '%\_alternative' then 'alternative' else 'priority' end;
  if k like 'apps_received_%' then
    return query
      select r.record_id, r.student_id, r.student_name, r.student_no, coalesce(r.application_ref || ' · ', '') || coalesce(r.university, '') || coalesce(' · ' || r.programme, ''),
             coalesce(public.tracking_label('stage', r.stage), r.status_label), 'Received on ' || to_char(p_date, 'DD Mon YYYY')
      from public.application_records r
      left join public.applications a on r.application_id = a.id
      left join public.student_university_preferences p on r.preference_id = p.id
      where public.application_class(r.priority) = cls
        and ((a.id is not null and (a.applied_at at time zone 'Asia/Kolkata')::date = p_date)
             or (p.id is not null and (p.created_at at time zone 'Asia/Kolkata')::date = p_date))
      order by r.student_name;
  elsif k like 'apps_sub_pending_%' or k like 'apps_hold_%' then
    return query
      select r.record_id, r.student_id, r.student_name, r.student_no, coalesce(r.application_ref || ' · ', '') || coalesce(r.university, '') || coalesce(' · ' || r.programme, ''),
             coalesce(public.tracking_label('stage', r.stage), r.status_label),
             case when q.queue = 'hold' then 'Not submitted; on hold / pending documents' || coalesce(' — ' || r.pending_documents, '')
                  else 'Not submitted and nothing done on it yet' end
      from public.application_queue() q join public.application_records r on r.record_id = q.record_id
      where q.cls = cls and q.queue = case when k like 'apps_hold_%' then 'hold' else 'sub_pending' end
      order by r.student_name;
  elsif k in ('apps_escalations_resolved', 'apps_escalations_not_resolved') then
    return query
      select coalesce('a:' || t.application_id, 'p:' || t.preference_id), t.student_id, nullif(btrim(s.first_name || ' ' || s.last_name), ''), s.student_no,
             t.related, case when t.done then 'Resolved' else 'Not Resolved' end,
             concat_ws(' · ', t.title, 'to ' || t.assignee, t.escalation_outcome_note)
      from public.tasks t left join public.students s on s.id = t.student_id
      where t.category = 'escalation' and (t.application_id is not null or t.preference_id is not null)
        and ((k = 'apps_escalations_resolved' and t.escalation_outcome = 'resolved' and (t.escalation_outcome_at at time zone 'Asia/Kolkata')::date = p_date)
             or (k = 'apps_escalations_not_resolved' and t.escalation_outcome = 'not_resolved' and not t.done and t.status <> 'Cancelled'))
      order by t.escalation_outcome_at desc;
  end if;
end $$;
revoke all on function public.report_queue_details(text, date, text) from public, anon;
grant execute on function public.report_queue_details(text, date, text) to authenticated;
