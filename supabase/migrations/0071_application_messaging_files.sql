-- 0071_application_messaging_files.sql — run after 0070_students_applications_dashboard.sql
-- (Supabase SQL Editor: Save this query as "0071_application_messaging_files")
--
-- Students and Applications, Stage B (29 Nov 2026): documents and internal notes in the application chat.
-- * application_files: documents that belong to ONE application (and its student), stored in the private
--   "application-files" bucket under <application id>/<file id>/<name>. Name, type, description, who uploaded
--   them (name, role, organisation) and when are recorded. Sources: a chat message, the Add Application form,
--   an escalation (supporting documents, staff only).
-- * Who may see them: everyone who may open the application's conversation, plus staff with Applications or
--   Documents, plus the agency's own users who may view its applications or documents. Internal files are
--   SSI GLOBAL staff only. Files are read through short signed links; nothing is public.
-- * Internal notes: application_messages.internal. Agents never read them (row-level rule, so neither the
--   app, the API nor realtime returns them), are never notified of them, and they are not counted in an
--   agent's unread totals or shown as the last sender in an agent's inbox. Only staff can write them.
-- * send_application_message gains p_internal and p_file (a document attached to the message); a retry
--   with the same client id still returns the saved message, so nothing is sent twice.
-- * Notifications: a message with a document is announced as "New document" with its name; internal notes
--   notify staff only. The existing rule (one unread notification per conversation) is kept.
-- Safe to run more than once.

