-- 0081_student_filters.sql — run after 0080_org_countersignature.sql
-- (Supabase SQL Editor: Save this query as "0081_student_filters")
--
-- Students section filters (1 Dec 2026), mapped to the student spreadsheet columns:
--   Country (F), Intake (E = the student's priority intake), Application receive date (new applications onwards),
--   Application submitted date (M), Agent (D), Aggregator (K = application portal), Program intake (J), University (H),
--   Submitted / Not submitted (L), Program title (I), Offer received date (Q), Current status (R), Paid status (T).
-- * Every list filter takes several values (a JSON array; a single string still works, so the Applications page keeps
--   working). Dates are ranges.
-- * Dates kept from now on: an imported application records the day it is received (new rows only), the submission
--   date when it is marked Submitted and the offer date when an offer is recorded, if the sheet did not give them.
--   CRM applications use their own dates (created, first submission, first offer).
-- * Priority 1 / Total / Other tabs use the existing priority filter. No data is reclassified.
-- Safe to run more than once.

-- =============================================================== dates from now on
alter table public.student_university_preferences add column if not exists received_on date;
alter table public.student_university_preferences alter column received_on set default public.company_today();

create or replace function public.preference_dates_follow()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.offer_code in ('conditional', 'unconditional') and coalesce(old.offer_code, '') not in ('conditional', 'unconditional') and new.offer_status_date is null then
    new.offer_status_date := public.company_today();
  end if;
  if new.stage_code = 'submitted' and old.stage_code is distinct from 'submitted' and new.submission_date is null then
    new.submission_date := public.company_today();
  end if;
  return new;
end $$;
drop trigger if exists student_university_preferences_dates on public.student_university_preferences;
create trigger student_university_preferences_dates before update on public.student_university_preferences
  for each row execute function public.preference_dates_follow();

-- =============================================================== records (columns added at the end)
create or replace view public.application_records with (security_invoker = true) as
  select 'a:' || a.id as record_id, 'crm'::text as source, a.id as application_id, null::uuid as preference_id, a.ref as application_ref,
         a.student_id, s.student_no, btrim(s.first_name || ' ' || s.last_name) as student_name, s.email as student_email,
         s.phone as student_phone, s.passport_no, a.partner_id, o.name as partner_name, coalesce(o.internal, false) as partner_internal,
         a.university_id, u.name as university, public.norm_country(u.country) as country, c.name as programme,
         public.norm_intake(a.intake) as intake, a.applied_at::date as applied_on, a.status as status_label,
         a.priority,
         coalesce(a.offer_code, case a.status when 'Unconditional Offer' then 'unconditional' when 'Conditional Offer' then 'conditional'
                                              when 'Offer Pending' then 'waiting' end) as offer,
         a.current_code as current_status,
         a.fee_code as fee,
         coalesce(a.visa_code, case a.status when 'Visa Lodged' then 'submitted' when 'Visa Granted' then 'received'
                                             when 'Visa Refused' then 'rejected' end) as visa,
         a.status not in ('Draft', 'Pending Assessment') as submitted,
         case when a.current_code like 'dropped%' then 'dropped' when a.current_code like 'on_hold%' then 'on_hold'
              when a.status not in ('Draft', 'Pending Assessment') then 'submitted' else 'pending' end as stage,
         a.assigned_to,
         -- 0081: Students filters (sheet K / M / Q, receive date, student intake E)
         null::text as aggregator,
         (select min((t.e ->> 'at')::timestamptz at time zone 'Asia/Kolkata')::date from jsonb_array_elements(a.timeline) t(e)
          where t.e ->> 'status' in ('Conditional Offer', 'Unconditional Offer')) as offer_on,
         (select min((t.e ->> 'at')::timestamptz at time zone 'Asia/Kolkata')::date from jsonb_array_elements(a.timeline) t(e)
          where t.e ->> 'status' not in ('Draft', 'Pending Assessment')) as submitted_on,
         (a.applied_at at time zone 'Asia/Kolkata')::date as received_on,
         public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)) as student_intake
  from public.applications a
  join public.students s on s.id = a.student_id
  left join public.partners o on o.id = a.partner_id
  left join public.universities u on u.id = a.university_id
  left join public.courses c on c.id = a.course_id
  union all
  select 'p:' || p.id, 'sheet', null, p.id, null,
         p.student_id, s.student_no, btrim(s.first_name || ' ' || s.last_name), s.email, s.phone, s.passport_no,
         s.partner_id, o.name, coalesce(o.internal, false),
         p.university_id, coalesce(u.name, p.university_name), public.norm_country(coalesce(p.country, u.country)), p.course_name,
         public.norm_intake(p.program_intake), p.submission_date, coalesce(p.application_status, 'Not recorded'),
         p.priority, p.offer_code, p.current_code, p.fee_code, p.visa_code,
         lower(btrim(coalesce(p.application_submitted, ''))) in ('yes', 'y') or p.stage_code = 'submitted',
         case when p.stage_code = 'dropped' or p.current_code like 'dropped%' then 'dropped'
              when p.stage_code = 'on_hold' or p.current_code like 'on_hold%' then 'on_hold'
              when lower(btrim(coalesce(p.application_submitted, ''))) in ('yes', 'y') or p.stage_code = 'submitted' then 'submitted'
              else 'pending' end,
         null::uuid,
         nullif(btrim(p.application_portal), ''), p.offer_status_date, p.submission_date, p.received_on,
         public.norm_intake(coalesce(s.priority_intake, s.preferred_intake))
  from public.student_university_preferences p
  join public.students s on s.id = p.student_id
  left join public.partners o on o.id = s.partner_id
  left join public.universities u on u.id = p.university_id
  where p.application_id is null;
