-- Standard onboarding, Stage B (0069): pre-filled registration, submission notifications, signature files, countersign rights.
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
\set mgr   '''00000000-0000-0000-0000-0000000000f2'''
\set ps1   '''00000000-0000-0000-0000-0000000000f5'''
\set po2   '''d0000000-0000-4000-8000-0000000006a1'''
\set ag    '''eeeeeeee-0000-4000-8000-000000000701'''

begin;
select pg_temp.trusted();
update public.employees set designation_id = 'senior_international_recruitment_manager' where id = :mgr;
insert into public.agency_prospects (id, reference, company_name, contact_name, email, phone, country, stage, assigned_officer, created_by, source)
values (:ag, 'AG-SB-1', 'Bright Futures Abroad', 'Bina Bright', 'bina@bright.test', '+91 90000 12345', 'India', 'proposal_sent', :po2, :super, 'manual');
insert into public.agency_proposals (id, reference, prospect_id, status, company_name, recipient_name, recipient_email, country, arrangement, terms_title, terms_body, request_key)
values ('eeeeeeee-0000-4000-8000-000000000702', 'PR-SB-1', :ag, 'confirmed', 'Bright Futures Abroad', 'Bina Bright', 'Bina@Bright.test', 'India', '{"universities":[]}', 'Terms', 'Body', gen_random_uuid());

\echo '== Section 2: registration pre-filled from the proposal (editable answers)'
select public.issue_registration_for_proposal('eeeeeeee-0000-4000-8000-000000000702') ->> 'registration_id' as rid \gset
select pg_temp.check((select answers ->> 'company_name' = 'Bright Futures Abroad' and answers ->> 'contact_full_name' = 'Bina Bright' and answers ->> 'company_email' = 'bina@bright.test'
  and answers ->> 'contact_mobile' = '+91 90000 12345' and answers ->> 'country' = 'India' from public.partner_registrations where id = :'rid'), 'company, contact, email, mobile and country pre-filled');

\echo '== submission notifies Partnership Officer, Senior IRM and Admin (once)'
update public.partner_registrations set status = 'submitted', submitted_at = now() where id = :'rid';
update public.partner_registrations set status = 'submitted' where id = :'rid';
select pg_temp.check((select count(distinct user_id) from public.notifications where title = 'Registration submitted: Bright Futures Abroad' and user_id in (:po2, :mgr, :super)) = 3, 'all three roles notified');
select pg_temp.check((select count(*) from public.notifications where title = 'Registration submitted: Bright Futures Abroad' and user_id = :po2::uuid) = 1, 'no duplicate on a repeated update');
select pg_temp.check((select body like '%' || (select reference from public.partner_registrations where id = :'rid') || '%' from public.notifications where title = 'Registration submitted: Bright Futures Abroad' limit 1), 'notification names the registration ID');

\echo '== signature images can be kept with the agreement files'
insert into public.registration_agreement_files (registration_id, kind, version, storage_path, sha256, size, pages, file_name)
values (:'rid', 'partner_signature', 1, :'rid' || '/agreement/partner_signature-v1.png', repeat('a', 64), 100, 1, 'partner-signature.png');
select pg_temp.check(true, 'partner_signature kind accepted');

\echo '== countersign rights: Partnership Officer with Partner registrations yes, Partner Success no'
select pg_temp.act_as(:po2);
select pg_temp.check(public.can_countersign_agreements(), 'Partnership Officer (registration manager) approves and countersigns');
select pg_temp.act_as(:ps1);
select pg_temp.check(not public.can_countersign_agreements(), 'Partner Success Officer cannot');
rollback;
