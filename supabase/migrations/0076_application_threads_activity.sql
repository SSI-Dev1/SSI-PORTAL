-- 0076_application_threads_activity.sql — run after 0075_mou_master_template_delete.sql
-- (Supabase SQL Editor: Save this query as "0076_application_threads_activity")
--
-- Restore Messages and Log Activity for every application (30 Nov 2026).
-- Why they were missing: every live application is an imported (spreadsheet) application
-- (student_university_preferences) — there are no CRM applications yet — and the application conversation,
-- its documents and assign / escalate were built for CRM applications only, so the Applications list hid
-- Messages for every row; a per-application activity log never existed.
-- * Conversations: the same application_messages / application_chat_reads / application_files now also belong to
--   an imported application (preference_id). One conversation per application; a thread id is the CRM
--   application id, or 'p:<imported application id>'. Access: Super Admin, staff with Applications or Students,
--   the agency's Partnership Officer, and the student's own agency users who can open applications (never another
--   agency). Internal notes stay staff only (0071).
-- * thread_* functions (send, read, context, files, list, inbox) work for both kinds; CRM conversations keep
--   using the existing functions underneath.
-- * Assign / Escalate on an imported application is linked to it (tasks.preference_id).
-- * Log Activity: application_activity(thread) — one read-only, chronological history assembled from the
--   records that already exist (status timeline, tracking changes with their reason, assignments, tasks and
--   escalations, documents, messages, import facts). Agents see only what concerns them (status, shared
--   documents and messages) — never internal notes, assignments or escalations.
-- * set_application_tracking gains a reason (required when an application is Dropped), kept in the history.
-- Safe to run more than once.

-- =============================================================== schema
alter table public.application_messages alter column application_id drop not null;
alter table public.application_messages add column if not exists preference_id uuid references public.student_university_preferences (id) on delete cascade;
do $$ begin
  alter table public.application_messages add constraint application_messages_thread_check check (num_nonnulls(application_id, preference_id) = 1);
exception when duplicate_object then null; end $$;
create index if not exists application_messages_pref_idx on public.application_messages (preference_id, id desc) where preference_id is not null;

alter table public.application_chat_reads add column if not exists preference_id uuid references public.student_university_preferences (id) on delete cascade;
do $$ begin
  if exists (select 1 from pg_constraint where conname = 'application_chat_reads_pkey') then
    alter table public.application_chat_reads drop constraint application_chat_reads_pkey;
  end if;
  begin alter table public.application_chat_reads add constraint application_chat_reads_app_user_key unique (application_id, user_id); exception when duplicate_object or duplicate_table then null; end;
  begin alter table public.application_chat_reads add constraint application_chat_reads_pref_user_key unique (preference_id, user_id); exception when duplicate_object or duplicate_table then null; end;
end $$;
alter table public.application_chat_reads alter column application_id drop not null;
-- Realtime publishes updates of this table, so it keeps a primary key (a surrogate id now).
alter table public.application_chat_reads add column if not exists id bigint generated always as identity;
do $$ begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.application_chat_reads'::regclass and contype = 'p') then
    alter table public.application_chat_reads add constraint application_chat_reads_id_pkey primary key (id);
  end if;
end $$;
do $$ begin
  alter table public.application_chat_reads add constraint application_chat_reads_thread_check check (num_nonnulls(application_id, preference_id) = 1);
exception when duplicate_object then null; end $$;

alter table public.application_files add column if not exists preference_id uuid references public.student_university_preferences (id) on delete cascade;
alter table public.application_files drop constraint if exists application_files_owner_check;
alter table public.application_files add constraint application_files_owner_check check (application_id is not null or assessment_id is not null or preference_id is not null);
create index if not exists application_files_pref_idx on public.application_files (preference_id) where preference_id is not null;

-- Deferred: deleting a student clears tasks.student_id and removes its imported applications in one statement.
alter table public.tasks add column if not exists preference_id uuid references public.student_university_preferences (id) on delete set null deferrable initially deferred;
create index if not exists tasks_preference_idx on public.tasks (preference_id) where preference_id is not null;

alter table public.application_tracking_log add column if not exists note text check (char_length(note) <= 2000);

