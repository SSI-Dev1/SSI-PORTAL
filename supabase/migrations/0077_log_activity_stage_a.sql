-- 0077_log_activity_stage_a.sql — run after 0076_application_threads_activity.sql
-- (Supabase SQL Editor: Save this query as "0077_log_activity_stage_a")
--
-- Log Activity for Students and Applications, Stage A (Applications Portal specification, 30 Nov 2026).
-- * Log Activity options: the four existing ones are kept; Offer Chase and Follow-Up Done are added. Activities can
--   belong to a CRM application or to an imported application (preference_id). Offer Chase is credited as a completed
--   offer follow-up; Follow-Up Done as an Admission follow-up (report figures follow in Stage B).
-- * Visa status stages: CAS Waiting, Acceptance Waiting, CAS Processing, CAS Received are added before the existing
--   visa outcomes (kept unchanged).
-- * Escalations: Resolved / Not Resolved, recorded with who, when and a note. Completing an escalation is Resolved.
--   Not Resolved keeps it open.
-- * Applications are assigned / escalated to the application desk: Partner Success Officers, the Senior IRM and Admin.
-- * application_activity gains the actor's role, logged activities and escalation outcomes; student_activity_history
--   gives a student's logged activities with the application they belong to. Both read-only.
-- Safe to run more than once.

-- =============================================================== report activity type
insert into public.work_activity_types (id, label, source, description, sort) values
  ('admission_followup', 'Admission follow-up (Follow-Up Done)', 'crm', 'You logged Follow-Up Done on a student or application', 19)
on conflict (id) do update set label = excluded.label, source = excluded.source, description = excluded.description;

