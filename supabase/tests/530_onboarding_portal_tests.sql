-- Historical agents by Partnership Officers, welcome-email payload, portal rights and proposal commission (0068).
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
\set partner '''d0000000-0000-4000-8000-0000000003e1'''
\set partner2 '''d0000000-0000-4000-8000-0000000003e3'''
\set po2   '''d0000000-0000-4000-8000-0000000006a1'''

\echo '== fixtures: a Partnership Officer with Partner registrations'
insert into auth.users (id, email) values (:po2, 'po2@ssi.test');
insert into public.profiles (id, role, full_name, status, permissions) values (:po2, 'admin_staff', 'Paula Partnerships', 'active', '{agency_outreach,partner_onboarding,tasks}');
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id)
values (:po2, 'SSI-T61', 'partnership_officer', 'partnerships', '2025-01-01', 'Active', 'standard');

\echo '== providers need a country'
select pg_temp.denied($$insert into public.universities (id, name, country) values ('u-nocountry', 'No Country University', '  ')$$, 'empty country refused', '%universities_country_required%');

\echo '== historical agent not in the Agency List: add, upload MOU, complete'
begin; select pg_temp.act_as(:app);
select pg_temp.denied($$select public.create_historical_agency('{"company_name":"Old Partner","contact_name":"Ola","email":"ola@old.test"}')$$, 'employees without the permission cannot add', '%authorised%');
select pg_temp.act_as(:po2);
select public.create_historical_agency('{"company_name":"Old Partner Abroad","contact_name":"Ola Old","email":"ola@oldpartner.test","phone":"+91 98000 11111","country":"India","agency_type":"domestic"}') as aid \gset
select pg_temp.denied($$select public.create_historical_agency('{"company_name":"Old Partner Abroad","contact_name":"Xavi","email":"other@oldpartner.test"}')$$, 'the same agency twice is refused', '%already in the Agency List%');
select pg_temp.check(public.historical_eligibility(:'aid') is null, 'eligible for historical onboarding');
select public.update_historical_agency_details(:'aid', '{"contact_name":"Ola Oldman","phone":"+91 98000 22222"}');
select pg_temp.trusted();
insert into storage.objects (bucket_id, name) values ('agency-documents', :'aid' || '/mou.pdf');
select pg_temp.act_as(:po2);
select pg_temp.check(public.historical_welcome_payload(:'aid') is null, 'no welcome email before completion');
select pg_temp.check((public.complete_historical_onboarding(:'aid', :'aid' || '/mou.pdf', 'Signed MOU 2023.pdf', 2048, true, '2023-04-01', 'Email Apr 2023', 'Signed MOU on file') ->> 'status') = 'completed',
  'a Partnership Officer completes it — no second approval');
select pg_temp.check((public.historical_welcome_payload(:'aid') ->> 'email') = 'ola@oldpartner.test', 'confirmation email payload available after completion');
select pg_temp.trusted();
select pg_temp.check((select a.stage = 'onboarded' and a.contact_name = 'Ola Oldman' and a.historical_reviewed_by = :po2::uuid and a.historical_original_date = '2023-04-01'
  and o.name = 'Old Partner Abroad' and not o.portal_enabled from public.agency_prospects a join public.partners o on o.id = a.partner_id where a.id = :'aid'),
  'onboarded, corrected details kept, completer and original date recorded, client created without a portal');
rollback;

\echo '== portal access rights by designation'
select pg_temp.check((select bool_and('partner_accounts' = any (default_permissions)) from public.designations where id in ('senior_international_recruitment_manager', 'partnership_officer')),
  'Senior IRM and Partnership Officers can create agent portal access');

\echo '== agent sees the commission of its confirmed proposal, and only its own'
begin; select pg_temp.trusted();
insert into public.agency_prospects (id, reference, company_name, contact_name, email, stage, partner_id, created_by, source)
values ('eeeeeeee-0000-4000-8000-000000000601', 'AG-PC-1', 'Sterling PS', 'Stella', 'st@ps.test', 'onboarded', 'ps-st', :super, 'manual');
insert into public.agency_proposals (reference, prospect_id, status, company_name, recipient_name, recipient_email, country, arrangement, terms_title, terms_body, request_key)
values ('PR-PC-1', 'eeeeeeee-0000-4000-8000-000000000601', 'confirmed', 'Sterling PS', 'Stella', 'st@ps.test', 'India',
        '{"universities":[{"university":"PS Test University","country":"UK","commission_kind":"percent","commission_value":15}]}', 'Terms', 'Body', gen_random_uuid());
update public.partners set commission_visible = true where id = 'ps-st';
select pg_temp.act_as(:partner);
select pg_temp.check((public.my_proposal_commission() -> 'universities' -> 0 ->> 'commission_value') = '15', 'Sterling''s Partner Admin sees its proposal commission');
select pg_temp.act_as(:partner2);
select pg_temp.check(public.my_proposal_commission() is null, 'another agent sees nothing of it');
select pg_temp.act_as(:app);
select pg_temp.check(public.my_proposal_commission() is null, 'staff accounts get nothing from this partner function');
rollback;