-- =============================================================== access
create or replace function public.can_access_imported_chat(p_pref uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.my_profile_ok() and exists (
    select 1 from public.student_university_preferences p
    join public.students s on s.id = p.student_id
    left join public.partners o on o.id = s.partner_id
    where p.id = p_pref and (
      public.is_super_admin()
      or (public.is_staff() and (public.staff_can('applications') or public.staff_can('students')))
      or (public.is_staff() and auth.uid() = o.partnership_officer_id)
      or (s.partner_id = public.my_partner_id() and public.partner_can('applications'))));
$$;
revoke all on function public.can_access_imported_chat(uuid) from public, anon;
grant execute on function public.can_access_imported_chat(uuid) to authenticated;

-- A thread id: the CRM application id, or 'p:<imported application id>'.
create or replace function public.thread_pref(p_thread text)
returns uuid language plpgsql immutable set search_path = '' as $$
begin
  if p_thread like 'p:%' then return substr(p_thread, 3)::uuid; end if;
  return null;
exception when invalid_text_representation then return null;
end $$;

create or replace function public.chat_thread_access(p_thread text)
returns boolean language sql stable security definer set search_path = '' as $$
  select case when p_thread like 'p:%' then coalesce(public.can_access_imported_chat(public.thread_pref(p_thread)), false)
              else public.can_access_application_chat(p_thread) end;
$$;
revoke all on function public.chat_thread_access(text) from public, anon;
grant execute on function public.chat_thread_access(text) to authenticated;

drop policy if exists "application messages: participants read" on public.application_messages;
create policy "application messages: participants read" on public.application_messages for select to authenticated using (
  (case when application_id is not null then public.can_access_application_chat(application_id) else public.can_access_imported_chat(preference_id) end)
  and (not internal or (select public.is_staff())));
drop policy if exists "chat reads: participants read" on public.application_chat_reads;
create policy "chat reads: participants read" on public.application_chat_reads for select to authenticated using (
  case when application_id is not null then public.can_access_application_chat(application_id) else public.can_access_imported_chat(preference_id) end);

drop policy if exists "application files: read" on public.application_files;
create policy "application files: read" on public.application_files for select to authenticated using (
  (uploaded and (not internal or (select public.is_staff())) and (
     (application_id is not null and (select public.can_access_application_files(application_id)))
     or (assessment_id is not null and (select public.can_access_assessment(assessment_id)))
     or (preference_id is not null and (select public.can_access_imported_chat(preference_id)))))
  or uploaded_by = (select auth.uid()));
drop policy if exists "application files storage: read" on storage.objects;
create policy "application files storage: read" on storage.objects for select to authenticated using (
  bucket_id = 'application-files'
  and exists (select 1 from public.application_files f where f.storage_path = name
              and (f.uploaded_by = auth.uid()
                   or (f.uploaded and (not f.internal or public.is_staff())
                       and ((f.application_id is not null and public.can_access_application_files(f.application_id))
                            or (f.assessment_id is not null and public.can_access_assessment(f.assessment_id))
                            or (f.preference_id is not null and public.can_access_imported_chat(f.preference_id)))))));

-- =============================================================== send / read / files
create or replace function public.send_thread_message(p_thread text, p_body text, p_client_id uuid, p_internal boolean default false, p_file uuid default null)
returns public.application_messages language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); pid uuid := public.thread_pref(p_thread); clean text; sender record; f public.application_files; saved public.application_messages;
begin
  if pid is null then return public.send_application_message(p_thread, p_body, p_client_id, p_internal, p_file); end if;
  if not public.can_access_imported_chat(pid) then raise exception 'CHAT_DENIED' using errcode = '42501'; end if;
  if p_client_id is null then raise exception 'CHAT_INVALID'; end if;
  select * into saved from public.application_messages m where m.sender_id = me and m.client_id = p_client_id;
  if found then
    if saved.preference_id is distinct from pid then raise exception 'CHAT_INVALID'; end if;
    return saved;
  end if;
  if coalesce(p_internal, false) and not public.is_staff() then raise exception 'CHAT_DENIED' using errcode = '42501'; end if;
  if p_file is not null then
    select * into f from public.application_files x where x.id = p_file and x.uploaded_by = me and x.preference_id = pid and x.uploaded;
    if not found then raise exception 'CHAT_INVALID'; end if;
    if exists (select 1 from public.application_messages m where m.file_id = p_file) then raise exception 'CHAT_INVALID'; end if;
    update public.application_files set internal = coalesce(p_internal, false) where id = p_file;
  end if;
  clean := btrim(regexp_replace(coalesce(p_body, ''), '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'), E' \t\r\n');
  if clean = '' and p_file is not null then clean := f.doc_name; end if;
  if clean = '' then raise exception 'CHAT_EMPTY'; end if;
  if char_length(clean) > 4000 then raise exception 'CHAT_TOO_LONG'; end if;
  if (select count(*) from public.application_messages m where m.sender_id = me and m.created_at > now() - interval '1 minute') >= 30 then
    raise exception 'CHAT_RATE_LIMIT';
  end if;
  select p.full_name, p.role, coalesce(o.name, 'SSI GLOBAL') as org into sender
  from public.profiles p left join public.partners o on o.id = p.partner_id where p.id = me;
  insert into public.application_messages (preference_id, sender_id, sender_name, sender_role, sender_org, body, client_id, internal, file_id)
  values (pid, me, coalesce(nullif(btrim(sender.full_name), ''), 'User'), sender.role, sender.org, clean, p_client_id, coalesce(p_internal, false), p_file)
  on conflict (sender_id, client_id) do nothing
  returning * into saved;
  if saved.id is null then
    select * into saved from public.application_messages m where m.sender_id = me and m.client_id = p_client_id;
    return saved;
  end if;
  insert into public.application_chat_reads (preference_id, user_id, last_read_id) values (pid, me, saved.id)
  on conflict (preference_id, user_id) do update set last_read_id = greatest(public.application_chat_reads.last_read_id, excluded.last_read_id), read_at = now();
  return saved;
