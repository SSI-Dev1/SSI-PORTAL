-- 0070_students_applications_dashboard.sql — run after 0069_standard_onboarding_signing.sql
-- (Supabase SQL Editor: Save this query as "0070_students_applications_dashboard")
--
-- Students and Applications dashboards, Stage A (29 Nov 2026).
-- * One application list for the dashboards: CRM applications plus the imported spreadsheet
--   applications (student_university_preferences, 0061) that are not yet linked to a CRM application.
--   A linked spreadsheet row is counted once, through its CRM application. Nothing is copied: the view
--   reads the two tables, so every count follows the live records.
-- * Tracking codes (offer, current status, fee payment, visa) on both tables. Spreadsheet rows get them
--   from their original text (kept unchanged in the text columns and in "source"); CRM applications
--   fall back to their status (e.g. "Conditional Offer" -> conditional) until a code is set.
-- * Application priority: a configurable list (application_priorities). The source sheet has "1" or
--   blank only, so the list starts with "Priority 1" and "Other option" — nothing else is invented.
--   A Super Admin can rename, add or retire categories. CRM applications start without a priority.
-- * Student number (STU000001…) for display and search, numbered by date added.
-- * application_dashboard / student_dashboard: counts, analytics and one page of rows in one call,
--   SECURITY INVOKER, so the existing row-level rules decide what each user sees (agents: their own
--   agency's CRM applications only; the spreadsheet rows stay SSI GLOBAL working data, as in 0061).
-- * set_application_tracking: staff with Students or Applications update priority / offer / current /
--   fee / visa (and the stage of a spreadsheet row), with a history row for every change.
-- Safe to run more than once.

-- =============================================================== normalisers
create or replace function public.norm_intake(p text)
returns text language plpgsql immutable set search_path = '' as $$
declare y text; m text; letters text;
begin
  if p is null or btrim(p) = '' then return null; end if;
  y := substring(p from '(20[0-9][0-9])');
  letters := lower(regexp_replace(p, '[^A-Za-z]', '', 'g'));
  m := substring(letters from 1 for 3);
  if m = 'seo' then m := 'sep'; end if;   -- "Seotember" in the source sheet
  if y is null or m not in ('jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec') then
    return btrim(p);
  end if;
  return initcap(m) || ' ' || y;
end $$;

create or replace function public.norm_country(p text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p is null or btrim(p) = '' then null
    when lower(regexp_replace(p, '[^A-Za-z]', '', 'g')) in ('uk', 'unitedkingdom', 'england', 'greatbritain', 'gb', 'scotland', 'wales') then 'United Kingdom'
    when lower(regexp_replace(p, '[^A-Za-z]', '', 'g')) in ('us', 'usa', 'unitedstates', 'unitedstatesofamerica', 'america') then 'United States'
    when lower(regexp_replace(p, '[^A-Za-z]', '', 'g')) in ('uae', 'unitedarabemirates') then 'United Arab Emirates'
    else btrim(p) end;
$$;

-- Spreadsheet text -> tracking code. Unknown text gives null (shown as "Not recorded"), never a guess.
create or replace function public.tracking_code(p_kind text, p_raw text)
returns text language sql immutable set search_path = '' as $$
  with t as (select lower(btrim(coalesce(p_raw, ''))) as v)
  select case
    when v = '' then null
    when p_kind = 'offer' then case
      when v in ('ucol', 'uco') or v like '%unconditional%' then 'unconditional'
      when v in ('col', 'co') or v like '%conditional%' then 'conditional'
      when v like '%reject%' or v like '%ineligible%' then 'rejected'
      when v like '%not received%' or v like '%waiting%' or v like '%pending%' or v like '%awaiting%' then 'waiting'
      end
    when p_kind = 'current' then case
      when v like '%will proceed%' then 'will_proceed'
      when v like '%defer%' and v like '%without%' then 'deferred_without_offer'
      when v like '%defer%' then 'deferred_with_offer'
      when v like '%hold%' and v like '%without%' then 'on_hold_without_offer'
      when v like '%hold%' then 'on_hold_with_offer'
      when v like '%drop%' and v like '%without%' then 'dropped_without_offer'
      when v like '%drop%' then 'dropped_with_offer'
      when v like '%reject%' or v like '%ineligible%' then 'rejected'
      when v like '%not received%' or v like '%waiting%' then 'offer_waiting'
      end
    when p_kind = 'fee' then case
      when v like '%full%' then 'full_paid'
      when v like '%not paid%' or v = 'unpaid' then 'not_paid'
      when v like '%initi%' or v like '%deposit%' then 'initial_paid'
      end
    when p_kind = 'visa' then case
      when v like '%resubmi%' then 'resubmission'
      when v like '%reject%' or v like '%refus%' then 'rejected'
      when v like '%received%' or v like '%granted%' or v like '%approved%' then 'received'
      when v like '%submitted%' or v like '%lodged%' then 'submitted'
      when v like '%process%' then 'processing'
      end
    when p_kind = 'stage' then case
      when v like '%drop%' then 'dropped'
      when v like '%hold%' then 'on_hold'
      when v like '%pending%' then 'pending'
      when v like '%submitted%' then 'submitted'
      end
    end
  from t;
$$;

-- Code -> label (written back into a spreadsheet row's text column when staff change it).
create or replace function public.tracking_label(p_kind text, p_code text)
returns text language sql immutable set search_path = '' as $$
  select case p_kind || ':' || coalesce(p_code, '')
    when 'offer:unconditional' then 'Unconditional Offer'
    when 'offer:conditional' then 'Conditional Offer'
    when 'offer:waiting' then 'Offer Waiting'
    when 'offer:rejected' then 'Offer Rejected / Ineligible'
    when 'current:will_proceed' then 'Offer Received & Will Proceed'
    when 'current:offer_waiting' then 'Offer Waiting'
    when 'current:deferred_with_offer' then 'Deferred With Offer'
    when 'current:deferred_without_offer' then 'Deferred Without Offer'
    when 'current:on_hold_with_offer' then 'On Hold With Offer'
    when 'current:on_hold_without_offer' then 'On Hold Without Offer'
    when 'current:dropped_with_offer' then 'Dropped With Offer'
    when 'current:dropped_without_offer' then 'Dropped Without Offer'
    when 'current:rejected' then 'Offer Rejected / Ineligible'
    when 'fee:not_paid' then 'Not Paid'
    when 'fee:initial_paid' then 'Initial Fee Paid'
    when 'fee:full_paid' then 'Full Fee Paid'
    when 'visa:processing' then 'Visa Processing'
    when 'visa:submitted' then 'Visa Submitted'
    when 'visa:received' then 'Visa Received'
    when 'visa:rejected' then 'Visa Rejection'
    when 'visa:resubmission' then 'Visa Resubmission'
    when 'stage:submitted' then 'Application Submitted'
    when 'stage:pending' then 'Pending Documents'
    when 'stage:on_hold' then 'On Hold'
    when 'stage:dropped' then 'Plan Dropped'
    end;
$$;

create or replace function public.tracking_codes(p_kind text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_kind
    when 'offer' then array['unconditional', 'conditional', 'waiting', 'rejected']
    when 'current' then array['will_proceed', 'offer_waiting', 'deferred_with_offer', 'deferred_without_offer', 'on_hold_with_offer',
                              'on_hold_without_offer', 'dropped_with_offer', 'dropped_without_offer', 'rejected']
    when 'fee' then array['not_paid', 'initial_paid', 'full_paid']
    when 'visa' then array['processing', 'submitted', 'received', 'rejected', 'resubmission']
    when 'stage' then array['submitted', 'pending', 'on_hold', 'dropped']
    end;
$$;

-- =============================================================== priority list
create table if not exists public.application_priorities (
  code       text primary key check (code ~ '^[a-z0-9_]{1,40}$'),
  label      text not null check (char_length(btrim(label)) between 1 and 60),
  sort_order int not null default 100,
  active     boolean not null default true,
  updated_by uuid,
  updated_at timestamptz not null default now()
);
insert into public.application_priorities (code, label, sort_order) values
  ('priority_1', 'Priority 1', 10),
  ('other', 'Other option', 20)
on conflict (code) do nothing;
alter table public.application_priorities enable row level security;
revoke all on public.application_priorities from anon, authenticated;
grant select on public.application_priorities to authenticated;
drop policy if exists "application priorities: read" on public.application_priorities;
create policy "application priorities: read" on public.application_priorities for select to authenticated using ((select public.my_profile_ok()));

create or replace function public.save_application_priority(p_code text, p_label text, p_sort int default 100, p_active boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not (public.my_profile_ok() and public.is_super_admin()) then raise exception 'Only a Super Admin can change application priorities'; end if;
  if coalesce(p_code, '') !~ '^[a-z0-9_]{1,40}$' then raise exception 'Use a short code of lower-case letters, digits and _'; end if;
  if char_length(btrim(coalesce(p_label, ''))) not between 1 and 60 then raise exception 'Give the priority a name (up to 60 characters)'; end if;
  insert into public.application_priorities (code, label, sort_order, active, updated_by, updated_at)
  values (p_code, btrim(p_label), coalesce(p_sort, 100), coalesce(p_active, true), auth.uid(), now())
  on conflict (code) do update set label = excluded.label, sort_order = excluded.sort_order, active = excluded.active,
    updated_by = excluded.updated_by, updated_at = excluded.updated_at;
end $$;
revoke all on function public.save_application_priority(text, text, int, boolean) from public, anon;
grant execute on function public.save_application_priority(text, text, int, boolean) to authenticated;

-- =============================================================== columns
alter table public.applications add column if not exists priority text references public.application_priorities (code) on update cascade;
alter table public.applications add column if not exists offer_code text;
alter table public.applications add column if not exists current_code text;
alter table public.applications add column if not exists fee_code text;
alter table public.applications add column if not exists visa_code text;

alter table public.student_university_preferences add column if not exists priority text references public.application_priorities (code) on update cascade;
alter table public.student_university_preferences add column if not exists offer_code text;
alter table public.student_university_preferences add column if not exists current_code text;
alter table public.student_university_preferences add column if not exists fee_code text;
alter table public.student_university_preferences add column if not exists visa_code text;
alter table public.student_university_preferences add column if not exists stage_code text;

do $$
declare t text; k text;
begin
  foreach t in array array['applications', 'student_university_preferences'] loop
    foreach k in array array['offer', 'current', 'fee', 'visa'] loop
      begin
        execute format('alter table public.%I add constraint %I check (%I is null or %I = any (public.tracking_codes(%L)))',
                       t, t || '_' || k || '_code_check', k || '_code', k || '_code', k);
      exception when duplicate_object then null; end;
    end loop;
  end loop;
  begin
    alter table public.student_university_preferences add constraint student_university_preferences_stage_code_check
      check (stage_code is null or stage_code = any (public.tracking_codes('stage')));
  exception when duplicate_object then null; end;
end $$;

-- Spreadsheet rows: codes follow the text when the text changes (import), unless the code was set at
-- the same time (set_application_tracking writes both).
create or replace function public.prefs_tracking_codes()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.offer_code := coalesce(new.offer_code, public.tracking_code('offer', new.offer_status));
    new.current_code := coalesce(new.current_code, public.tracking_code('current', new.current_status));
    new.fee_code := coalesce(new.fee_code, public.tracking_code('fee', new.payment));
    new.visa_code := coalesce(new.visa_code, public.tracking_code('visa', new.visa_status));
    new.stage_code := coalesce(new.stage_code, public.tracking_code('stage', new.application_status));
    new.priority := coalesce(new.priority, case when new.priority_source ~ '^\s*1(\.0+)?\s*$' then 'priority_1' else 'other' end);
    return new;
  end if;
  if new.offer_status is distinct from old.offer_status and new.offer_code is not distinct from old.offer_code then
    new.offer_code := public.tracking_code('offer', new.offer_status); end if;
  if new.current_status is distinct from old.current_status and new.current_code is not distinct from old.current_code then
    new.current_code := public.tracking_code('current', new.current_status); end if;
  if new.payment is distinct from old.payment and new.fee_code is not distinct from old.fee_code then
    new.fee_code := public.tracking_code('fee', new.payment); end if;
  if new.visa_status is distinct from old.visa_status and new.visa_code is not distinct from old.visa_code then
    new.visa_code := public.tracking_code('visa', new.visa_status); end if;
  if new.application_status is distinct from old.application_status and new.stage_code is not distinct from old.stage_code then
    new.stage_code := public.tracking_code('stage', new.application_status); end if;
  return new;
end $$;
drop trigger if exists prefs_tracking_codes on public.student_university_preferences;
create trigger prefs_tracking_codes before insert or update on public.student_university_preferences
  for each row execute function public.prefs_tracking_codes();

-- Backfill once (only rows never coded).
update public.student_university_preferences set
  offer_code = public.tracking_code('offer', offer_status),
  current_code = public.tracking_code('current', current_status),
  fee_code = public.tracking_code('fee', payment),
  visa_code = public.tracking_code('visa', visa_status),
  stage_code = public.tracking_code('stage', application_status),
  priority = case when priority_source ~ '^\s*1(\.0+)?\s*$' then 'priority_1' else 'other' end
where priority is null;

-- Student number for display and search (STU000001), by date added.
create sequence if not exists public.student_no_seq;
alter table public.students add column if not exists student_no bigint;
do $$ begin
  if exists (select 1 from public.students where student_no is null) then
    update public.students s set student_no = n.no
    from (select id, (select coalesce(max(student_no), 0) from public.students) + row_number() over (order by created_at, id) as no
          from public.students where student_no is null) n
    where s.id = n.id;
  end if;
  perform setval('public.student_no_seq', greatest((select coalesce(max(student_no), 0) from public.students), 1));
end $$;
alter table public.students alter column student_no set default nextval('public.student_no_seq');
create unique index if not exists students_student_no_idx on public.students (student_no);

-- Change history of tracking values (CRM and spreadsheet applications).
create table if not exists public.application_tracking_log (
  id          bigint generated always as identity primary key,
  record_id   text not null,               -- 'a:<application id>' or 'p:<spreadsheet row id>'
  student_id  text references public.students (id) on delete cascade,
  field       text not null,
  old_value   text,
  new_value   text,
  changed_by  uuid,
  changed_at  timestamptz not null default now()
);
create index if not exists application_tracking_log_record_idx on public.application_tracking_log (record_id, id desc);
create index if not exists application_tracking_log_student_idx on public.application_tracking_log (student_id, id desc);
alter table public.application_tracking_log enable row level security;
revoke all on public.application_tracking_log from anon, authenticated;
grant select on public.application_tracking_log to authenticated;
drop policy if exists "tracking log: staff read" on public.application_tracking_log;
create policy "tracking log: staff read" on public.application_tracking_log for select to authenticated
  using ((select public.is_staff()) and exists (select 1 from public.students s where s.id = student_id));

-- =============================================================== one list of applications
-- The "Direct" flag (0056) is shown as the agent name for direct students; readable like the other partner columns.
grant select (internal) on public.partners to authenticated;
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
         a.assigned_to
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
         null::uuid
  from public.student_university_preferences p
  join public.students s on s.id = p.student_id
  left join public.partners o on o.id = s.partner_id
  left join public.universities u on u.id = p.university_id
  where p.application_id is null;
revoke all on public.application_records from anon, authenticated;
grant select on public.application_records to authenticated;

-- f: { country, intake, from, to, submitted: yes|no, priority: <code>|none, status: <stage>|<status label>,
--      partner, university, programme, search, student }
create or replace function public.app_records_filtered(f jsonb)
returns setof public.application_records language sql stable set search_path = '' as $$
  select r.* from public.application_records r
  where (nullif(f ->> 'country', '') is null or r.country = f ->> 'country')
    and (nullif(f ->> 'intake', '') is null or r.intake = f ->> 'intake')
    and (nullif(f ->> 'from', '') is null or r.applied_on >= (f ->> 'from')::date)
    and (nullif(f ->> 'to', '') is null or r.applied_on <= (f ->> 'to')::date)
    and (nullif(f ->> 'submitted', '') is null or r.submitted = ((f ->> 'submitted') = 'yes'))
    and (nullif(f ->> 'priority', '') is null or (f ->> 'priority' = 'none' and r.priority is null) or r.priority = f ->> 'priority')
    and (nullif(f ->> 'status', '') is null or r.stage = f ->> 'status' or r.status_label = f ->> 'status')
    and (nullif(f ->> 'partner', '') is null or r.partner_id = f ->> 'partner')
    and (nullif(f ->> 'university', '') is null or r.university = f ->> 'university')
    and (nullif(f ->> 'programme', '') is null or r.programme = f ->> 'programme')
    and (nullif(f ->> 'student', '') is null or r.student_id = f ->> 'student')
    and (nullif(btrim(coalesce(f ->> 'search', '')), '') is null
         or position(lower(btrim(f ->> 'search')) in lower(concat_ws(' ', r.student_name, r.student_email, r.student_phone, r.passport_no,
              r.application_ref, 'stu' || lpad(r.student_no::text, 6, '0')))) > 0);
$$;

create or replace function public.app_records_stats(f jsonb)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'total', count(*), 'students', count(distinct r.student_id),
    'submitted', count(*) filter (where r.submitted), 'pending', count(*) filter (where r.stage = 'pending'),
    'on_hold', count(*) filter (where r.stage = 'on_hold'), 'dropped', count(*) filter (where r.stage = 'dropped'),
    'offer', jsonb_build_object('received', count(*) filter (where r.offer in ('unconditional', 'conditional')),
      'unconditional', count(*) filter (where r.offer = 'unconditional'), 'conditional', count(*) filter (where r.offer = 'conditional'),
      'waiting', count(*) filter (where r.offer = 'waiting'), 'rejected', count(*) filter (where r.offer = 'rejected')),
    'current', jsonb_build_object('will_proceed', count(*) filter (where r.current_status = 'will_proceed'),
      'offer_waiting', count(*) filter (where r.current_status = 'offer_waiting'),
      'deferred_with_offer', count(*) filter (where r.current_status = 'deferred_with_offer'),
      'deferred_without_offer', count(*) filter (where r.current_status = 'deferred_without_offer'),
      'on_hold_with_offer', count(*) filter (where r.current_status = 'on_hold_with_offer'),
      'on_hold_without_offer', count(*) filter (where r.current_status = 'on_hold_without_offer'),
      'dropped_with_offer', count(*) filter (where r.current_status = 'dropped_with_offer'),
      'dropped_without_offer', count(*) filter (where r.current_status = 'dropped_without_offer'),
      'rejected', count(*) filter (where r.current_status = 'rejected')),
    'fee', jsonb_build_object('initial_paid', count(*) filter (where r.fee = 'initial_paid'),
      'full_paid', count(*) filter (where r.fee = 'full_paid'), 'not_paid', count(*) filter (where r.fee = 'not_paid')),
    'visa', jsonb_build_object('processing', count(*) filter (where r.visa = 'processing'),
      'submitted', count(*) filter (where r.visa = 'submitted'), 'received', count(*) filter (where r.visa = 'received'),
      'rejected', count(*) filter (where r.visa = 'rejected'), 'resubmission', count(*) filter (where r.visa = 'resubmission')),
    -- Distribution across priorities, with every other filter applied (so the selector shows what each choice gives).
    'priority', (select coalesce(jsonb_object_agg(k, n), '{}') from (
        select coalesce(x.priority, 'none') as k, count(*) as n from public.app_records_filtered(f - 'priority') x group by 1) d))
  from public.app_records_filtered(f) r;
$$;

-- Applications dashboard: stats + one page of rows (p_limit up to 5000 for export).
create or replace function public.application_dashboard(f jsonb default '{}', p_offset int default 0, p_limit int default 10)
returns jsonb language sql stable set search_path = '' as $$
  select public.app_records_stats(coalesce(f, '{}')) || jsonb_build_object('rows', coalesce((
    select jsonb_agg(to_jsonb(x) order by x.applied_on desc nulls last, x.student_name, x.record_id) from (
      select r.* from public.app_records_filtered(coalesce(f, '{}')) r
      order by r.applied_on desc nulls last, r.student_name, r.record_id
      offset greatest(coalesce(p_offset, 0), 0) limit least(greatest(coalesce(p_limit, 10), 1), 5000)) x), '[]'));
$$;

-- Students dashboard. Student-level filters: search (name, email, phone, passport, student number), partner.
-- Application-level filters (country, intake, from, to, submitted, priority, status, university, programme):
-- a student is listed when one of their applications matches; a student without applications is listed
-- when only country / intake are set and their own destination / intake match. Counts: unique students;
-- application cards count the matching applications of the listed students.
create or replace function public.student_dashboard(f jsonb default '{}', p_offset int default 0, p_limit int default 10)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
  ff jsonb := coalesce(f, '{}');
  af jsonb := coalesce(f, '{}') - 'search' - 'partner' - 'student';
  q text := lower(nullif(btrim(coalesce(f ->> 'search', '')), ''));
  app_only boolean;
  any_app boolean;
  res jsonb;
begin
  any_app := exists (select 1 from jsonb_each_text(af) e where nullif(e.value, '') is not null);
  app_only := exists (select 1 from jsonb_each_text(af - 'country' - 'intake') e where nullif(e.value, '') is not null);
  with st as (
    select s.* from public.students s
    where (nullif(ff ->> 'partner', '') is null or s.partner_id = ff ->> 'partner')
      and (q is null or position(q in lower(concat_ws(' ', s.first_name || ' ' || s.last_name, s.email, s.phone, s.passport_no,
                                                       'stu' || lpad(s.student_no::text, 6, '0')))) > 0)
  ), allrec as (
    select r.* from public.application_records r where r.student_id in (select id from st)
  ), rec as (
    select r.* from public.app_records_filtered(af) r where r.student_id in (select id from st)
  ), m as (
    select s.* from st s
    where not any_app
       or exists (select 1 from rec r where r.student_id = s.id)
       or (not app_only and not exists (select 1 from allrec r where r.student_id = s.id)
           and (nullif(af ->> 'country', '') is null or exists (select 1 from unnest(s.preferred_countries) c where public.norm_country(c) = af ->> 'country'))
           and (nullif(af ->> 'intake', '') is null or public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)) = af ->> 'intake'))
  ), ld as (
    select distinct on (r.student_id) r.* from allrec r
    order by r.student_id, (r.priority = 'priority_1') desc nulls last, r.applied_on desc nulls last, r.record_id
  ), page as (
    select m.*, l.record_id as lead_record, l.country as lead_country, l.intake as lead_intake, l.offer, l.current_status, l.visa,
           l.university as lead_university, l.status_label as lead_status,
           (select count(*) from allrec r where r.student_id = m.id) as app_count,
           o.name as partner_name, coalesce(o.internal, false) as partner_internal
    from m left join ld l on l.student_id = m.id left join public.partners o on o.id = m.partner_id
    order by m.created_at desc, m.student_no desc
    offset greatest(coalesce(p_offset, 0), 0) limit least(greatest(coalesce(p_limit, 10), 1), 5000)
  )
  select jsonb_build_object(
    'total_students', (select count(*) from m),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'student_no', p.student_no, 'name', btrim(p.first_name || ' ' || p.last_name), 'email', p.email, 'phone', p.phone,
        'partner_id', p.partner_id, 'partner_name', p.partner_name, 'partner_internal', p.partner_internal,
        'country', coalesce(p.lead_country, public.norm_country(p.preferred_countries[1])),
        'intake', coalesce(p.lead_intake, public.norm_intake(coalesce(p.priority_intake, p.preferred_intake))),
        'applications', p.app_count, 'offer', p.offer, 'current_status', p.current_status, 'visa', p.visa,
        'lead_university', p.lead_university, 'lead_status', p.lead_status, 'status', p.status, 'created_at', p.created_at)
      order by p.created_at desc, p.student_no desc) from page p), '[]'),
    'stats', (with r as (select x.* from rec x where x.student_id in (select id from m))
      select jsonb_build_object(
        'applications', count(*), 'submitted', count(*) filter (where r.submitted),
        'on_hold', count(*) filter (where r.stage = 'on_hold'), 'dropped', count(*) filter (where r.stage = 'dropped'),
        'pending', count(*) filter (where r.stage = 'pending'),
        'offer', jsonb_build_object('received', count(*) filter (where r.offer in ('unconditional', 'conditional')),
          'unconditional', count(*) filter (where r.offer = 'unconditional'), 'conditional', count(*) filter (where r.offer = 'conditional'),
          'waiting', count(*) filter (where r.offer = 'waiting'), 'rejected', count(*) filter (where r.offer = 'rejected')),
        'current', jsonb_build_object('will_proceed', count(*) filter (where r.current_status = 'will_proceed'),
          'offer_waiting', count(*) filter (where r.current_status = 'offer_waiting'),
          'deferred_with_offer', count(*) filter (where r.current_status = 'deferred_with_offer'),
          'deferred_without_offer', count(*) filter (where r.current_status = 'deferred_without_offer'),
          'on_hold_with_offer', count(*) filter (where r.current_status = 'on_hold_with_offer')),
        'fee', jsonb_build_object('initial_paid', count(*) filter (where r.fee = 'initial_paid'), 'full_paid', count(*) filter (where r.fee = 'full_paid')),
        'visa', jsonb_build_object('processing', count(*) filter (where r.visa = 'processing'),
          'submitted', count(*) filter (where r.visa = 'submitted'), 'received', count(*) filter (where r.visa = 'received'),
          'rejected', count(*) filter (where r.visa = 'rejected'), 'resubmission', count(*) filter (where r.visa = 'resubmission')),
        'priority', (select coalesce(jsonb_object_agg(k, n), '{}') from (
            select coalesce(x.priority, 'none') as k, count(*) as n from public.app_records_filtered(af - 'priority') x
            where x.student_id in (select id from m) group by 1) d))
      from r))
  into res;
  return res;
