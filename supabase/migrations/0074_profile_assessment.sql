-- 0074_profile_assessment.sql — run after 0073_providers_leads_universities.sql
-- (Supabase SQL Editor: Save this query as "0074_profile_assessment")
--
-- Final specification, Stage E (30 Nov 2026): Profile Assessment.
-- * The existing assessments table gains a student profile (same fields as Add Student, ALL optional),
--   so an assessment can be recorded before a student exists. The student and the course become optional;
--   the agent (partner) is the agent's own organisation, or "Direct" when SSI GLOBAL records it.
--   Earlier assessments (student + course) keep working unchanged.
-- * Who: staff with Assessments or Students (Super Admin always); agents with their Assessments module
--   (their own organisation only). Saved through save_profile_assessment (idempotent per request).
-- * Log Activity (call, email, meeting, follow-up, WhatsApp, note, other; optional schedule) with history.
-- * Optional documents: application_files rows with an assessment (no application yet), same private
--   bucket and access rules; when the assessment moves to an application they become that application's
--   documents (same file, never copied).
-- * Move to Applications: move_assessment_to_student creates the student — or links the existing one
--   (same passport, else same email under the same agent) — so no duplicate student is made; the student
--   is then in the Students list. link_assessment_application records the new application, moves the
--   documents, and keeps the assessment and its history.
-- * Assign / Escalate (0073) uses can_access_assessment.
-- Safe to run more than once.

-- =============================================================== table
alter table public.assessments alter column student_id drop not null;
alter table public.assessments alter column course_id drop not null;
alter table public.assessments add column if not exists reference text;
alter table public.assessments add column if not exists profile jsonb not null default '{}';
alter table public.assessments add column if not exists university_id text references public.universities (id) on delete set null;
alter table public.assessments add column if not exists created_by uuid;
alter table public.assessments add column if not exists updated_at timestamptz not null default now();
alter table public.assessments add column if not exists application_id text references public.applications (id) on delete set null;
alter table public.assessments add column if not exists moved_at timestamptz;
alter table public.assessments add column if not exists moved_by uuid;
alter table public.assessments add column if not exists request_key uuid;
create unique index if not exists assessments_reference_idx on public.assessments (reference) where reference is not null;
create unique index if not exists assessments_request_idx on public.assessments (request_key) where request_key is not null;

-- The organisation comes from the student when there is one; otherwise it is kept as given.
create or replace function public.set_assessment_tenant()
returns trigger language plpgsql security definer set search_path = '' as $$
declare sp text;
begin
  if new.student_id is not null then
    select partner_id into sp from public.students where id = new.student_id;
    if sp is null then raise exception 'Unknown student'; end if;
    new.partner_id := sp;
  elsif new.partner_id is null then
    new.partner_id := 'direct';
  end if;
  return new;
end $$;
drop trigger if exists assessments_tenant on public.assessments;
create trigger assessments_tenant before insert or update on public.assessments
  for each row execute function public.set_assessment_tenant();

-- Staff with Students may read them too (the existing rule covers Assessments staff and agents).
drop policy if exists "assessments: students staff read" on public.assessments;
create policy "assessments: students staff read" on public.assessments for select to authenticated
  using ((select public.staff_can('students')));

create or replace function public.can_access_assessment(p_id text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.my_profile_ok() and exists (
    select 1 from public.assessments a where a.id = p_id and (
      public.is_super_admin()
      or (public.is_staff() and (public.staff_can('assessments') or public.staff_can('students')))
      or (a.partner_id = public.my_partner_id() and public.partner_can('assessments'))));
$$;
revoke all on function public.can_access_assessment(text) from public, anon;
grant execute on function public.can_access_assessment(text) to authenticated;

create or replace function public.assessment_display_name(p_id text)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(coalesce(s.first_name, '') || ' ' || coalesce(s.last_name, '')), ''),
                  nullif(btrim(coalesce(a.profile ->> 'firstName', '') || ' ' || coalesce(a.profile ->> 'lastName', '')), ''),
                  a.profile ->> 'email', a.reference, 'Assessment')
  from public.assessments a left join public.students s on s.id = a.student_id where a.id = p_id;
