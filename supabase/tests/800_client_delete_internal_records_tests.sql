-- 0094: a deleted client stays deleted; internal holding records cannot be deleted.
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
\echo '== fixtures: an onboarded agency with its client'
insert into public.partners (id, name, code, contact_name, email, status) values ('cd-p1', 'Loop Agency', 'CDLP', 'A', 'loop@cd.test', 'Active');
insert into public.agency_prospects (id, reference, company_name, stage, historical_status, partner_id)
values ('f0000000-0000-4000-8000-0000000000c1', 'AG-CD1', 'Loop Agency', 'onboarded', 'approved', 'cd-p1');
select pg_temp.check((select partner_id = 'cd-p1' from public.agency_prospects where id = 'f0000000-0000-4000-8000-0000000000c1'), 'agency linked to its client');

\echo '== 1. permanent deletion of the client is not undone'
update public.agency_prospects set needs_reconciliation = true, reconciliation_note = 'Client record "Loop Agency" permanently deleted by a Super Admin' where partner_id = 'cd-p1';   -- as delete_records does first
delete from public.partners where id = 'cd-p1';
select pg_temp.check((select partner_id is null and needs_reconciliation from public.agency_prospects where id = 'f0000000-0000-4000-8000-0000000000c1'), 'agency kept, unlinked, flagged for reconciliation');
select pg_temp.check((select count(*) from public.partners where name = 'Loop Agency') = 0, 'no new client record created');

\echo '== onboarding still creates the client'
insert into public.agency_prospects (id, reference, company_name, contact_name, phone, stage) values ('f0000000-0000-4000-8000-0000000000c2', 'AG-CD2', 'Fresh Onboard', 'Fay Fresh', '9300000002', 'new_prospect');
update public.agency_prospects set stage = 'onboarded', historical_status = 'approved' where id = 'f0000000-0000-4000-8000-0000000000c2';
select pg_temp.check((select partner_id is not null from public.agency_prospects where id = 'f0000000-0000-4000-8000-0000000000c2'), 'approved onboarding creates the client as before');

\echo '== 2. internal holding records'
select pg_temp.check((select internal and not portal_enabled from public.partners where id = 'agency-list'), 'Agency List (not onboarded) exists, internal, no portal');
select pg_temp.denied($q$delete from public.partners where id = 'agency-list'$q$, 'the database refuses deleting it', '%cannot be deleted%');
select pg_temp.act_as(:super);
select pg_temp.check((select not (it ->> 'eligible')::boolean and (it -> 'blockers')::text like '%Internal SSI GLOBAL record%'
  from jsonb_array_elements(public.deletion_preview('partner', array['agency-list']) -> 'items') it), 'the delete screen shows it blocked');
select pg_temp.check((public.deletion_preview('partner', array['agency-list']) ->> 'eligible')::int = 0, 'nothing eligible');
select pg_temp.check(jsonb_array_length(public.deletion_preview('agency', array['f0000000-0000-4000-8000-0000000000c1']) -> 'items') = 1, 'other kinds unchanged');

rollback;
\echo '800 OK'