-- =============================================================== who (name → role label)
create or replace function public.person_role_label(p_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(d.name, case p.role when 'super_admin' then 'Admin' when 'partner_admin' then 'Agent' when 'partner_staff' then 'Agent'
                                      else initcap(replace(p.role, '_', ' ')) end)
  from public.profiles p left join public.employees e on e.id = p.id left join public.designations d on d.id = e.designation_id
  where p.id = p_id;
$$;
revoke all on function public.person_role_label(uuid) from public, anon;
grant execute on function public.person_role_label(uuid) to authenticated;

-- =============================================================== Log Activity options
alter table public.student_activities add column if not exists preference_id uuid references public.student_university_preferences (id) on delete set null;
create index if not exists student_activities_pref_idx on public.student_activities (preference_id) where preference_id is not null;
create index if not exists student_activities_app_idx on public.student_activities (application_id) where application_id is not null;
alter table public.student_activities drop constraint if exists student_activities_kind_check;
alter table public.student_activities add constraint student_activities_kind_check
  check (kind in ('course_options', 'offer_followup', 'case_closed', 'note', 'offer_chase', 'followup_done'));
do $$ begin
  alter table public.student_activities add constraint student_activities_one_app check (num_nonnulls(application_id, preference_id) <= 1);
exception when duplicate_object then null; end $$;

-- Read: staff as before (0056). Agents never see logged activities.
drop function if exists public.log_student_activity(text, text, text, text, text, jsonb, date, uuid);
create or replace function public.log_student_activity(p_student text, p_application text, p_kind text, p_outcome text, p_note text,
  p_options jsonb, p_completed date, p_request uuid, p_preference uuid default null)
returns bigint language plpgsql security definer set search_path = '' as $$
declare s record; a record; rid bigint; me uuid := public.my_employee_id(); n text := nullif(btrim(coalesce(p_note, '')), ''); o jsonb; opts jsonb := '[]';
        has_app boolean := p_application is not null or p_preference is not null; app_key text;
begin
  if not (public.my_profile_ok() and public.is_staff() and (public.is_super_admin() or public.staff_can('students') or public.staff_can('applications'))) then
    raise exception 'Not allowed to log student activities';
  end if;
  if p_request is null then raise exception 'A request id is required'; end if;
  select id into rid from public.student_activities where request_id = p_request;
  if rid is not null then return rid; end if;
  select * into s from public.students where id = p_student;
  if s.id is null then raise exception 'Student not found'; end if;
  if p_application is not null and p_preference is not null then raise exception 'Choose one application'; end if;
  if p_application is not null then
    select * into a from public.applications where id = p_application;
    if a.id is null or a.student_id <> p_student then raise exception 'That application does not belong to this student'; end if;
  end if;
  if p_preference is not null and not exists (select 1 from public.student_university_preferences x where x.id = p_preference and x.student_id = p_student) then
    raise exception 'That application does not belong to this student';
  end if;
  app_key := coalesce(p_application, 'p:' || p_preference);
  if p_kind not in ('course_options', 'offer_followup', 'case_closed', 'note', 'offer_chase', 'followup_done') then raise exception 'Unknown activity'; end if;
  if p_kind in ('offer_followup', 'case_closed', 'offer_chase') and not has_app then raise exception 'Choose the application'; end if;
  if p_kind = 'offer_followup' and coalesce(p_outcome, '') not in ('completed', 'pending', 'no_response') then raise exception 'Choose the outcome'; end if;
  if p_kind = 'case_closed' and coalesce(p_outcome, '') not in ('completed', 'withdrawn', 'refused', 'deferred') then raise exception 'Choose how the case was closed'; end if;
  if p_kind in ('note', 'offer_chase', 'followup_done') and n is null then
    raise exception '%', case p_kind when 'note' then 'Write the note' else 'Write what was done in Details' end;
  end if;
  if p_completed is not null and p_completed > public.company_today() then raise exception 'The completion date cannot be in the future'; end if;
  if p_kind = 'course_options' then
    if jsonb_typeof(coalesce(p_options, '[]')) <> 'array' or jsonb_array_length(coalesce(p_options, '[]')) = 0 then
      raise exception 'Add at least one university or course option';
    end if;
    for o in select * from jsonb_array_elements(p_options) loop
      if nullif(o ->> 'university_id', '') is null or not exists (select 1 from public.universities where id = o ->> 'university_id') then
        raise exception 'Choose a university from the Education Providers list';
      end if;
      if nullif(o ->> 'course_id', '') is not null and not exists (select 1 from public.courses where id = o ->> 'course_id' and university_id = o ->> 'university_id') then
        raise exception 'That course does not belong to the chosen university';
      end if;
      opts := opts || jsonb_build_array(jsonb_build_object('university_id', o ->> 'university_id', 'course_id', nullif(o ->> 'course_id', '')));
    end loop;
    if jsonb_array_length(opts) > 20 then raise exception 'Up to 20 options at a time'; end if;
  end if;
  insert into public.student_activities (student_id, application_id, preference_id, kind, outcome, note, detail, completed_on, employee_id, request_id)
  values (p_student, p_application, p_preference, p_kind, case when p_kind in ('offer_followup', 'case_closed') then p_outcome end, n,
          case when p_kind = 'course_options' then jsonb_build_object('options', opts) else '{}'::jsonb end,
          coalesce(p_completed, case when p_kind <> 'note' then public.company_today() end), auth.uid(), p_request)
  returning id into rid;
  -- Report credit: once per logged activity (dedupe key), to the employee who logged it.
  if p_kind = 'course_options' then
    perform public.record_work_activity(me, 'course_options', 'stu-options:' || rid, 'student', p_student, null, p_student, s.partner_id, null, null, 1, n);
    update public.work_activities set source = 'crm' where dedupe_key = 'stu-options:' || rid;
  elsif (p_kind = 'offer_followup' and p_outcome = 'completed') or p_kind = 'offer_chase' then
    perform public.record_work_activity(me, 'offer_followup', 'stu-offer-fu:' || rid, 'student', p_student, p_application, p_student, s.partner_id, null, null, 1, n,
                                        jsonb_build_object('application', app_key, 'activity', p_kind));
    update public.work_activities set source = 'crm' where dedupe_key = 'stu-offer-fu:' || rid;
  elsif p_kind = 'followup_done' then
    perform public.record_work_activity(me, 'admission_followup', 'stu-followup:' || rid, 'student', p_student, p_application, p_student, s.partner_id, null, null, 1, n,
                                        jsonb_build_object('application', app_key));
  elsif p_kind = 'case_closed' then
    perform public.record_work_activity(me, 'case_closed', 'case-closed:' || app_key, 'student', p_student, p_application, p_student, s.partner_id, null, p_outcome, 1, n);
  end if;
  return rid;
end $$;
revoke all on function public.log_student_activity(text, text, text, text, text, jsonb, date, uuid, uuid) from public, anon;
grant execute on function public.log_student_activity(text, text, text, text, text, jsonb, date, uuid, uuid) to authenticated;

-- Logged activities are permanent: no edits or deletes (a deleted student takes its activities with it).
create or replace function public.student_activities_immutable()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    -- Only the links that the database clears itself when an application is deleted.
    if (new.application_id is null and old.application_id is not null or new.preference_id is null and old.preference_id is not null)
       and (new.id, new.student_id, new.kind, new.outcome, new.note, new.detail, new.completed_on, new.employee_id, new.at)
           is not distinct from (old.id, old.student_id, old.kind, old.outcome, old.note, old.detail, old.completed_on, old.employee_id, old.at) then
      return new;
    end if;
    raise exception 'Logged activities cannot be changed';
  end if;
  if pg_trigger_depth() > 1 then return old; end if;
  raise exception 'Logged activities cannot be deleted';
end $$;
drop trigger if exists student_activities_immutable on public.student_activities;
create trigger student_activities_immutable before update or delete on public.student_activities
  for each row execute function public.student_activities_immutable();

-- =============================================================== visa stages
create or replace function public.tracking_codes(p_kind text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_kind
    when 'offer' then array['unconditional', 'conditional', 'waiting', 'rejected']
    when 'current' then array['will_proceed', 'offer_waiting', 'deferred_with_offer', 'deferred_without_offer', 'on_hold_with_offer',
                              'on_hold_without_offer', 'dropped_with_offer', 'dropped_without_offer', 'rejected']
    when 'fee' then array['not_paid', 'initial_paid', 'full_paid']
    when 'visa' then array['cas_waiting', 'acceptance_waiting', 'cas_processing', 'cas_received',
                           'processing', 'submitted', 'received', 'rejected', 'resubmission']
    when 'stage' then array['submitted', 'pending', 'on_hold', 'dropped']
    end;
$$;
DO $do$
DECLARE body text;
BEGIN
  -- tracking_label: add the four CAS stages (other labels unchanged).
  SELECT pg_get_functiondef('public.tracking_label(text, text)'::regprocedure) INTO body;
  IF position('visa:cas_waiting' in body) = 0 THEN
    body := replace(body, $q$when 'visa:processing' then 'Visa Processing'$q$,
      $q$when 'visa:cas_waiting' then 'CAS Waiting'
    when 'visa:acceptance_waiting' then 'Acceptance Waiting'
    when 'visa:cas_processing' then 'CAS Processing'
    when 'visa:cas_received' then 'CAS Received'
    when 'visa:processing' then 'Visa Processing'$q$);
    EXECUTE body;
  END IF;
  -- tracking_code: sheet text for the CAS stages (checked before the general visa words).
  SELECT pg_get_functiondef('public.tracking_code(text, text)'::regprocedure) INTO body;
  IF position('acceptance' in body) = 0 THEN
    body := replace(body, $q$when p_kind = 'visa' then case
      when v like '%resubmi%' then 'resubmission'$q$,
      $q$when p_kind = 'visa' then case
      when v like '%cas%' and (v like '%received%' or v like '%issued%') then 'cas_received'
      when v like '%cas%' and v like '%process%' then 'cas_processing'
      when v like '%acceptance%' then 'acceptance_waiting'
      when v like '%cas%' then 'cas_waiting'
      when v like '%resubmi%' then 'resubmission'$q$);
    EXECUTE body;
  END IF;
END $do$;

-- =============================================================== escalation outcome
alter table public.tasks add column if not exists escalation_outcome text check (escalation_outcome in ('resolved', 'not_resolved'));
alter table public.tasks add column if not exists escalation_outcome_at timestamptz;
alter table public.tasks add column if not exists escalation_outcome_by uuid;
alter table public.tasks add column if not exists escalation_outcome_note text check (char_length(escalation_outcome_note) <= 2000);
create index if not exists tasks_escalation_open_idx on public.tasks (escalation_outcome) where category = 'escalation' and not done;

-- Completing an escalation (any way) is Resolved; reopening clears it.
create or replace function public.escalation_outcome_follows()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.category is distinct from 'escalation' then return new; end if;
  if new.done and not coalesce(old.done, false) and new.escalation_outcome is distinct from 'resolved' then
    new.escalation_outcome := 'resolved'; new.escalation_outcome_at := now(); new.escalation_outcome_by := auth.uid();
  elsif not new.done and old.done and old.escalation_outcome = 'resolved' then
    new.escalation_outcome := null; new.escalation_outcome_at := null; new.escalation_outcome_by := null;
  end if;
  return new;
end $$;
drop trigger if exists tasks_escalation_outcome on public.tasks;
create trigger tasks_escalation_outcome before update of done on public.tasks
  for each row execute function public.escalation_outcome_follows();

-- Resolved: the escalation is completed (credited as Escalation resolved, 0059). Not Resolved: stays open, with a note.
create or replace function public.set_escalation_outcome(p_id text, p_outcome text, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare t record; n text := nullif(btrim(coalesce(p_note, '')), '');
begin
  select * into t from public.tasks where id = p_id and kind = 'assignment' and category = 'escalation' for update;
  if t.id is null then raise exception 'Escalation not found'; end if;
  if not (t.assigned_to = auth.uid() or t.assigned_by = auth.uid() or public.is_super_admin()) then raise exception 'You cannot update this escalation'; end if;
  if t.status = 'Cancelled' then raise exception 'This escalation was cancelled'; end if;
  if p_outcome not in ('resolved', 'not_resolved') then raise exception 'Choose Resolved or Not Resolved'; end if;
  if p_outcome = 'not_resolved' and char_length(coalesce(n, '')) < 5 then raise exception 'Say why it is not resolved yet'; end if;
  if char_length(coalesce(n, '')) > 2000 then raise exception 'The note is too long'; end if;
  if p_outcome = 'resolved' then
    if t.done then return; end if;
    update public.tasks set escalation_outcome = 'resolved', escalation_outcome_at = now(), escalation_outcome_by = auth.uid(), escalation_outcome_note = n where id = p_id;
    perform public.update_assignment_progress(p_id, 'Completed', 100, coalesce(n, 'Resolved'));
  else
    if t.done then raise exception 'This escalation is already resolved. Reopen it first.'; end if;
    update public.tasks set escalation_outcome = 'not_resolved', escalation_outcome_at = now(), escalation_outcome_by = auth.uid(), escalation_outcome_note = n,
      status = case when status = 'Not Started' then 'In Progress' else status end, last_note = n where id = p_id;
    insert into public.task_events (task_id, actor, action, detail)
    values (p_id, auth.uid(), 'progress', jsonb_build_object('status', 'In Progress', 'outcome', 'not_resolved', 'note', n));
    if t.assigned_by is not null and t.assigned_by is distinct from auth.uid() then
      perform public.notify(array[t.assigned_by], 'task', 'Escalation not resolved: ' || t.title, n, 'hr/work');
    end if;
  end if;
end $$;
revoke all on function public.set_escalation_outcome(text, text, text) from public, anon;
grant execute on function public.set_escalation_outcome(text, text, text) to authenticated;

-- =============================================================== application desk (Escalate / Assign)
-- Partner Success Officers, the Senior IRM and Admin (by designation / role, so new staff appear automatically).
create or replace function public.application_desk()
returns table (id uuid, level integer)
language sql stable security definer set search_path = '' as $$
  select p.id, min(case when p.role = 'super_admin' then 99
                        when 'partner_success_officer' in (e.designation_id) or 'partner_success_officer' = any (coalesce(e.additional_designations, '{}')) then 1
                        else 2 end)::int
  from public.profiles p left join public.employees e on e.id = p.id
  where p.status = 'active' and p.role = any (public.staff_roles()) and p.id <> auth.uid()
    and coalesce(e.employment_status, 'Active') <> 'Resigned'
    and (p.role = 'super_admin'
         or e.designation_id in ('partner_success_officer', 'senior_international_recruitment_manager')
         or coalesce(e.additional_designations, '{}') && array['partner_success_officer', 'senior_international_recruitment_manager'])
  group by p.id;
$$;
revoke all on function public.application_desk() from public, anon;
grant execute on function public.application_desk() to authenticated;

-- =============================================================== assign / escalate lists (as 0076, applications → application desk)
create or replace function public.record_task_people(p_student text default null, p_app text default null, p_agency uuid default null,
                                                     p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                     p_partnership uuid default null, p_lead uuid default null, p_assessment text default null,
                                                      p_preference uuid default null)
returns table (id uuid, full_name text, designation text, role text, kind text, level integer, open_tasks bigint)
language sql stable security definer set search_path = '' as $$
  with ok as (select public.record_task_context(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference) is not null as v),
  app as (select (p_app is not null or p_preference is not null) as v),
  raw as (
    select p.id, 'assign'::text as kind, null::int as level from public.profiles p, ok
    where ok.v and p.status = 'active' and public.can_delegate_to(p.id)
    union all
    -- Other records: the reporting chain. Applications: the application desk (0077).
    select c.id, 'escalate', c.level from public.escalation_chain() c, ok, app where ok.v and not app.v
    union all
    select x.id, k.kind, case when k.kind = 'escalate' then x.level end from public.application_desk() x, ok, app,
      (values ('assign'), ('escalate')) k(kind) where ok.v and app.v
  ),
  people as (select r.id, r.kind, min(r.level) as level from raw r group by r.id, r.kind)
  select x.id, p.full_name, coalesce(d.name, e.designation_id), p.role, x.kind, x.level,
         (select count(*) from public.tasks t where t.kind = 'assignment' and t.assigned_to = x.id and t.status not in ('Completed', 'Cancelled'))
  from people x join public.profiles p on p.id = x.id
  left join public.employees e on e.id = x.id
  left join public.designations d on d.id = e.designation_id
  order by x.kind, x.level nulls first, p.full_name;
$$;

create or replace function public.create_record_task(p_category text, p_student text, p_app text, p_title text, p_description text,
                                                     p_assignee uuid, p_priority text, p_due date, p_notes text default null,
                                                     p_reason text default null, p_request uuid default null,
                                                     p_agency uuid default null, p_linkedin uuid default null, p_client text default null,
                                                     p_university text default null, p_partnership uuid default null, p_lead uuid default null,
                                                     p_assessment text default null, p_preference uuid default null)
returns text language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); ctx jsonb; nm text; rid text; today date := public.company_today(); act text;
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
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference) = 0 then raise exception 'Open a record first'; end if;
  ctx := public.record_task_context(case when p_app is null then p_student end, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference);
  if ctx is null then raise exception 'You do not have access to this record'; end if;
  -- Applications (0077): assign or escalate to the application desk (Partner Success Officers, Senior IRM, Admin).
  if ctx ->> 'kind' = 'application' then
    if p_category = 'escalation' and not exists (select 1 from public.application_desk() x where x.id = p_assignee) then
      raise exception 'Escalate an application to a Partner Success Officer, the Senior IRM or Admin';
    end if;
    if p_category = 'task' and not (public.can_delegate_to(p_assignee) or exists (select 1 from public.application_desk() x where x.id = p_assignee)) then
      raise exception 'You can assign tasks only to your team, eligible Application Team members, Partner Success Officers, the Senior IRM or Admin';
    end if;
  else
    if p_category = 'task' and not public.can_delegate_to(p_assignee) then
      raise exception 'You can assign tasks only to your team or to eligible Application Team members';
    end if;
    if p_category = 'escalation' and not public.can_escalate_to(p_assignee) then
      raise exception 'Escalate only to your reporting manager or a higher authority';
    end if;
  end if;
  select full_name into nm from public.profiles where id = p_assignee;
  insert into public.tasks (kind, category, title, description, assigned_to, assignee, assigned_by, priority, due, status, progress, done, created_by,
                            student_id, application_id, agency_id, linkedin_id, client_id, university_id, uni_partnership_id, lead_id, assessment_id, preference_id,
                            related, notes, escalation_reason, request_id)
  values ('assignment', p_category, btrim(p_title), nullif(btrim(coalesce(p_description, '')), ''), p_assignee, nm, me, p_priority,
          (p_due + time '18:00') at time zone 'Asia/Kolkata', 'Not Started', 0, false, me,
          ctx ->> 'student', ctx ->> 'application', (ctx ->> 'agency')::uuid, (ctx ->> 'linkedin')::uuid, ctx ->> 'client',
          ctx ->> 'university', (ctx ->> 'partnership')::uuid, (ctx ->> 'lead')::uuid, ctx ->> 'assessment', (ctx ->> 'preference')::uuid,
          ctx ->> 'label', nullif(btrim(coalesce(p_notes, '')), ''), nullif(btrim(coalesce(p_reason, '')), ''), p_request)
  returning id into rid;
  insert into public.task_events (task_id, actor, action, detail)
  values (rid, me, 'created', jsonb_build_object('category', p_category, 'assignee', p_assignee, 'due', p_due, 'priority', p_priority,
                                                 'record', ctx ->> 'label', 'record_kind', ctx ->> 'kind', 'original_owner', ctx ->> 'owner_id',
                                                 'reason', nullif(btrim(coalesce(p_reason, '')), '')));
  -- Notification: title and record reference only (no student personal data).
  perform public.notify(array[p_assignee], 'task',
    case when p_category = 'escalation' then 'Escalated to you: ' else 'New task: ' end || btrim(p_title),
    concat_ws(' · ', case when ctx ->> 'kind' in ('student', 'assessment', 'lead') then initcap(replace(ctx ->> 'kind', '_', ' ')) || ' record' else ctx ->> 'label' end,
              'Due ' || to_char(p_due, 'DD Mon YYYY'), p_priority || ' priority', 'from ' || coalesce((select full_name from public.profiles where id = me), 'a colleague')),
    'work/assigned');
  act := case when p_category = 'escalation' then 'task_escalated' else 'task_assigned' end;
  perform public.record_work_activity(me, act, act || ':' || rid, 'task', rid, ctx ->> 'application', ctx ->> 'student', ctx ->> 'client', null, null, 1, btrim(p_title));
  return rid;
end $$;

revoke all on function public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) from public, anon;
revoke all on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text, uuid) from public, anon;
grant execute on function public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) to authenticated;
grant execute on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text, uuid) to authenticated;

