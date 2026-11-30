-- 0079_hierarchy_tasks.sql — run after 0078_application_report_feeds.sql
-- (Supabase SQL Editor: Save this query as "0079_hierarchy_tasks")
--
-- Hierarchical assignment and escalation (30 Nov 2026). Work moves DOWN by assignment and UP by escalation,
-- following the reporting relationships kept on employees (reporting_manager_id); nothing is hard-coded per person.
--   Chief Business Officer → Senior IRM → Partnership Officers / Partner Success Officers → Application Executives
--   (Application Team, mapped to their Partner Success Officer through their reporting manager).
-- * Assign: only to employees who report directly to you (CBO → Senior IRM, Senior IRM → PO / PSO, PSO → their
--   Application Executives). No one assigns outside their own line; Admin / HR keep their view of every task but
--   follow their own place in the hierarchy when assigning.
-- * Escalate: only to the next level up — your reporting manager; an Application Executive also to the Partnership
--   Officers under the same Senior IRM. The top of the hierarchy cannot escalate. Applications follow the same rules
--   (the 0077 application desk is withdrawn).
-- * A task can be escalated from My Assigned Tasks: an escalation record linked to the original task (chain kept,
--   the original task stays open as Escalated). Resolving the top escalation resolves the chain below it, puts the
--   original task back In Progress with the resolution, and tells everyone on the chain.
-- * Statuses: New, Assigned, Accepted, In Progress, Pending, Escalated, Resolved, Completed (Cancelled kept).
--   Existing tasks: Not Started → Assigned (own tasks → New), On Hold → Pending. Every change is in the task history.
-- Safe to run more than once.

-- =============================================================== statuses
alter table public.tasks drop constraint if exists tasks_status_check;
alter table public.tasks add constraint tasks_status_check check (status is null or status in
  ('New', 'Assigned', 'Accepted', 'In Progress', 'Pending', 'Escalated', 'Resolved', 'Completed', 'Cancelled', 'Not Started', 'On Hold'));
alter table public.tasks add column if not exists parent_task_id text references public.tasks (id) on delete set null;
alter table public.tasks add column if not exists root_task_id text references public.tasks (id) on delete set null;
alter table public.tasks add column if not exists accepted_at timestamptz;
alter table public.tasks add column if not exists resolution_note text check (char_length(resolution_note) <= 2000);
create index if not exists tasks_parent_idx on public.tasks (parent_task_id) where parent_task_id is not null;
create index if not exists tasks_root_idx on public.tasks (root_task_id) where root_task_id is not null;

-- The two old words are written as the new ones (older functions and clients keep working).
create or replace function public.task_status_words()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.kind = 'assignment' then
    if new.status = 'Not Started' then
      new.status := case when new.assigned_by is null or new.assigned_by = new.assigned_to then 'New' else 'Assigned' end;
    elsif new.status = 'On Hold' then new.status := 'Pending';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists tasks_status_words on public.tasks;
create trigger tasks_status_words before insert or update of status on public.tasks
  for each row execute function public.task_status_words();
update public.tasks set status = status where kind = 'assignment' and status in ('Not Started', 'On Hold');

alter table public.task_events drop constraint if exists task_events_action_check;
alter table public.task_events add constraint task_events_action_check check (action in
  ('created', 'edited', 'reassigned', 'progress', 'completed', 'reopened', 'cancelled', 'accepted', 'escalated', 'resolved'));

-- Resolved counts as closed wherever the code lists the closed statuses.
DO $do$
DECLARE r record; body text;
BEGIN
  FOR r IN SELECT p.oid FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prokind = 'f'
           AND pg_get_functiondef(p.oid) LIKE $q$%('Completed', 'Cancelled')%$q$ LOOP
    body := pg_get_functiondef(r.oid);
    body := replace(body, $q$('Completed', 'Cancelled')$q$, $q$('Completed', 'Cancelled', 'Resolved')$q$);
    EXECUTE body;
  END LOOP;
END $do$;