revoke all on public.application_records from anon, authenticated;
grant select on public.application_records to authenticated;

-- =============================================================== multi-value filters
-- The values of one filter key: a JSON array, or one non-empty string; null = not filtered.
create or replace function public.filter_values(f jsonb, k text)
returns text[] language sql immutable set search_path = '' as $$
  select case jsonb_typeof(f -> k)
    when 'array' then nullif(array(select btrim(x) from jsonb_array_elements_text(f -> k) x where btrim(x) <> ''), '{}')
    when 'string' then case when btrim(f ->> k) <> '' then array[btrim(f ->> k)] end
    end;
$$;

-- f: country[], intake[] (program intake), student_intake[], from/to (application date), recv_from/recv_to, sub_from/sub_to,
--    offer_from/offer_to, submitted[] (yes|no), priority[] (code | none), status[], partner[] (agent; 'direct' = SSI GLOBAL direct),
--    university[], programme[], aggregator[], current[] (code | none), fee[] (code | none), search, student
create or replace function public.app_records_filtered(f jsonb)
returns setof public.application_records language sql stable set search_path = '' as $$
  with v as (select public.filter_values(f, 'country') as country, public.filter_values(f, 'intake') as intake,
                    public.filter_values(f, 'student_intake') as student_intake, public.filter_values(f, 'submitted') as submitted,
                    public.filter_values(f, 'priority') as priority, public.filter_values(f, 'status') as status,
                    public.filter_values(f, 'partner') as partner, public.filter_values(f, 'university') as university,
                    public.filter_values(f, 'programme') as programme, public.filter_values(f, 'aggregator') as aggregator,
                    public.filter_values(f, 'current') as cur, public.filter_values(f, 'fee') as fee)
  select r.* from public.application_records r, v
  where (v.country is null or r.country = any (v.country))
    and (v.intake is null or r.intake = any (v.intake))
    and (v.student_intake is null or r.student_intake = any (v.student_intake))
    and (nullif(f ->> 'from', '') is null or r.applied_on >= (f ->> 'from')::date)
    and (nullif(f ->> 'to', '') is null or r.applied_on <= (f ->> 'to')::date)
    and (nullif(f ->> 'recv_from', '') is null or r.received_on >= (f ->> 'recv_from')::date)
    and (nullif(f ->> 'recv_to', '') is null or r.received_on <= (f ->> 'recv_to')::date)
    and (nullif(f ->> 'sub_from', '') is null or r.submitted_on >= (f ->> 'sub_from')::date)
    and (nullif(f ->> 'sub_to', '') is null or r.submitted_on <= (f ->> 'sub_to')::date)
    and (nullif(f ->> 'offer_from', '') is null or r.offer_on >= (f ->> 'offer_from')::date)
    and (nullif(f ->> 'offer_to', '') is null or r.offer_on <= (f ->> 'offer_to')::date)
    and (v.submitted is null or (case when coalesce(r.submitted, false) then 'yes' else 'no' end) = any (v.submitted))
    and (v.priority is null or coalesce(r.priority, 'none') = any (v.priority))
    and (v.status is null or r.stage = any (v.status) or r.status_label = any (v.status))
    and (v.partner is null or r.partner_id = any (v.partner) or ('direct' = any (v.partner) and (r.partner_id is null or r.partner_internal)))
    and (v.university is null or r.university = any (v.university))
    and (v.programme is null or r.programme = any (v.programme))
    and (v.aggregator is null or r.aggregator = any (v.aggregator))
    and (v.cur is null or coalesce(r.current_status, 'none') = any (v.cur))
    and (v.fee is null or coalesce(r.fee, 'none') = any (v.fee))
    and (nullif(f ->> 'student', '') is null or r.student_id = f ->> 'student')
    and (nullif(btrim(coalesce(f ->> 'search', '')), '') is null
         or position(lower(btrim(f ->> 'search')) in lower(concat_ws(' ', r.student_name, r.student_email, r.student_phone, r.passport_no,
              r.application_ref, 'stu' || lpad(r.student_no::text, 6, '0')))) > 0);
