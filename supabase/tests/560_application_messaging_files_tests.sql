-- Application messages (0071): documents linked to one application, internal notes never shown to agents, notifications.
\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned
set client_min_messages = notice;

create or replace function pg_temp.check(ok boolean, msg text) returns void language plpgsql as $$
begin
  if not coalesce(ok, false) then raise exception 'FAIL: %', msg using errcode = 'TF001'; end if;
  raise notice 'pass: %', msg;
end $$;
create or replace function pg_temp.denied(stmt text, msg text, pattern text default '') returns void language plpgsql as $$
begin
  begin
    execute stmt;
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    if pattern <> '' and sqlerrm not like pattern then raise exception 'FAIL: % — wrong error: %', msg, sqlerrm using errcode = 'TF001'; end if;
    raise notice 'pass: % (rejected: %)', msg, sqlerrm;
    return;
  end;
  raise exception 'FAIL: % — statement was allowed', msg using errcode = 'TF001';
end $$;
create or replace function pg_temp.act_as(uid text) returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated',
    'iat', extract(epoch from clock_timestamp())::bigint + 1)::text, true);
  execute 'set local role authenticated';
end $$;
create or replace function pg_temp.trusted() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end $$;

\set super '''00000000-0000-0000-0000-0000000000a1'''
\set app   '''00000000-0000-0000-0000-0000000000f4'''
\set ag1   '''d0000000-0000-4000-8000-0000000008a1'''
\set ag2   '''d0000000-0000-4000-8000-0000000008a2'''

begin;
select pg_temp.trusted();
insert into auth.users (id, email) values (:ag1, 'ag1@msg.test'), (:ag2, 'ag2@msg.test');
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, modules) values
  ('msg-a', 'Msg Agency A', 'MSGA', 'A', 'a@msg.test', 'Active', true, '{students,applications,documents}'),
  ('msg-b', 'Msg Agency B', 'MSGB', 'B', 'b@msg.test', 'Active', true, '{students,applications,documents}');
insert into public.profiles (id, role, partner_id, full_name, status) values
  (:ag1, 'partner_admin', 'msg-a', 'Agent Asha', 'active'), (:ag2, 'partner_admin', 'msg-b', 'Agent Bala', 'active');
insert into public.universities (id, name, country) values ('msg-u', 'Msg University', 'United Kingdom') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('msg-c', 'msg-u', 'MSc Msg', 'Postgraduate', 1, 'GBP', '{Jan 2027}') on conflict do nothing;
insert into public.students (id, partner_id, first_name, last_name, email) values ('msg-s1', 'msg-a', 'Meera', 'Msg', 'meera@msg.test'), ('msg-s2', 'msg-a', 'Mani', 'Msg', 'mani@msg.test');
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values
  ('msg-a1', 'MSG-1', 'msg-s1', 'msg-a', 'msg-u', 'msg-c', 'Jan 2027', 'Submitted'),
  ('msg-a2', 'MSG-2', 'msg-s2', 'msg-a', 'msg-u', 'msg-c', 'Sep 2027', 'Submitted');

\echo '== agent uploads an academic transcript through the application conversation'
select pg_temp.act_as(:ag1);
select public.create_application_file('msg-a1', 'Academic Transcript', 'Academic Transcript', 'Final year marks', 'transcript ../x.pdf', 2048, 'application/pdf', false, 'message', 'aaaaaaaa-0000-4000-8000-000000000001') as f1 \gset
select pg_temp.check((:'f1'::jsonb ->> 'path') like 'msg-a1/%/x.pdf', 'stored under the application; folder parts stripped from the name');
select pg_temp.check(public.create_application_file('msg-a1', 'Academic Transcript', 'Academic Transcript', null, 'transcript.pdf', 2048, 'application/pdf', false, 'message', 'aaaaaaaa-0000-4000-8000-000000000001') ->> 'id' = :'f1'::jsonb ->> 'id', 'retry of the same request = same record');
select pg_temp.denied($q$select public.finish_application_file('$q$ || (:'f1'::jsonb ->> 'id') || $q$')$q$, 'cannot finish before the file is uploaded', '%not been uploaded%');
select pg_temp.denied($q$insert into storage.objects (bucket_id, name) values ('application-files', 'msg-a1/elsewhere/evil.pdf')$q$, 'no upload to a path without a record');
insert into storage.objects (bucket_id, name) values ('application-files', :'f1'::jsonb ->> 'path');
select public.finish_application_file((:'f1'::jsonb ->> 'id')::uuid);
select (public.send_application_message('msg-a1', '', 'bbbbbbbb-0000-4000-8000-000000000001', false, (:'f1'::jsonb ->> 'id')::uuid)).id as m1 \gset
select pg_temp.check((select body = 'Academic Transcript' and file_id = (:'f1'::jsonb ->> 'id')::uuid and not internal from public.application_messages where id = :m1), 'message carries the document');
select pg_temp.check(((public.send_application_message('msg-a1', '', 'bbbbbbbb-0000-4000-8000-000000000001', false, (:'f1'::jsonb ->> 'id')::uuid)).id) = :m1, 'retry does not send twice');
select pg_temp.denied($q$select public.send_application_message('msg-a2', 'again', gen_random_uuid(), false, '$q$ || (:'f1'::jsonb ->> 'id') || $q$')$q$, 'document of application 1 cannot go to application 2', '%CHAT_INVALID%');
select pg_temp.denied($q$select public.send_application_message('msg-a1', 'secret', gen_random_uuid(), true)$q$, 'agent cannot write internal notes', '%CHAT_DENIED%');
select pg_temp.denied($q$select public.create_application_file('msg-a1', 'X', 'Other', null, 'x.pdf', 10, 'application/pdf', true, 'message', gen_random_uuid())$q$, 'agent cannot add internal documents', '%internal%');

