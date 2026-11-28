-- Master specification, Stage B: standard agent onboarding (29 Nov 2026). Safe to run more than once.
--
-- * Registration form v2 (partnerRegistrationForm.ts): Post Code required and validated; Official
--   Contact Number split into Country Code + Phone Number; Incorporation Certificate required; the
--   company name and the pre-filled profile are editable. New registrations from a confirmed proposal
--   are pre-filled (company, country, emails, contact person, mobile).
-- * Section 6 — MOU and Declaration: the agreement (approved template filled from Sections 1–5, regenerated
--   whenever they change) is signed online: Legal Name + Designation + an uploaded signature image, which
--   the server stamps on the agreement (registration_agreement_files kind partner_signature / ssi_signature
--   keep the images for the record).
-- * Submission notifies the agency's Partnership Officer, Senior IRM and Super Admins.
-- * Approve + countersign: registration managers (Partnership Officers with "Partner registrations") may
--   now countersign as well as Super Admins and "Countersign Agreement" holders. The organisation
--   signature image is required; the executed PDF is generated, stored, emailed and the registration
--   approved, so the existing onboarding (0063) moves the agency to Clients & Partnerships.

alter table public.registration_agreement_files drop constraint if exists registration_agreement_files_kind_check;
alter table public.registration_agreement_files add constraint registration_agreement_files_kind_check
  check (kind in ('generated', 'annexure', 'partner_signed', 'countersigned', 'partner_signature', 'ssi_signature'));

create or replace function public.can_countersign_agreements()
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_super_admin() or (public.is_staff() and public.staff_can('agreement_countersign')) or public.can_manage_registrations();
$$;

-- Submission → Partnership Officer (the agency's officer), Senior IRM and Admin, once per submission.
create or replace function public.notify_registration_submitted()
returns trigger language plpgsql security definer set search_path = '' as $$
declare who uuid[];
begin
  if new.status = 'submitted' and old.status is distinct from 'submitted' then
    select array_agg(distinct x) into who from (
      select a.assigned_officer as x from public.agency_prospects a where a.registration_id = new.id and a.assigned_officer is not null
      union select new.created_by where new.created_by is not null
      union select p.id from public.profiles p join public.employees e on e.id = p.id
            where p.status = 'active' and e.designation_id = 'senior_international_recruitment_manager'
      union select p.id from public.profiles p where p.status = 'active' and p.role = 'super_admin') t
    where x is not null;
    perform public.notify(coalesce(who, '{}'), 'partner', 'Registration submitted: ' || new.company_name,
      concat_ws(' · ', new.reference, 'submitted ' || to_char(coalesce(new.submitted_at, now()) at time zone 'Asia/Kolkata', 'DD Mon YYYY HH24:MI'), 'status Submitted — review the registration'),
      'partners/registrations');
  end if;
  return null;
end $$;
drop trigger if exists partner_registrations_submitted_notify on public.partner_registrations;
create trigger partner_registrations_submitted_notify after update of status on public.partner_registrations
  for each row execute function public.notify_registration_submitted();

create or replace function public.issue_registration_for_proposal(p_proposal uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; a record; tok text := public.new_registration_token(); rid uuid; ref text; exp timestamptz; auto boolean;
begin
  select * into r from public.agency_proposals where id = p_proposal and status = 'confirmed';
  if r.id is null then raise exception 'Proposal is not confirmed'; end if;
  select * into a from public.agency_prospects where id = r.prospect_id for update;
  if a.registration_id is not null then return jsonb_build_object('state', 'exists', 'registration_id', a.registration_id); end if;
  select auto_registration_link into auto from public.partnership_settings;
  if not coalesce(auto, true) then
    perform public.agency_advance(a.id, 'registration_pending', null);
    perform public.notify(public.registration_managers(), 'partner', 'Registration link needed', r.company_name || ' confirmed proposal ' || r.reference, 'agencies/' || a.id);
    return jsonb_build_object('state', 'manual');
  end if;
  exp := now() + interval '14 days';
  loop
    ref := 'PR-' || to_char(now(), 'YY') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    exit when not exists (select 1 from public.partner_registrations where reference = ref);
  end loop;
  -- Section 2: the profile is pre-filled from what the proposal stage already captured (all editable).
  insert into public.partner_registrations (reference, company_name, intended_email, country, internal_notes, token_hash, link_expires_at, created_by, answers)
  values (ref, r.company_name, r.recipient_email, r.country, 'From agency ' || a.reference || ', proposal ' || r.reference, public.registration_token_hash(tok), exp, a.assigned_officer,
          jsonb_strip_nulls(jsonb_build_object('company_name', r.company_name, 'country', nullif(btrim(r.country), ''), 'company_email', lower(r.recipient_email),
            'contact_full_name', coalesce(nullif(btrim(r.recipient_name), ''), a.contact_name), 'contact_email', lower(coalesce(nullif(btrim(a.email), ''), r.recipient_email)),
            'contact_mobile', nullif(btrim(a.phone), ''), 'registered_email', lower(r.recipient_email))))
  returning id into rid;
  insert into public.partner_registration_events (registration_id, actor, action, detail) values (rid, null, 'link_created', jsonb_build_object('expires_at', exp, 'proposal', r.reference));
  update public.agency_prospects set registration_id = rid, updated_at = now() where id = a.id;
  perform public.agency_log(a.id, 'registration_link', null, jsonb_build_object('registration_id', rid, 'reference', ref), null, null);
  perform public.agency_advance(a.id, 'registration_pending', null);
  return jsonb_build_object('state', 'created', 'registration_id', rid, 'reference', ref, 'token', tok, 'expires_at', exp, 'company_name', r.company_name, 'email', r.recipient_email);
end $$;