$$;
revoke all on function public.app_records_filtered(jsonb) from public, anon;
grant execute on function public.app_records_filtered(jsonb) to authenticated;

-- Students list: agent and student intake are student-level; the country / intake fallback for students without
-- applications takes several values too.
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.student_dashboard(jsonb, int, int)'::regprocedure) INTO body;
  IF position('filter_values' in body) = 0 THEN
    body := replace(body, $q$af jsonb := coalesce(f, '{}') - 'search' - 'partner' - 'student';$q$,
                          $q$af jsonb := coalesce(f, '{}') - 'search' - 'partner' - 'student' - 'student_intake';$q$);
    body := replace(body, $q$where (nullif(ff ->> 'partner', '') is null or s.partner_id = ff ->> 'partner')$q$,
      $q$where (public.filter_values(ff, 'partner') is null or s.partner_id = any (public.filter_values(ff, 'partner'))
             or ('direct' = any (public.filter_values(ff, 'partner'))
                 and (s.partner_id is null or exists (select 1 from public.partners o where o.id = s.partner_id and o.internal))))
      and (public.filter_values(ff, 'student_intake') is null
           or public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)) = any (public.filter_values(ff, 'student_intake')))$q$);
    body := replace(body, $q$(nullif(af ->> 'country', '') is null or exists (select 1 from unnest(s.preferred_countries) c where public.norm_country(c) = af ->> 'country'))$q$,
      $q$(public.filter_values(af, 'country') is null or exists (select 1 from unnest(s.preferred_countries) c where public.norm_country(c) = any (public.filter_values(af, 'country'))))$q$);
    body := replace(body, $q$(nullif(af ->> 'intake', '') is null or public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)) = af ->> 'intake'))$q$,
      $q$(public.filter_values(af, 'intake') is null or public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)) = any (public.filter_values(af, 'intake'))))$q$);
    IF position('student_intake' in body) = 0 OR position($q$any (public.filter_values(af, 'country'))$q$ in body) = 0 THEN
      RAISE EXCEPTION 'student_dashboard was not patched as expected';
    END IF;
    EXECUTE body;
  END IF;
END $do$;

-- Filter choices: aggregators and student intakes too.
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.application_filter_options()'::regprocedure) INTO body;
  IF position('aggregators' in body) = 0 THEN
    body := replace(body, $q$'statuses', coalesce($q$,
      $q$'aggregators', coalesce((select jsonb_agg(distinct r.aggregator order by r.aggregator) from public.application_records r where r.aggregator is not null), '[]'),
    'student_intakes', coalesce((select jsonb_agg(x.i order by x.d nulls last, x.i) from (
        select distinct s.i, case when s.i ~ '^[A-Z][a-z]{2} 20[0-9]{2}$' then to_date(s.i, 'Mon YYYY') end as d
        from (select public.norm_intake(coalesce(st.priority_intake, st.preferred_intake)) as i from public.students st) s where s.i is not null) x), '[]'),
    'statuses', coalesce($q$);
    EXECUTE body;
  END IF;
END $do$;
