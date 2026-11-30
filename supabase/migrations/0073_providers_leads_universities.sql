-- 0073_providers_leads_universities.sql — run after 0072_onboarding_approval_assignment.sql
-- (Supabase SQL Editor: Save this query as "0073_providers_leads_universities")
--
-- Final specification, Stage D (30 Nov 2026).
-- * Assign to Junior / Escalate to Senior from Education Providers, University Partnerships, Leads and
--   Profile Assessments, with the same task system as every other record (0059 / 0067): one task per
--   submission (request id), linked to the record, notification to the target, history in task_events.
--     Education Providers, University Partnerships — Admin, Senior IRM, Partnership Officer (agency access);
--     Leads — the people who may see the lead (lead_visible); Profile Assessments — staff with Assessments
--     or Students.
-- * Admin (Super Admin) permanent delete for Education Providers and Leads, through the existing
--   deletion framework (preview, typed confirmation, recent sign-in, audit log, never twice).
--     Provider: refused while applications use its courses or commission records point at it; its
--     courses and intakes go with it; a linked University Partnership is kept (unlinked).
--     Lead: its activity history and follow-up tasks go with it; a student created from it is kept.
-- * University Partnerships: address and partnership details; a typed activity log (follow-up, meeting,
--   visit, call, email, note, other) with optional scheduling and completion; the assigned officer is
--   told when someone else schedules something, and every morning about follow-ups due today.
-- * Onboarded University Partnership → Education Provider automatically: linked to an existing provider
--   with the same name and country, otherwise created (name, country, city, website). Never twice.
--   The partnership (contact person, activity history) stays linked to the provider.
-- Safe to run more than once.

-- =============================================================== task links
alter table public.tasks add column if not exists university_id text references public.universities (id) on delete set null;
alter table public.tasks add column if not exists uni_partnership_id uuid references public.university_partnerships (id) on delete set null;
alter table public.tasks add column if not exists lead_id uuid references public.leads (id) on delete set null;
alter table public.tasks add column if not exists assessment_id text references public.assessments (id) on delete set null;
create index if not exists tasks_university_idx on public.tasks (university_id) where university_id is not null;
create index if not exists tasks_uni_partnership_idx on public.tasks (uni_partnership_id) where uni_partnership_id is not null;
create index if not exists tasks_lead_idx on public.tasks (lead_id) where lead_id is not null;
create index if not exists tasks_assessment_idx on public.tasks (assessment_id) where assessment_id is not null;

create or replace function public.provider_work_access()
returns boolean language sql stable security definer set search_path = '' as $$
  select public.my_profile_ok() and public.is_staff() and (public.is_super_admin() or public.agency_access());
$$;
revoke all on function public.provider_work_access() from public, anon;
grant execute on function public.provider_work_access() to authenticated;

