-- Messages and Log Activity for every application (0076): imported conversations, documents, isolation, history, drop reason.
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
\set ag1   '''d0000000-0000-4000-8000-000000000ba1'''
\set ag2   '''d0000000-0000-4000-8000-000000000ba2'''
\set po    '''d0000000-0000-4000-8000-000000000ba3'''
\set sirm  '''d0000000-0000-4000-8000-000000000ba4'''
\set none  '''d0000000-0000-4000-8000-000000000ba5'''
\set p1    '''bbbbbbbb-0000-4000-8000-000000000001'''
\set p2    '''bbbbbbbb-0000-4000-8000-000000000002'''

begin;
select pg_temp.trusted();
\echo '== fixtures: two agencies, an imported application each, a CRM application, PO + Senior IRM + no-access staff'
insert into auth.users (id, email) values (:ag1, 'ag1@thr.test'), (:ag2, 'ag2@thr.test'), (:po, 'po@thr.test'), (:sirm, 'sirm@thr.test'), (:none, 'none@thr.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:po, 'admin_staff', 'Priya PO', 'active', (select default_permissions from public.designations where id = 'partnership_officer')),
  (:sirm, 'admin_staff', 'Sam SIRM', 'active', (select default_permissions from public.designations where id = 'senior_international_recruitment_manager')),
  (:none, 'support_staff', 'No Access', 'active', '{tasks}');
insert into public.partners (id, name, code, contact_name, email, status, portal_enabled, modules, partnership_officer_id) values
  ('thr-a', 'Thr Agency A', 'THRA', 'A', 'a@thr.test', 'Active', true, '{students,applications,documents}', :po),
  ('thr-b', 'Thr Agency B', 'THRB', 'B', 'b@thr.test', 'Active', true, '{students,applications,documents}', null);
insert into public.profiles (id, role, partner_id, full_name, status) values
  (:ag1, 'partner_admin', 'thr-a', 'Agent Asha', 'active'), (:ag2, 'partner_admin', 'thr-b', 'Agent Bala', 'active');
insert into public.universities (id, name, country) values ('thr-u', 'Thr University', 'United Kingdom') on conflict do nothing;
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('thr-c', 'thr-u', 'MSc Thr', 'Postgraduate', 1, 'GBP', '{Jan 2027}') on conflict do nothing;
insert into public.students (id, partner_id, first_name, last_name, email) values
  ('thr-s1', 'thr-a', 'Tara', 'Thr', 'tara@thr.test'), ('thr-s2', 'thr-b', 'Tom', 'Thr', 'tom@thr.test');
insert into public.student_university_preferences (id, student_id, is_primary, university_name, course_name, program_intake, country,
  application_submitted, submission_date, application_status, offer_status, offer_status_date, payment, payment_status_date) values
  (:p1, 'thr-s1', true, 'Sheet Uni', 'MBA', 'Jan 2027', 'UK', 'Yes', '2026-06-01', 'Application Submitted', 'COL', '2026-07-01', 'Not Paid', '2026-07-05'),
  (:p2, 'thr-s2', true, 'Other Uni', 'MSc', 'Jan 2027', 'UK', 'Yes', '2026-06-02', 'Application Submitted', null, null, null, null);
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values
  ('thr-a1', 'THR-1', 'thr-s1', 'thr-a', 'thr-u', 'thr-c', 'Jan 2027', 'Submitted');

\echo '== access: staff, the agency Partnership Officer, the own agent — never another agency'
select pg_temp.act_as(:app);
select pg_temp.check(public.chat_thread_access('p:' || :p1) and public.chat_thread_access('p:' || :p2), 'Applications team: every imported application');
select pg_temp.act_as(:super);
select pg_temp.check(public.chat_thread_access('p:' || :p2), 'Admin: every imported application');
select pg_temp.act_as(:ag1);
select pg_temp.check(public.chat_thread_access('p:' || :p1) and not public.chat_thread_access('p:' || :p2), 'agent A: own student only');
select pg_temp.act_as(:ag2);
select pg_temp.check(public.chat_thread_access('p:' || :p2) and not public.chat_thread_access('p:' || :p1), 'agent B: own student only');
select pg_temp.act_as(:po);
select pg_temp.check(public.chat_thread_access('p:' || :p1) and not public.chat_thread_access('p:' || :p2), 'Partnership Officer: own agency''s applications');
select pg_temp.act_as(:none);
select pg_temp.check(not public.chat_thread_access('p:' || :p1), 'staff without Students / Applications: no access');
select pg_temp.check(not public.chat_thread_access('p:not-a-uuid'), 'malformed id: no access, no error');

\echo '== staff asks, the agent replies with a document and a description'
select pg_temp.act_as(:app);
select (public.send_thread_message('p:' || :p1, 'Please upload the updated passport copy.', 'cccccccc-0000-4000-8000-000000000001')).id as m1 \gset
select pg_temp.check((select preference_id = :p1::uuid and application_id is null and sender_name is not null from public.application_messages where id = :m1), 'message linked to the imported application');
select pg_temp.trusted();
select pg_temp.check((select count(*) from public.notifications where user_id = :ag1 and link = 'applications?chat=p:' || :p1) = 1, 'agent notified with a link to the conversation');
select pg_temp.act_as(:app);
select (public.send_thread_message('p:' || :p1, 'Check fee before replying', 'cccccccc-0000-4000-8000-000000000002', true)).id as note1 \gset
select pg_temp.act_as(:ag1);
select pg_temp.check((select count(*) from public.application_messages where preference_id = :p1::uuid) = 1, 'agent sees the message, not the internal note');
select pg_temp.denied($q$select public.send_thread_message('p:bbbbbbbb-0000-4000-8000-000000000001', 'x', gen_random_uuid(), true)$q$, 'agent cannot write internal notes', '%CHAT_DENIED%');
select public.create_thread_file('p:' || :p1, 'Passport', 'Passport', 'Updated passport copy', 'Passport_Copy_Updated.pdf', 4096, 'application/pdf', false, 'cccccccc-0000-4000-8000-0000000000f1') as f1 \gset
select pg_temp.check((:'f1'::jsonb ->> 'path') like 'imported/' || :p1 || '/%/Passport_Copy_Updated.pdf', 'stored privately under the application');
select pg_temp.check((select student_id = 'thr-s1' and preference_id = :p1::uuid from public.application_files where id = (:'f1'::jsonb ->> 'id')::uuid), 'document linked to the student and the application');
insert into storage.objects (bucket_id, name) values ('application-files', :'f1'::jsonb ->> 'path');
select public.finish_application_file((:'f1'::jsonb ->> 'id')::uuid);
select (public.send_thread_message('p:' || :p1, 'Uploaded the updated passport copy.', 'cccccccc-0000-4000-8000-000000000003', false, (:'f1'::jsonb ->> 'id')::uuid)).id as m2 \gset
select pg_temp.check(((public.send_thread_message('p:' || :p1, 'Uploaded the updated passport copy.', 'cccccccc-0000-4000-8000-000000000003', false, (:'f1'::jsonb ->> 'id')::uuid)).id) = :m2, 'retry does not send twice');
select pg_temp.denied($q$select public.send_thread_message('p:bbbbbbbb-0000-4000-8000-000000000002', 'hi', gen_random_uuid())$q$, 'agent A cannot write to agency B''s application', '%CHAT_DENIED%');
select pg_temp.denied($q$select public.create_thread_file('p:bbbbbbbb-0000-4000-8000-000000000002', 'X', 'Other', null, 'x.pdf', 10, 'application/pdf', false, gen_random_uuid())$q$, 'nor upload to it', '%FILE_DENIED%');
select pg_temp.denied($q$select public.thread_context('p:bbbbbbbb-0000-4000-8000-000000000002')$q$, 'nor open it', '%CHAT_DENIED%');

\echo '== isolation: agent B sees nothing of agency A'
select pg_temp.act_as(:ag2);
select pg_temp.check((select count(*) from public.application_messages where preference_id = :p1::uuid) = 0, 'no messages of another agency');
select pg_temp.check((select count(*) from public.application_files where preference_id = :p1::uuid) = 0, 'no documents of another agency');
select pg_temp.check((select count(*) from storage.objects where name = :'f1'::jsonb ->> 'path') = 0, 'no storage access to the file');
select pg_temp.check(not exists (select 1 from public.my_thread_inbox(null, true, 500) where application_id = 'p:' || :p1), 'not in agent B''s inbox');
select pg_temp.denied($q$select * from public.application_activity('p:bbbbbbbb-0000-4000-8000-000000000001')$q$, 'no activity of another agency', '%access%');

\echo '== staff see the document, the conversation in the inbox, unread counts'
select pg_temp.act_as(:app);
select pg_temp.check((select uploader_name = 'Agent Asha' and description = 'Updated passport copy' and file_name = 'Passport_Copy_Updated.pdf' from public.application_files where id = (:'f1'::jsonb ->> 'id')::uuid), 'filename, uploader, description');
select pg_temp.check((select count(*) from storage.objects where name = :'f1'::jsonb ->> 'path') = 1, 'staff can download (signed URL through storage policy)');
select pg_temp.check((select unread from public.my_chat_threads() where thread_id = 'p:' || :p1) = 1, '1 unread (the agent''s reply)');
select pg_temp.check((select ref like 'STU%imported' and unread = 1 from public.my_thread_inbox(null, false, 500) where application_id = 'p:' || :p1), 'conversation in the Messages inbox');
select public.mark_thread_read('p:' || :p1);
select pg_temp.check((select unread from public.my_chat_threads() where thread_id = 'p:' || :p1) = 0, 'read');
select pg_temp.check((public.thread_context('p:' || :p1) ->> 'student') = 'Tara Thr', 'conversation header');
select pg_temp.check((select count(*) from public.my_chat_threads() where thread_id = 'thr-a1') = 1, 'CRM conversations still listed');
select pg_temp.act_as(:po);
select pg_temp.check((select count(*) from public.application_messages where preference_id = :p1::uuid) = 3, 'Partnership Officer reads the conversation incl. internal note');
select pg_temp.check((select count(*) from public.application_files where preference_id = :p1::uuid) = 1, '...and the document');

\echo '== status change with reason; dropping needs a reason; history is read-only'
select pg_temp.act_as(:app);
select pg_temp.denied($q$select public.set_application_tracking('p:bbbbbbbb-0000-4000-8000-000000000001', 'stage', 'dropped')$q$, 'Dropped without a reason', '%reason%');
select pg_temp.check((public.set_application_tracking('p:' || :p1, 'stage', 'dropped', 'Student decided not to proceed with the application.') ->> 'changed')::boolean, 'Dropped with a reason');
select pg_temp.check((public.set_application_tracking('p:' || :p1, 'stage', 'submitted', 'Student changed their mind') ->> 'changed')::boolean, 'reopened');
select pg_temp.check((public.set_application_tracking('p:' || :p1, 'fee', 'initial_paid') ->> 'changed')::boolean, 'fee change (no reason needed)');
select pg_temp.check((public.set_application_tracking('a:thr-a1', 'priority', 'priority_1') ->> 'changed')::boolean, '3-argument calls still work (CRM)');
select pg_temp.trusted();
select pg_temp.denied($q$update public.application_tracking_log set note = 'edited' where record_id = 'p:bbbbbbbb-0000-4000-8000-000000000001'$q$, 'history cannot be edited (even by the database owner)', '%cannot be changed%');
select pg_temp.denied($q$delete from public.application_tracking_log where record_id = 'p:bbbbbbbb-0000-4000-8000-000000000001'$q$, 'history cannot be deleted', '%cannot be deleted%');
select pg_temp.act_as(:app);
select pg_temp.denied($q$insert into public.application_tracking_log (record_id, field) values ('p:x', 'stage')$q$, 'no client writes to the history');

\echo '== assign / escalate an imported application'
-- 0079: escalation goes to the reporting manager; give the Applications team member one for this test.
select pg_temp.trusted();
update public.employees set reporting_manager_id = '00000000-0000-0000-0000-0000000000f2' where id = :app;
select pg_temp.act_as(:app);
select pg_temp.check((select count(*) from public.record_task_people(p_preference => :p1::uuid)) > 0, 'people to assign / escalate to');
select pg_temp.check((public.record_task_context(p_preference => :p1::uuid) ->> 'label') like 'Application STU%Sheet Uni', 'record label');
select public.create_record_task('escalation', null, null, 'Passport still missing', null,
  (select id from public.record_task_people(p_preference => :p1::uuid) where kind = 'escalate' order by level limit 1), 'High', public.company_today(),
  p_reason => 'Agent has not sent the passport for two weeks', p_preference => :p1::uuid) as t1 \gset
select pg_temp.check((select preference_id = :p1::uuid and student_id = 'thr-s1' from public.tasks where id = :'t1'), 'escalation linked to the application and the student');

\echo '== Log Activity: staff see everything, newest last'
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'created') = 1, 'created');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'sheet') = 3, 'spreadsheet dates (submitted, offer, payment)');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1)
  where kind = 'status' and from_value = 'Application Submitted' and to_value = 'Plan Dropped' and note = 'Student decided not to proceed with the application.' and actor is not null) = 1,
  'drop: previous → new, who, reason');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'status' and to_value = 'Application Submitted' and note = 'Student changed their mind') = 1, 'reopen recorded');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'escalation' and title = 'Escalated' and note like '%two weeks%') = 1, 'escalation recorded with its reason');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'document' and to_value = 'Passport' and actor = 'Agent Asha') = 1, 'document upload recorded');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'message') = 2, 'messages + internal note recorded (document message counted once)');

