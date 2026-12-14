-- 0093: Add Student — choose the agent from the onboarded agencies or from the whole Agency List.
--
-- * students.agency_id: the Agency List agency the student came through. A student must belong to a partner record,
--   so a student of an agency that is not onboarded yet is kept under an internal holding record, "Agency List (not
--   onboarded)" (internal like 0056's: no portal, no logins, no commission, never listed as a client or partner), with
--   this link. Onboarded agencies file the student under their partner record.
-- * When the agency is onboarded later (its partner record is linked), its students move to that partner automatically.
-- * student_agency_options(): the Agency List names for the Add Student form — staff with Students (or agency access)
--   may read them even without access to the Agency List itself. Name, reference, stage and partner only.
-- * Students list shows the agency name for these students (student_dashboard).
-- Partner logins cannot set the link. Safe to run more than once.

insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, commission_visible, internal)
values ('agency-list', 'Agency List (not onboarded)', 'AGENCYLIST', 'SSI GLOBAL', 'agency-list@ssiglobal.invalid', 'Onboarding', false, false, true)
on conflict (id) do update set internal = true, portal_enabled = false, commission_visible = false;

alter table public.students add column if not exists agency_id uuid references public.agency_prospects (id) on delete set null;
create index if not exists students_agency_idx on public.students (agency_id) where agency_id is not null;

create or replace function public.student_agency_link()
returns trigger language plpgsql security definer set search_path = '' as $$
declare pid text;
begin
  if tg_op = 'UPDATE' and new.agency_id is not distinct from old.agency_id then return new; end if;
  if public.is_end_user_request() and not public.is_staff() then
    new.agency_id := case when tg_op = 'UPDATE' then old.agency_id end;   -- partner logins never set it
    return new;
  end if;
  if new.agency_id is null then return new; end if;
  select a.partner_id into pid from public.agency_prospects a where a.id = new.agency_id;
  if not found then raise exception 'Choose an agency from the Agency List'; end if;
  if pid is not null and exists (select 1 from public.partners o where o.id = pid and o.archived_at is null) then
    new.partner_id := pid;
  else
    new.partner_id := 'agency-list';
  end if;
  return new;
end $$;
drop trigger if exists students_agency_link on public.students;
create trigger students_agency_link before insert or update of agency_id on public.students
  for each row execute function public.student_agency_link();

-- The agency is onboarded (partner record linked): its students held under Agency List move to it.
create or replace function public.agency_students_follow_partner()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.partner_id is not null and old.partner_id is distinct from new.partner_id then
    update public.students set partner_id = new.partner_id, updated_at = now()
    where agency_id = new.id and partner_id = 'agency-list';
  end if;
  return new;
end $$;
drop trigger if exists agency_prospects_students_follow on public.agency_prospects;
create trigger agency_prospects_students_follow after update of partner_id on public.agency_prospects
  for each row execute function public.agency_students_follow_partner();

create or replace function public.student_agency_options()
returns table (id uuid, reference text, name text, stage text, partner_id text, onboarded boolean)
language sql stable security definer set search_path = '' as $$
  select a.id, a.reference, a.company_name, a.stage,
         case when o.archived_at is null then o.id end, o.id is not null and o.archived_at is null
  from public.agency_prospects a
  left join public.partners o on o.id = a.partner_id
  where public.my_profile_ok() and public.is_staff() and (public.staff_can('students') or public.agency_access())
    and nullif(btrim(coalesce(a.company_name, '')), '') is not null
  order by lower(a.company_name), a.reference;
$$;
revoke all on function public.student_agency_options() from public, anon;
grant execute on function public.student_agency_options() to authenticated;

-- Students list: the agency's name for these students (staff only; the list itself runs as the user,
-- who may not have Agency List access).
create or replace function public.student_agency_name(p_agency uuid)
returns text language sql stable security definer set search_path = '' as $$
  select a.company_name from public.agency_prospects a where a.id = p_agency and public.is_staff();
$$;
revoke all on function public.student_agency_name(uuid) from public, anon;
grant execute on function public.student_agency_name(uuid) to authenticated;

do $$
declare src text; out text;
begin
  src := pg_get_functiondef('public.student_dashboard(jsonb, integer, integer)'::regprocedure);
  out := replace(src, 'o.name as partner_name, coalesce(o.internal, false) as partner_internal',
    'coalesce(case when o.internal then public.student_agency_name(m.agency_id) end, o.name) as partner_name,
           coalesce(o.internal, false) and m.agency_id is null as partner_internal   -- 0093: Agency List agent');
  if out = src and src !~ '0093' then raise exception '0093: student_dashboard not patched'; end if;
  if src !~ '0093' then execute out; end if;
end $$;

-- Student profile: the agency and its officers for a student linked to the Agency List.
create or replace function public.student_officers(p_student text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'partner', case when o.internal and s.agency_id is not null then a.company_name else o.name end, 'agency_reference', a.reference,
    'main_officer', (select full_name from public.profiles where id = coalesce(a.assigned_officer, o.partnership_officer_id)),
    'sub_officer', (select full_name from public.profiles where id = a.sub_officer))
  from public.students s
  left join public.partners o on o.id = s.partner_id
  left join public.agency_prospects a on (s.agency_id is not null and a.id = s.agency_id) or (s.agency_id is null and a.partner_id = s.partner_id)
  where s.id = p_student and public.my_profile_ok()
    and (public.staff_can('students') or public.staff_can('students_view')
         or (s.partner_id = public.my_partner_id() and public.partner_perm('students.view')))
  limit 1;
$$;
revoke all on function public.student_officers(text) from public, anon;
grant execute on function public.student_officers(text) to authenticated;
