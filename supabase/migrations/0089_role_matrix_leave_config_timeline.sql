-- 0089_role_matrix_leave_config_timeline.sql — run after 0088_registrations_students_escalation_universities.sql
-- (Supabase SQL Editor: Save this query as "0089_role_matrix_leave_config_timeline")
--
-- 3 Dec 2026.
-- A. Assign / Escalate by role (permission matrix). Who may assign to / escalate to whom is decided by the
--    employee's designation, not by the reporting line, for the five roles of the matrix:
--      Chief Business Officer  assign: Senior IRM, Partnership Officer, PSO, Application Executive · escalate: —
--      Senior IRM               assign: Partnership Officer, PSO, Application Executive         · escalate: CBO
--      Partnership Officer      assign: PSO, Application Executive                              · escalate: Senior IRM, CBO
--      Partner Success Officer  assign: Partnership Officer, the other PSO, Application Exec.   · escalate: Senior IRM, CBO
--      Application Executive    assign: —                                                       · escalate: PO, PSO, Senior IRM, CBO
--    The matrix is a table (task_route_rules) read by can_assign_to / escalation_chain, so every module that
--    raises tasks (records, Work Assignment, task escalation) follows it and the server refuses anything else.
--    Employees outside the matrix (HR …) keep the 0079 reporting-line rules. The Chief Business Officer sees all
--    assigned work. record_task_case(): the case reference (student, Student ID, application) and the employee
--    currently responsible, for the Assign / Escalate form.
-- B. Leave configuration (Admin): weekly-off rules by company, office location, department, shift or employee,
--    each with an effective date range, so changing the weekly off never rewrites past days. Backdating needs a
--    reason and is audited. Types of off (leave_types) can be added; whether a type is paid (balance) or Loss of Pay
--    cannot change once leave was taken with it (history stays correct). Super Admin only.
--    is_working_day() reads the rules, so attendance, leave days, calendars, LOP and payroll follow them.
-- C. Daily Work Report timeline: who did it, the student (name, Student ID), application, university / course, the
--    Log Activity option, details, notes and a link to the record. The submitted-report snapshot keeps the same.
-- Safe to run more than once.

-- =============================================================== A. permission matrix
create table if not exists public.task_route_rules (
  from_designation text not null,
  to_designation   text not null,
  action           text not null check (action in ('assign', 'escalate')),
  primary key (from_designation, to_designation, action)
);
alter table public.task_route_rules enable row level security;
revoke all on public.task_route_rules from anon, authenticated;
grant select on public.task_route_rules to authenticated;
drop policy if exists "task route rules: read" on public.task_route_rules;
create policy "task route rules: read" on public.task_route_rules for select to authenticated using ((select public.is_staff()));

insert into public.task_route_rules (from_designation, to_designation, action) values
  ('chief_business_officer', 'senior_international_recruitment_manager', 'assign'),
  ('chief_business_officer', 'partnership_officer', 'assign'),
  ('chief_business_officer', 'partner_success_officer', 'assign'),
  ('chief_business_officer', 'application_team', 'assign'),
  ('senior_international_recruitment_manager', 'partnership_officer', 'assign'),
  ('senior_international_recruitment_manager', 'partner_success_officer', 'assign'),
  ('senior_international_recruitment_manager', 'application_team', 'assign'),
  ('senior_international_recruitment_manager', 'chief_business_officer', 'escalate'),
  ('partnership_officer', 'partner_success_officer', 'assign'),
  ('partnership_officer', 'application_team', 'assign'),
  ('partnership_officer', 'senior_international_recruitment_manager', 'escalate'),
  ('partnership_officer', 'chief_business_officer', 'escalate'),
  ('partner_success_officer', 'partnership_officer', 'assign'),
  ('partner_success_officer', 'partner_success_officer', 'assign'),       -- the other PSO (never yourself)
  ('partner_success_officer', 'application_team', 'assign'),
  ('partner_success_officer', 'senior_international_recruitment_manager', 'escalate'),
  ('partner_success_officer', 'chief_business_officer', 'escalate'),
  ('application_team', 'partnership_officer', 'escalate'),
  ('application_team', 'partner_success_officer', 'escalate'),
  ('application_team', 'senior_international_recruitment_manager', 'escalate'),
  ('application_team', 'chief_business_officer', 'escalate')
on conflict do nothing;

-- The matrix roles an employee holds (main + additional designations).
create or replace function public.task_matrix_roles(p_emp uuid)
returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce(array(
    select distinct x from public.employees e, unnest(array[e.designation_id] || coalesce(e.additional_designations, '{}')) x
    where e.id = p_emp and x in (select from_designation from public.task_route_rules union select to_designation from public.task_route_rules)), '{}');
$$;