drop function if exists public.record_task_context(text, text, uuid, uuid, text);
create or replace function public.record_task_context(p_student text default null, p_app text default null, p_agency uuid default null,
                                                      p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                      p_partnership uuid default null, p_lead uuid default null, p_assessment text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r record; label text;
begin
  if auth.uid() is null or not (public.my_profile_ok() and public.is_staff()) then return null; end if;
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment) <> 1 then return null; end if;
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
  if p_university is not null then
    select u.id, u.name, u.country, (select x.assigned_officer from public.university_partnerships x where x.university_id = u.id order by x.updated_at desc limit 1) as main
      into r from public.universities u where u.id = p_university;
    if r.id is null or not public.provider_work_access() then return null; end if;
    return jsonb_build_object('kind', 'university', 'label', 'Education Provider · ' || r.name || coalesce(' (' || r.country || ')', ''), 'university', p_university,
      'owner_id', r.main, 'owner_name', (select full_name from public.profiles where id = r.main));
  end if;
  if p_partnership is not null then
    select x.id, x.reference, x.institution_name, x.assigned_officer into r from public.university_partnerships x where x.id = p_partnership;
    if r.id is null or not public.provider_work_access() then return null; end if;
    return jsonb_build_object('kind', 'uni_partnership', 'label', 'University Partnership ' || r.reference || ' · ' || r.institution_name, 'partnership', p_partnership,
      'owner_id', r.assigned_officer, 'owner_name', (select full_name from public.profiles where id = r.assigned_officer));
  end if;
  if p_lead is not null then
    select l.id, l.reference, l.name, l.assigned_to, l.created_by into r from public.leads l where l.id = p_lead;
    if r.id is null or not public.lead_visible(r.assigned_to, r.created_by) then return null; end if;
    return jsonb_build_object('kind', 'lead', 'label', 'Lead ' || coalesce(r.reference, '') || ' · ' || coalesce(r.name, ''), 'lead', p_lead,
      'owner_id', r.assigned_to, 'owner_name', (select full_name from public.profiles where id = r.assigned_to));
  end if;
  if p_assessment is not null then
    select a.id, a.student_id into r from public.assessments a where a.id = p_assessment;
    if r.id is null or not (public.is_super_admin() or public.staff_can('assessments') or public.staff_can('students')) then return null; end if;
    return jsonb_build_object('kind', 'assessment', 'label', 'Profile Assessment · ' || coalesce(public.assessment_display_name(p_assessment), p_assessment),
      'assessment', p_assessment, 'student', r.student_id, 'owner_id', null, 'owner_name', null);
  end if;
  select o.id, o.name, o.internal, coalesce((select x.assigned_officer from public.agency_prospects x where x.partner_id = o.id limit 1), o.partnership_officer_id) as main
    into r from public.partners o where o.id = p_client;
  if r.id is null or r.internal or not public.client_directory_access() then return null; end if;
  return jsonb_build_object('kind', 'client', 'label', 'Client · ' || r.name, 'client', p_client,
    'owner_id', r.main, 'owner_name', (select full_name from public.profiles where id = r.main));
end $$;

-- Assessment label: student name, or the name typed on the assessment (Stage E adds standalone details).
create or replace function public.assessment_display_name(p_id text)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(s.first_name || ' ' || s.last_name), ''), 'Assessment')
  from public.assessments a left join public.students s on s.id = a.student_id where a.id = p_id;
$$;
revoke all on function public.assessment_display_name(text) from public, anon;

drop function if exists public.record_task_people(text, text, uuid, uuid, text);
create or replace function public.record_task_people(p_student text default null, p_app text default null, p_agency uuid default null,
                                                     p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                     p_partnership uuid default null, p_lead uuid default null, p_assessment text default null)
returns table (id uuid, full_name text, designation text, role text, kind text, level integer, open_tasks bigint)
language sql stable security definer set search_path = '' as $$
  with ok as (select public.record_task_context(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment) is not null as v),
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

drop function if exists public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text);
create or replace function public.create_record_task(p_category text, p_student text, p_app text, p_title text, p_description text,
                                                     p_assignee uuid, p_priority text, p_due date, p_notes text default null,
                                                     p_reason text default null, p_request uuid default null,
                                                     p_agency uuid default null, p_linkedin uuid default null, p_client text default null,
                                                     p_university text default null, p_partnership uuid default null, p_lead uuid default null,
                                                     p_assessment text default null)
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
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment) = 0 then raise exception 'Open a record first'; end if;
  ctx := public.record_task_context(case when p_app is null then p_student end, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment);
  if ctx is null then raise exception 'You do not have access to this record'; end if;
  if p_category = 'task' and not public.can_delegate_to(p_assignee) then
    raise exception 'You can assign tasks only to your team or to eligible Application Team members';
  end if;
  if p_category = 'escalation' and not public.can_escalate_to(p_assignee) then
    raise exception 'Escalate only to your reporting manager or a higher authority';
  end if;
  select full_name into nm from public.profiles where id = p_assignee;
  insert into public.tasks (kind, category, title, description, assigned_to, assignee, assigned_by, priority, due, status, progress, done, created_by,
                            student_id, application_id, agency_id, linkedin_id, client_id, university_id, uni_partnership_id, lead_id, assessment_id,
                            related, notes, escalation_reason, request_id)
  values ('assignment', p_category, btrim(p_title), nullif(btrim(coalesce(p_description, '')), ''), p_assignee, nm, me, p_priority,
          (p_due + time '18:00') at time zone 'Asia/Kolkata', 'Not Started', 0, false, me,
          ctx ->> 'student', ctx ->> 'application', (ctx ->> 'agency')::uuid, (ctx ->> 'linkedin')::uuid, ctx ->> 'client',
          ctx ->> 'university', (ctx ->> 'partnership')::uuid, (ctx ->> 'lead')::uuid, ctx ->> 'assessment',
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

revoke all on function public.record_task_context(text, text, uuid, uuid, text, text, uuid, uuid, text) from public, anon;
revoke all on function public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text) from public, anon;
revoke all on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text) from public, anon;
grant execute on function public.record_task_context(text, text, uuid, uuid, text, text, uuid, uuid, text) to authenticated;
grant execute on function public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text) to authenticated;
grant execute on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text) to authenticated;

