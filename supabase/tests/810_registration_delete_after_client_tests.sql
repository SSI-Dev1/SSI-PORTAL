-- 0095: an activated registration whose client was deleted can be deleted; then its agency.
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

begin;
select pg_temp.trusted();
insert into public.partners (id, name, code, contact_name, email, status) values ('rd-p1', 'Reg Client', 'RDCL', 'A', 'rd@rd.test', 'Active');
insert into public.partner_registrations (id, reference, company_name, status, partner_id) values
  ('f0000000-0000-4000-8000-0000000000d1', 'PR-RD1', 'Reg Client', 'activated', 'rd-p1');
insert into public.agency_prospects (id, reference, company_name, contact_name, phone, stage, registration_id, partner_id)
values ('f0000000-0000-4000-8000-0000000000d2', 'AG-RD1', 'Reg Client', 'Rae', '9300000003', 'onboarded', 'f0000000-0000-4000-8000-0000000000d1', 'rd-p1');
select pg_temp.act_as(:super);
select pg_temp.check(not (public.deletion_preview('partner_registration', array['f0000000-0000-4000-8000-0000000000d1']) -> 'items' -> 0 ->> 'eligible')::boolean,
  'while the client exists the registration is blocked');

\echo '== the client is permanently deleted'
select pg_temp.trusted();
update public.agency_prospects set needs_reconciliation = true, reconciliation_note = 'Client record "Reg Client" permanently deleted by a Super Admin' where partner_id = 'rd-p1';
delete from public.partners where id = 'rd-p1';
select pg_temp.check((select partner_id is null from public.partner_registrations where id = 'f0000000-0000-4000-8000-0000000000d1')
  and (select partner_id is null from public.agency_prospects where id = 'f0000000-0000-4000-8000-0000000000d2'), 'client gone, nothing re-created');
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('partner_registration', array['f0000000-0000-4000-8000-0000000000d1']) -> 'items' -> 0 ->> 'eligible')::boolean,
  'the activated registration can now be deleted');
select pg_temp.check(not (public.deletion_preview('agency', array['f0000000-0000-4000-8000-0000000000d2']) -> 'items' -> 0 ->> 'eligible')::boolean,
  'the agency is still blocked by its registration');

\echo '== the registration is deleted'
select pg_temp.trusted();
delete from public.partner_registrations where id = 'f0000000-0000-4000-8000-0000000000d1';
select pg_temp.check((select registration_id is null and partner_id is null from public.agency_prospects where id = 'f0000000-0000-4000-8000-0000000000d2')
  and (select count(*) from public.partners where name = 'Reg Client') = 0, 'agency unlinked, no client re-created');
select pg_temp.act_as(:super);
select pg_temp.check((public.deletion_preview('agency', array['f0000000-0000-4000-8000-0000000000d2']) -> 'items' -> 0 ->> 'eligible')::boolean,
  'the agency can now be deleted');

rollback;
\echo '810 OK'
