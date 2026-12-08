-- 0091: HR read policies evaluate "who can I see" once per query instead of once per row.
--
-- The read policies on employees, attendance, breaks, leave, daily reports and work activities called
-- public.can_view_employee(employee_id) for every row. For a manager (not super admin / HR) that walks the
-- reporting line (team_of, recursive) again for each row, so the cost grew with the number of rows: the
-- 60-day work_activities read took ~1–4 s for staff after the 0089 activity triggers added more rows, and
-- the portal's first load could time out (pages stuck on "Loading").
--
-- Same rule, same result: staff AND (own row OR super admin OR HR OR the employee is in my team). Each
-- part is now an initPlan (select …), so the team list is computed once per query. can_view_employee()
-- itself is unchanged for the functions that call it.

create or replace function public.my_team_ids()
returns uuid[] language sql stable security definer set search_path = '' as $$
  select coalesce(array(select public.team_of(auth.uid())), '{}'::uuid[]);
$$;
revoke all on function public.my_team_ids() from public, anon;
grant execute on function public.my_team_ids() to authenticated;

do $$
declare
  p record;
  q text;
  n int := 0;
begin
  for p in
    select schemaname, tablename, policyname, qual from pg_policies
    where schemaname = 'public' and qual ~ 'can_view_employee\('
  loop
    q := regexp_replace(p.qual, '(public\.)?can_view_employee\(([A-Za-z_][A-Za-z0-9_.]*)\)',
      '((select public.is_staff()) and (\2 = (select auth.uid()) or (select public.is_super_admin()) or (select public.is_hr()) or \2 = any ((select public.my_team_ids())::uuid[])))',
      'g');
    if q ~ 'can_view_employee\(' then raise exception '0091: could not rewrite policy % on %', p.policyname, p.tablename; end if;
    execute format('alter policy %I on %I.%I using (%s)', p.policyname, p.schemaname, p.tablename, q);
    n := n + 1;
  end loop;
  if n < 10 then raise exception '0091: expected the HR read policies, rewrote only %', n; end if;
  raise notice '0091: rewrote % policies', n;
end $$;
