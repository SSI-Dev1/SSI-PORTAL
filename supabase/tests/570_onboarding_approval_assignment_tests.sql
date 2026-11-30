-- Final spec Stage C (0072): approvers, countersign notification, PO read-only Students, Senior IRM Leads, assignment for all Applications departments.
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
\set po    '''d0000000-0000-4000-8000-0000000009a1'''
\set sirm  '''d0000000-0000-4000-8000-0000000009a2'''

begin;
select pg_temp.trusted();
\echo '== designations and current accounts'
select pg_temp.check((select 'partner_onboarding' = any (default_permissions) and 'students_view' = any (default_permissions) and not ('students' = any (default_permissions))
  from public.designations where id = 'partnership_officer'), 'Partnership Officer: MOU approval + read-only Students');
select pg_temp.check((select 'partner_onboarding' = any (default_permissions) and 'leads' = any (default_permissions)
  from public.designations where id = 'senior_international_recruitment_manager'), 'Senior IRM: MOU approval + Leads');

insert into auth.users (id, email) values (:po, 'po@c.test'), (:sirm, 'sirm@c.test');
insert into public.profiles (id, role, full_name, status, permissions) values
  (:po, 'admin_staff', 'Priya PO', 'active', (select default_permissions from public.designations where id = 'partnership_officer')),
  (:sirm, 'admin_staff', 'Sam SIRM', 'active', (select default_permissions from public.designations where id = 'senior_international_recruitment_manager'));
insert into public.employees (id, employee_code, designation_id, department_id, joining_date, employment_status, shift_id) values
  (:po, 'SSI-C01', 'partnership_officer', 'partnerships', '2025-01-01', 'Active', 'standard'),
  (:sirm, 'SSI-C02', 'senior_international_recruitment_manager', 'partnerships', '2025-01-01', 'Active', 'standard');

select pg_temp.act_as(:po);
select pg_temp.check(public.can_manage_registrations() and public.can_countersign_agreements(), 'Partnership Officer can approve and countersign');
select pg_temp.check((select count(*) from public.students) > 0, 'Partnership Officer reads students (read-only)');
select pg_temp.check(not public.staff_can('students') and not public.staff_can('documents'), '...without editing or documents');
select pg_temp.act_as(:sirm);
select pg_temp.check(public.can_manage_registrations() and public.can_countersign_agreements(), 'Senior IRM can approve and countersign');
select pg_temp.check(public.staff_can('leads'), 'Senior IRM has Leads');

\echo '== countersigned agreement notifies the others once'
select pg_temp.trusted();
insert into public.partner_registrations (id, reference, company_name, status, token_hash, link_expires_at, created_by)
values ('eeeeeeee-0000-4000-8000-0000000009c1', 'REG-C-1', 'Stage C Agency', 'submitted', 'x-c-1', now() + interval '1 day', :po);
insert into public.registration_agreements (registration_id, status) values ('eeeeeeee-0000-4000-8000-0000000009c1', 'approved_for_countersign');
update public.registration_agreements set status = 'countersigned', countersigned_by = :sirm, countersigned_at = now(),
  ssi_signatory_name = 'Sam SIRM', ssi_signatory_designation = 'Senior IRM' where registration_id = 'eeeeeeee-0000-4000-8000-0000000009c1';
update public.registration_agreements set status = 'countersigned' where registration_id = 'eeeeeeee-0000-4000-8000-0000000009c1';
select pg_temp.check((select count(*) from public.notifications where title = 'MOU approved: Stage C Agency' and user_id = :po) = 1, 'Partnership Officer told once');
select pg_temp.check((select count(*) from public.notifications where title = 'MOU approved: Stage C Agency' and user_id = :super) = 1, 'Admin told');
select pg_temp.check((select count(*) from public.notifications where title = 'MOU approved: Stage C Agency' and user_id = :sirm) = 0, 'not the person who countersigned');
select pg_temp.check((select body like '%countersigned by Sam SIRM%' from public.notifications where title = 'MOU approved: Stage C Agency' limit 1), 'names the signatory');

\echo '== assignment: every Applications department'
select id as aid from public.applications order by id limit 1 \gset
select pg_temp.act_as(:app);
select pg_temp.check(public.can_assign_application(:'aid'), 'Application Team can assign');
select pg_temp.check((public.application_assignment_panel(:'aid') ->> 'can_assign')::boolean, 'panel says so');
select pg_temp.check(jsonb_typeof(public.application_assignment_panel(:'aid') -> 'history') = 'array', 'panel has the history');
select pg_temp.act_as(:sirm);
select pg_temp.check(public.can_assign_application(:'aid'), 'Senior IRM can assign');
select pg_temp.act_as(:po);
select pg_temp.check(not public.can_assign_application(:'aid'), 'read-only Partnership Officer cannot assign');
select pg_temp.check(public.application_assignment_panel(:'aid') is not null, '...but sees who is assigned');
rollback;
