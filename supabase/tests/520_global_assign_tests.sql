-- Assign to Junior / Escalate to Senior from Agencies, LinkedIn Outreach and Clients (0067).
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
\set app   '''00000000-0000-0000-0000-0000000000f4'''
\set ps1   '''00000000-0000-0000-0000-0000000000f5'''
\set ag    '''f0000000-0000-4000-8000-000000000001'''
\set li    '''f0000000-0000-4000-8000-0000000007a1'''

begin;
select pg_temp.trusted();
update public.profiles set permissions = '{agency_outreach,tasks,students,applications}' where id = :mgr;   -- manager with Agencies
insert into public.linkedin_prospects (id, reference, name, assigned_to, created_by) values (:li, 'LI-T-1', 'Lina Lead', :mgr, :mgr);

\echo '== context: record label and the person responsible'
select pg_temp.act_as(:mgr);
select pg_temp.check((select public.record_task_context(p_agency => :ag::uuid) ->> 'owner_id') = :mgr and (public.record_task_context(p_agency => :ag::uuid) ->> 'label') like 'Agency AG-PS-01%', 'agency: label and Main Officer');
select pg_temp.check((public.record_task_context(p_linkedin => :li::uuid) ->> 'kind') = 'linkedin', 'LinkedIn prospect');
select pg_temp.check((public.record_task_context(p_client => 'ps-st') ->> 'label') = 'Client · Sterling PS', 'client');
select pg_temp.check(public.record_task_context(p_agency => :ag::uuid, p_client => 'ps-st') is null, 'exactly one record');

\echo '== Assign to Junior from each kind of record'
create temp table t (k text, id text); grant all on t to authenticated;
insert into t select 'ag', public.create_record_task('task', null, null, 'Call the agency back', 'They asked about intakes', :ps1::uuid, 'Normal', public.company_today() + 1, 'note', null, '77777777-0000-4000-8000-000000000001', p_agency => :ag::uuid);
insert into t select 'ag2', public.create_record_task('task', null, null, 'Call the agency back', 'They asked about intakes', :ps1::uuid, 'Normal', public.company_today() + 1, 'note', null, '77777777-0000-4000-8000-000000000001', p_agency => :ag::uuid);
insert into t select 'li', public.create_record_task('task', null, null, 'Follow up on LinkedIn', null, :ps1::uuid, 'High', public.company_today(), null, null, null, p_linkedin => :li::uuid);
insert into t select 'cl', public.create_record_task('task', null, null, 'Review client branches', null, :ps1::uuid, 'Medium', public.company_today(), null, null, null, p_client => 'ps-st');
select pg_temp.check((select count(distinct id) from t where k in ('ag', 'ag2')) = 1, 'retry gives the same task');
select pg_temp.trusted();
select pg_temp.check((select agency_id = :ag::uuid and assigned_to = :ps1::uuid and assigned_by = :mgr::uuid and description = 'They asked about intakes' and notes = 'note' and related like 'Agency AG-PS-01%'
  from public.tasks where id = (select id from t where k = 'ag')), 'agency task: linked, context and notes saved, assigner and target recorded');
select pg_temp.check((select linkedin_id = :li::uuid from public.tasks where id = (select id from t where k = 'li')) and (select client_id = 'ps-st' from public.tasks where id = (select id from t where k = 'cl')), 'LinkedIn and client tasks linked');
select pg_temp.check((select detail ->> 'original_owner' = :mgr and detail ->> 'record_kind' = 'agency' from public.task_events where task_id = (select id from t where k = 'ag') and action = 'created'), 'history keeps the original responsible person');
select pg_temp.check((select count(*) from public.notifications where user_id = :ps1::uuid and title = 'New task: Call the agency back') = 1, 'target notified once');
select pg_temp.check((select assigned_officer = :mgr::uuid from public.agency_prospects where id = :ag), 'the agency itself is unchanged');

\echo '== Escalate to Senior from a client'
select pg_temp.act_as(:ps1);
select pg_temp.check(public.create_record_task('escalation', null, null, 'Client disputes commission', null, :mgr::uuid, 'High', public.company_today(), null, 'The client says the agreed rate was different', null, p_client => 'ps-st') is not null, 'PSO escalates a client case to the manager');

\echo '== no access, no task'
select pg_temp.act_as(:app);
select pg_temp.check(public.record_task_context(p_agency => :ag::uuid) is null and (select count(*) from public.record_task_people(p_linkedin => :li::uuid)) = 0, 'Application Team: no agency / LinkedIn context');
select pg_temp.denied($$select public.create_record_task('task', null, null, 'Nope', null, '00000000-0000-0000-0000-0000000000f5'::uuid, 'Normal', public.company_today(), p_agency => 'f0000000-0000-4000-8000-000000000001'::uuid)$$, 'cannot assign on an agency it cannot see', '%access%');
rollback;
