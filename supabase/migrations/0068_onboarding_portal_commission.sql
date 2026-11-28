-- Master specification, part 2 (28 Nov 2026). Safe to run more than once.
--
-- * Education Providers: a country is required (database check; the form makes it a selector).
-- * Historical onboarding by authorised Partnership Officers (can_manage_registrations — Partnership
--   Officers who hold "Partner registrations"): the one-step completion (0065) can now also correct the
--   agency's core details, and a historical agent that is not in the Agency List yet can be added
--   (create_historical_agency) and completed without the proposal / registration path.
-- * The onboarding confirmation email for a completed historical onboarding is logged with the other
--   agency emails (kind 'historical_welcome'; status and delivery errors kept).
-- * Agent portal access: Senior IRM and Partnership Officers get "Partner accounts" (create partner
--   logins through the existing secure admin-users flow), by designation and on current accounts.
-- * my_proposal_commission(): the commission agreed in the agency's confirmed proposal, read-only, for
--   the signed-in Partner Admin of that agency only (commission visible). Historical agents see the
--   commission configured manually in Commission Management (existing assignments, unchanged).

-- =============================================================== providers: country required
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'universities_country_required') then
    alter table public.universities add constraint universities_country_required check (char_length(btrim(coalesce(country, ''))) > 0) not valid;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from public.universities where char_length(btrim(coalesce(country, ''))) = 0) then
    alter table public.universities validate constraint universities_country_required;
  end if;
end $$;

-- =============================================================== emails
alter table public.agency_emails drop constraint if exists agency_emails_kind_check;
alter table public.agency_emails add constraint agency_emails_kind_check check (kind in ('mou', 'registration', 'historical_welcome'));

-- =============================================================== historical agents
-- A historical agent that is not in the Agency List yet (onboarded before the CRM). Not onboarded by this
-- call: complete_historical_onboarding (with its MOU) does that.
create or replace function public.create_historical_agency(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare ref text; rid uuid; me uuid := auth.uid(); em text := lower(nullif(btrim(coalesce(p ->> 'email', '')), ''));
begin
  if not public.can_manage_registrations() then raise exception 'Only authorised Partnership Officers or administrators can add a historical agent'; end if;
  if char_length(btrim(coalesce(p ->> 'company_name', ''))) < 2 then raise exception 'Enter the company name'; end if;
  if char_length(btrim(coalesce(p ->> 'contact_name', ''))) < 2 then raise exception 'Enter the contact person'; end if;
  if em is null or em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email address'; end if;
  if exists (select 1 from public.agency_prospects a where lower(a.email) = em or public.agency_name_key(a.company_name) = public.agency_name_key(p ->> 'company_name')) then
    raise exception 'This agency is already in the Agency List — open it there and complete its historical onboarding';
  end if;
  loop
    ref := public.agency_ref('AG');
    exit when not exists (select 1 from public.agency_prospects where reference = ref);
  end loop;
  insert into public.agency_prospects (reference, company_name, contact_name, phone, email, country, contact_status, contact_changed_by, contact_changed_at,
                                       assigned_officer, created_by, onboarding_type, historical_onboarded, agency_type)
  values (ref, public.agency_clean(p, 'company_name', 160), public.agency_clean(p, 'contact_name', 120), public.agency_clean(p, 'phone', 40), em,
          public.agency_clean(p, 'country', 80), 'connected', me, now(), me, me, 'historical', true,
          case when p ->> 'agency_type' in ('domestic', 'international') then p ->> 'agency_type' end)
  returning id into rid;
  perform public.agency_log(rid, 'created', 'Historical agent added for historical onboarding', jsonb_build_object('historical', true));
  return rid;
end $$;
revoke all on function public.create_historical_agency(jsonb) from public, anon;
grant execute on function public.create_historical_agency(jsonb) to authenticated;

-- Core details corrected during historical onboarding (only the fields given).
create or replace function public.update_historical_agency_details(p_id uuid, p jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare em text := lower(nullif(btrim(coalesce(p ->> 'email', '')), ''));
begin
  if not public.can_manage_registrations() then raise exception 'Not allowed'; end if;
  if public.historical_eligibility(p_id) is not null then raise exception '%', public.historical_eligibility(p_id); end if;
  if em is not null and em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email address'; end if;
  update public.agency_prospects set
    company_name = coalesce(public.agency_clean(p, 'company_name', 160), company_name),
    contact_name = coalesce(public.agency_clean(p, 'contact_name', 120), contact_name),
    phone = coalesce(public.agency_clean(p, 'phone', 40), phone),
    email = coalesce(em, email),
    country = coalesce(public.agency_clean(p, 'country', 80), country),
    updated_at = now()
  where id = p_id;
end $$;
revoke all on function public.update_historical_agency_details(uuid, jsonb) from public, anon;
grant execute on function public.update_historical_agency_details(uuid, jsonb) to authenticated;

-- What the confirmation email needs (only for a completed historical onboarding, authorised callers).
create or replace function public.historical_welcome_payload(p_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('email', a.email, 'company', coalesce(o.name, a.company_name), 'contact', a.contact_name, 'reference', a.reference)
  from public.agency_prospects a left join public.partners o on o.id = a.partner_id
  where a.id = p_id and public.can_manage_registrations() and a.stage = 'onboarded' and a.historical_status = 'approved' and a.partner_id is not null;
$$;
revoke all on function public.historical_welcome_payload(uuid) from public, anon;
grant execute on function public.historical_welcome_payload(uuid) to authenticated;

-- =============================================================== portal access: Senior IRM and Partnership Officers
update public.designations set default_permissions = array_append(default_permissions, 'partner_accounts')
where id in ('senior_international_recruitment_manager', 'partnership_officer') and not ('partner_accounts' = any (default_permissions));
update public.profiles p set permissions = array_append(p.permissions, 'partner_accounts')
from public.employees e
where e.id = p.id and e.designation_id in ('senior_international_recruitment_manager', 'partnership_officer') and p.status = 'active'
  and p.permissions is not null and not ('partner_accounts' = any (p.permissions));

-- =============================================================== agent: commission from the confirmed proposal
create or replace function public.my_proposal_commission()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('reference', pr.reference, 'confirmed_at', pr.updated_at, 'universities', pr.arrangement -> 'universities')
  from public.profiles me
  join public.partners o on o.id = me.partner_id and o.commission_visible
  join public.agency_prospects a on a.partner_id = o.id
  join public.agency_proposals pr on pr.prospect_id = a.id and pr.status = 'confirmed'
  where me.id = auth.uid() and me.role = 'partner_admin' and me.status = 'active'
  order by pr.updated_at desc
  limit 1;
$$;
revoke all on function public.my_proposal_commission() from public, anon;
grant execute on function public.my_proposal_commission() to authenticated;
