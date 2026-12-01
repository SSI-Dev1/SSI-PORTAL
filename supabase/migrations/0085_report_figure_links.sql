-- 0085_report_figure_links.sql — run after 0084_report_figure_details.sql
-- (Supabase SQL Editor: Save this query as "0085_report_figure_links")
--
-- Report figures: every activity names its record and links to it (1 Dec 2026) — agency, LinkedIn prospect, lead,
-- student, application (CRM or imported, with the aggregator / application portal), partner, client, university
-- partnership, task, leave or attendance correction. The link is a portal path (the page adds /admin or /staff).
-- Read-only; same access as 0084. Safe to run more than once.
drop function if exists public.report_activity_details(bigint[]);
create or replace function public.report_activity_details(p_ids bigint[])
returns table (activity_id bigint, occurred_at timestamptz, what text, why text, source text, student_id text, student text, student_no bigint,
               application text, from_value text, to_value text, note text, quantity integer, voided boolean,
               record_kind text, record_name text, link text)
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
         end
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
