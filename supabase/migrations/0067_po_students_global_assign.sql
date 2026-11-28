-- Master specification, part 1 (28 Nov 2026). Safe to run more than once.
--
-- 1. Partnership Officers: no Students module. "students" / "students_view" are removed from the
--    partnership_officer designation and from Partnership Officer accounts; the database policies
--    (staff_can) then refuse their student and application reads, whatever URL or API call is used.
--    Senior IRM, Partner Success and Applications keep their Students access.
-- 2. Assign to Junior / Escalate to Senior from every assignable record: Students and Applications
--    (0059) and now Agencies, LinkedIn Outreach prospects and Clients & Partnerships. Same task system
--    (tasks kind 'assignment' + task_events), same hierarchy rules (can_delegate_to / escalation_chain),
--    one task per submission (request id), linked to the original record, notification to the target.
--    record_task_context() gives the record label and its currently responsible person ("Original
--    Assigned Person") for the form.

-- =============================================================== 1. Partnership Officers: no Students
update public.designations set default_permissions = array_remove(array_remove(default_permissions, 'students_view'), 'students')
where id = 'partnership_officer' and (default_permissions && array['students', 'students_view']);
update public.profiles p set permissions = array_remove(array_remove(p.permissions, 'students_view'), 'students')
from public.employees e
where e.id = p.id and e.designation_id = 'partnership_officer' and p.role <> 'super_admin'
  and p.permissions is not null and p.permissions && array['students', 'students_view'];

-- =============================================================== 2. records beyond students / applications
alter table public.tasks add column if not exists agency_id uuid references public.agency_prospects (id) on delete set null;
alter table public.tasks add column if not exists linkedin_id uuid references public.linkedin_prospects (id) on delete set null;
alter table public.tasks add column if not exists client_id text references public.partners (id) on delete set null;
create index if not exists tasks_agency_idx on public.tasks (agency_id) where agency_id is not null;
create index if not exists tasks_linkedin_idx on public.tasks (linkedin_id) where linkedin_id is not null;
create index if not exists tasks_client_idx on public.tasks (client_id) where client_id is not null;

-- The record a task is raised from, if this user may see it: label, link ids, responsible person.
-- Exactly one of student / application / agency / linkedin / client is given.
create or replace function public.record_task_context(p_student text default null, p_app text default null, p_agency uuid default null,
                                                      p_linkedin uuid default null, p_client text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r record; owner uuid; label text; kind text; st text;
begin
  if auth.uid() is null or not (public.my_profile_ok() and public.is_staff()) then return null; end if;
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client) <> 1 then return null; end if;
  if p_app is not null or p_student is not null then
    if not public.record_task_access(p_student, p_app) then return null; end if;
    if p_app is not null then
      select a.ref, a.assigned_to, a.student_id into r from public.applications a where a.id = p_app;
      return jsonb_build_object('kind', 'application', 'label', 'Application ' || r.ref, 'student', r.student_id, 'application', p_app,
        'owner_id', r.assigned_to, 'owner_name', (select full_name from public.profiles where id = r.assigned_to));
    end if;
    select 'Student · ' || s.first_name || ' ' || left(s.last_name, 1) || '.' into label from public.students s where s.id = p_student;
    return jsonb_build_object('kind', 'student', 'label', label, 'student', p_student, 'owner_id', null, 'owner_name', null);
  end if;
  if p_agency is not null then
    select a.id, a.reference, a.company_name, a.assigned_officer into r from public.agency_prospects a where a.id = p_agency;
    if r.id is null or not public.agency_can_see(p_agency) then return null; end if;
    return jsonb_build_object('kind', 'agency', 'label', 'Agency ' || r.reference || coalesce(' · ' || r.company_name, ''), 'agency', p_agency,
      'owner_id', r.assigned_officer, 'owner_name', (select full_name from public.profiles where id = r.assigned_officer));
  end if;
  if p_linkedin is not null then
    select l.id, l.reference, l.name, l.assigned_to, l.created_by into r from public.linkedin_prospects l where l.id = p_linkedin;
    if r.id is null or not public.linkedin_can_see(r.assigned_to, r.created_by) then return null; end if;
    return jsonb_build_object('kind', 'linkedin', 'label', 'LinkedIn ' || r.reference || ' · ' || r.name, 'linkedin', p_linkedin,
      'owner_id', r.assigned_to, 'owner_name', (select full_name from public.profiles where id = r.assigned_to));
  end if;
  select o.id, o.name, o.internal, coalesce((select x.assigned_officer from public.agency_prospects x where x.partner_id = o.id limit 1), o.partnership_officer_id) as main
    into r from public.partners o where o.id = p_client;
  if r.id is null or r.internal or not public.client_directory_access() then return null; end if;
  return jsonb_build_object('kind', 'client', 'label', 'Client · ' || r.name, 'client', p_client,
    'owner_id', r.main, 'owner_name', (select full_name from public.profiles where id = r.main));
end $$;

-- Choices for the form of one record (empty when the record is not accessible).
drop function if exists public.record_task_people(text, text);
create or replace function public.record_task_people(p_student text default null, p_app text default null, p_agency uuid default null,
                                                     p_linkedin uuid default null, p_client text default null)
returns table (id uuid, full_name text, designation text, role text, kind text, level integer, open_tasks bigint)
language sql stable security definer set search_path = '' as $$
  with ok as (select public.record_task_context(p_student, p_app, p_agency, p_linkedin, p_client) is not null as v),
  people as (
    select p.id, 'assign'::text as kind, null::int as level from public.profiles p, ok
    where ok.v and p.status = 'active' and public.can_delegate_to(p.id)
    union all
    select c.id, 'escalate', c.level from public.escalation_chain() c, ok where ok.v
  )
  select x.id, p.full_name, coalesce(d.name, e.designation_id), p.role, x.kind, x.level,
         (select count(*) from public.tasks t where t.kind = 'assignment' and t.assigned_to = x.id and t.status not in ('Completed', 'Cancelled'))
  from people x join public.profiles p on p.id = x.id
  left join public.employees e on e.id = x.id
  left join public.designations d on d.id = e.designation_id
  order by x.kind, x.level nulls first, p.full_name;
$$;

drop function if exists public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid);
create or replace function public.create_record_task(p_category text, p_student text, p_app text, p_title text, p_description text,
                                                     p_assignee uuid, p_priority text, p_due date, p_notes text default null,
                                                     p_reason text default null, p_request uuid default null,
                                                     p_agency uuid default null, p_linkedin uuid default null, p_client text default null)