-- 1 = top. Used to order the escalation list (nearest level first).
create or replace function public.task_matrix_rank(p_designation text)
returns integer language sql immutable set search_path = '' as $$
  select case p_designation when 'chief_business_officer' then 1 when 'senior_international_recruitment_manager' then 2
                            when 'partnership_officer' then 3 when 'partner_success_officer' then 3 when 'application_team' then 4 end;
$$;

-- Assign: matrix roles follow the matrix; everyone else keeps the 0079 rule (a direct report).
create or replace function public.can_assign_to(p_emp uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  with mine as (select public.task_matrix_roles(auth.uid()) as r)
  select public.is_staff() and p_emp is distinct from auth.uid() and exists (
    select 1 from public.employees e join public.profiles p on p.id = e.id, mine
    where e.id = p_emp and p.status = 'active' and e.employment_status <> 'Resigned'
      and case when cardinality(mine.r) > 0
               then p.role = any (public.staff_roles()) and exists (
                      select 1 from public.task_route_rules x
                      where x.action = 'assign' and x.from_designation = any (mine.r) and x.to_designation = any (public.task_matrix_roles(e.id)))
               else e.reporting_manager_id = auth.uid() end);
$$;

-- Escalate: matrix roles follow the matrix (level = how many levels up); everyone else keeps the 0088 rule.
create or replace function public.escalation_chain()
returns table (id uuid, level integer)
language sql stable security definer set search_path = '' as $$
  with mine as (select public.task_matrix_roles(auth.uid()) as r),
  my_rank as (select min(public.task_matrix_rank(x)) as k from mine, unnest(mine.r) x),
  matrix as (
    select e.id, greatest(my_rank.k - min(public.task_matrix_rank(t.x)), 1) as level
    from public.employees e, mine, my_rank, unnest(public.task_matrix_roles(e.id)) t(x)
    where cardinality(mine.r) > 0
      and exists (select 1 from public.task_route_rules rr where rr.action = 'escalate' and rr.from_designation = any (mine.r) and rr.to_designation = t.x)
    group by e.id, my_rank.k
  ),
  me as (select e.id, e.reporting_manager_id as mgr, e.designation_id, e.additional_designations from public.employees e, mine where e.id = auth.uid() and cardinality(mine.r) = 0),
  up as (select m.reporting_manager_id as grand from public.employees m join me on m.id = me.mgr),
  app_exec as (select exists (select 1 from me where me.designation_id = 'application_team' or 'application_team' = any (coalesce(me.additional_designations, '{}'))) as v),
  c as (
    select matrix.id, matrix.level from matrix
    union all
    select me.mgr, 1 from me where me.mgr is not null
    union all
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

-- The Chief Business Officer sees all assigned work and its progress.
create or replace function public.can_see_assignment(p_assignee uuid, p_by uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_staff() and (auth.uid() = p_assignee or auth.uid() = p_by or public.is_super_admin() or public.is_hr()
                                or 'chief_business_officer' = any (public.task_matrix_roles(auth.uid()))
                                or (p_assignee is not null and public.in_my_team(p_assignee)));
$$;

-- The refusal messages name the role rule instead of the reporting line.
DO $do$
DECLARE r record; body text;
BEGIN
  FOR r IN SELECT p.oid FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prokind = 'f'
           AND (pg_get_functiondef(p.oid) LIKE '%You can assign work only to employees who report directly to you%'
             OR pg_get_functiondef(p.oid) LIKE '%Escalate only to the next level above you in the reporting hierarchy%'
             OR pg_get_functiondef(p.oid) LIKE '%You can only assign work to current employees in your team%') LOOP
    body := pg_get_functiondef(r.oid);
    body := replace(body, 'You can assign work only to employees who report directly to you', 'Your role cannot assign work to this employee');
    body := replace(body, 'You can only assign work to current employees in your team', 'Your role cannot assign work to this employee');
    body := replace(body, 'Escalate only to the next level above you in the reporting hierarchy', 'Your role cannot escalate to this employee');
    EXECUTE body;
  END LOOP;
END $do$;

-- The case behind an Assign / Escalate form: student, Student ID, application and who is responsible now
-- (the holder of the newest open task on this record; otherwise the record's owner).
create or replace function public.record_task_case(p_student text default null, p_app text default null, p_agency uuid default null,
                                                   p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                   p_partnership uuid default null, p_lead uuid default null, p_assessment text default null,
                                                   p_preference uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare ctx jsonb; sid text; s_name text; s_no bigint; a_ref text; a_uni text; a_course text; c_to uuid; c_name text; c_cat text; c_status text;
begin
  ctx := public.record_task_context(case when p_app is null then p_student end, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference);
  if ctx is null then return null; end if;
  sid := ctx ->> 'student';
  if sid is not null then select btrim(x.first_name || ' ' || x.last_name), x.student_no into s_name, s_no from public.students x where x.id = sid; end if;
  if p_app is not null then
    select a.ref, u.name, c.name into a_ref, a_uni, a_course
    from public.applications a left join public.universities u on u.id = a.university_id left join public.courses c on c.id = a.course_id where a.id = p_app;
  elsif p_preference is not null then
    select coalesce(u.name, p.university_name), p.course_name into a_uni, a_course
    from public.student_university_preferences p left join public.universities u on u.id = p.university_id where p.id = p_preference;
  end if;
  select t.assigned_to, pt.full_name, t.category, t.status into c_to, c_name, c_cat, c_status
  from public.tasks t left join public.profiles pt on pt.id = t.assigned_to
  where t.kind = 'assignment' and not t.done and t.status <> 'Cancelled'
    and ((p_app is not null and t.application_id = p_app) or (p_app is null and p_preference is not null and t.preference_id = p_preference)
      or (p_app is null and p_preference is null and p_student is not null and t.student_id = p_student and t.application_id is null and t.preference_id is null)
      or (p_agency is not null and t.agency_id = p_agency) or (p_linkedin is not null and t.linkedin_id = p_linkedin)
      or (p_client is not null and t.client_id = p_client) or (p_university is not null and t.university_id = p_university)
      or (p_partnership is not null and t.uni_partnership_id = p_partnership) or (p_lead is not null and t.lead_id = p_lead)
      or (p_assessment is not null and t.assessment_id = p_assessment))
    and not exists (select 1 from public.tasks c where c.parent_task_id = t.id and not c.done and c.status <> 'Cancelled')
  order by t.created_at desc limit 1;
  return ctx || jsonb_build_object(
    'student_name', nullif(s_name, ''), 'student_no', s_no,
    'student_ref', case when s_no is not null then 'STU' || lpad(s_no::text, 6, '0') end,
    'application_ref', a_ref, 'university', nullif(a_uni, ''), 'course', nullif(a_course, ''),
    'responsible_id', coalesce(c_to, (ctx ->> 'owner_id')::uuid),
    'responsible_name', coalesce(c_name, ctx ->> 'owner_name'),
    'responsible_status', case when c_to is not null then c_status end,
    'responsible_via', case when c_to is not null then coalesce(c_cat, 'task') end);
end $$;
revoke all on function public.record_task_case(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) from public, anon;
grant execute on function public.record_task_case(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) to authenticated;
revoke all on function public.task_matrix_roles(uuid) from public, anon;
grant execute on function public.task_matrix_roles(uuid) to authenticated;

-- =============================================================== B. weekly off rules
create table if not exists public.weekly_off_rules (
  id             uuid primary key default gen_random_uuid(),
  scope          text not null check (scope in ('company', 'location', 'department', 'shift', 'employee')),
  scope_id       text,
  off_days       integer[] not null default '{}',
  effective_from date not null,
  effective_to   date,
  note           text check (char_length(note) <= 1000),
  created_by     uuid,
  created_at     timestamptz not null default now(),
  updated_by     uuid,
  updated_at     timestamptz not null default now(),
  constraint weekly_off_days check (off_days <@ '{1,2,3,4,5,6,7}' and cardinality(off_days) <= 6),
  constraint weekly_off_scope check ((scope = 'company') = (scope_id is null)),
  constraint weekly_off_range check (effective_to is null or effective_to >= effective_from)
);
create index if not exists weekly_off_rules_scope_idx on public.weekly_off_rules (scope, scope_id, effective_from);
alter table public.weekly_off_rules enable row level security;
revoke all on public.weekly_off_rules from anon, authenticated;
grant select on public.weekly_off_rules to authenticated;
drop policy if exists "weekly off rules: read" on public.weekly_off_rules;
create policy "weekly off rules: read" on public.weekly_off_rules for select to authenticated using ((select public.is_staff()));
drop trigger if exists weekly_off_rules_audit on public.weekly_off_rules;
create trigger weekly_off_rules_audit after insert or update or delete on public.weekly_off_rules for each row execute function public.audit_row();
drop trigger if exists leave_types_audit on public.leave_types;
create trigger leave_types_audit after insert or update or delete on public.leave_types for each row execute function public.audit_row();
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'weekly_off_rules') then
    alter publication supabase_realtime add table public.weekly_off_rules;
  end if;
end $$;

-- The weekly off that applies to one employee on one day: the most specific rule in force that day
-- (employee > shift > department > office location > company), else the shift's working days (as before).
create or replace function public.weekly_off_rule_for(p_emp uuid, p_date date)
returns integer[] language sql stable security definer set search_path = '' as $$
  select w.off_days from public.weekly_off_rules w, public.employees e
  where e.id = p_emp and p_date >= w.effective_from and (w.effective_to is null or p_date <= w.effective_to)
    and (w.scope = 'company' or (w.scope = 'employee' and w.scope_id = e.id::text) or (w.scope = 'shift' and w.scope_id = e.shift_id)
         or (w.scope = 'department' and w.scope_id = e.department_id) or (w.scope = 'location' and w.scope_id = e.work_location))
  order by case w.scope when 'employee' then 1 when 'shift' then 2 when 'department' then 3 when 'location' then 4 else 5 end, w.effective_from desc
  limit 1;
$$;

create or replace function public.is_working_day(p_emp uuid, p_date date)
returns boolean language sql stable security definer set search_path = '' as $$
  with e as (
    select e.id, e.department_id, e.work_location, coalesce(s.working_days, '{1,2,3,4,5,6}') as days, e.shift_id
    from public.employees e left join public.shifts s on s.id = e.shift_id where e.id = p_emp
  ), o as (
    select w.kind from public.work_calendar w, e
    where w.work_date = p_date and (w.shift_id is null or w.shift_id = e.shift_id)
    order by (w.shift_id is null) limit 1   -- a shift-specific entry wins
  ), r as (select public.weekly_off_rule_for(p_emp, p_date) as off)
  select case
    when not exists (select 1 from e) then false
    when exists (select 1 from public.holidays h, e
                 where h.active and h.holiday_date = p_date
                   and (cardinality(h.department_ids) = 0 or e.department_id = any (h.department_ids))
                   and (cardinality(h.locations) = 0 or e.work_location = any (h.locations))) then false
    when (select kind from o) = 'working_day' then true
    when (select kind from o) in ('saturday_off', 'day_off') then false
    when (select off from r) is not null then not exists (select 1 from r where extract(isodow from p_date)::int = any (r.off))
    else (select extract(isodow from p_date)::int = any (e.days) from e)
  end;
$$;

-- Add or change a weekly-off rule. A new rule for a scope ends the previous open rule the day before.
-- Rules already in force are not rewritten: change from a date instead (history stays). Backdating needs a reason.
create or replace function public.save_weekly_off_rule(p_id uuid, p_scope text, p_scope_id text, p_off_days integer[], p_effective_from date, p_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare today date := public.company_today(); cur record; prev record; rid uuid; n text := nullif(btrim(coalesce(p_note, '')), ''); days integer[];
begin
  if not (public.my_profile_ok() and public.is_super_admin()) then raise exception 'Only Admin can change the leave configuration' using errcode = '42501'; end if;
  if p_scope not in ('company', 'location', 'department', 'shift', 'employee') then raise exception 'Choose who the weekly off applies to'; end if;
  if p_scope = 'company' then p_scope_id := null;
  elsif nullif(btrim(coalesce(p_scope_id, '')), '') is null then raise exception 'Choose the % for this rule', p_scope;
  end if;
  if p_scope = 'department' and not exists (select 1 from public.departments where id = p_scope_id) then raise exception 'Unknown department'; end if;
  if p_scope = 'shift' and not exists (select 1 from public.shifts where id = p_scope_id) then raise exception 'Unknown shift'; end if;
  if p_scope = 'employee' and not exists (select 1 from public.employees where id::text = p_scope_id) then raise exception 'Unknown employee'; end if;
  days := array(select distinct d from unnest(coalesce(p_off_days, '{}')) d order by d);
  if not days <@ '{1,2,3,4,5,6,7}'::int[] then raise exception 'Unknown day of the week'; end if;
  if cardinality(days) > 6 then raise exception 'Leave at least one working day in the week'; end if;
  if p_effective_from is null then raise exception 'Choose the date the weekly off starts'; end if;
  if p_effective_from < today and char_length(coalesce(n, '')) < 10 then
    raise exception 'A weekly off that starts in the past changes attendance already recorded. Give the reason (at least 10 characters).';
  end if;
  if p_id is not null then
    select * into cur from public.weekly_off_rules where id = p_id for update;
    if cur.id is null then raise exception 'Rule not found'; end if;
    if cur.effective_from <= today and (cur.off_days is distinct from days or cur.effective_from is distinct from p_effective_from
                                        or cur.scope is distinct from p_scope or cur.scope_id is distinct from p_scope_id) then
      raise exception 'This weekly off is already in force. Add a new rule from the date the change starts — past days keep the old weekly off.';
    end if;
    update public.weekly_off_rules set scope = p_scope, scope_id = p_scope_id, off_days = days, effective_from = p_effective_from,
      note = n, updated_by = auth.uid(), updated_at = now() where id = p_id;
    return p_id;
  end if;
  -- The rule now in force (or the latest one) for the same scope ends the day before the new one starts.
  select * into prev from public.weekly_off_rules w
  where w.scope = p_scope and w.scope_id is not distinct from p_scope_id and (w.effective_to is null or w.effective_to >= p_effective_from)
  order by w.effective_from desc limit 1 for update;
  if prev.id is not null then
    if prev.effective_from >= p_effective_from then
      raise exception 'Another weekly off for the same group starts on % — change that one or choose a later date.', to_char(prev.effective_from, 'DD Mon YYYY');
    end if;
    update public.weekly_off_rules set effective_to = p_effective_from - 1, updated_by = auth.uid(), updated_at = now() where id = prev.id;
  end if;
  insert into public.weekly_off_rules (scope, scope_id, off_days, effective_from, note, created_by, updated_by)
  values (p_scope, p_scope_id, days, p_effective_from, n, auth.uid(), auth.uid()) returning id into rid;
  return rid;
end $$;

-- Deactivate: the rule stops after p_last_day (default today); days before keep it. A rule not yet in force is removed.
create or replace function public.end_weekly_off_rule(p_id uuid, p_last_day date default null, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare today date := public.company_today(); cur record; last_day date := coalesce(p_last_day, public.company_today()); n text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if not (public.my_profile_ok() and public.is_super_admin()) then raise exception 'Only Admin can change the leave configuration' using errcode = '42501'; end if;
  select * into cur from public.weekly_off_rules where id = p_id for update;
  if cur.id is null then raise exception 'Rule not found'; end if;
  if cur.effective_from > today then
    -- Not in force yet: remove it and let the rule it replaced run on again.
    delete from public.weekly_off_rules where id = p_id;
    update public.weekly_off_rules w set effective_to = cur.effective_to, updated_by = auth.uid(), updated_at = now()
    where w.scope = cur.scope and w.scope_id is not distinct from cur.scope_id and w.effective_to = cur.effective_from - 1;
    return;
  end if;
  if last_day < cur.effective_from then raise exception 'The last day cannot be before the rule starts'; end if;
  if last_day < today and char_length(coalesce(n, '')) < 10 then
    raise exception 'Ending a weekly off in the past changes attendance already recorded. Give the reason (at least 10 characters).';
  end if;
  update public.weekly_off_rules set effective_to = last_day, note = coalesce(n, note), updated_by = auth.uid(), updated_at = now() where id = p_id;
end $$;

-- =============================================================== B. types of off
alter table public.leave_types add column if not exists description text check (char_length(description) <= 500);

-- Add or edit a type of off. Paid (counted against the balance) or Loss of Pay is fixed once leave was taken with it.
create or replace function public.save_leave_type(p_id text, p_name text, p_paid boolean, p_annual_days numeric, p_carry_forward boolean,
                                                  p_carry_forward_max numeric, p_accrual text, p_requires_reason boolean, p_active boolean,
                                                  p_description text default null)
returns text language plpgsql security definer set search_path = '' as $$
declare cur record; rid text; nm text := btrim(coalesce(p_name, ''));
begin
  if not (public.my_profile_ok() and public.is_super_admin()) then raise exception 'Only Admin can change the leave configuration' using errcode = '42501'; end if;
  if char_length(nm) not between 2 and 60 then raise exception 'Enter a name of 2 to 60 characters'; end if;
  if p_paid is null then raise exception 'Choose how this type is treated (paid or Loss of Pay)'; end if;
  if coalesce(p_annual_days, -1) < 0 or p_annual_days > 366 then raise exception 'Days per leave year must be 0 to 366'; end if;
  if coalesce(p_accrual, '') not in ('upfront', 'monthly') then raise exception 'Unknown accrual'; end if;
  if p_carry_forward_max is not null and p_carry_forward_max < 0 then raise exception 'The carry-forward limit cannot be negative'; end if;
  if char_length(coalesce(p_description, '')) > 500 then raise exception 'The description is too long'; end if;
  if exists (select 1 from public.leave_types t where lower(t.name) = lower(nm) and t.id is distinct from p_id) then raise exception 'A type with this name already exists'; end if;
  if p_id is null then
    rid := left(regexp_replace(lower(nm), '[^a-z0-9]+', '_', 'g'), 40);
    rid := btrim(rid, '_');
    if rid = '' then rid := 'type'; end if;
    while exists (select 1 from public.leave_types where id = rid) loop rid := left(rid, 34) || '_' || substr(md5(random()::text), 1, 4); end loop;
    insert into public.leave_types (id, name, annual_days, carry_forward, carry_forward_max, accrual, requires_reason, active, paid, description, updated_at)
    values (rid, nm, case when p_paid then p_annual_days else 0 end, p_paid and coalesce(p_carry_forward, false),
            case when p_paid and p_carry_forward then p_carry_forward_max end, p_accrual, coalesce(p_requires_reason, true), coalesce(p_active, true), p_paid,
            nullif(btrim(coalesce(p_description, '')), ''), now());
    return rid;
  end if;
  select * into cur from public.leave_types where id = p_id for update;
  if cur.id is null then raise exception 'Type not found'; end if;
  if cur.paid is distinct from p_paid and exists (select 1 from public.leave_requests r where r.leave_type = p_id) then
    raise exception 'Leave was already taken as %. Its treatment cannot change — add a new type instead (past records stay correct).', cur.name;
  end if;
  if p_id = 'lop' and p_paid then raise exception 'Loss of Pay is always unpaid'; end if;
  update public.leave_types set name = nm, paid = p_paid, annual_days = case when p_paid then p_annual_days else 0 end,
    carry_forward = p_paid and coalesce(p_carry_forward, false), carry_forward_max = case when p_paid and p_carry_forward then p_carry_forward_max end,
    accrual = p_accrual, requires_reason = coalesce(p_requires_reason, true), active = coalesce(p_active, true),
    description = nullif(btrim(coalesce(p_description, '')), ''), updated_at = now()
  where id = p_id;
  return p_id;
end $$;

revoke all on function public.save_weekly_off_rule(uuid, text, text, integer[], date, text) from public, anon;
revoke all on function public.end_weekly_off_rule(uuid, date, text) from public, anon;
revoke all on function public.save_leave_type(text, text, boolean, numeric, boolean, numeric, text, boolean, boolean, text) from public, anon;
revoke all on function public.weekly_off_rule_for(uuid, date) from public, anon;
grant execute on function public.save_weekly_off_rule(uuid, text, text, integer[], date, text) to authenticated;
grant execute on function public.end_weekly_off_rule(uuid, date, text) to authenticated;
grant execute on function public.save_leave_type(text, text, boolean, numeric, boolean, numeric, text, boolean, boolean, text) to authenticated;
grant execute on function public.weekly_off_rule_for(uuid, date) to authenticated;

-- =============================================================== C. Daily Work Report timeline
-- Internal: the rows of one employee's day (no access check — callers check).
create or replace function public.work_timeline_rows(p_emp uuid, p_date date, p_limit integer default 300, p_with_voided boolean default true)
returns table (id bigint, occurred_at timestamptz, activity_type text, label text, manual boolean, entity_type text, entity_id text,
               entity_name text, application_id text, from_status text, to_status text, quantity integer, note text, voided boolean,
               employee_id uuid, employee_name text, student_id text, student_name text, student_no bigint, application_ref text,
               university text, course text, activity_option text, description text, details text, record_kind text, link text)
language sql stable security definer set search_path = '' as $$
  select a.id, a.occurred_at, a.activity_type, coalesce(t.label, a.activity_type), coalesce(t.source, 'crm') = 'logged',
         a.entity_type, a.entity_id,
         coalesce(ag.company_name, ag.contact_name, ag.reference, li.name, ld.name,
                  case when a.entity_type = 'student' then nullif(btrim(s.first_name || ' ' || s.last_name), '') end,
                  pa.name, up.institution_name, tk.title),
         a.application_id, public.report_value_label(a.activity_type, a.from_status), public.report_value_label(a.activity_type, a.to_status),
         a.quantity, a.note, a.voided_at is not null,
         a.employee_id, ep.full_name,
         s.id, nullif(btrim(s.first_name || ' ' || s.last_name), ''), s.student_no,
         coalesce(ap.ref, case when p.id is not null then 'Imported application' end),
         coalesce(u.name, pu.name, p.university_name), coalesce(co.name, p.course_name),
         -- The Log Activity option chosen: from the student / application Log Activity form, else the logged type.
         coalesce(case sa.kind when 'course_options' then 'University / course options suggested' when 'offer_followup' then 'Offer follow-up'
                               when 'case_closed' then 'Case closure' when 'offer_chase' then 'Offer Chase' when 'followup_done' then 'Follow-Up Done'
                               when 'note' then 'Note' end,
                  case when a.activity_type = 'case_closed' then 'Case closure' end,
                  case when coalesce(t.source, 'crm') = 'logged' then t.label end),
         t.description,
         case when a.entity_type = 'task' then concat_ws(' · ', nullif(tk.title, ''),
                    case when tk.category = 'escalation' then 'Escalation' || coalesce(': ' || tk.escalation_reason, '') end,
                    'To ' || tk.assignee, nullif(tk.status, ''))
              when sa.id is not null then nullif(concat_ws(' · ',
                    case when sa.outcome is not null then 'Outcome: ' || initcap(replace(sa.outcome, '_', ' ')) end,
                    case when sa.completed_on is not null and sa.completed_on <> a.report_date then 'Done ' || to_char(sa.completed_on, 'DD Mon YYYY') end,
                    (select 'Options: ' || string_agg(coalesce(ou.name, '?') || coalesce(' — ' || oc.name, ''), '; ')
                     from jsonb_array_elements(coalesce(sa.detail -> 'options', '[]')) o
                     left join public.universities ou on ou.id = o ->> 'university_id' left join public.courses oc on oc.id = o ->> 'course_id')), '')
              when a.activity_type = 'case_closed' and a.to_status is not null then 'Outcome: ' || initcap(replace(a.to_status, '_', ' ')) end,
         case a.entity_type when 'agency' then 'Agency' when 'linkedin' then 'LinkedIn prospect' when 'lead' then 'Lead' when 'student' then 'Student'
                            when 'application' then 'Application' when 'partner' then 'Partner' when 'client' then 'Client'
                            when 'university' then 'University partnership' when 'task' then 'Task' when 'leave' then 'Leave request'
                            when 'attendance_correction' then 'Attendance correction' else null end,
         case
           when a.entity_type = 'agency' and ag.id is not null then 'agencies/' || a.entity_id
           when a.entity_type = 'linkedin' and li.id is not null then 'agencies/linkedin?p=' || a.entity_id
           when a.entity_type = 'lead' and ld.id is not null then 'leads?p=' || a.entity_id
           when a.entity_type = 'partner' and pa.id is not null then 'partners/' || a.entity_id
           when a.entity_type = 'client' then 'clients/' || a.entity_id
           when a.entity_type = 'university' and up.id is not null then 'university-partnerships?open=' || a.entity_id
           when ap.id is not null then 'applications?open=' || ap.id
           when s.id is not null then 'students/' || s.id || case when p.id is not null then '#applications' else '' end
           when a.entity_type = 'task' then 'work/assigned'
           when a.entity_type = 'leave' then 'work/leave'
           when a.entity_type = 'attendance_correction' then 'hr/attendance-review'
         end
  from public.work_activities a
  left join public.work_activity_types t on t.id = a.activity_type
  left join public.profiles ep on ep.id = a.employee_id
  left join public.agency_prospects ag on a.entity_type = 'agency' and ag.id::text = a.entity_id
  left join public.linkedin_prospects li on a.entity_type = 'linkedin' and li.id::text = a.entity_id
  left join public.leads ld on a.entity_type = 'lead' and ld.id::text = a.entity_id
  left join public.partners pa on pa.id = coalesce(case when a.entity_type = 'partner' then a.entity_id end, a.partner_id)
  left join public.university_partnerships up on a.entity_type = 'university' and up.id::text = a.entity_id
  left join public.tasks tk on a.entity_type = 'task' and tk.id = a.entity_id
  left join public.students s on s.id = coalesce(a.student_id, tk.student_id)
  left join public.applications ap on ap.id = coalesce(a.application_id, tk.application_id)
  left join public.universities u on u.id = ap.university_id
  left join public.courses co on co.id = ap.course_id
  left join public.student_university_preferences p on (a.metadata ->> 'application') like 'p:%' and p.id::text = substr(a.metadata ->> 'application', 3)
  left join public.universities pu on pu.id = p.university_id
  left join public.student_activities sa
         on sa.id = case when a.dedupe_key ~ '^stu-(options|offer-fu|followup|note):[0-9]{1,18}$' then split_part(a.dedupe_key, ':', 2)::bigint end
  where a.employee_id = p_emp and a.report_date = p_date and (p_with_voided or a.voided_at is null)
  order by a.occurred_at, a.id
  limit least(greatest(coalesce(p_limit, 300), 1), 500);
$$;
revoke all on function public.work_timeline_rows(uuid, date, integer, boolean) from public, anon, authenticated;

drop function if exists public.my_work_timeline(date, uuid, integer);
create or replace function public.my_work_timeline(p_date date, p_emp uuid default null, p_limit integer default 200)
returns table (id bigint, occurred_at timestamptz, activity_type text, label text, manual boolean, entity_type text, entity_id text,
               entity_name text, application_id text, from_status text, to_status text, quantity integer, note text, voided boolean,
               employee_id uuid, employee_name text, student_id text, student_name text, student_no bigint, application_ref text,
               university text, course text, activity_option text, description text, details text, record_kind text, link text)
language plpgsql stable security definer set search_path = '' as $$
declare emp uuid := coalesce(p_emp, auth.uid());
begin
  if auth.uid() is null or not public.my_profile_ok() then raise exception 'Not permitted' using errcode = '42501'; end if;
  if emp <> auth.uid() and not (public.can_view_employee(emp) or public.is_super_admin()) then return; end if;
  return query select * from public.work_timeline_rows(emp, p_date, p_limit, true);
end $$;
revoke all on function public.my_work_timeline(date, uuid, integer) from public, anon;
grant execute on function public.my_work_timeline(date, uuid, integer) to authenticated;

-- Work that was not recorded before: notes on a student, student status changes, documents uploaded, application
-- messages sent. Timeline only — no report head counts these types (figures unchanged). Partners, service jobs and
-- accounts without an employee record are not attributed (as for every other activity).
insert into public.work_activity_types (id, label, source, description, sort) values
  ('student_note', 'Note added', 'crm', 'You added a note on a student with Log Activity', 300),
  ('student_status', 'Student status changed', 'crm', 'You changed a student''s status', 301),
  ('document_uploaded', 'Document uploaded', 'crm', 'You uploaded a document for a student or application', 302),
  ('message_sent', 'Message sent', 'crm', 'You sent a message on an application', 303)
on conflict (id) do nothing;

DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.log_student_activity(text, text, text, text, text, jsonb, date, uuid, uuid)'::regprocedure) INTO body;
  IF position('stu-note:' in body) = 0 THEN
    body := replace(body, $q$  elsif p_kind = 'case_closed' then$q$,
      $q$  elsif p_kind = 'note' then
    perform public.record_work_activity(me, 'student_note', 'stu-note:' || rid, 'student', p_student, p_application, p_student, s.partner_id, null, null, 1, n,
                                        case when has_app then jsonb_build_object('application', app_key) else '{}'::jsonb end);
  elsif p_kind = 'case_closed' then$q$);
    IF position('stu-note:' in body) = 0 THEN RAISE EXCEPTION 'log_student_activity was not patched as expected'; END IF;
    EXECUTE body;
  END IF;
END $do$;

create or replace function public.track_student_status_work()
returns trigger language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_employee_id();
begin
  if new.status is distinct from old.status and me is not null then
    perform public.record_work_activity(me, 'student_status', 'stu-status:' || new.id || ':' || coalesce(old.status, '') || '>' || coalesce(new.status, '') || ':' || me || ':' || public.company_today(),
      'student', new.id, null, new.id, new.partner_id, old.status, new.status);
  end if;
  return new;
end $$;
drop trigger if exists students_track_status_work on public.students;
create trigger students_track_status_work after update of status on public.students for each row execute function public.track_student_status_work();

create or replace function public.track_document_work()
returns trigger language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_employee_id();
begin
  if me is null then return new; end if;
  if tg_table_name = 'documents' then
    perform public.record_work_activity(me, 'document_uploaded', 'doc:' || new.id, 'student', new.student_id, null, new.student_id, new.partner_id, null, null, 1,
                                        left(new.name || coalesce(' (' || new.type || ')', ''), 300));
  else
    perform public.record_work_activity(me, 'document_uploaded', 'appfile:' || new.id, 'application', new.application_id, new.application_id, new.student_id,
                                        (select a.partner_id from public.applications a where a.id = new.application_id), null, null, 1,
                                        left(new.doc_name || coalesce(' (' || new.doc_type || ')', '') || case when new.internal then ' · internal' else '' end, 300));
  end if;
  return new;
end $$;
drop trigger if exists documents_track_work on public.documents;
create trigger documents_track_work after insert on public.documents for each row execute function public.track_document_work();
drop trigger if exists application_files_track_work on public.application_files;
create trigger application_files_track_work after insert on public.application_files for each row execute function public.track_document_work();

-- The message text stays in the conversation; the timeline only says a message was sent on the application.
create or replace function public.track_message_work()
returns trigger language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_employee_id(); a record;
begin
  if me is null or new.sender_id is distinct from auth.uid() then return new; end if;
  select x.student_id, x.partner_id into a from public.applications x where x.id = new.application_id;
  perform public.record_work_activity(me, 'message_sent', 'msg:' || new.id, 'application', new.application_id, new.application_id, a.student_id, a.partner_id);
  return new;
end $$;
drop trigger if exists application_messages_track_work on public.application_messages;
create trigger application_messages_track_work after insert on public.application_messages for each row execute function public.track_message_work();
revoke all on function public.track_student_status_work() from public, anon, authenticated;
revoke all on function public.track_document_work() from public, anon, authenticated;
revoke all on function public.track_message_work() from public, anon, authenticated;

-- The submitted report keeps the same detail.
create or replace function public.snapshot_daily_report()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'Submitted' and (tg_op = 'INSERT' or old.status is distinct from 'Submitted' or old.submitted_at is distinct from new.submitted_at) then
    new.timeline_snapshot := coalesce((select jsonb_agg(to_jsonb(r) order by r.occurred_at, r.id)
                                       from public.work_timeline_rows(new.employee_id, new.report_date, 500, false) r), '[]');
    begin
      new.pending_snapshot := case when auth.uid() = new.employee_id then public.my_pending_work(new.report_date) end;
    exception when others then
      new.pending_snapshot := null;
    end;
  end if;
  return new;
end $$;
revoke all on function public.snapshot_daily_report() from public, anon, authenticated;