end $$;

-- Filter choices, from the records this user can see.
create or replace function public.application_filter_options()
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'countries', coalesce((select jsonb_agg(distinct r.country order by r.country) from public.application_records r where r.country is not null), '[]'),
    'intakes', coalesce((select jsonb_agg(x.intake order by x.d nulls last, x.intake) from (
        select distinct r.intake, to_date(r.intake, 'Mon YYYY') as d from public.application_records r where r.intake ~ '^[A-Z][a-z]{2} 20[0-9]{2}$'
        union select distinct r.intake, null::date from public.application_records r where r.intake is not null and r.intake !~ '^[A-Z][a-z]{2} 20[0-9]{2}$') x), '[]'),
    'universities', coalesce((select jsonb_agg(distinct r.university order by r.university) from public.application_records r where r.university is not null), '[]'),
    'programmes', coalesce((select jsonb_agg(distinct r.programme order by r.programme) from public.application_records r where r.programme is not null), '[]'),
    'statuses', coalesce((select jsonb_agg(distinct r.status_label order by r.status_label) from public.application_records r), '[]'),
    'agents', coalesce((select jsonb_agg(jsonb_build_object('id', a.partner_id, 'name', a.partner_name) order by a.partner_name) from (
        select distinct r.partner_id, r.partner_name from public.application_records r where r.partner_id is not null) a), '[]'),
    'priorities', coalesce((select jsonb_agg(jsonb_build_object('code', p.code, 'label', p.label, 'active', p.active) order by p.sort_order, p.label)
        from public.application_priorities p), '[]'));