returns text language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); ctx jsonb; nm text; rid text; today date := public.company_today(); act text; ref text;
begin
  if me is null or not (public.my_profile_ok() and public.is_staff()) then raise exception 'Not permitted'; end if;
  if coalesce(p_category, '') not in ('task', 'escalation') then raise exception 'Choose Assign to Junior or Escalate to Senior'; end if;
  if p_request is not null then
    select id into rid from public.tasks where request_id = p_request and assigned_by = me;
    if rid is not null then return rid; end if;                 -- double click / retry: the same task
  end if;
  if char_length(btrim(coalesce(p_title, ''))) not between 3 and 300 then raise exception 'Enter a title of 3 to 300 characters'; end if;
  if char_length(coalesce(p_description, '')) > 4000 then raise exception 'The case context is too long'; end if;
  if char_length(coalesce(p_notes, '')) > 2000 then raise exception 'The notes are too long'; end if;
  if coalesce(p_priority, '') not in ('High', 'Medium', 'Normal') then raise exception 'Unknown priority'; end if;
  if p_due is null then raise exception 'Choose a due date'; end if;
  if p_due < today then raise exception 'The due date cannot be in the past'; end if;
  if p_category = 'escalation' and length(btrim(coalesce(p_reason, ''))) < 10 then raise exception 'Give the reason for the escalation (at least 10 characters)'; end if;
  if char_length(coalesce(p_reason, '')) > 2000 then raise exception 'The reason is too long'; end if;
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client) = 0 then raise exception 'Open a record first'; end if;
  ctx := public.record_task_context(case when p_app is null then p_student end, p_app, p_agency, p_linkedin, p_client);
  if ctx is null then raise exception 'You do not have access to this record'; end if;
  if p_category = 'task' and not public.can_delegate_to(p_assignee) then
    raise exception 'You can assign tasks only to your team or to eligible Application Team members';
  end if;
  if p_category = 'escalation' and not public.can_escalate_to(p_assignee) then
    raise exception 'Escalate only to your reporting manager or a higher authority';
  end if;
  select full_name into nm from public.profiles where id = p_assignee;
  ref := case when ctx ->> 'kind' = 'application' then (select a.ref from public.applications a where a.id = p_app) end;
  insert into public.tasks (kind, category, title, description, assigned_to, assignee, assigned_by, priority, due, status, progress, done, created_by,
                            student_id, application_id, agency_id, linkedin_id, client_id, related, notes, escalation_reason, request_id)
  values ('assignment', p_category, btrim(p_title), nullif(btrim(coalesce(p_description, '')), ''), p_assignee, nm, me, p_priority,
          (p_due + time '18:00') at time zone 'Asia/Kolkata', 'Not Started', 0, false, me,
          ctx ->> 'student', ctx ->> 'application', (ctx ->> 'agency')::uuid, (ctx ->> 'linkedin')::uuid, ctx ->> 'client',
          ctx ->> 'label', nullif(btrim(coalesce(p_notes, '')), ''), nullif(btrim(coalesce(p_reason, '')), ''), p_request)
  returning id into rid;
  insert into public.task_events (task_id, actor, action, detail)
  values (rid, me, 'created', jsonb_build_object('category', p_category, 'assignee', p_assignee, 'due', p_due, 'priority', p_priority,
                                                 'record', ctx ->> 'label', 'record_kind', ctx ->> 'kind', 'original_owner', ctx ->> 'owner_id',
                                                 'reason', nullif(btrim(coalesce(p_reason, '')), '')));
  -- Notification: title and record reference only (no student personal data).
  perform public.notify(array[p_assignee], 'task',
    case when p_category = 'escalation' then 'Escalated to you: ' else 'New task: ' end || btrim(p_title),
    concat_ws(' · ', case when ctx ->> 'kind' = 'student' then 'Student record' else ctx ->> 'label' end, 'Due ' || to_char(p_due, 'DD Mon YYYY'),
              p_priority || ' priority', 'from ' || coalesce((select full_name from public.profiles where id = me), 'a colleague')),
    'work/assigned');
  act := case when p_category = 'escalation' then 'task_escalated' else 'task_assigned' end;
  perform public.record_work_activity(me, act, act || ':' || rid, 'task', rid, ctx ->> 'application', ctx ->> 'student', ctx ->> 'client', null, null, 1, btrim(p_title));
  return rid;
end $$;

revoke all on function public.record_task_context(text, text, uuid, uuid, text) from public, anon;
revoke all on function public.record_task_people(text, text, uuid, uuid, text) from public, anon;
revoke all on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text) from public, anon;
grant execute on function public.record_task_context(text, text, uuid, uuid, text) to authenticated;
grant execute on function public.record_task_people(text, text, uuid, uuid, text) to authenticated;
grant execute on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text) to authenticated;