-- =============================================================== Log Activity history (application)
-- As 0076, plus: the role of whoever did it, logged activities (Offer Chase, Follow-Up Done, …) and escalation outcomes.
drop function if exists public.application_activity(text);
create or replace function public.application_activity(p_thread text)
returns table (at timestamptz, kind text, title text, from_value text, to_value text, actor text, actor_role text, note text, internal boolean)
language plpgsql stable security definer set search_path = '' as $$
declare pid uuid := public.thread_pref(p_thread); staff boolean := public.is_staff(); rec text; sid text; app public.applications;
begin
  if p_thread is null or not public.chat_thread_access(p_thread) then raise exception 'You do not have access to this application' using errcode = '42501'; end if;
  if pid is not null then
    rec := 'p:' || pid;
    select student_id into sid from public.student_university_preferences where id = pid;
    return query
      select p.created_at, 'created'::text, 'Application imported'::text, null::text, coalesce(public.tracking_label('stage', p.stage_code), p.application_status),
             coalesce((select pr.full_name from public.student_import_batches b join public.profiles pr on pr.id = b.imported_by where b.id = p.import_batch_id), 'Import'),
             (select public.person_role_label(b.imported_by) from public.student_import_batches b where b.id = p.import_batch_id),
             'Created from the student spreadsheet' || coalesce(' · ' || coalesce(u.name, p.university_name), ''), false
      from public.student_university_preferences p left join public.universities u on u.id = p.university_id where p.id = pid
      union all
      select (d.day + time '12:00') at time zone 'Asia/Kolkata', 'sheet', d.title, null, d.val, 'Spreadsheet', null::text, 'Date recorded in the spreadsheet', d.internal
      from public.student_university_preferences p
      cross join lateral (values
        (p.submission_date, 'Application submitted', p.application_submitted, false),
        (p.offer_status_date, 'Offer status', p.offer_status, false),
        (p.current_status_date, 'Current status', p.current_status, true),
        (p.payment_status_date, 'Payment status', p.payment, true),
        (p.visa_status_date, 'Visa status', p.visa_status, false)) d(day, title, val, internal)
      where p.id = pid and d.day is not null and (staff or not d.internal);
  else
    select * into app from public.applications a where a.id = p_thread;
    rec := 'a:' || app.id; sid := app.student_id;
    return query
      select (t.e ->> 'at')::timestamptz, case when t.n = 1 then 'created' else 'status' end,
             case when t.n = 1 then 'Application created' else 'Status changed' end,
             lag(t.e ->> 'status') over (order by t.n), t.e ->> 'status', t.e ->> 'by', null::text, t.e ->> 'note', false
      from jsonb_array_elements(app.timeline) with ordinality t(e, n);
    if staff then
      return query
        select h.at, 'assignment'::text, case when h.previous_staff is null then 'Assigned' else 'Reassigned' end, h.previous_name, h.new_name,
               h.assigned_by_name, public.person_role_label(h.assigned_by), h.reason, true
        from public.application_assignment_history h where h.application_id = app.id
        union all
        select l.at, 'edit', 'Details edited', null, null, coalesce(pr.full_name, 'System'), public.person_role_label(l.actor_id),
               (select string_agg(initcap(replace(f, '_', ' ')), ', ') from jsonb_array_elements_text(l.changes -> 'fields') f
                where f not in ('status', 'assigned_to')), true
        from public.audit_log l left join public.profiles pr on pr.id = l.actor_id
        where l.entity = 'applications' and l.entity_id = app.id and l.action = 'update'
          and exists (select 1 from jsonb_array_elements_text(l.changes -> 'fields') f where f not in ('status', 'assigned_to'));
    end if;
  end if;
  -- Status / offer / visa (everyone), priority / fee / current status (staff), with the reason.
  return query
    select l.changed_at, 'status', case l.field when 'stage' then 'Status changed' when 'offer' then 'Offer status changed' when 'visa' then 'Visa status changed'
                                     when 'current' then 'Current status changed' when 'fee' then 'Payment status changed' else 'Priority changed' end,
           case when l.field = 'priority' then (select x.label from public.application_priorities x where x.code = l.old_value) else public.tracking_label(l.field, l.old_value) end,
           case when l.field = 'priority' then (select x.label from public.application_priorities x where x.code = l.new_value) else public.tracking_label(l.field, l.new_value) end,
           coalesce(pr.full_name, 'System'), public.person_role_label(l.changed_by), l.note, l.field in ('priority', 'fee', 'current')
    from public.application_tracking_log l left join public.profiles pr on pr.id = l.changed_by
    where l.record_id = rec and (staff or l.field in ('stage', 'offer', 'visa'));
  if staff then
    -- Assign / Escalate and what happened to it (Resolved / Not Resolved).
    return query
      select e.at, case when t.category = 'escalation' then 'escalation' else 'assignment' end,
             case when e.action = 'created' then case when t.category = 'escalation' then 'Escalated' else 'Task assigned' end
                  when t.category = 'escalation' and e.action = 'completed' then 'Escalation resolved'
                  when t.category = 'escalation' and e.detail ->> 'outcome' = 'not_resolved' then 'Escalation not resolved'
                  when e.action = 'reassigned' then 'Task reassigned' when e.action = 'completed' then 'Task completed'
                  when e.action = 'reopened' then 'Task reopened' when e.action = 'cancelled' then 'Task cancelled' else 'Task updated' end,
             null, case when e.action in ('created', 'reassigned') then t.assignee end, coalesce(pr.full_name, 'System'), public.person_role_label(e.actor),
             case when e.action = 'created' then concat_ws(' · ', t.title, t.escalation_reason) else concat_ws(' · ', t.title, e.detail ->> 'note') end, true
      from public.tasks t join public.task_events e on e.task_id = t.id left join public.profiles pr on pr.id = e.actor
      where (case when pid is not null then t.preference_id = pid else t.application_id = p_thread end)
        and (e.action in ('created', 'reassigned', 'completed', 'reopened', 'cancelled') or e.detail ->> 'outcome' = 'not_resolved');
    -- Logged activities (Log Activity on the application or the student, for this application).
    return query
      select sa.at, 'logged', case sa.kind when 'course_options' then 'University / course options suggested' when 'offer_followup' then 'Offer follow-up'
                                          when 'case_closed' then 'Case closure' when 'offer_chase' then 'Offer Chase' when 'followup_done' then 'Follow-Up Done' else 'Note' end,
             null, case when sa.outcome is not null then initcap(replace(sa.outcome, '_', ' ')) end,
             coalesce(pr.full_name, 'Employee'), public.person_role_label(sa.employee_id),
             concat_ws(' · ', case when sa.completed_on is not null and sa.completed_on <> (sa.at at time zone 'Asia/Kolkata')::date then 'Done ' || to_char(sa.completed_on, 'DD Mon YYYY') end, sa.note), true
      from public.student_activities sa left join public.profiles pr on pr.id = sa.employee_id
      where (case when pid is not null then sa.preference_id = pid else sa.application_id = p_thread end);
  end if;
  return query
    select f.created_at, 'document', case when f.internal then 'Internal document uploaded' else 'Document uploaded' end, null, f.doc_name,
           f.uploader_name, f.uploader_role_label, concat_ws(' · ', f.file_name, f.description), f.internal
    from (select x.*, case when x.uploader_org = 'SSI GLOBAL' then public.person_role_label(x.uploaded_by) else 'Agent · ' || x.uploader_org end as uploader_role_label
          from public.application_files x) f
    where f.uploaded and (case when pid is not null then f.preference_id = pid else f.application_id = p_thread end) and (staff or not f.internal)
    union all
    select m.created_at, 'message', case when m.internal then 'Internal note' else 'Message' end, null, null, m.sender_name,
           case when m.sender_org = 'SSI GLOBAL' then public.person_role_label(m.sender_id) else 'Agent · ' || m.sender_org end,
           left(m.body, 160) || case when char_length(m.body) > 160 then '…' else '' end, m.internal
    from public.application_messages m
    where m.file_id is null and (case when pid is not null then m.preference_id = pid else m.application_id = p_thread end) and (staff or not m.internal);
