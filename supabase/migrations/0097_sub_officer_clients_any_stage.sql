-- 0097: A Partner Success Officer sees every agency they are Sub Officer of in My Clients — at any stage, not only once
-- onboarded — with its students.
--
-- * onboarded_client_directory(): agencies that are not onboarded clients yet (any Agency List stage, or onboarded but
--   their client record not active yet) are listed with status "not_onboarded" — only to their own Sub Officer, so the
--   Clients directory for everyone else is unchanged. My Clients, the portfolio count and Log activity follow it.
-- * my_client_students(key): the students of a client — its partner record's students, and students added under the
--   agency from the Agency List (0093) — for its Sub Officer, or staff with full client access.
-- Safe to run more than once.

create or replace function public.onboarded_client_directory()
returns table (key text, partner_id text, agency_id uuid, name text, country text, city text, agency_type text, business_status text, onboarded_on date,
               main_officer_id uuid, main_officer text, sub_officer_id uuid, sub_officer text, mine boolean, contact_name text, phone text, email text)
language sql stable security definer set search_path = '' as $$
  with full_view as (select public.is_super_admin() or public.agency_access() or public.staff_can('partners') as ok),
  rows as (
    -- same business status rule as partner_directory_status() (0045), which is reserved for partnership staff
    select 'p:' || o.id as key, o.id as partner_id, a.id as agency_id, o.name, o.country, o.city, coalesce(o.agency_type, a.agency_type) as agency_type,
           case when o.onboarding_source = 'historical' and coalesce(u.n, 0) = 0 then 'historical' else 'verified' end as business_status,
           coalesce(a.stage_changed_at::date, o.joined_at::date) as onboarded_on,
           coalesce(a.assigned_officer, o.partnership_officer_id) as main_id, coalesce(a.sub_officer, o.sub_officer_id) as sub_id,
           o.contact_name, o.phone, o.email
    from public.partners o
    left join (select p.partner_id, count(*) filter (where p.status = 'active')::int as n from public.profiles p where p.partner_id is not null group by 1) u on u.partner_id = o.id
    left join public.agency_prospects a on a.partner_id = o.id
    where o.archived_at is null
      and ((o.onboarding_source = 'historical' and coalesce(u.n, 0) = 0) or o.status in ('Active', 'Inactive'))
    union all
    select 'a:' || a.id, null, a.id, coalesce(a.company_name, a.contact_name, a.reference), a.country, null, a.agency_type,
           'historical', a.stage_changed_at::date, a.assigned_officer, a.sub_officer, a.contact_name, a.phone, a.email
    from public.agency_prospects a
    where a.stage = 'onboarded' and a.partner_id is null
    union all
    -- 0097: every other agency with a Sub Officer (any Agency List stage) — shown to that Sub Officer only (below).
    select 'a:' || a.id, null, a.id, coalesce(a.company_name, a.contact_name, a.reference), a.country, null, a.agency_type,
           'not_onboarded', null::date, a.assigned_officer, a.sub_officer, a.contact_name, a.phone, a.email
    from public.agency_prospects a
    left join (select p.partner_id, count(*) filter (where p.status = 'active')::int as n from public.profiles p where p.partner_id is not null group by 1) u on u.partner_id = a.partner_id
    left join public.partners o on o.id = a.partner_id
    where a.sub_officer is not null
      and not (a.stage = 'onboarded' and a.partner_id is null)
      and not (o.id is not null and o.archived_at is null
               and ((o.onboarding_source = 'historical' and coalesce(u.n, 0) = 0) or o.status in ('Active', 'Inactive')))
  )
  select r.key, r.partner_id, r.agency_id, r.name, r.country, r.city, r.agency_type, r.business_status, r.onboarded_on,
         r.main_id, pm.full_name, r.sub_id, ps.full_name, r.sub_id = auth.uid(),
         case when r.sub_id = auth.uid() or f.ok then r.contact_name end,
         case when r.sub_id = auth.uid() or f.ok then r.phone end,
         case when r.sub_id = auth.uid() or f.ok then r.email end
  from rows r cross join full_view f
  left join public.profiles pm on pm.id = r.main_id
  left join public.profiles ps on ps.id = r.sub_id
  where public.client_directory_access()
    and (r.business_status <> 'not_onboarded' or r.sub_id = auth.uid())
  order by r.name;
$$;

create or replace function public.my_client_students(p_key text)
returns table (id text, name text, student_no bigint, status text, created_at timestamptz, applications bigint)
language sql stable security definer set search_path = '' as $$
  with d as (select * from public.onboarded_client_directory() x where x.key = p_key
             and (x.mine or public.is_super_admin() or public.agency_access() or public.staff_can('partners')))
  select s.id, nullif(btrim(s.first_name || ' ' || s.last_name), ''), s.student_no, s.status::text, s.created_at,
         (select count(*) from public.application_records r where r.student_id = s.id)
  from d join public.students s on (d.partner_id is not null and s.partner_id = d.partner_id) or (d.agency_id is not null and s.agency_id = d.agency_id)
  order by s.created_at desc;
$$;
revoke all on function public.my_client_students(text) from public, anon;
grant execute on function public.my_client_students(text) to authenticated;
