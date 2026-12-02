-- 0087_filter_options_speed.sql — run after 0086_catalogue_version.sql
-- (Supabase SQL Editor: Save this query as "0087_filter_options_speed")
--
-- Students / Applications filters (2 Dec 2026): application_filter_options() read the application_records view nine
-- times (~320 ms, and past the 8 s statement timeout when the server was busy, so the page got a 500). It now reads
-- the view once. Same result, same access (runs as the caller, RLS applies). Safe to run more than once.
create or replace function public.application_filter_options()
returns jsonb
language sql stable set search_path = '' as $$
  with r as materialized (
    select x.country, x.intake, x.university, x.programme, x.aggregator, x.status_label, x.partner_id, x.partner_name
    from public.application_records x
  )
  select jsonb_build_object(
    'countries', coalesce((select jsonb_agg(distinct r.country order by r.country) from r where r.country is not null), '[]'),
    'intakes', coalesce((select jsonb_agg(x.intake order by x.d nulls last, x.intake) from (
        select distinct r.intake, to_date(r.intake, 'Mon YYYY') as d from r where r.intake ~ '^[A-Z][a-z]{2} 20[0-9]{2}$'
        union select distinct r.intake, null::date from r where r.intake is not null and r.intake !~ '^[A-Z][a-z]{2} 20[0-9]{2}$') x), '[]'),
    'universities', coalesce((select jsonb_agg(distinct r.university order by r.university) from r where r.university is not null), '[]'),
    'programmes', coalesce((select jsonb_agg(distinct r.programme order by r.programme) from r where r.programme is not null), '[]'),
    'aggregators', coalesce((select jsonb_agg(distinct r.aggregator order by r.aggregator) from r where r.aggregator is not null), '[]'),
    'student_intakes', coalesce((select jsonb_agg(x.i order by x.d nulls last, x.i) from (
        select distinct s.i, case when s.i ~ '^[A-Z][a-z]{2} 20[0-9]{2}$' then to_date(s.i, 'Mon YYYY') end as d
        from (select public.norm_intake(coalesce(st.priority_intake, st.preferred_intake)) as i from public.students st) s where s.i is not null) x), '[]'),
    'statuses', coalesce((select jsonb_agg(distinct r.status_label order by r.status_label) from r), '[]'),
    'agents', coalesce((select jsonb_agg(jsonb_build_object('id', a.partner_id, 'name', a.partner_name) order by a.partner_name) from (
        select distinct r.partner_id, r.partner_name from r where r.partner_id is not null) a), '[]'),
    'priorities', coalesce((select jsonb_agg(jsonb_build_object('code', p.code, 'label', p.label, 'active', p.active) order by p.sort_order, p.label)
        from public.application_priorities p), '[]'));
$$;
revoke all on function public.application_filter_options() from public, anon;
grant execute on function public.application_filter_options() to authenticated;