end $$;
revoke all on function public.send_thread_message(text, text, uuid, boolean, uuid) from public, anon;
grant execute on function public.send_thread_message(text, text, uuid, boolean, uuid) to authenticated;

create or replace function public.mark_thread_read(p_thread text, p_upto bigint default null)
returns void language plpgsql security definer set search_path = '' as $$
declare pid uuid := public.thread_pref(p_thread); newest bigint; upto bigint;
begin
  if pid is null then perform public.mark_application_chat_read(p_thread, p_upto); return; end if;
  if not public.can_access_imported_chat(pid) then raise exception 'CHAT_DENIED' using errcode = '42501'; end if;
  select max(m.id) into newest from public.application_messages m where m.preference_id = pid;
  upto := least(coalesce(p_upto, newest, 0), coalesce(newest, 0));
  if upto > 0 then
    insert into public.application_chat_reads (preference_id, user_id, last_read_id) values (pid, auth.uid(), upto)
    on conflict (preference_id, user_id) do update set last_read_id = greatest(public.application_chat_reads.last_read_id, excluded.last_read_id), read_at = now()
      where public.application_chat_reads.last_read_id < excluded.last_read_id;
  end if;
  update public.notifications n set read_at = now()
  where n.user_id = auth.uid() and n.kind = 'chat' and n.read_at is null and n.link = 'applications?chat=' || p_thread;
end $$;
revoke all on function public.mark_thread_read(text, bigint) from public, anon;
grant execute on function public.mark_thread_read(text, bigint) to authenticated;

