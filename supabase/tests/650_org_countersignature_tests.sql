-- SSI GLOBAL organisation counter-signature (0080): versions, one active, Super Admin only, audit, snapshot column.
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
insert into public.org_countersign_signatures (id, version, legal_name, signatory_name, signatory_designation, storage_path, sha256, image_kind, active) values
  ('ffffffff-0000-4000-8000-000000000001', 1, 'SSI Education Private Limited', 'Abhirami', 'Chief Business Officer', 'org-signature/v1.png', 'aa', 'png', true),
  ('ffffffff-0000-4000-8000-000000000002', 2, 'SSI Education Private Limited', 'Abhirami', 'Chief Business Officer', 'org-signature/v2.png', 'bb', 'png', false);
select pg_temp.denied($q$update public.org_countersign_signatures set active = true where version = 2$q$, 'only one Active version (unique index)', '%org_countersign_one_active%');

\echo '== Super Admin: list and switch Active / Inactive, audited'
select pg_temp.act_as(:super);
select pg_temp.check((select count(*) from public.org_countersign_settings()) = 2 and (select version from public.org_countersign_settings() limit 1) = 2, 'Super Admin sees every version, newest first');
select public.set_org_countersign_status('ffffffff-0000-4000-8000-000000000002', true);
select pg_temp.check((select string_agg(version || ':' || active, ',' order by version) from public.org_countersign_settings()) = '1:false,2:true', 'activating v2 deactivates v1');
select public.set_org_countersign_status('ffffffff-0000-4000-8000-000000000002', false);
select pg_temp.check(not exists (select 1 from public.org_countersign_settings() where active), 'can be made Inactive (countersigning then refused by the server)');
select pg_temp.trusted();
select pg_temp.check((select count(*) from public.audit_log where entity = 'org_countersign_signatures' and action in ('org_countersign_activated', 'org_countersign_deactivated')) = 2, 'every change audited');

\echo '== nobody else reads or changes it'
select pg_temp.act_as(:app);
select pg_temp.check((select count(*) from public.org_countersign_settings()) = 0, 'staff: no settings');
select pg_temp.denied($q$select public.set_org_countersign_status('ffffffff-0000-4000-8000-000000000001', true)$q$, 'staff cannot activate', '%Super Admin%');
select pg_temp.denied($q$select * from public.org_countersign_signatures$q$, 'no direct table read (paths stay private)', '%permission denied%');
select pg_temp.trusted();
select pg_temp.check((select count(*) from information_schema.columns where table_name = 'registration_agreements' and column_name in ('countersign_signature_id', 'ssi_legal_name')) = 2, 'executed MOUs keep a snapshot of the version and legal name');
rollback;
\echo '650 OK'