\echo '== Log Activity: agent sees status, documents and messages only'
select pg_temp.act_as(:ag1);
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where internal) = 0, 'nothing internal');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind in ('assignment', 'escalation')) = 0, 'no assignments / escalations');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where kind = 'status' and note = 'Student decided not to proceed with the application.') = 1, 'agent sees why the application was dropped');
select pg_temp.check((select count(*) from public.application_activity('p:' || :p1) where title like '%Fee%' or title = 'Payment status') = 0, 'fee / payment kept internal');

\echo '== CRM application: timeline still drives the history'
select pg_temp.act_as(:app);
select pg_temp.check((select count(*) from public.application_activity('thr-a1') where kind = 'created') = 1, 'CRM created');
select pg_temp.check((select count(*) from public.application_activity('thr-a1') where title = 'Priority changed') = 1, 'CRM tracking change');
select (public.send_thread_message('thr-a1', 'CRM still works', 'cccccccc-0000-4000-8000-000000000009')).id as m9 \gset
select pg_temp.check((select application_id = 'thr-a1' and preference_id is null from public.application_messages where id = :m9), 'CRM conversation through the same function');

\echo '== deleting the imported application removes its conversation (Admin framework)'
select pg_temp.trusted();
delete from public.student_university_preferences where id = :p2;
select pg_temp.check(true, 'imported application deleted (cascade ok)');
delete from public.students where id = 'thr-s1';
select pg_temp.check((select count(*) from public.application_tracking_log where record_id = 'p:' || :p1) = 0, 'student delete removes its history (cascade allowed)');

rollback;
\echo '610 OK'