-- Conversation header. Imported applications show the student number and the stage (not internal remarks).
create or replace function public.thread_context(p_thread text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare pid uuid := public.thread_pref(p_thread); res jsonb;
begin
  if pid is null then return public.application_chat_context(p_thread); end if;
  if not public.can_access_imported_chat(pid) then raise exception 'CHAT_DENIED' using errcode = '42501'; end if;
  select jsonb_build_object(
    'id', p_thread, 'ref', 'STU' || lpad(s.student_no::text, 6, '0') || ' · imported',
    'status', coalesce(public.tracking_label('stage', p.stage_code), 'Imported application'), 'intake', coalesce(public.norm_intake(p.program_intake), ''),
    'student', s.first_name || ' ' || s.last_name, 'university', coalesce(u.name, p.university_name), 'course', p.course_name, 'partner', o.name,
    'myLastReadId', coalesce((select r.last_read_id from public.application_chat_reads r where r.preference_id = pid and r.user_id = auth.uid()), 0),
    'reads', coalesce((select jsonb_agg(jsonb_build_object('userId', r.user_id, 'name', pr.full_name, 'lastReadId', r.last_read_id))
                       from public.application_chat_reads r join public.profiles pr on pr.id = r.user_id where r.preference_id = pid), '[]'::jsonb))
  into res
  from public.student_university_preferences p join public.students s on s.id = p.student_id
  left join public.universities u on u.id = p.university_id left join public.partners o on o.id = s.partner_id
  where p.id = pid;
  return res;
end $$;
revoke all on function public.thread_context(text) from public, anon;
grant execute on function public.thread_context(text) to authenticated;

create or replace function public.create_thread_file(p_thread text, p_doc_name text, p_doc_type text, p_description text,
                                                     p_file_name text, p_size bigint, p_mime text, p_internal boolean, p_request uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); pid uuid := public.thread_pref(p_thread); f public.application_files; who record; fid uuid := gen_random_uuid(); safe text; sid text;
begin
  if pid is null then
    return public.create_application_file(p_thread, p_doc_name, p_doc_type, p_description, p_file_name, p_size, p_mime, p_internal, 'message', p_request);
  end if;
  if not public.can_access_imported_chat(pid) then raise exception 'FILE_DENIED' using errcode = '42501'; end if;
  if p_request is null then raise exception 'FILE_INVALID'; end if;
  select * into f from public.application_files where uploaded_by = me and request_id = p_request;
  if found then return jsonb_build_object('id', f.id, 'path', f.storage_path, 'uploaded', f.uploaded); end if;
  if coalesce(p_internal, false) and not public.is_staff() then raise exception 'Only SSI GLOBAL staff can add internal documents'; end if;
  if coalesce(p_size, 0) <= 0 or p_size > 15728640 then raise exception 'Files can be up to 15 MB'; end if;
  if (select count(*) from public.application_files x where x.uploaded_by = me and x.created_at > now() - interval '1 minute') >= 30 then raise exception 'FILE_RATE_LIMIT'; end if;
  select student_id into sid from public.student_university_preferences where id = pid;
  select p.full_name, p.role, coalesce(o.name, 'SSI GLOBAL') as org into who from public.profiles p left join public.partners o on o.id = p.partner_id where p.id = me;
  safe := left(coalesce(nullif(regexp_replace(regexp_replace(coalesce(p_file_name, ''), '^.*[\\/]', ''), '[^A-Za-z0-9._() -]', '_', 'g'), ''), 'file'), 120);
  insert into public.application_files (id, preference_id, student_id, doc_name, doc_type, description, file_name, size, mime, storage_path,
                                        internal, source, uploaded_by, uploader_name, uploader_role, uploader_org, request_id)
  values (fid, pid, sid, btrim(p_doc_name), btrim(p_doc_type), nullif(btrim(coalesce(p_description, '')), ''), safe, p_size, p_mime,
          'imported/' || pid || '/' || fid || '/' || safe, coalesce(p_internal, false), 'message', me,
          coalesce(nullif(btrim(who.full_name), ''), 'User'), who.role, who.org, p_request)
  returning * into f;
  return jsonb_build_object('id', f.id, 'path', f.storage_path, 'uploaded', false);
end $$;
revoke all on function public.create_thread_file(text, text, text, text, text, bigint, text, boolean, uuid) from public, anon;
grant execute on function public.create_thread_file(text, text, text, text, text, bigint, text, boolean, uuid) to authenticated;

-- Unread / totals for every conversation this user may open (CRM and imported).
create or replace function public.my_chat_threads()
returns table (thread_id text, unread bigint, total bigint, last_message_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select application_id, unread, total, last_message_at from public.my_application_chats()
  union all
  select 'p:' || p.id,
         count(m.id) filter (where m.sender_id is distinct from auth.uid() and m.id > coalesce(r.last_read_id, 0)),
         count(m.id), max(m.created_at)
  from public.student_university_preferences p
  join public.students s on s.id = p.student_id
  left join public.partners o on o.id = s.partner_id
  left join public.application_chat_reads r on r.preference_id = p.id and r.user_id = auth.uid()
  left join public.application_messages m on m.preference_id = p.id and (public.is_staff() or not m.internal)
  where p.application_id is null and public.my_profile_ok() and (
    public.is_super_admin()
    or (public.is_staff() and (public.staff_can('applications') or public.staff_can('students')))
    or (public.is_staff() and auth.uid() = o.partnership_officer_id)
    or (s.partner_id = public.my_partner_id() and public.partner_can('applications')))
  group by p.id;
$$;
revoke all on function public.my_chat_threads() from public, anon;
grant execute on function public.my_chat_threads() to authenticated;

create or replace function public.my_thread_inbox(p_search text default null, p_all boolean default false, p_limit int default 100)
returns table (application_id text, ref text, student text, university text, course text, partner text, status text, intake text,
               unread bigint, total bigint, last_message_at timestamptz, last_sender text)
language sql stable security definer set search_path = '' as $$
  with q as (select nullif(btrim(coalesce(p_search, '')), '') as s, public.is_staff() as staff),
  rows as (
    select i.* from public.my_application_chat_inbox(p_search, p_all, least(greatest(coalesce(p_limit, 100), 1), 500)) i
    union all
    select t.thread_id, 'STU' || lpad(s.student_no::text, 6, '0') || ' · imported', s.first_name || ' ' || s.last_name, coalesce(u.name, p.university_name),
           p.course_name, o.name, coalesce(public.tracking_label('stage', p.stage_code), 'Imported'), coalesce(public.norm_intake(p.program_intake), ''),
           t.unread, t.total, t.last_message_at,
           (select m.sender_name from public.application_messages m where m.preference_id = p.id and (q.staff or not m.internal) order by m.id desc limit 1)
    from public.my_chat_threads() t
    join public.student_university_preferences p on t.thread_id = 'p:' || p.id
    join public.students s on s.id = p.student_id
    left join public.universities u on u.id = p.university_id
    left join public.partners o on o.id = s.partner_id
    cross join q
    where (p_all or t.total > 0)
      and (q.s is null or concat_ws(' ', 'STU' || lpad(s.student_no::text, 6, '0'), s.first_name, s.last_name, u.name, p.university_name, p.course_name, o.name)
                          ilike '%' || replace(replace(replace(q.s, '\', '\\'), '%', '\%'), '_', '\_') || '%'))
  select * from rows order by last_message_at desc nulls last, application_id desc
  limit least(greatest(coalesce(p_limit, 100), 1), 500);
$$;
revoke all on function public.my_thread_inbox(text, boolean, int) from public, anon;
grant execute on function public.my_thread_inbox(text, boolean, int) to authenticated;

-- =============================================================== notifications for imported conversations
create or replace function public.notify_imported_message()
returns trigger language plpgsql security definer set search_path = '' as $$
declare app record; v_link text; people uuid[]; doc text;
begin
  if new.preference_id is null then return null; end if;
  v_link := 'applications?chat=p:' || new.preference_id;
  select s.partner_id, o.partnership_officer_id as officer, s.first_name || ' ' || s.last_name as student, 'STU' || lpad(s.student_no::text, 6, '0') as ref
  into app from public.student_university_preferences p join public.students s on s.id = p.student_id left join public.partners o on o.id = s.partner_id
  where p.id = new.preference_id;
  if new.file_id is not null then select f.doc_name into doc from public.application_files f where f.id = new.file_id; end if;
  select array_agg(distinct u) into people from (
    select r as u from public.partner_recipients(app.partner_id, 'chat') r where not new.internal
    union select p.id from public.profiles p
      where p.status = 'active' and (p.role = 'super_admin'
        or (p.role = 'admin_staff' and 'applications' = any (coalesce(p.permissions, public.role_default_permissions(p.role)))))
    union select p.id from public.profiles p where p.status = 'active' and p.role = any (public.staff_roles()) and p.id = app.officer
    union select p.id from public.application_chat_reads r join public.profiles p on p.id = r.user_id
      where r.preference_id = new.preference_id and p.status = 'active' and (new.internal is false or p.role = any (public.staff_roles()))
  ) x
  where u is distinct from new.sender_id
    and not exists (select 1 from public.notifications n where n.user_id = u and n.kind = 'chat' and n.link = v_link and n.read_at is null);
  if people is not null then
    perform public.notify(people, 'chat',
      case when new.internal then 'Internal note · ' when doc is not null then 'New document · ' else 'New message · ' end || app.ref,
      new.sender_name || ' · ' || coalesce(doc || ' · ', '') || coalesce(app.student, ''), v_link);
  end if;
  return null;
end $$;
drop trigger if exists application_messages_notify_imported on public.application_messages;
create trigger application_messages_notify_imported after insert on public.application_messages
  for each row when (new.preference_id is not null) execute function public.notify_imported_message();
-- The CRM trigger only handles CRM conversations.
drop trigger if exists application_messages_notify on public.application_messages;
create trigger application_messages_notify after insert on public.application_messages
  for each row when (new.application_id is not null) execute function public.notify_application_message();

-- =============================================================== assign / escalate an imported application
-- As 0073, plus p_preference (the imported application). The task is linked to the application and its student.
drop function if exists public.record_task_context(text, text, uuid, uuid, text, text, uuid, uuid, text);
create or replace function public.record_task_context(p_student text default null, p_app text default null, p_agency uuid default null,
                                                      p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                      p_partnership uuid default null, p_lead uuid default null, p_assessment text default null,
                                                      p_preference uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r record; label text;
begin
  if auth.uid() is null or not (public.my_profile_ok() and public.is_staff()) then return null; end if;
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference) <> 1 then return null; end if;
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
  if p_preference is not null then
    select p.id, p.student_id, coalesce(u.name, p.university_name) as uni, 'STU' || lpad(s.student_no::text, 6, '0') as ref into r
    from public.student_university_preferences p join public.students s on s.id = p.student_id left join public.universities u on u.id = p.university_id
    where p.id = p_preference;
    if r.id is null or not public.record_task_access(r.student_id, null) then return null; end if;
    return jsonb_build_object('kind', 'application', 'label', 'Application ' || r.ref || coalesce(' · ' || r.uni, ''), 'student', r.student_id,
      'preference', p_preference, 'owner_id', null, 'owner_name', null);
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

drop function if exists public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text);
create or replace function public.record_task_people(p_student text default null, p_app text default null, p_agency uuid default null,
                                                     p_linkedin uuid default null, p_client text default null, p_university text default null,
                                                     p_partnership uuid default null, p_lead uuid default null, p_assessment text default null,
                                                      p_preference uuid default null)
returns table (id uuid, full_name text, designation text, role text, kind text, level integer, open_tasks bigint)
language sql stable security definer set search_path = '' as $$
  with ok as (select public.record_task_context(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference) is not null as v),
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

drop function if exists public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text);
create or replace function public.create_record_task(p_category text, p_student text, p_app text, p_title text, p_description text,
                                                     p_assignee uuid, p_priority text, p_due date, p_notes text default null,
                                                     p_reason text default null, p_request uuid default null,
                                                     p_agency uuid default null, p_linkedin uuid default null, p_client text default null,
                                                     p_university text default null, p_partnership uuid default null, p_lead uuid default null,
                                                     p_assessment text default null, p_preference uuid default null)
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
  if num_nonnulls(p_student, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference) = 0 then raise exception 'Open a record first'; end if;
  ctx := public.record_task_context(case when p_app is null then p_student end, p_app, p_agency, p_linkedin, p_client, p_university, p_partnership, p_lead, p_assessment, p_preference);
  if ctx is null then raise exception 'You do not have access to this record'; end if;
  if p_category = 'task' and not public.can_delegate_to(p_assignee) then
    raise exception 'You can assign tasks only to your team or to eligible Application Team members';
  end if;
  if p_category = 'escalation' and not public.can_escalate_to(p_assignee) then
    raise exception 'Escalate only to your reporting manager or a higher authority';
  end if;
  select full_name into nm from public.profiles where id = p_assignee;
  insert into public.tasks (kind, category, title, description, assigned_to, assignee, assigned_by, priority, due, status, progress, done, created_by,
                            student_id, application_id, agency_id, linkedin_id, client_id, university_id, uni_partnership_id, lead_id, assessment_id, preference_id,
                            related, notes, escalation_reason, request_id)
  values ('assignment', p_category, btrim(p_title), nullif(btrim(coalesce(p_description, '')), ''), p_assignee, nm, me, p_priority,
          (p_due + time '18:00') at time zone 'Asia/Kolkata', 'Not Started', 0, false, me,
          ctx ->> 'student', ctx ->> 'application', (ctx ->> 'agency')::uuid, (ctx ->> 'linkedin')::uuid, ctx ->> 'client',
          ctx ->> 'university', (ctx ->> 'partnership')::uuid, (ctx ->> 'lead')::uuid, ctx ->> 'assessment', (ctx ->> 'preference')::uuid,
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

revoke all on function public.record_task_context(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) from public, anon;
revoke all on function public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) from public, anon;
revoke all on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text, uuid) from public, anon;
grant execute on function public.record_task_context(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) to authenticated;
grant execute on function public.record_task_people(text, text, uuid, uuid, text, text, uuid, uuid, text, uuid) to authenticated;
grant execute on function public.create_record_task(text, text, text, text, text, uuid, text, date, text, text, uuid, uuid, uuid, text, text, uuid, uuid, text, uuid) to authenticated;


-- =============================================================== status change reason
-- Same rules as 0070, plus a reason kept in the history. Dropping an application needs a reason.
drop function if exists public.set_application_tracking(text, text, text);
create or replace function public.set_application_tracking(p_record text, p_field text, p_value text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v text := nullif(btrim(coalesce(p_value, '')), ''); note text := nullif(btrim(coalesce(p_note, '')), ''); kind text; rid text; old text; sid text; col text;
begin
  if not public.can_edit_application_tracking() then raise exception 'You do not have permission to update application tracking'; end if;
  if p_field not in ('priority', 'offer', 'current', 'fee', 'visa', 'stage') then raise exception 'Unknown field'; end if;
  if char_length(coalesce(note, '')) > 2000 then raise exception 'The reason is too long'; end if;
  kind := split_part(coalesce(p_record, ''), ':', 1);
  rid := substr(coalesce(p_record, ''), length(kind) + 2);
  if kind not in ('a', 'p') or rid = '' then raise exception 'Unknown application'; end if;
  if p_field = 'priority' then
    if v is not null and not exists (select 1 from public.application_priorities where code = v and active) then raise exception 'Unknown priority'; end if;
  elsif v is not null and not (v = any (public.tracking_codes(p_field))) then
    raise exception 'Unknown value';
  end if;
  col := case p_field when 'priority' then 'priority' else p_field || '_code' end;
  if kind = 'a' then
    if p_field = 'stage' then raise exception 'A CRM application''s stage follows its status'; end if;
    execute format('select %I, student_id from public.applications where id = $1', col) into old, sid using rid;
  else
    begin
      execute format('select %I, student_id from public.student_university_preferences where id = $1::uuid', col) into old, sid using rid;
    exception when invalid_text_representation then raise exception 'Application not found'; end;
  end if;
  if sid is null then raise exception 'Application not found'; end if;
  if old is not distinct from v then return jsonb_build_object('changed', false); end if;
  if (p_field = 'stage' and v = 'dropped') or (p_field = 'current' and v like 'dropped%') then
    if char_length(coalesce(note, '')) < 5 then raise exception 'Give the reason for dropping the application'; end if;
  end if;
  if kind = 'a' then
    execute format('update public.applications set %I = $1 where id = $2', col) using v, rid;
  elsif p_field = 'priority' then
    update public.student_university_preferences set priority = v where id = rid::uuid;
  else
    execute format('update public.student_university_preferences set %I = $1, %I = $2 where id = $3::uuid',
      col, case p_field when 'offer' then 'offer_status' when 'current' then 'current_status' when 'fee' then 'payment'
                        when 'visa' then 'visa_status' else 'application_status' end)
      using v, public.tracking_label(p_field, v), rid;
  end if;
  insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
  values (p_record, sid, p_field, old, v, auth.uid(), note);
  return jsonb_build_object('changed', true);
end $$;
revoke all on function public.set_application_tracking(text, text, text, text) from public, anon;
grant execute on function public.set_application_tracking(text, text, text, text) to authenticated;

-- History rows are append-only for everyone (no client writes; 0070 grants select only).
create or replace function public.tracking_log_immutable()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then raise exception 'Application history cannot be changed'; end if;
  -- Deleting the student / application (the Admin deletion framework) removes its history with it.
  if pg_trigger_depth() > 1 then return old; end if;
  raise exception 'Application history cannot be deleted';
end $$;
drop trigger if exists application_tracking_log_immutable on public.application_tracking_log;
create trigger application_tracking_log_immutable before update or delete on public.application_tracking_log
  for each row execute function public.tracking_log_immutable();

-- =============================================================== Log Activity
-- One application's history, oldest first. Read-only; built from the records the CRM already keeps.
-- Agents (the student's own agency) see status, documents and messages that are not internal.
create or replace function public.application_activity(p_thread text)
returns table (at timestamptz, kind text, title text, from_value text, to_value text, actor text, note text, internal boolean)
language plpgsql stable security definer set search_path = '' as $$
declare pid uuid := public.thread_pref(p_thread); staff boolean := public.is_staff(); rec text; sid text; app public.applications;
begin
  if p_thread is null or not public.chat_thread_access(p_thread) then raise exception 'You do not have access to this application' using errcode = '42501'; end if;
  if pid is not null then
    rec := 'p:' || pid;
    select student_id into sid from public.student_university_preferences where id = pid;
    -- Created (imported) and the dates written in the spreadsheet.
    return query
      select p.created_at, 'created'::text, 'Application created'::text, null::text, coalesce(public.tracking_label('stage', p.stage_code), p.application_status),
             coalesce((select pr.full_name from public.student_import_batches b join public.profiles pr on pr.id = b.imported_by where b.id = p.import_batch_id), 'Import'),
             'Imported from the student spreadsheet' || coalesce(' · ' || coalesce(u.name, p.university_name), ''), false
      from public.student_university_preferences p left join public.universities u on u.id = p.university_id where p.id = pid
      union all
      select (d.day + time '12:00') at time zone 'Asia/Kolkata', 'sheet', d.title, null, d.val, 'Spreadsheet', 'Date recorded in the spreadsheet', d.internal
      from public.student_university_preferences p
      cross join lateral (values
        (p.submission_date, 'Application submitted', p.application_submitted, false),
        (p.offer_status_date, 'Offer status', p.offer_status, false),
        (p.current_status_date, 'Current status', p.current_status, true),
        (p.payment_status_date, 'Payment status', p.payment, true),
        (p.visa_status_date, 'Visa status', p.visa_status, false)) d(day, title, val, internal)
      where p.id = pid and d.day is not null and (staff or not d.internal);
  else
    select * into app from public.applications a where a.id = p_thread;
    rec := 'a:' || app.id; sid := app.student_id;
    -- Created and every status change (previous → new, who, when, note) from the server-kept timeline.
    return query
      select (t.e ->> 'at')::timestamptz, case when t.n = 1 then 'created' else 'status' end,
             case when t.n = 1 then 'Application created' else 'Status changed' end,
             lag(t.e ->> 'status') over (order by t.n), t.e ->> 'status', t.e ->> 'by', t.e ->> 'note', false
      from jsonb_array_elements(app.timeline) with ordinality t(e, n);
    if staff then
      return query
        select h.at, 'assignment'::text, case when h.previous_staff is null then 'Assigned' else 'Reassigned' end, h.previous_name, h.new_name,
               h.assigned_by_name, h.reason, true
        from public.application_assignment_history h where h.application_id = app.id
        union all
        select l.at, 'edit', 'Details edited', null, null, coalesce(pr.full_name, 'System'),
               (select string_agg(initcap(replace(f, '_', ' ')), ', ') from jsonb_array_elements_text(l.changes -> 'fields') f
                where f not in ('status', 'assigned_to')), true
        from public.audit_log l left join public.profiles pr on pr.id = l.actor_id
        where l.entity = 'applications' and l.entity_id = app.id and l.action = 'update'
          and exists (select 1 from jsonb_array_elements_text(l.changes -> 'fields') f where f not in ('status', 'assigned_to'));
    end if;
  end if;
  -- Tracking changes (status / offer / visa for everyone; priority, fee and current status for staff), with the reason.
  return query
    select l.changed_at, 'status', case l.field when 'stage' then 'Status changed' when 'offer' then 'Offer status changed' when 'visa' then 'Visa status changed'
                                     when 'current' then 'Current status changed' when 'fee' then 'Fee status changed' else 'Priority changed' end,
           case when l.field = 'priority' then (select x.label from public.application_priorities x where x.code = l.old_value) else public.tracking_label(l.field, l.old_value) end,
           case when l.field = 'priority' then (select x.label from public.application_priorities x where x.code = l.new_value) else public.tracking_label(l.field, l.new_value) end,
           coalesce(pr.full_name, 'System'), l.note, l.field in ('priority', 'fee', 'current')
    from public.application_tracking_log l left join public.profiles pr on pr.id = l.changed_by
    where l.record_id = rec and (staff or l.field in ('stage', 'offer', 'visa'));
  if staff then
    -- Assign / Escalate on this application, and what happened to those tasks.
    return query
      select e.at, case when t.category = 'escalation' then 'escalation' else 'assignment' end,
             case e.action when 'created' then case when t.category = 'escalation' then 'Escalated' else 'Task assigned' end
                           when 'reassigned' then 'Task reassigned' when 'completed' then 'Task completed' when 'reopened' then 'Task reopened'
                           when 'cancelled' then 'Task cancelled' else 'Task updated' end,
             null, case when e.action in ('created', 'reassigned') then t.assignee end, coalesce(pr.full_name, 'System'),
             concat_ws(' · ', t.title, t.escalation_reason), true
      from public.tasks t join public.task_events e on e.task_id = t.id left join public.profiles pr on pr.id = e.actor
      where (case when pid is not null then t.preference_id = pid else t.application_id = p_thread end)
        and e.action in ('created', 'reassigned', 'completed', 'reopened', 'cancelled');
  end if;
  -- Documents and messages.
  return query
    select f.created_at, 'document', case when f.internal then 'Internal document uploaded' else 'Document uploaded' end, null, f.doc_name,
           f.uploader_name, concat_ws(' · ', f.file_name, f.description), f.internal
    from public.application_files f
    where f.uploaded and (case when pid is not null then f.preference_id = pid else f.application_id = p_thread end) and (staff or not f.internal)
    union all
    select m.created_at, 'message', case when m.internal then 'Internal note' else 'Message' end, null, null, m.sender_name,
           left(m.body, 160) || case when char_length(m.body) > 160 then '…' else '' end, m.internal
    from public.application_messages m
    where m.file_id is null and (case when pid is not null then m.preference_id = pid else m.application_id = p_thread end) and (staff or not m.internal);
end $$;
revoke all on function public.application_activity(text) from public, anon;
grant execute on function public.application_activity(text) to authenticated;