-- =============================================================== hierarchy
-- Assign: a direct report (current, active). Used by Work Assignment, record tasks and reassignment.
create or replace function public.can_assign_to(p_emp uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_staff() and p_emp is distinct from auth.uid() and exists (
    select 1 from public.employees e join public.profiles p on p.id = e.id
    where e.id = p_emp and p.status = 'active' and e.employment_status <> 'Resigned' and e.reporting_manager_id = auth.uid());
$$;

create or replace function public.can_delegate_to(p_emp uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_emp is not null and public.my_profile_ok() and public.can_assign_to(p_emp);
$$;

-- Escalate: the next level up. Level 1 = your reporting manager; an Application Executive (Application Team) also
-- reaches the Partnership Officers who report to the same Senior IRM as their Partner Success Officer.
create or replace function public.escalation_chain()
returns table (id uuid, level integer)
language sql stable security definer set search_path = '' as $$
  with me as (select e.id, e.reporting_manager_id as mgr, e.designation_id, e.additional_designations from public.employees e where e.id = auth.uid()),
  up as (select m.reporting_manager_id as grand from public.employees m join me on m.id = me.mgr),
  c as (
    select me.mgr as id, 1 as level from me where me.mgr is not null
    union all
    select e.id, 2 from public.employees e, me, up
    where (me.designation_id = 'application_team' or 'application_team' = any (coalesce(me.additional_designations, '{}')))
      and up.grand is not null and e.reporting_manager_id = up.grand
      and (e.designation_id = 'partnership_officer' or 'partnership_officer' = any (coalesce(e.additional_designations, '{}')))
  )
  select c.id, min(c.level)::int from c
  join public.profiles p on p.id = c.id and p.status = 'active' and p.role = any (public.staff_roles())
  left join public.employees e on e.id = c.id
  where c.id <> auth.uid() and coalesce(e.employment_status, 'Active') <> 'Resigned'
  group by c.id;
$$;

create or replace function public.can_escalate_to(p_emp uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.escalation_chain() c where c.id = p_emp);
$$;

-- The people this user may assign to / escalate to (for the forms; the server checks again on save).
create or replace function public.my_task_people()
returns table (id uuid, full_name text, designation text, kind text, level integer)
language sql stable security definer set search_path = '' as $$
  select p.id, p.full_name, coalesce(d.name, e.designation_id), 'assign'::text, null::int
  from public.profiles p join public.employees e on e.id = p.id left join public.designations d on d.id = e.designation_id
  where public.can_assign_to(p.id)
  union all
  select p.id, p.full_name, coalesce(d.name, e.designation_id), 'escalate', c.level
  from public.escalation_chain() c join public.profiles p on p.id = c.id
  left join public.employees e on e.id = p.id left join public.designations d on d.id = e.designation_id
  order by 4, 5 nulls first, 2;
$$;
revoke all on function public.my_task_people() from public, anon;
grant execute on function public.my_task_people() to authenticated;

-- =============================================================== assign / escalate lists (0077 without the application desk)
create or replace function public.record_task_people(p_student text default null, p_app text default null, p_agency uuid default null,
                                                     p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                     p_partnership uuid default null, p_lead uuid default null, p_assessment text default null,
                                                      p_preference uuid default null)
returns table (id uuid, full_name text, designation text, role text, kind text, level integer, open_tasks bigint)
language sql stable security definer set search_path = '' as $$
  with ok as (select public.record_task_context(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference) is not null as v),
  people as (
    -- 0079: strict hierarchy for every record: Assign to direct reports, Escalate to the next level up.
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
  -- 0079: work moves down (direct reports) and escalations up (the next level), for every record.
  if p_category = 'task' and not public.can_delegate_to(p_assignee) then
    raise exception 'You can assign work only to employees who report directly to you';
  end if;
  if p_category = 'escalation' and not public.can_escalate_to(p_assignee) then
    raise exception 'Escalate only to the next level above you in the reporting hierarchy';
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


-- =============================================================== status changes (the person working on it, their managers)
-- Assignee: Accepted, In Progress, Pending (with why), Completed. Escalated / Resolved only through escalate_task and
-- set_escalation_outcome. Completing an escalation is resolving it.
create or replace function public.update_assignment_progress(p_id text, p_status text, p_progress integer, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare t record; prog int; st text := case p_status when 'Not Started' then 'Accepted' when 'On Hold' then 'Pending' else p_status end; act text;
begin
  select * into t from public.tasks where id = p_id and kind = 'assignment' for update;
  if t.id is null then raise exception 'Assignment not found'; end if;
  if not (t.assigned_to = auth.uid() or t.assigned_by = auth.uid() or public.is_super_admin() or public.is_hr() or public.in_my_team(t.assigned_to)) then
    raise exception 'You cannot update this assignment';
  end if;
  if t.status = 'Cancelled' then raise exception 'This assignment was cancelled'; end if;
  if st not in ('Accepted', 'In Progress', 'Pending', 'Completed') then raise exception 'Unknown status'; end if;
  if char_length(coalesce(p_note, '')) > 1000 then raise exception 'The note is too long'; end if;
  if st = 'Pending' and length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Say why the work is pending'; end if;
  if t.category = 'escalation' and st = 'Completed' then
    perform public.set_escalation_outcome(p_id, 'resolved', p_note); return;
  end if;
  if t.status = 'Escalated' and st = 'Completed' then raise exception 'This work is escalated. Complete it once the escalation is resolved.'; end if;
  if t.status = 'Resolved' then raise exception 'This escalation is already resolved'; end if;
  prog := case when st = 'Completed' then 100 when st = 'Accepted' then coalesce(t.progress, 0) else least(greatest(coalesce(p_progress, t.progress), 0), 99) end;
  update public.tasks set status = st, progress = prog, done = (st = 'Completed'),
    completed_at = case when st = 'Completed' then coalesce(t.completed_at, now()) else null end,
    accepted_at = case when st in ('Accepted', 'In Progress', 'Pending', 'Completed') then coalesce(t.accepted_at, now()) else t.accepted_at end,
    last_note = coalesce(nullif(btrim(coalesce(p_note, '')), ''), last_note) where id = p_id;
  act := case when st = 'Completed' and t.status <> 'Completed' then 'completed' when t.status = 'Completed' and st <> 'Completed' then 'reopened'
              when st = 'Accepted' and t.accepted_at is null then 'accepted' else 'progress' end;
  insert into public.task_events (task_id, actor, action, detail) values (p_id, auth.uid(), act,
    jsonb_build_object('status', st, 'from', t.status, 'progress', prog, 'note', nullif(btrim(coalesce(p_note, '')), '')));
  if t.assigned_by is not null and t.assigned_by is distinct from auth.uid() then
    if st = 'Completed' and t.status <> 'Completed' then
      perform public.notify(array[t.assigned_by], 'task', 'Work completed: ' || t.title, (select full_name from public.profiles where id = t.assigned_to), 'hr/work');
    elsif st = 'Pending' then
      perform public.notify(array[t.assigned_by], 'task', 'Work pending: ' || t.title, btrim(p_note), 'hr/work');
    elsif act = 'accepted' then
      perform public.notify(array[t.assigned_by], 'task', case when t.category = 'escalation' then 'Escalation acknowledged: ' else 'Task accepted: ' end || t.title,
        (select full_name from public.profiles where id = t.assigned_to), 'hr/work');
    end if;
  end if;
end $$;

-- =============================================================== escalate a task (from My Assigned Tasks)
create or replace function public.escalate_task(p_task text, p_to uuid, p_reason text, p_details text, p_notes text default null, p_request uuid default null)
returns text language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); t record; rid text; nm text; root text; today date := public.company_today();
begin
  if me is null or not (public.my_profile_ok() and public.is_staff()) then raise exception 'Not permitted'; end if;
  if p_request is not null then
    select id into rid from public.tasks where request_id = p_request and assigned_by = me;
    if rid is not null then return rid; end if;
  end if;
  select * into t from public.tasks where id = p_task and kind = 'assignment' for update;
  if t.id is null then raise exception 'Task not found'; end if;
  if t.assigned_to is distinct from me then raise exception 'Only the person who holds this work can escalate it'; end if;
  if t.done or t.status in ('Cancelled', 'Resolved', 'Completed') then raise exception 'This work is already closed'; end if;
  if exists (select 1 from public.tasks x where x.parent_task_id = p_task and x.category = 'escalation' and not x.done and x.status <> 'Cancelled') then
    raise exception 'This work is already escalated and waiting for a response';
  end if;
  if not public.can_escalate_to(p_to) then raise exception 'Escalate only to the next level above you in the reporting hierarchy'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 10 then raise exception 'Give the reason for the escalation (at least 10 characters)'; end if;
  if length(btrim(coalesce(p_details, ''))) < 10 then raise exception 'Explain the problem in detail (at least 10 characters)'; end if;
  if char_length(coalesce(p_reason, '')) > 2000 or char_length(coalesce(p_details, '')) > 4000 or char_length(coalesce(p_notes, '')) > 2000 then
    raise exception 'The escalation text is too long';
  end if;
  select full_name into nm from public.profiles where id = p_to;
  root := coalesce(t.root_task_id, t.id);
  insert into public.tasks (kind, category, title, description, assigned_to, assignee, assigned_by, priority, due, status, progress, done, created_by,
                            student_id, application_id, agency_id, linkedin_id, client_id, university_id, uni_partnership_id, lead_id, assessment_id, preference_id,
                            related, notes, escalation_reason, request_id, parent_task_id, root_task_id)
  values ('assignment', 'escalation', left('Escalated: ' || regexp_replace(t.title, '^Escalated: ', ''), 300), btrim(p_details), p_to, nm, me, t.priority,
          greatest(t.due, (today + 1 + time '18:00') at time zone 'Asia/Kolkata'), 'Assigned', 0, false, me,
          t.student_id, t.application_id, t.agency_id, t.linkedin_id, t.client_id, t.university_id, t.uni_partnership_id, t.lead_id, t.assessment_id, t.preference_id,
          t.related, nullif(btrim(coalesce(p_notes, '')), ''), btrim(p_reason), p_request, t.id, root)
  returning id into rid;
  update public.tasks set status = 'Escalated', last_note = 'Escalated to ' || nm || ': ' || btrim(p_reason) where id = t.id;
  insert into public.task_events (task_id, actor, action, detail) values
    (t.id, me, 'escalated', jsonb_build_object('status', 'Escalated', 'from', t.status, 'to', p_to, 'escalation', rid, 'reason', btrim(p_reason))),
    (rid, me, 'created', jsonb_build_object('category', 'escalation', 'assignee', p_to, 'parent', t.id, 'root', root, 'reason', btrim(p_reason)));
  perform public.notify(array[p_to], 'task', 'Escalated to you: ' || t.title,
    concat_ws(' · ', t.related, 'from ' || coalesce((select full_name from public.profiles where id = me), 'a colleague')), 'work/assigned');
  perform public.record_work_activity(me, 'task_escalated', 'task_escalated:' || rid, 'task', rid, t.application_id, t.student_id, t.client_id, null, null, 1, t.title);
  return rid;
end $$;
revoke all on function public.escalate_task(text, uuid, text, text, text, uuid) from public, anon;
grant execute on function public.escalate_task(text, uuid, text, text, text, uuid) to authenticated;

-- =============================================================== escalation outcome (0077) + the chain
create or replace function public.set_escalation_outcome(p_id text, p_outcome text, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare t record; n text := nullif(btrim(coalesce(p_note, '')), ''); cur text; par record; who uuid[]; me text;
begin
  select * into t from public.tasks where id = p_id and kind = 'assignment' and category = 'escalation' for update;
  if t.id is null then raise exception 'Escalation not found'; end if;
  if not (t.assigned_to = auth.uid() or t.assigned_by = auth.uid() or public.is_super_admin()) then raise exception 'You cannot update this escalation'; end if;
  if t.status = 'Cancelled' then raise exception 'This escalation was cancelled'; end if;
  if p_outcome not in ('resolved', 'not_resolved') then raise exception 'Choose Resolved or Not Resolved'; end if;
  if p_outcome = 'not_resolved' and char_length(coalesce(n, '')) < 5 then raise exception 'Say why it is not resolved yet'; end if;
  if char_length(coalesce(n, '')) > 2000 then raise exception 'The note is too long'; end if;
  me := coalesce((select full_name from public.profiles where id = auth.uid()), 'A colleague');
  if p_outcome = 'not_resolved' then
    if t.done then raise exception 'This escalation is already resolved. Reopen it first.'; end if;
    update public.tasks set escalation_outcome = 'not_resolved', escalation_outcome_at = now(), escalation_outcome_by = auth.uid(), escalation_outcome_note = n,
      status = case when status in ('Assigned', 'New', 'Accepted') then 'In Progress' else status end, last_note = n,
      accepted_at = coalesce(accepted_at, now()) where id = p_id;
    insert into public.task_events (task_id, actor, action, detail)
    values (p_id, auth.uid(), 'progress', jsonb_build_object('status', 'In Progress', 'outcome', 'not_resolved', 'note', n));
    if t.assigned_by is not null and t.assigned_by is distinct from auth.uid() then
      perform public.notify(array[t.assigned_by], 'task', 'Escalation not resolved: ' || t.title, n, 'hr/work');
    end if;
    return;
  end if;
  if t.done then return; end if;
  -- Resolved: this escalation, then every escalation below it, then the original work goes back to its owner.
  update public.tasks set escalation_outcome = 'resolved', escalation_outcome_at = now(), escalation_outcome_by = auth.uid(), escalation_outcome_note = n,
    status = 'Resolved', progress = 100, done = true, completed_at = now(), resolution_note = n, last_note = coalesce(n, last_note),
    accepted_at = coalesce(accepted_at, now()) where id = p_id;
  insert into public.task_events (task_id, actor, action, detail) values (p_id, auth.uid(), 'resolved', jsonb_build_object('status', 'Resolved', 'note', n));
  who := array_remove(array[t.assigned_by], null);
  cur := t.parent_task_id;
  while cur is not null loop
    select * into par from public.tasks where id = cur for update;
    exit when par.id is null;
    who := who || array_remove(array[par.assigned_to, par.assigned_by], null);
    if par.category = 'escalation' and not par.done and par.status <> 'Cancelled' then
      update public.tasks set escalation_outcome = 'resolved', escalation_outcome_at = now(), escalation_outcome_by = auth.uid(),
        escalation_outcome_note = n, status = 'Resolved', progress = 100, done = true, completed_at = now(),
        resolution_note = 'Resolved at a higher level by ' || me || coalesce(': ' || n, ''), last_note = 'Resolved by ' || me || coalesce(': ' || n, '') where id = par.id;
      insert into public.task_events (task_id, actor, action, detail) values (par.id, auth.uid(), 'resolved', jsonb_build_object('status', 'Resolved', 'note', n, 'by_escalation', p_id));
    elsif par.status = 'Escalated' then
      update public.tasks set status = 'In Progress', resolution_note = 'Escalation resolved by ' || me || coalesce(': ' || n, ''),
        last_note = 'Escalation resolved by ' || me || coalesce(': ' || n, '') where id = par.id;
      insert into public.task_events (task_id, actor, action, detail) values (par.id, auth.uid(), 'progress', jsonb_build_object('status', 'In Progress', 'from', 'Escalated', 'resolution', n, 'by_escalation', p_id));
    end if;
    cur := par.parent_task_id;
  end loop;
  who := array(select distinct x from unnest(who) x where x is distinct from auth.uid());
  if array_length(who, 1) > 0 then
    perform public.notify(who, 'task', 'Escalation resolved: ' || regexp_replace(t.title, '^Escalated: ', ''), concat_ws(' · ', 'by ' || me, n), 'work/assigned');
  end if;
end $$;
revoke all on function public.set_escalation_outcome(text, text, text) from public, anon;
grant execute on function public.set_escalation_outcome(text, text, text) to authenticated;

-- The whole chain of one piece of work (original + escalations), for anyone on it, their managers, HR and Admin.
create or replace function public.task_chain(p_task text)
returns table (id text, parent_task_id text, title text, category text, status text, assigned_by text, assigned_to text, assigned_to_role text,
               priority text, created_at timestamptz, due timestamptz, completed_at timestamptz, reason text, details text, notes text,
               resolution text, outcome text, related text, current_owner boolean)
language plpgsql stable security definer set search_path = '' as $$
declare root text;
begin
  select coalesce(t.root_task_id, t.id) into root from public.tasks t where t.id = p_task;
  if root is null then raise exception 'Task not found'; end if;
  if not exists (select 1 from public.tasks t where (t.id = root or t.root_task_id = root)
                 and (auth.uid() in (t.assigned_to, t.assigned_by) or public.can_see_assignment(t.assigned_to, t.assigned_by))) then
    raise exception 'You cannot see this work' using errcode = '42501';
  end if;
  return query
    select t.id, t.parent_task_id, t.title, coalesce(t.category, 'task'), t.status, pb.full_name, pt.full_name, public.person_role_label(t.assigned_to),
           t.priority, t.created_at, t.due, t.completed_at, t.escalation_reason,
           case when t.category = 'escalation' then t.description end, t.notes, coalesce(t.resolution_note, t.escalation_outcome_note), t.escalation_outcome, t.related,
           not t.done and t.status <> 'Cancelled' and not exists (select 1 from public.tasks c where c.parent_task_id = t.id and not c.done and c.status <> 'Cancelled')
    from public.tasks t left join public.profiles pb on pb.id = t.assigned_by left join public.profiles pt on pt.id = t.assigned_to
    where t.id = root or t.root_task_id = root
    order by t.created_at;
end $$;
revoke all on function public.task_chain(text) from public, anon;
grant execute on function public.task_chain(text) to authenticated;

-- =============================================================== Log Activity: the new task events
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.application_activity(text)'::regprocedure) INTO body;
  IF position('Escalated upward' in body) = 0 THEN
    body := replace(body, $q$when t.category = 'escalation' and e.action = 'completed' then 'Escalation resolved'$q$,
      $q$when e.action = 'resolved' then 'Escalation resolved' when e.action = 'escalated' then 'Escalated upward' when e.action = 'accepted' then 'Task accepted'
                  when t.category = 'escalation' and e.action = 'completed' then 'Escalation resolved'$q$);
    body := replace(body, $q$(e.action in ('created', 'reassigned', 'completed', 'reopened', 'cancelled') or$q$,
      $q$(e.action in ('created', 'reassigned', 'completed', 'reopened', 'cancelled', 'resolved', 'escalated', 'accepted') or$q$);
    EXECUTE body;
  END IF;
END $do$;
