-- Clickable breakdowns (0083): offer and visa filters return the applications behind each figure.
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

\set app '''00000000-0000-0000-0000-0000000000f4'''
begin;
select pg_temp.act_as(:app);
select pg_temp.check((select bool_and(((public.application_dashboard(jsonb_build_object('offer', k), 0, 1) ->> 'total')::int)
                                       = ((public.application_dashboard('{}', 0, 1) -> 'offer' ->> k)::int))
                      from unnest(array['received', 'unconditional', 'conditional', 'waiting', 'rejected']) k), 'each offer figure = its list');
select pg_temp.check((select bool_and(((public.application_dashboard(jsonb_build_object('visa', k), 0, 1) ->> 'total')::int)
                                       = ((public.application_dashboard('{}', 0, 1) -> 'visa' ->> k)::int))
                      from unnest(array['processing', 'submitted', 'received', 'rejected', 'resubmission', 'cas_received']) k), 'each visa figure = its list');
select pg_temp.check((select bool_and(((public.application_dashboard(jsonb_build_object('fee', k), 0, 1) ->> 'total')::int)
                                       = ((public.application_dashboard('{}', 0, 1) -> 'fee' ->> k)::int))
                      from unnest(array['initial_paid', 'full_paid']) k), 'each fee figure = its list');
select pg_temp.check((public.application_dashboard('{"offer":["conditional","unconditional"]}', 0, 1) ->> 'total')::int
                     = (public.application_dashboard('{"offer":"received"}', 0, 1) ->> 'total')::int, 'received = conditional + unconditional');
rollback;
\echo '690 OK'
