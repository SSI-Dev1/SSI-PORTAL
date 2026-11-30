-- Urgent update (0075): master agreement replaces the MOU email; Admin delete for university partnerships, profile assessments, imported applications.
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

begin;
select pg_temp.trusted();
\echo '== MOU step: not blocking once a master agreement is published'
insert into public.agency_prospects (id, reference, company_name, contact_name, email, country, stage, created_by, source)
values ('eeeeeeee-0000-4000-8000-00000000f001', 'AG-F-1', 'Foxtrot Agency', 'Fay', 'fay@f.test', 'India', 'proposal_sent', :super, 'manual');
insert into public.agency_proposals (id, reference, prospect_id, status, company_name, recipient_name, recipient_email, country, arrangement, terms_title, terms_body, request_key, confirmed_at)
values ('eeeeeeee-0000-4000-8000-00000000f002', 'PR-F-1', 'eeeeeeee-0000-4000-8000-00000000f001', 'confirmed', 'Foxtrot Agency', 'Fay', 'fay@f.test', 'India', '{"universities":[]}', 'T', 'B', gen_random_uuid(), now());
insert into public.agency_emails (prospect_id, kind, status, detail) values ('eeeeeeee-0000-4000-8000-00000000f001', 'mou', 'not_configured', 'No MOU document is published');
select pg_temp.act_as(:super);
select pg_temp.check((select s ->> 'state' from jsonb_array_elements(public.agency_onboarding_progress('eeeeeeee-0000-4000-8000-00000000f001') -> 'steps') s where s ->> 'key' = 'mou_email') = 'blocked',
  'without a master agreement the old rule still applies');
select pg_temp.trusted();
update public.agreement_templates set status = 'retired' where status = 'approved';
insert into public.agreement_templates (agency_type, version, name, layout, storage_path, sha256, pages, status)
values ('domestic', 99, 'Master agreement', 'ssi_domestic_v1', 'templates/test-master.pdf', 'x', 13, 'approved');
select pg_temp.act_as(:super);
select pg_temp.check((select s ->> 'state' = 'done' and s ->> 'detail' like '%generated from the published master agreement%'
  from jsonb_array_elements(public.agency_onboarding_progress('eeeeeeee-0000-4000-8000-00000000f001') -> 'steps') s where s ->> 'key' = 'mou_email'),
  'with a published master agreement the MOU step is done, not "Blocked at: MOU email"');

\echo '== Admin delete: university partnership'
select pg_temp.trusted();
insert into public.university_partnerships (id, reference, institution_name, country, status, created_by) values
  ('eeeeeeee-0000-4000-8000-00000000f010', 'UP-F-1', 'Free University', 'UK', 'prospect', :super);
insert into public.universities (id, name, country) values ('f-uni', 'Linked Uni', 'United Kingdom');
insert into public.university_partnerships (id, reference, institution_name, country, status, created_by, university_id) values
  ('eeeeeeee-0000-4000-8000-00000000f011', 'UP-F-2', 'Linked Uni', 'UK', 'in_discussion', :super, 'f-uni');
select pg_temp.act_as(:app);
select pg_temp.denied($q$select public.deletion_preview('uni_partnership', array['eeeeeeee-0000-4000-8000-00000000f010'])$q$, 'only Super Admin', '%Super Admin%');
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('uni_partnership', array['eeeeeeee-0000-4000-8000-00000000f011']) -> 'items' -> 0 ->> 'eligible')::boolean is false, 'partnership linked to a provider is protected');
select public.deletion_preview('uni_partnership', array['eeeeeeee-0000-4000-8000-00000000f010']) ->> 'confirm' as c1 \gset
select pg_temp.check(:'c1' = 'Free University', 'confirmation is the record name');
select pg_temp.denied($q$select public.delete_records('uni_partnership', array['eeeeeeee-0000-4000-8000-00000000f010'], 'wrong')$q$, 'refused without a recent sign-in and typed confirmation', '%REAUTH%');