\echo '== staff see the document with its details; notification says "New document"'
select pg_temp.act_as(:app);
select pg_temp.check((select doc_name = 'Academic Transcript' and doc_type = 'Academic Transcript' and uploader_name = 'Agent Asha' and uploader_org = 'Msg Agency A'
  and student_id = 'msg-s1' and application_id = 'msg-a1' and uploaded from public.application_files where id = (:'f1'::jsonb ->> 'id')::uuid), 'name, type, uploader, student and application recorded');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'application-files' and name = :'f1'::jsonb ->> 'path') = 1, 'staff can open the file');
select pg_temp.trusted();
select pg_temp.check((select count(*) from public.notifications where user_id = :super and title like 'New document · %' and body like 'Agent Asha · Academic Transcript · Meera Msg%') = 1, 'Super Admin notified of the new document (existing recipient rule)');

\echo '== internal notes and internal documents: staff only'
update public.notifications set read_at = now() where link = 'applications?chat=msg-a1';
select pg_temp.act_as(:app);
select (public.send_application_message('msg-a1', 'Check the transcript against the offer conditions', 'cccccccc-0000-4000-8000-000000000001', true)).id as n1 \gset
select public.create_application_file('msg-a1', 'University email', 'Other', null, 'uni.pdf', 100, 'application/pdf', true, 'message', gen_random_uuid()) as f2 \gset
insert into storage.objects (bucket_id, name) values ('application-files', :'f2'::jsonb ->> 'path');
select public.finish_application_file((:'f2'::jsonb ->> 'id')::uuid);
select public.send_application_message('msg-a1', '', gen_random_uuid(), true, (:'f2'::jsonb ->> 'id')::uuid);
select (public.send_application_message('msg-a1', 'Thanks, received.', 'cccccccc-0000-4000-8000-000000000002')).id as r1 \gset
select pg_temp.check((select count(*) from public.application_messages where application_id = 'msg-a1') = 4, 'staff read all 4 messages');
select pg_temp.trusted();
select pg_temp.check((select count(*) from public.notifications where user_id = :ag1 and title like 'Internal note%') = 0, 'agent never notified of internal notes');
select pg_temp.check((select count(*) from public.notifications where user_id = :ag1 and title like 'New message · %') = 1, 'agent notified of the staff reply');

select pg_temp.act_as(:ag1);
select pg_temp.check((select count(*) from public.application_messages where application_id = 'msg-a1') = 2 and
  (select bool_and(not internal) from public.application_messages where application_id = 'msg-a1'), 'agent reads 2 messages, no internal note');
select pg_temp.check((select count(*) from public.application_files where application_id = 'msg-a1') = 1, 'agent sees only the shared document');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'application-files' and name = :'f2'::jsonb ->> 'path') = 0, 'internal file cannot be opened by the agent');
select pg_temp.check((select unread = 1 and total = 2 from public.my_application_chats() where application_id = 'msg-a1'), 'agent unread / total ignore internal notes');
select pg_temp.check((select last_sender from public.my_application_chat_inbox() where application_id = 'msg-a1') is not null, 'inbox works for the agent');

\echo '== other agency and documents of other applications'
select pg_temp.act_as(:ag2);
select pg_temp.check((select count(*) from public.application_files where student_id = 'msg-s1') = 0, 'another agency sees no documents');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'application-files') = 0, 'and opens no files');
select pg_temp.denied($q$select public.create_application_file('msg-a1', 'X', 'Other', null, 'x.pdf', 10, 'application/pdf', false, 'message', gen_random_uuid())$q$, 'another agency cannot upload', '%FILE_DENIED%');
select pg_temp.act_as(:app);
select pg_temp.check((select count(*) from public.application_files where application_id = 'msg-a2') = 0, 'application 2 has none of application 1''s documents');

\echo '== Add Application form: documents without a message'
select pg_temp.act_as(:ag1);
select public.create_application_file('msg-a2', 'Passport', 'Passport', null, 'passport.jpg', 500, 'image/jpeg', false, 'application_form', gen_random_uuid()) as f3 \gset
insert into storage.objects (bucket_id, name) values ('application-files', :'f3'::jsonb ->> 'path');
select public.finish_application_file((:'f3'::jsonb ->> 'id')::uuid);
select pg_temp.act_as(:app);
select pg_temp.check((select source = 'application_form' and uploaded from public.application_files where id = (:'f3'::jsonb ->> 'id')::uuid), 'form document saved against application 2');
select pg_temp.denied($q$select public.create_application_file('msg-a1', 'X', 'Other', null, 'x.exe', 10, 'application/x-msdownload', false, 'message', gen_random_uuid())$q$, 'unsupported file type refused', '%check%');
rollback;
