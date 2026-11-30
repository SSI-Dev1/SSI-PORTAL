-- 0072_onboarding_approval_assignment.sql — run after 0071_application_messaging_files.sql
-- (Supabase SQL Editor: Save this query as "0072_onboarding_approval_assignment")
--
-- Final specification, Stage C (30 Nov 2026).
-- * MOU approval by any ONE of Admin, Partnership Officer and Senior IRM: both designations get
--   "partner_onboarding" (registration review and approval, which also allows countersigning, 0069) —
--   for future accounts through the designation and for current accounts with their own permission list.
--   The first approval wins (the agreement status moves on atomically; the others then see it approved).
-- * Countersignature: the authorised signatory's name and designation are recorded on the agreement
--   (and printed on the executed MOU by the partner-registration function).
-- * "MOU approved" notification to Admin, the agency's Partnership Officer and Senior IRM once the
--   agreement is countersigned (never to the person who did it; once per agreement).
-- * Students: Partnership Officers get read-only Students again ("students_view", 0066), as the final
--   specification lists Partnerships among the Students departments. No editing, documents or deletion.
-- * Leads: Senior IRM gets the Leads module (Admin, Senior IRM and Partner Success Officers).
-- * Application assignment: every department that manages applications (staff with Applications) can
--   assign the applications it can see, not only Admin Portal users and a Partner Success Officer's own
--   clients. Choice: Application Team members; Admin Portal users may still choose any active employee
--   and remove the assignment. application_assignment_panel() gives the details view the assigned
--   person, their department and designation, the latest reason and the full history.
-- Safe to run more than once.

-- =============================================================== permissions
do $$
declare d record; k text;
begin
  for d in select * from (values ('partnership_officer', array['partner_onboarding', 'students_view']),
                                 ('senior_international_recruitment_manager', array['partner_onboarding', 'leads'])) v(id, add) loop
    foreach k in array d.add loop
      update public.designations set default_permissions = array_append(default_permissions, k)
      where id = d.id and not (k = any (default_permissions));
      update public.profiles p set permissions = array_append(p.permissions, k)
      from public.employees e
      where e.id = p.id and e.designation_id = d.id and p.permissions is not null and not (k = any (p.permissions))
        -- read-only Students is not added on top of the full Students module
        and not (k = 'students_view' and 'students' = any (p.permissions));
    end loop;
  end loop;
end $$;

-- =============================================================== countersignature details
alter table public.registration_agreements add column if not exists ssi_signatory_name text check (char_length(ssi_signatory_name) <= 120);
alter table public.registration_agreements add column if not exists ssi_signatory_designation text check (char_length(ssi_signatory_designation) <= 120);

create or replace function public.notify_agreement_countersigned()
returns trigger language plpgsql security definer set search_path = '' as $$
declare who uuid[]; reg record;
begin
  if new.status = 'countersigned' and old.status is distinct from 'countersigned' then
    select r.id, r.reference, r.company_name, r.created_by into reg from public.partner_registrations r where r.id = new.registration_id;
    select array_agg(distinct x) into who from (
      select a.assigned_officer as x from public.agency_prospects a where a.registration_id = new.registration_id and a.assigned_officer is not null
      union select reg.created_by where reg.created_by is not null
      union select p.id from public.profiles p join public.employees e on e.id = p.id
            where p.status = 'active' and e.designation_id = 'senior_international_recruitment_manager'
      union select p.id from public.profiles p where p.status = 'active' and p.role = 'super_admin') t
    where x is not null and x is distinct from new.countersigned_by;
    perform public.notify(coalesce(who, '{}'), 'partner', 'MOU approved: ' || coalesce(reg.company_name, 'agency'),
      concat_ws(' · ', reg.reference, 'countersigned by ' || coalesce(new.ssi_signatory_name, (select full_name from public.profiles where id = new.countersigned_by), 'SSI GLOBAL'),
                'executed MOU emailed — agency onboarded'),
      'partners/registrations');
  end if;
  return null;
end $$;
drop trigger if exists registration_agreements_countersigned_notify on public.registration_agreements;
create trigger registration_agreements_countersigned_notify after update of status on public.registration_agreements
  for each row execute function public.notify_agreement_countersigned();

-- =============================================================== application assignment
create or replace function public.can_assign_application(p_app text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.my_profile_ok() and public.is_staff()
     and (public.application_assign_admin() or public.staff_can('applications'))
     and exists (select 1 from public.applications a where a.id = p_app);
$$;

create or replace function public.application_assignment_panel(p_app text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when public.my_profile_ok() and public.is_staff() and (public.staff_can('applications') or public.staff_can('students_view') or public.is_super_admin())
              and exists (select 1 from public.applications a where a.id = p_app) then
    jsonb_build_object(
      'assigned', (select jsonb_build_object('id', p.id, 'name', p.full_name, 'designation', coalesce(d.name, e.designation_id),
                                             'department', coalesce(dep.name, e.department_id))
                   from public.applications a join public.profiles p on p.id = a.assigned_to
                   left join public.employees e on e.id = p.id
                   left join public.designations d on d.id = e.designation_id
                   left join public.departments dep on dep.id = coalesce(e.department_id, d.department_id)
                   where a.id = p_app),
      'can_assign', public.can_assign_application(p_app),
      'history', coalesce((select jsonb_agg(jsonb_build_object('at', h.at, 'from', h.previous_name, 'to', h.new_name, 'by', h.assigned_by_name, 'reason', h.reason,
                                  'department', (select coalesce(dep.name, e.department_id) from public.employees e
                                                 left join public.designations d on d.id = e.designation_id
                                                 left join public.departments dep on dep.id = coalesce(e.department_id, d.department_id)
                                                 where e.id = h.new_staff)) order by h.at desc)
                           from public.application_assignment_history h where h.application_id = p_app), '[]'))
  end;
$$;
revoke all on function public.application_assignment_panel(text) from public, anon;
grant execute on function public.application_assignment_panel(text) to authenticated;