\echo '== Admin delete: profile assessment keeps the student and the application documents'
select pg_temp.trusted();
insert into public.students (id, partner_id, first_name, last_name, email) values ('f-s1', 'direct', 'Finn', 'Fox', 'finn@f.test');
insert into public.courses (id, university_id, name, level, tuition, currency, intakes) values ('f-crs', 'f-uni', 'MSc F', 'Postgraduate', 1, 'GBP', '{Jan 2027}');
insert into public.applications (id, ref, student_id, partner_id, university_id, course_id, intake, status) values ('f-app', 'F-1', 'f-s1', 'direct', 'f-uni', 'f-crs', 'Jan 2027', 'Draft');
insert into public.assessments (id, partner_id, student_id, status, notes, profile, reference, application_id) values ('f-as', 'direct', 'f-s1', 'Pending', '', '{"firstName":"Finn"}', 'PA-F-1', 'f-app');
insert into public.application_files (id, application_id, assessment_id, student_id, doc_name, doc_type, file_name, size, mime, storage_path, source, uploader_name, uploader_role, uploader_org, uploaded, request_id)
values ('eeeeeeee-0000-4000-8000-00000000f020', 'f-app', 'f-as', 'f-s1', 'Passport', 'Passport', 'p.pdf', 10, 'application/pdf', 'assessment/f-as/x/p.pdf', 'assessment', 'X', 'super_admin', 'SSI GLOBAL', true, gen_random_uuid());
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('assessment', array['f-as']) -> 'items' -> 0 -> 'kept' ->> 'Documents already with an application (kept)')::int = 1, 'preview says the application document is kept');
select pg_temp.check((public.deletion_preview('assessment', array['f-as']) -> 'items' -> 0 ->> 'eligible')::boolean, 'assessment can be deleted');

\echo '== Admin delete: imported application'
select pg_temp.trusted();
insert into public.student_university_preferences (id, student_id, is_primary, university_name) values
  ('eeeeeeee-0000-4000-8000-00000000f030', 'f-s1', false, 'Sheet Uni'), ('eeeeeeee-0000-4000-8000-00000000f031', 'f-s1', true, 'Primary Uni');
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('imported_application', array['eeeeeeee-0000-4000-8000-00000000f030']) -> 'items' -> 0 ->> 'eligible')::boolean, 'other choice can be deleted');
select pg_temp.check((public.deletion_preview('imported_application', array['eeeeeeee-0000-4000-8000-00000000f031']) -> 'items' -> 0 ->> 'eligible')::boolean is false, 'Priority 1 choice is protected');
select pg_temp.check((public.deletion_preview('lead', array[gen_random_uuid()::text]) ->> 'kind') = 'lead' and (public.deletion_preview('agency', array[gen_random_uuid()::text]) ->> 'kind') = 'agency', 'earlier kinds still work');
rollback;

\echo '== delete itself (recent sign-in stubbed as the deletion suite does)'
begin;
select pg_temp.trusted();
insert into public.university_partnerships (id, reference, institution_name, country, status, created_by) values
  ('eeeeeeee-0000-4000-8000-00000000f040', 'UP-F-4', 'Gone University', 'UK', 'prospect', :super);
insert into public.assessments (id, partner_id, status, notes, profile, reference) values ('f-as2', 'direct', 'Pending', '', '{"firstName":"Gina"}', 'PA-F-2');
create or replace function public.recent_sign_in(p_hours integer default 12) returns boolean language sql stable as $$ select true $$;
select pg_temp.act_as(:super);
select public.delete_records('uni_partnership', array['eeeeeeee-0000-4000-8000-00000000f040'], 'Gone University');
select public.delete_records('assessment', array['f-as2'], 'Gina');
select pg_temp.trusted();
select pg_temp.check(not exists (select 1 from public.university_partnerships where id = 'eeeeeeee-0000-4000-8000-00000000f040') and not exists (select 1 from public.assessments where id = 'f-as2'), 'deleted');
select pg_temp.check((select count(*) from public.audit_log where action = 'record_deleted' and entity in ('uni_partnership', 'assessment') and entity_id in ('eeeeeeee-0000-4000-8000-00000000f040', 'f-as2')) = 2, 'audited');
rollback;