$$;
revoke all on function public.assessment_display_name(text) from public, anon;

-- =============================================================== save (all fields optional)
create or replace function public.clean_assessment_profile(p jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare out jsonb := '{}'; k text; v jsonb;
  allowed text[] := array['firstName', 'lastName', 'email', 'phone', 'dob', 'gender', 'nationality', 'passportNo', 'address', 'qualification',
                          'institution', 'gpa', 'graduationYear', 'englishTest', 'englishScore', 'preferredLevel', 'preferredIntake', 'budget',
                          'workExperience', 'remarks'];
begin
  foreach k in array allowed loop
    v := p -> k;
    if v is not null and jsonb_typeof(v) = 'string' and btrim(v #>> '{}') <> '' then
      out := out || jsonb_build_object(k, left(btrim(v #>> '{}'), case when k in ('address', 'remarks', 'workExperience') then 2000 else 200 end));
    end if;
  end loop;
  if jsonb_typeof(p -> 'preferredCountries') = 'array' then
    out := out || jsonb_build_object('preferredCountries', (select coalesce(jsonb_agg(left(btrim(x), 80)), '[]') from jsonb_array_elements_text(p -> 'preferredCountries') x
                                                            where btrim(x) <> ''));
  end if;
  return out;
end $$;

create or replace function public.save_profile_assessment(p_id text, p jsonb, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare rid text := p_id; prof jsonb := public.clean_assessment_profile(coalesce(p -> 'profile', '{}')); ref text; pid text;
        crs text := nullif(p ->> 'course_id', ''); uni text := nullif(p ->> 'university_id', ''); staff boolean := public.is_staff(); a record;
begin
  if not public.my_profile_ok() then raise exception 'Not permitted'; end if;
  if not (public.is_super_admin() or (staff and (public.staff_can('assessments') or public.staff_can('students')))
          or (not staff and public.my_partner_id() is not null and public.partner_can('assessments'))) then
    raise exception 'You do not have access to Profile Assessments';
  end if;
  if crs is not null and not exists (select 1 from public.courses where id = crs) then raise exception 'Unknown course'; end if;
  if uni is not null and not exists (select 1 from public.universities where id = uni) then raise exception 'Unknown Education Provider'; end if;
  if crs is not null and uni is null then select university_id into uni from public.courses where id = crs; end if;
  if char_length(coalesce(p ->> 'notes', '')) > 4000 then raise exception 'The notes are too long'; end if;
  pid := case when staff then coalesce(nullif(p ->> 'partner_id', ''), 'direct') else public.my_partner_id() end;
  if staff and not exists (select 1 from public.partners where id = pid) then raise exception 'Unknown agent'; end if;
  if rid is null then
    if p_request is not null then
      select id into rid from public.assessments where request_key = p_request;
      if rid is not null then return jsonb_build_object('id', rid, 'duplicate', true); end if;
    end if;
    loop
      ref := 'PA-' || to_char(public.company_today(), 'YYMM') || '-' || upper(substr(md5(random()::text), 1, 5));
      exit when not exists (select 1 from public.assessments where reference = ref);
    end loop;
    insert into public.assessments (partner_id, student_id, course_id, university_id, status, notes, profile, reference, created_by, request_key)
    values (pid, null, crs, uni, 'Pending', coalesce(nullif(btrim(p ->> 'notes'), ''), ''), prof, ref, auth.uid(), p_request)
    returning id into rid;
    insert into public.assessment_activities (assessment_id, kind, note, author) values (rid, 'created', null, auth.uid());
  else
    if not public.can_access_assessment(rid) then raise exception 'You do not have access to this assessment'; end if;
    select * into a from public.assessments where id = rid for update;
    if a.moved_at is not null and a.student_id is not null then raise exception 'This assessment has moved to Applications — edit the student instead'; end if;
    update public.assessments set profile = prof, course_id = crs, university_id = uni,
      partner_id = case when staff and a.student_id is null then pid else partner_id end,
      notes = case when staff then coalesce(nullif(btrim(p ->> 'notes'), ''), notes) else notes end,
      updated_at = now()
    where id = rid;
    insert into public.assessment_activities (assessment_id, kind, note, author) values (rid, 'edited', null, auth.uid());
  end if;
  return jsonb_build_object('id', rid, 'duplicate', false);
end $$;
revoke all on function public.save_profile_assessment(text, jsonb, uuid) from public, anon;
grant execute on function public.save_profile_assessment(text, jsonb, uuid) to authenticated;

-- =============================================================== activity log
create table if not exists public.assessment_activities (
  id            bigint generated always as identity primary key,
  assessment_id text not null references public.assessments (id) on delete cascade,
  kind          text not null check (kind in ('created', 'edited', 'status', 'call', 'email', 'meeting', 'follow_up', 'whatsapp', 'note', 'other',
                                              'student_linked', 'student_created', 'moved_to_application', 'document')),
  note          text check (char_length(note) <= 4000),
  detail        jsonb not null default '{}',
  scheduled_at  timestamptz,
  author        uuid,
  at            timestamptz not null default now(),
  request_key   uuid unique
);
create index if not exists assessment_activities_idx on public.assessment_activities (assessment_id, at desc);
alter table public.assessment_activities enable row level security;
revoke all on public.assessment_activities from anon, authenticated;
grant select on public.assessment_activities to authenticated;
drop policy if exists "assessment activities: read" on public.assessment_activities;
create policy "assessment activities: read" on public.assessment_activities for select to authenticated
  using ((select public.can_access_assessment(assessment_id)));
do $$ begin
  begin alter publication supabase_realtime add table public.assessment_activities; exception when others then null; end;
end $$;

create or replace function public.log_assessment_activity(p_id text, p_kind text, p_note text, p_scheduled timestamptz default null, p_request uuid default null)
returns bigint language plpgsql security definer set search_path = '' as $$
declare nid bigint;
begin
  if not public.can_access_assessment(p_id) then raise exception 'You do not have access to this assessment'; end if;
  if coalesce(p_kind, '') not in ('call', 'email', 'meeting', 'follow_up', 'whatsapp', 'note', 'other') then raise exception 'Choose the activity type'; end if;
  if p_request is not null then
    select id into nid from public.assessment_activities where request_key = p_request;
    if nid is not null then return nid; end if;
  end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 1 and 4000 then raise exception 'Add a note (up to 4000 characters)'; end if;
  insert into public.assessment_activities (assessment_id, kind, note, scheduled_at, author, request_key)
  values (p_id, p_kind, btrim(p_note), p_scheduled, auth.uid(), p_request) returning id into nid;
  update public.assessments set updated_at = now() where id = p_id;
  return nid;
end $$;
revoke all on function public.log_assessment_activity(text, text, text, timestamptz, uuid) from public, anon;
grant execute on function public.log_assessment_activity(text, text, text, timestamptz, uuid) to authenticated;

-- Status changes (staff, existing review) appear in the activity history too.
create or replace function public.assessment_status_logged()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status is distinct from old.status then
    insert into public.assessment_activities (assessment_id, kind, note, detail, author)
    values (new.id, 'status', nullif(btrim(coalesce(new.notes, '')), ''), jsonb_build_object('from', old.status, 'to', new.status), auth.uid());
  end if;
  return null;
end $$;
drop trigger if exists assessments_status_logged on public.assessments;
create trigger assessments_status_logged after update of status on public.assessments
  for each row execute function public.assessment_status_logged();

-- =============================================================== documents
alter table public.application_files alter column application_id drop not null;
alter table public.application_files alter column student_id drop not null;
alter table public.application_files add column if not exists assessment_id text references public.assessments (id) on delete cascade;
alter table public.application_files drop constraint if exists application_files_source_check;
alter table public.application_files add constraint application_files_source_check check (source in ('message', 'application_form', 'escalation', 'assessment'));
do $$ begin
  alter table public.application_files add constraint application_files_owner_check check (application_id is not null or assessment_id is not null);
exception when duplicate_object then null; end $$;
create index if not exists application_files_assessment_idx on public.application_files (assessment_id) where assessment_id is not null;

drop policy if exists "application files: read" on public.application_files;
create policy "application files: read" on public.application_files for select to authenticated using (
  (uploaded and (not internal or (select public.is_staff())) and (
     (application_id is not null and (select public.can_access_application_files(application_id)))
     or (assessment_id is not null and (select public.can_access_assessment(assessment_id)))))
  or uploaded_by = (select auth.uid()));

drop policy if exists "application files storage: read" on storage.objects;
create policy "application files storage: read" on storage.objects for select to authenticated using (
  bucket_id = 'application-files'
  and exists (select 1 from public.application_files f where f.storage_path = name
              and (f.uploaded_by = auth.uid()
                   or (f.uploaded and (not f.internal or public.is_staff())
                       and ((f.application_id is not null and public.can_access_application_files(f.application_id))
                            or (f.assessment_id is not null and public.can_access_assessment(f.assessment_id)))))));

create or replace function public.create_assessment_file(p_assessment text, p_doc_name text, p_doc_type text, p_description text,
                                                         p_file_name text, p_size bigint, p_mime text, p_request uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); f public.application_files; who record; fid uuid := gen_random_uuid(); safe text; a record;
begin
  if not public.can_access_assessment(p_assessment) then raise exception 'FILE_DENIED' using errcode = '42501'; end if;
  if p_request is null then raise exception 'FILE_INVALID'; end if;
  select * into f from public.application_files where uploaded_by = me and request_id = p_request;
  if found then return jsonb_build_object('id', f.id, 'path', f.storage_path, 'uploaded', f.uploaded); end if;
  if coalesce(p_size, 0) <= 0 or p_size > 15728640 then raise exception 'Files can be up to 15 MB'; end if;
  select * into a from public.assessments where id = p_assessment;
  select p.full_name, p.role, coalesce(o.name, 'SSI GLOBAL') as org into who
  from public.profiles p left join public.partners o on o.id = p.partner_id where p.id = me;
  safe := left(coalesce(nullif(regexp_replace(regexp_replace(coalesce(p_file_name, ''), '^.*[\\/]', ''), '[^A-Za-z0-9._() -]', '_', 'g'), ''), 'file'), 120);
  insert into public.application_files (id, application_id, assessment_id, student_id, doc_name, doc_type, description, file_name, size, mime, storage_path,
                                        internal, source, uploaded_by, uploader_name, uploader_role, uploader_org, request_id)
  values (fid, a.application_id, p_assessment, a.student_id, btrim(p_doc_name), btrim(p_doc_type), nullif(btrim(coalesce(p_description, '')), ''), safe, p_size, p_mime,
          'assessment/' || p_assessment || '/' || fid || '/' || safe, false, 'assessment', me,
          coalesce(nullif(btrim(who.full_name), ''), 'User'), who.role, who.org, p_request)
  returning * into f;
  insert into public.assessment_activities (assessment_id, kind, note, detail, author)
  values (p_assessment, 'document', btrim(p_doc_name), jsonb_build_object('file_id', fid, 'type', btrim(p_doc_type)), me);
  return jsonb_build_object('id', f.id, 'path', f.storage_path, 'uploaded', false);
end $$;
revoke all on function public.create_assessment_file(text, text, text, text, text, bigint, text, uuid) from public, anon;
grant execute on function public.create_assessment_file(text, text, text, text, text, bigint, text, uuid) to authenticated;

-- =============================================================== move to Applications
create or replace function public.move_assessment_to_student(p_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; pr jsonb; sid text; n int; created boolean := false; fn text; ln text; em text; pp text;
begin
  if not public.can_access_assessment(p_id) then raise exception 'You do not have access to this assessment'; end if;
  if not (public.is_super_admin() or (public.is_staff() and public.staff_can('students')) or (not public.is_staff() and public.partner_perm('students.add'))) then
    raise exception 'Moving to Applications creates a student — you need permission to add students';
  end if;
  select * into a from public.assessments where id = p_id for update;
  if a.student_id is not null then return jsonb_build_object('student_id', a.student_id, 'created', false, 'linked', true); end if;
  pr := a.profile;
  fn := nullif(btrim(pr ->> 'firstName'), ''); ln := nullif(btrim(pr ->> 'lastName'), '');
  em := lower(nullif(btrim(pr ->> 'email'), '')); pp := upper(nullif(btrim(pr ->> 'passportNo'), ''));
  -- An existing student: same passport (exact), else same email under the same agent. Never by name alone.
  if pp is not null then
    select count(*), min(id) into n, sid from public.students where upper(btrim(passport_no)) = pp;
    if n > 1 then raise exception 'Several students have passport %. Link the right student from the Students list.', pp; end if;
  end if;
  if sid is null and em is not null then
    select count(*), min(id) into n, sid from public.students where lower(btrim(email)) = em and partner_id = a.partner_id;
    if n > 1 then raise exception 'Several students of this agent have the email %.', em; end if;
  end if;
  if sid is null then
    if fn is null or ln is null or em is null then
      raise exception 'MISSING: To create the student, add at least the first name, last name and email in the assessment';
    end if;
    insert into public.students (partner_id, first_name, last_name, email, phone, dob, gender, nationality, passport_no, address, qualification,
                                 institution, gpa, graduation_year, english_test, english_score, preferred_countries, preferred_level, preferred_intake,
                                 budget, status, created_by)
    values (a.partner_id, fn, ln, em, nullif(pr ->> 'phone', ''),
            case when pr ->> 'dob' ~ '^\d{4}-\d{2}-\d{2}$' then (pr ->> 'dob')::date end,
            nullif(pr ->> 'gender', ''), nullif(pr ->> 'nationality', ''), nullif(btrim(pr ->> 'passportNo'), ''), nullif(pr ->> 'address', ''),
            nullif(pr ->> 'qualification', ''), nullif(pr ->> 'institution', ''), nullif(pr ->> 'gpa', ''), nullif(pr ->> 'graduationYear', ''),
            coalesce(nullif(pr ->> 'englishTest', ''), 'Not taken'), nullif(pr ->> 'englishScore', ''),
            coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(pr -> 'preferredCountries', '[]')) x), '{}'),
            nullif(pr ->> 'preferredLevel', ''), nullif(pr ->> 'preferredIntake', ''), nullif(pr ->> 'budget', ''), 'Active', auth.uid())
    returning id into sid;
    created := true;
  end if;
  update public.assessments set student_id = sid, updated_at = now() where id = p_id;
  update public.application_files set student_id = sid where assessment_id = p_id and student_id is null;
  insert into public.assessment_activities (assessment_id, kind, note, detail, author)
  values (p_id, case when created then 'student_created' else 'student_linked' end, null, jsonb_build_object('student_id', sid), auth.uid());
  return jsonb_build_object('student_id', sid, 'created', created, 'linked', not created);
end $$;
revoke all on function public.move_assessment_to_student(text) from public, anon;
grant execute on function public.move_assessment_to_student(text) to authenticated;

create or replace function public.link_assessment_application(p_id text, p_app text)
returns void language plpgsql security definer set search_path = '' as $$
declare a record; app record;
begin
  if not public.can_access_assessment(p_id) then raise exception 'You do not have access to this assessment'; end if;
  select * into a from public.assessments where id = p_id for update;
  select id, ref, student_id into app from public.applications where id = p_app;
  if app.id is null or a.student_id is null or app.student_id <> a.student_id then raise exception 'This application is not for the assessment''s student'; end if;
  if a.application_id = p_app then return; end if;
  update public.assessments set application_id = p_app, moved_at = coalesce(moved_at, now()), moved_by = coalesce(moved_by, auth.uid()), updated_at = now() where id = p_id;
  -- The assessment's documents now belong to the application (same files).
  update public.application_files set application_id = p_app, student_id = a.student_id where assessment_id = p_id and application_id is null;
  insert into public.assessment_activities (assessment_id, kind, note, detail, author)
  values (p_id, 'moved_to_application', app.ref, jsonb_build_object('application_id', p_app, 'ref', app.ref), auth.uid());
end $$;
revoke all on function public.link_assessment_application(text, text) from public, anon;
grant execute on function public.link_assessment_application(text, text) to authenticated;