end $$;
revoke all on function public.application_activity(text) from public, anon;
grant execute on function public.application_activity(text) to authenticated;

-- =============================================================== Log Activity history (student)
-- Logged activities of one student, with the application each belongs to. Staff only (as student_activities).
create or replace function public.student_activity_history(p_student text)
returns table (at timestamptz, kind text, title text, outcome text, actor text, actor_role text, note text, application text, completed_on date, detail jsonb)
language sql stable security definer set search_path = '' as $$
  select sa.at, sa.kind,
         case sa.kind when 'course_options' then 'University / course options suggested' when 'offer_followup' then 'Offer follow-up'
                      when 'case_closed' then 'Case closure' when 'offer_chase' then 'Offer Chase' when 'followup_done' then 'Follow-Up Done' else 'Note' end,
         sa.outcome, coalesce(pr.full_name, 'Employee'), public.person_role_label(sa.employee_id), sa.note,
         coalesce(a.ref, case when p.id is not null then coalesce(u.name, p.university_name) || coalesce(' · ' || p.course_name, '') end),
         sa.completed_on, sa.detail
  from public.student_activities sa
  left join public.profiles pr on pr.id = sa.employee_id
  left join public.applications a on a.id = sa.application_id
  left join public.student_university_preferences p on p.id = sa.preference_id
  left join public.universities u on u.id = p.university_id
  where sa.student_id = p_student and public.my_profile_ok() and public.is_staff()
    and exists (select 1 from public.students s where s.id = p_student)
    and (public.is_super_admin() or public.staff_can('students') or public.staff_can('students_view') or public.staff_can('applications'))
  order by sa.at desc
  limit 500;
$$;
revoke all on function public.student_activity_history(text) from public, anon;
grant execute on function public.student_activity_history(text) to authenticated;