-- =============================================================== permanent delete: providers and leads
do $$ begin
  if exists (select 1 from pg_proc where proname = 'deletion_preview' and pronamespace = 'public'::regnamespace)
     and not exists (select 1 from pg_proc where proname = 'deletion_preview_core' and pronamespace = 'public'::regnamespace) then
    alter function public.deletion_preview(text, text[]) rename to deletion_preview_core;
    alter function public.delete_records(text, text[], text, boolean, uuid) rename to delete_records_core;
  end if;
end $$;
revoke all on function public.deletion_preview_core(text, text[]) from public, anon, authenticated;
revoke all on function public.delete_records_core(text, text[], text, boolean, uuid) from public, anon, authenticated;

create or replace function public.deletion_preview(p_kind text, p_ids text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare out jsonb := '[]'; i text; blockers text[]; related jsonb; nm text; ref text; n bigint; r record; kept jsonb;
begin
  if p_kind not in ('provider', 'lead') then return public.deletion_preview_core(p_kind, p_ids); end if;
  if not public.is_super_admin() then raise exception 'Only a Super Admin can permanently delete records'; end if;
  if coalesce(cardinality(p_ids), 0) = 0 then raise exception 'Select at least one record'; end if;
  if cardinality(p_ids) > 100 then raise exception 'Delete at most 100 records at a time'; end if;
  foreach i in array (select array_agg(distinct x) from unnest(p_ids) x) loop
    blockers := '{}'; related := '{}'; kept := '{}';
    if p_kind = 'provider' then
      select * into r from public.universities where id = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := r.name; ref := r.country;
      select count(*) into n from public.applications where university_id = i;
      if n > 0 then blockers := blockers || format('%s application(s) use this provider — applications are never deleted with a provider.', n); end if;
      select count(*) into n from public.commission_records where university_id = i;
      if n > 0 then blockers := blockers || format('%s commission record(s) point at this provider. Remove them in Commission Management first.', n); end if;
      select count(*) into n from public.assessments a join public.courses c on c.id = a.course_id where c.university_id = i;
      if n > 0 then blockers := blockers || format('%s profile assessment(s) use its courses.', n); end if;
      related := jsonb_build_object('Courses', (select count(*) from public.courses where university_id = i),
                                    'Course intakes', (select count(*) from public.course_intakes ci join public.courses c on c.id = ci.course_id where c.university_id = i));
      kept := jsonb_build_object('University Partnership (unlinked)', (select count(*) from public.university_partnerships where university_id = i),
                                 'Student university choices (unlinked)', (select count(*) from public.student_university_preferences where university_id = i),
                                 'Tasks (unlinked)', (select count(*) from public.tasks where university_id = i));
    else
      select * into r from public.leads where id::text = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := coalesce(r.name, r.reference); ref := r.reference;
      related := jsonb_build_object('Lead activity history', (select count(*) from public.lead_activities where lead_id = r.id),
                                    'Lead follow-up tasks', (select count(*) from public.lead_tasks where lead_id = r.id));
      kept := jsonb_build_object('Student created from it (kept)', (select count(*) from public.students where lead_id = r.id),
                                 'Tasks (unlinked)', (select count(*) from public.tasks where lead_id = r.id));
    end if;
    out := out || jsonb_build_object('id', i, 'exists', true, 'name', nm, 'reference', ref, 'type', p_kind, 'related', related, 'kept', kept,
      'affected', 1 + coalesce((select sum(v::bigint) from jsonb_each_text(related) x(k, v)), 0),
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
  if p_kind not in ('provider', 'lead') then return public.delete_records_core(p_kind, p_ids, p_confirm, p_include_logins, p_request); end if;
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
    if p_kind = 'provider' then
      delete from public.universities where id = i;            -- courses and intakes cascade; links are set to null
    else
      delete from public.leads where id::text = i;             -- activities and lead tasks cascade; students keep lead_id null
    end if;
    insert into public.audit_log (actor_id, actor_role, action, entity, entity_id, partner_id, changes)
    values (me, 'super_admin', 'record_deleted', p_kind, i, null,
            jsonb_build_object('name', it ->> 'name', 'reference', it ->> 'reference', 'related', it -> 'related', 'kept', it -> 'kept', 'request', p_request));
    done := done || jsonb_build_object('id', i, 'name', it ->> 'name');
  end loop;
  return jsonb_build_object('deleted', done, 'skipped', skipped);
end $$;
revoke all on function public.delete_records(text, text[], text, boolean, uuid) from public, anon;
grant execute on function public.delete_records(text, text[], text, boolean, uuid) to authenticated;

-- =============================================================== University Partnerships
alter table public.university_partnerships add column if not exists address text check (char_length(address) <= 500);
alter table public.university_partnerships add column if not exists partnership_details text check (char_length(partnership_details) <= 4000);
alter table public.university_partnership_notes add column if not exists scheduled_at timestamptz;
alter table public.university_partnership_notes add column if not exists completed_at timestamptz;
alter table public.university_partnership_notes add column if not exists completed_by uuid;
alter table public.university_partnership_notes add column if not exists request_key uuid;
create unique index if not exists university_partnership_notes_request_idx on public.university_partnership_notes (request_key) where request_key is not null;
create index if not exists university_partnership_notes_due_idx on public.university_partnership_notes (scheduled_at) where scheduled_at is not null and completed_at is null;

-- Address and partnership details, saved with the existing form (the rest stays in save_university_partnership).
create or replace function public.save_university_partnership_extra(p_id uuid, p_address text, p_details text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.agency_access() then raise exception 'Not allowed to manage university partnerships'; end if;
  if char_length(coalesce(p_address, '')) > 500 or char_length(coalesce(p_details, '')) > 4000 then raise exception 'Too long'; end if;
  update public.university_partnerships set address = nullif(btrim(coalesce(p_address, '')), ''), partnership_details = nullif(btrim(coalesce(p_details, '')), ''),
    updated_by = auth.uid(), updated_at = now()
  where id = p_id;
  if not found then raise exception 'Not found'; end if;
end $$;
revoke all on function public.save_university_partnership_extra(uuid, text, text) from public, anon;
grant execute on function public.save_university_partnership_extra(uuid, text, text) to authenticated;

-- Activity log: follow-up, meeting, visit, call, email, note, other — optionally scheduled.
create or replace function public.log_university_activity(p_id uuid, p_kind text, p_note text, p_scheduled timestamptz default null, p_request uuid default null)
returns bigint language plpgsql security definer set search_path = '' as $$
declare r record; nid bigint; me uuid := auth.uid();
begin
  if not public.agency_access() then raise exception 'Not allowed to manage university partnerships'; end if;
  if coalesce(p_kind, '') not in ('follow_up', 'meeting', 'visit', 'call', 'email', 'note', 'other') then raise exception 'Choose the activity type'; end if;
  if p_request is not null then
    select id into nid from public.university_partnership_notes where request_key = p_request;
    if nid is not null then return nid; end if;
  end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 1 and 4000 then raise exception 'Add a note (up to 4000 characters)'; end if;
  if p_kind in ('follow_up', 'meeting', 'visit') and p_scheduled is null and p_kind <> 'visit' then raise exception 'Choose when it is scheduled'; end if;
  select * into r from public.university_partnerships where id = p_id for update;
  if r.id is null then raise exception 'Not found'; end if;
  insert into public.university_partnership_notes (partnership_id, kind, note, detail, author, scheduled_at, request_key)
  values (p_id, p_kind, btrim(p_note), jsonb_build_object('status', r.status), me, p_scheduled, p_request)
  returning id into nid;
  if p_kind = 'follow_up' and p_scheduled is not null then
    update public.university_partnerships set follow_up_date = (p_scheduled at time zone 'Asia/Kolkata')::date, updated_by = me, updated_at = now() where id = p_id;
  end if;
  if p_kind = 'meeting' then perform public.record_work_activity(public.my_employee_id(), 'university_meeting', 'up-meeting:' || p_id || ':' || nid, 'university', p_id::text); end if;
  perform public.record_work_activity(public.my_employee_id(), 'university_contact', 'up-contact:' || p_id, 'university', p_id::text);
  -- The assigned officer hears about something scheduled on their partnership by someone else.
  if p_scheduled is not null and r.assigned_officer is not null and r.assigned_officer is distinct from me then
    perform public.notify(array[r.assigned_officer], 'partner',
      initcap(replace(p_kind, '_', '-')) || ' scheduled · ' || r.institution_name,
      concat_ws(' · ', r.reference, to_char(p_scheduled at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI'), 'by ' || (select full_name from public.profiles where id = me)),
      'university-partnerships?open=' || p_id);
  end if;
  return nid;
end $$;
revoke all on function public.log_university_activity(uuid, text, text, timestamptz, uuid) from public, anon;
grant execute on function public.log_university_activity(uuid, text, text, timestamptz, uuid) to authenticated;

create or replace function public.complete_university_activity(p_note_id bigint, p_outcome text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare n record;
begin
  if not public.agency_access() then raise exception 'Not allowed to manage university partnerships'; end if;
  select * into n from public.university_partnership_notes where id = p_note_id for update;
  if n.id is null or n.scheduled_at is null then raise exception 'Not a scheduled activity'; end if;
  if n.completed_at is not null then return; end if;
  if char_length(coalesce(p_outcome, '')) > 2000 then raise exception 'The outcome is too long'; end if;
  update public.university_partnership_notes set completed_at = now(), completed_by = auth.uid(),
    detail = detail || jsonb_build_object('outcome', nullif(btrim(coalesce(p_outcome, '')), ''))
  where id = p_note_id;
end $$;
revoke all on function public.complete_university_activity(bigint, text) from public, anon;
grant execute on function public.complete_university_activity(bigint, text) to authenticated;

-- Every morning (07:30 IST): follow-ups and meetings due today, to the partnership's officer (once a day).
create or replace function public.send_university_followup_reminders()
returns integer language plpgsql security definer set search_path = '' as $$
declare r record; n integer := 0; today date := public.company_today();
begin
  for r in
    select x.assigned_officer as who, x.id, x.institution_name, x.reference, count(*) as due
    from public.university_partnership_notes t join public.university_partnerships x on x.id = t.partnership_id
    where t.scheduled_at is not null and t.completed_at is null and (t.scheduled_at at time zone 'Asia/Kolkata')::date <= today
      and x.assigned_officer is not null and x.status not in ('closed')
    group by 1, 2, 3, 4
  loop
    if not exists (select 1 from public.notifications where user_id = r.who and link = 'university-partnerships?open=' || r.id
                   and title like 'Follow-up due%' and created_at >= (today::timestamp at time zone 'Asia/Kolkata')) then
      perform public.notify(array[r.who], 'partner', 'Follow-up due · ' || r.institution_name,
        concat_ws(' · ', r.reference, r.due || ' scheduled activit' || case when r.due = 1 then 'y' else 'ies' end || ' due'),
        'university-partnerships?open=' || r.id);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
revoke all on function public.send_university_followup_reminders() from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'ssi-university-followups';
    perform cron.schedule('ssi-university-followups', '0 2 * * *', 'select public.send_university_followup_reminders()');
  end if;
end $$;

-- =============================================================== Onboarded → Education Provider
create or replace function public.university_partnership_provider_link()
returns trigger language plpgsql security definer set search_path = '' as $$
declare uid text; created boolean := false;
begin
  if new.status <> 'onboarded' or new.university_id is not null then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'onboarded' and old.university_id is not distinct from new.university_id then return new; end if;
  -- An existing provider with the same name and country: link it (never a second record).
  select u.id into uid from public.universities u
  where lower(regexp_replace(btrim(u.name), '\s+', ' ', 'g')) = lower(regexp_replace(btrim(new.institution_name), '\s+', ' ', 'g'))
    and public.norm_country(u.country) is not distinct from public.norm_country(coalesce(new.country, u.country))
  order by u.id limit 1;
  if uid is null then
    insert into public.universities (name, country, city, website, partner_since, type)
    values (btrim(new.institution_name), coalesce(public.norm_country(new.country), 'Not specified'), new.city, new.website,
            to_char(public.company_today(), 'YYYY'), 'Private')
    returning id into uid;
    created := true;
  end if;
  new.university_id := uid;
  perform set_config('ssi.provider_created', case when created then 'on' else '' end, true);
  return new;
end $$;
drop trigger if exists university_partnerships_provider_link on public.university_partnerships;
create trigger university_partnerships_provider_link before insert or update of status, university_id on public.university_partnerships
  for each row execute function public.university_partnership_provider_link();

-- History line once the row exists: which provider it now belongs to.
create or replace function public.university_partnership_provider_logged()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'onboarded' and new.university_id is not null and (tg_op = 'INSERT' or old.university_id is distinct from new.university_id) then
    insert into public.university_partnership_notes (partnership_id, kind, note, detail, author)
    values (new.id, 'provider_linked',
            case when coalesce(current_setting('ssi.provider_created', true), '') = 'on' then 'Added to Education Providers' else 'Linked to the Education Provider' end,
            jsonb_build_object('university_id', new.university_id), auth.uid());
    perform set_config('ssi.provider_created', '', true);
  end if;
  return null;
end $$;
drop trigger if exists university_partnerships_provider_logged on public.university_partnerships;
create trigger university_partnerships_provider_logged after insert or update of status, university_id on public.university_partnerships
  for each row execute function public.university_partnership_provider_logged();

-- Onboarded before this migration: link them now (same rules).
update public.university_partnerships set status = status where status = 'onboarded' and university_id is null;

-- =============================================================== sidebar: order of items inside a section
-- Presentation only, the user's own row (0057). Stored under sidebar_order.__items.<set>.<section>.
-- The menu itself still comes from the user's permissions: a saved order can only sort what they may see.
create or replace function public.save_sidebar_items(p_set text, p_section text, p_order text[])
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare me uuid := auth.uid(); clean text[]; res jsonb;
begin
  if me is null then raise exception 'Sign in again'; end if;
  if p_set !~ '^[a-z_]{2,40}$' or p_section !~ '^[a-z0-9-]{1,40}$' then raise exception 'Unknown navigation'; end if;
  if coalesce(cardinality(p_order), 0) > 60 then raise exception 'Too many items'; end if;
  clean := array(select x from (select x, min(n) as n from unnest(coalesce(p_order, '{}')) with ordinality u(x, n)
                                where x ~ '^[a-z0-9/_-]{1,80}$' group by x) t order by n);
  insert into public.user_preferences (user_id, sidebar_order) values (me, '{}') on conflict (user_id) do nothing;
  update public.user_preferences
     set sidebar_order = case when coalesce(cardinality(clean), 0) = 0 then sidebar_order #- array['__items', p_set, p_section]
                              else sidebar_order || jsonb_build_object('__items', coalesce(sidebar_order -> '__items', '{}')
                                     || jsonb_build_object(p_set, coalesce(sidebar_order -> '__items' -> p_set, '{}') || jsonb_build_object(p_section, to_jsonb(clean)))) end,
         updated_at = now()
   where user_id = me
  returning sidebar_order into res;
  return res;
end $$;
revoke all on function public.save_sidebar_items(text, text, text[]) from public, anon;
grant execute on function public.save_sidebar_items(text, text, text[]) to authenticated;