$$;

revoke all on function public.app_records_filtered(jsonb) from public, anon;
revoke all on function public.app_records_stats(jsonb) from public, anon;
revoke all on function public.application_dashboard(jsonb, int, int) from public, anon;
revoke all on function public.student_dashboard(jsonb, int, int) from public, anon;
revoke all on function public.application_filter_options() from public, anon;
grant execute on function public.app_records_filtered(jsonb) to authenticated;
grant execute on function public.app_records_stats(jsonb) to authenticated;
grant execute on function public.application_dashboard(jsonb, int, int) to authenticated;
grant execute on function public.student_dashboard(jsonb, int, int) to authenticated;
grant execute on function public.application_filter_options() to authenticated;

-- =============================================================== updates
-- Staff with Students or Applications (Super Admin always). Read-only Students ("students_view") and
-- agents cannot change tracking values.
create or replace function public.can_edit_application_tracking()
returns boolean language sql stable security definer set search_path = '' as $$
  select public.my_profile_ok() and public.is_staff()
     and (public.is_super_admin() or public.staff_can('applications') or public.staff_can('students'));
$$;
revoke all on function public.can_edit_application_tracking() from public, anon;
grant execute on function public.can_edit_application_tracking() to authenticated;

create or replace function public.set_application_tracking(p_record text, p_field text, p_value text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v text := nullif(btrim(coalesce(p_value, '')), ''); kind text; rid text; old text; sid text; col text;
begin
  if not public.can_edit_application_tracking() then raise exception 'You do not have permission to update application tracking'; end if;
  if p_field not in ('priority', 'offer', 'current', 'fee', 'visa', 'stage') then raise exception 'Unknown field'; end if;
  kind := split_part(coalesce(p_record, ''), ':', 1);
  rid := substr(coalesce(p_record, ''), length(kind) + 2);
  if kind not in ('a', 'p') or rid = '' then raise exception 'Unknown application'; end if;
  if p_field = 'priority' then
    if v is not null and not exists (select 1 from public.application_priorities where code = v and active) then raise exception 'Unknown priority'; end if;
  elsif v is not null and not (v = any (public.tracking_codes(p_field))) then
    raise exception 'Unknown value';
  end if;
  if kind = 'a' then
    if p_field = 'stage' then raise exception 'A CRM application''s stage follows its status'; end if;
    col := case p_field when 'priority' then 'priority' else p_field || '_code' end;
    execute format('select %I, student_id from public.applications where id = $1', col) into old, sid using rid;
    if sid is null then raise exception 'Application not found'; end if;
    if old is not distinct from v then return jsonb_build_object('changed', false); end if;
    execute format('update public.applications set %I = $1 where id = $2', col) using v, rid;
  else
    col := case p_field when 'priority' then 'priority' else p_field || '_code' end;
    begin
      execute format('select %I, student_id from public.student_university_preferences where id = $1::uuid', col) into old, sid using rid;
    exception when invalid_text_representation then raise exception 'Application not found'; end;
    if sid is null then raise exception 'Application not found'; end if;
    if old is not distinct from v then return jsonb_build_object('changed', false); end if;
    if p_field = 'priority' then
      update public.student_university_preferences set priority = v where id = rid::uuid;
    else
      -- The code and its label together, so the text column stays in step (the import's original cell stays in "source").
      execute format('update public.student_university_preferences set %I = $1, %I = $2 where id = $3::uuid',
        col, case p_field when 'offer' then 'offer_status' when 'current' then 'current_status' when 'fee' then 'payment'
                          when 'visa' then 'visa_status' else 'application_status' end)
        using v, public.tracking_label(p_field, v), rid;
    end if;
  end if;
  insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by)
  values (p_record, sid, p_field, old, v, auth.uid());
  return jsonb_build_object('changed', true);
end $$;
revoke all on function public.set_application_tracking(text, text, text) from public, anon;
grant execute on function public.set_application_tracking(text, text, text) to authenticated;

do $$ begin
  begin alter publication supabase_realtime add table public.applications; exception when others then null; end;
  begin alter publication supabase_realtime add table public.application_tracking_log; exception when others then null; end;
end $$;