-- =============================================================== storage
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('application-files', 'application-files', false, 15728640,
        array['application/pdf', 'image/png', 'image/jpeg', 'application/msword',
              'application/vnd.openxmlformats-officedocument.wordprocessingml.document'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- =============================================================== access
create or replace function public.can_access_application_files(p_application text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.my_profile_ok() and exists (
    select 1 from public.applications a
    left join public.partners o on o.id = a.partner_id
    where a.id = p_application and (
      public.is_super_admin()
      or (public.is_staff() and (public.staff_can('applications') or public.staff_can('documents')))
      or (public.is_staff() and auth.uid() in (a.assigned_to, o.partnership_officer_id))
      or (a.partner_id = public.my_partner_id()
          and (public.partner_perm('chat') or public.partner_perm('applications.view') or public.partner_perm('documents.view')))
    ));
$$;
revoke all on function public.can_access_application_files(text) from public, anon;
grant execute on function public.can_access_application_files(text) to authenticated;

-- =============================================================== files
create table if not exists public.application_files (
  id              uuid primary key default gen_random_uuid(),
  application_id  text not null references public.applications (id) on delete cascade,
  student_id      text not null references public.students (id) on delete cascade,
  doc_name        text not null check (char_length(btrim(doc_name)) between 1 and 200),
  doc_type        text not null check (char_length(btrim(doc_type)) between 1 and 80),
  description     text check (char_length(description) <= 1000),
  file_name       text not null check (char_length(file_name) between 1 and 200),
  size            bigint not null check (size > 0 and size <= 15728640),
  mime            text not null check (mime in ('application/pdf', 'image/png', 'image/jpeg', 'application/msword',
                                                'application/vnd.openxmlformats-officedocument.wordprocessingml.document')),
  storage_path    text not null unique,
  internal        boolean not null default false,
  source          text not null default 'message' check (source in ('message', 'application_form', 'escalation')),
  task_id         text references public.tasks (id) on delete set null,
  uploaded_by     uuid references public.profiles (id) on delete set null,
  uploader_name   text not null,
  uploader_role   text not null,
  uploader_org    text not null,
  uploaded        boolean not null default false,   -- true once the file itself is in storage
  request_id      uuid not null,
  created_at      timestamptz not null default now(),
  unique (uploaded_by, request_id)
);
create index if not exists application_files_app_idx on public.application_files (application_id, created_at desc);
create index if not exists application_files_student_idx on public.application_files (student_id, created_at desc);
alter table public.application_files enable row level security;
revoke all on public.application_files from anon, authenticated;
grant select on public.application_files to authenticated;
drop policy if exists "application files: read" on public.application_files;
create policy "application files: read" on public.application_files for select to authenticated using (
  (uploaded and (select public.can_access_application_files(application_id)) and (not internal or (select public.is_staff())))
  or uploaded_by = (select auth.uid()));

drop policy if exists "application files storage: upload" on storage.objects;
create policy "application files storage: upload" on storage.objects for insert to authenticated with check (
  bucket_id = 'application-files'
  and exists (select 1 from public.application_files f where f.storage_path = name and f.uploaded_by = auth.uid() and not f.uploaded));
drop policy if exists "application files storage: read" on storage.objects;
create policy "application files storage: read" on storage.objects for select to authenticated using (
  bucket_id = 'application-files'
  and exists (select 1 from public.application_files f where f.storage_path = name
              and (f.uploaded_by = auth.uid()
                   or (f.uploaded and public.can_access_application_files(f.application_id) and (not f.internal or public.is_staff())))));

-- Step 1 of an upload: the record (and the path the browser may write once). Idempotent per request id.
create or replace function public.create_application_file(p_application text, p_doc_name text, p_doc_type text, p_description text,
                                                          p_file_name text, p_size bigint, p_mime text, p_internal boolean,
                                                          p_source text, p_request uuid, p_task text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); f public.application_files; sid text; who record; fid uuid := gen_random_uuid(); safe text;
begin
  if not public.can_access_application_files(p_application) then raise exception 'FILE_DENIED' using errcode = '42501'; end if;
  if p_request is null then raise exception 'FILE_INVALID'; end if;
  select * into f from public.application_files where uploaded_by = me and request_id = p_request;
  if found then
    if f.application_id <> p_application then raise exception 'FILE_INVALID'; end if;
    return jsonb_build_object('id', f.id, 'path', f.storage_path, 'uploaded', f.uploaded);
  end if;
  if coalesce(p_internal, false) and not public.is_staff() then raise exception 'Only SSI GLOBAL staff can add internal documents'; end if;
  if coalesce(p_source, '') not in ('message', 'application_form', 'escalation') then raise exception 'FILE_INVALID'; end if;
  if p_source = 'escalation' and not coalesce(p_internal, false) then raise exception 'Escalation documents are internal'; end if;
  if p_task is not null and not exists (select 1 from public.tasks t where t.id = p_task and t.assigned_by = me) then raise exception 'FILE_INVALID'; end if;
  if coalesce(p_size, 0) <= 0 or p_size > 15728640 then raise exception 'Files can be up to 15 MB'; end if;
  if (select count(*) from public.application_files x where x.uploaded_by = me and x.created_at > now() - interval '1 minute') >= 30 then
    raise exception 'FILE_RATE_LIMIT';
  end if;
  select a.student_id into sid from public.applications a where a.id = p_application;
  select p.full_name, p.role, coalesce(o.name, 'SSI GLOBAL') as org into who
  from public.profiles p left join public.partners o on o.id = p.partner_id where p.id = me;
  safe := left(coalesce(nullif(regexp_replace(regexp_replace(coalesce(p_file_name, ''), '^.*[\\/]', ''), '[^A-Za-z0-9._() -]', '_', 'g'), ''), 'file'), 120);
  insert into public.application_files (id, application_id, student_id, doc_name, doc_type, description, file_name, size, mime, storage_path,
                                        internal, source, task_id, uploaded_by, uploader_name, uploader_role, uploader_org, request_id)
  values (fid, p_application, sid, btrim(p_doc_name), btrim(p_doc_type), nullif(btrim(coalesce(p_description, '')), ''), safe, p_size, p_mime,
          p_application || '/' || fid || '/' || safe, coalesce(p_internal, false), p_source, p_task, me,
          coalesce(nullif(btrim(who.full_name), ''), 'User'), who.role, who.org, p_request)
  returning * into f;
  return jsonb_build_object('id', f.id, 'path', f.storage_path, 'uploaded', false);
end $$;
revoke all on function public.create_application_file(text, text, text, text, text, bigint, text, boolean, text, uuid, text) from public, anon;
grant execute on function public.create_application_file(text, text, text, text, text, bigint, text, boolean, text, uuid, text) to authenticated;

-- Step 2: the file is in storage — the record becomes visible to the others.
create or replace function public.finish_application_file(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare f public.application_files;
begin
  select * into f from public.application_files where id = p_id and uploaded_by = auth.uid();
  if not found then raise exception 'FILE_INVALID'; end if;
  if f.uploaded then return; end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'application-files' and o.name = f.storage_path) then
    raise exception 'The file has not been uploaded';
  end if;
  update public.application_files set uploaded = true where id = p_id;
end $$;
revoke all on function public.finish_application_file(uuid) from public, anon;
grant execute on function public.finish_application_file(uuid) to authenticated;

-- =============================================================== messages: internal notes + attachments
alter table public.application_messages add column if not exists internal boolean not null default false;
alter table public.application_messages add column if not exists file_id uuid references public.application_files (id) on delete set null;
create index if not exists application_messages_file_idx on public.application_messages (file_id) where file_id is not null;

drop policy if exists "application messages: participants read" on public.application_messages;
create policy "application messages: participants read" on public.application_messages for select to authenticated
  using (public.can_access_application_chat(application_id) and (not internal or (select public.is_staff())));

drop function if exists public.send_application_message(text, text, uuid);
create or replace function public.send_application_message(p_application text, p_body text, p_client_id uuid,
                                                           p_internal boolean default false, p_file uuid default null)
returns public.application_messages language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  clean text;
  sender record;
  f public.application_files;
  saved public.application_messages;
begin
  if not public.can_access_application_chat(p_application) then
    raise exception 'CHAT_DENIED' using errcode = '42501';
  end if;
  if p_client_id is null then raise exception 'CHAT_INVALID'; end if;

  -- A retry of a message that was already saved returns that message.
  select * into saved from public.application_messages m where m.sender_id = me and m.client_id = p_client_id;
  if found then
    if saved.application_id <> p_application then raise exception 'CHAT_INVALID'; end if;
    return saved;
  end if;

  if coalesce(p_internal, false) and not public.is_staff() then raise exception 'CHAT_DENIED' using errcode = '42501'; end if;
  if p_file is not null then
    select * into f from public.application_files x where x.id = p_file and x.uploaded_by = me and x.application_id = p_application and x.uploaded;
    if not found then raise exception 'CHAT_INVALID'; end if;
    if exists (select 1 from public.application_messages m where m.file_id = p_file) then raise exception 'CHAT_INVALID'; end if;
    -- A document shared in the internal notes stays internal; one shared with the agent is visible to the agent.
    update public.application_files set internal = coalesce(p_internal, false) where id = p_file;
  end if;

  -- Plain text: control characters other than new lines and tabs are removed.
  clean := btrim(regexp_replace(coalesce(p_body, ''), '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'), E' \t\r\n');
  if clean = '' and p_file is not null then clean := f.doc_name; end if;
  if clean = '' then raise exception 'CHAT_EMPTY'; end if;
  if char_length(clean) > 4000 then raise exception 'CHAT_TOO_LONG'; end if;
  if (select count(*) from public.application_messages m where m.sender_id = me and m.created_at > now() - interval '1 minute') >= 30 then
    raise exception 'CHAT_RATE_LIMIT';
  end if;

  select p.full_name, p.role, coalesce(o.name, 'SSI GLOBAL') as org into sender
  from public.profiles p left join public.partners o on o.id = p.partner_id
  where p.id = me;

  insert into public.application_messages (application_id, sender_id, sender_name, sender_role, sender_org, body, client_id, internal, file_id)
  values (p_application, me, coalesce(nullif(btrim(sender.full_name), ''), 'User'), sender.role, sender.org, clean, p_client_id,
          coalesce(p_internal, false), p_file)
  on conflict (sender_id, client_id) do nothing
  returning * into saved;
  if saved.id is null then  -- the same request arrived twice at once
    select * into saved from public.application_messages m where m.sender_id = me and m.client_id = p_client_id;
    return saved;
  end if;

  insert into public.application_chat_reads (application_id, user_id, last_read_id)
  values (p_application, me, saved.id)
  on conflict (application_id, user_id) do update
    set last_read_id = greatest(public.application_chat_reads.last_read_id, excluded.last_read_id), read_at = now();
  return saved;
end $$;
revoke all on function public.send_application_message(text, text, uuid, boolean, uuid) from public, anon;
grant execute on function public.send_application_message(text, text, uuid, boolean, uuid) to authenticated;

-- Unread and totals: agents never count internal notes.
create or replace function public.my_application_chats()
returns table (application_id text, unread bigint, total bigint, last_message_at timestamptz)
language sql stable security definer set search_path = '' as $$
  with me as (
    select auth.uid() as uid, public.my_profile_ok() as ok,
           public.is_super_admin() or (public.is_staff() and public.staff_can('applications')) as all_apps,
           public.is_staff() as staff, public.my_partner_id() as partner, public.partner_perm('chat') as partner_ok
  )
  select a.id,
         count(m.id) filter (where m.sender_id is distinct from me.uid and m.id > coalesce(r.last_read_id, 0)),
         count(m.id),
         max(m.created_at)
  from me
  join public.applications a on me.ok and (
    me.all_apps
    or (me.staff and a.assigned_to = me.uid)
    or (me.staff and exists (select 1 from public.partners o where o.id = a.partner_id and o.partnership_officer_id = me.uid))
    or (a.partner_id = me.partner and me.partner_ok))
  left join public.application_chat_reads r on r.application_id = a.id and r.user_id = me.uid
  left join public.application_messages m on m.application_id = a.id and (me.staff or not m.internal)
  group by a.id;
$$;

create or replace function public.my_application_chat_inbox(p_search text default null, p_all boolean default false, p_limit int default 100)
returns table (application_id text, ref text, student text, university text, course text, partner text, status text, intake text,
               unread bigint, total bigint, last_message_at timestamptz, last_sender text)
language sql stable security definer set search_path = '' as $$
  with mine as (select * from public.my_application_chats()),
  q as (select nullif(btrim(coalesce(p_search, '')), '') as s, public.is_staff() as staff)
  select a.id, a.ref, s.first_name || ' ' || s.last_name, u.name, c.name, o.name, a.status::text, a.intake,
         mine.unread, mine.total, mine.last_message_at,
         (select m.sender_name from public.application_messages m where m.application_id = a.id and (q.staff or not m.internal) order by m.id desc limit 1)
  from mine
  join public.applications a on a.id = mine.application_id
  join public.students s on s.id = a.student_id
  left join public.universities u on u.id = a.university_id
  left join public.courses c on c.id = a.course_id
  left join public.partners o on o.id = a.partner_id
  cross join q
  where (p_all or mine.total > 0)
    and (q.s is null or concat_ws(' ', a.ref, s.first_name, s.last_name, u.name, c.name, o.name) ilike '%' || replace(replace(replace(q.s, '\', '\\'), '%', '\%'), '_', '\_') || '%')
  order by mine.last_message_at desc nulls last, a.id desc
  limit least(greatest(coalesce(p_limit, 100), 1), 500);
$$;

-- Notifications: internal notes to staff only; documents announced by name.
create or replace function public.notify_application_message()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  app record;
  v_link text := 'applications?chat=' || new.application_id;
  people uuid[];
  doc text;
begin
  select a.ref, a.partner_id, a.assigned_to, o.partnership_officer_id as officer, s.first_name || ' ' || s.last_name as student
  into app
  from public.applications a
  join public.students s on s.id = a.student_id
  left join public.partners o on o.id = a.partner_id
  where a.id = new.application_id;
  if new.file_id is not null then select f.doc_name into doc from public.application_files f where f.id = new.file_id; end if;

  select array_agg(distinct u) into people from (
    select r as u from public.partner_recipients(app.partner_id, 'chat') r where not new.internal
    union select p.id from public.profiles p
      where p.status = 'active' and (p.role = 'super_admin'
        or (p.role = 'admin_staff' and 'applications' = any (coalesce(p.permissions, public.role_default_permissions(p.role)))))
    union select p.id from public.profiles p
      where p.status = 'active' and p.role = any (public.staff_roles()) and p.id in (app.assigned_to, app.officer)
    union select p.id from public.application_chat_reads r join public.profiles p on p.id = r.user_id
      where r.application_id = new.application_id and p.status = 'active' and p.role = any (public.staff_roles())
        and 'applications' = any (coalesce(p.permissions, public.role_default_permissions(p.role)))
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

do $$ begin
  begin alter publication supabase_realtime add table public.application_files; exception when others then null; end;
end $$;
