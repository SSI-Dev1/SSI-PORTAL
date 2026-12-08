-- 0090_application_entry_aggregator.sql — run after 0089_role_matrix_leave_config_timeline.sql
-- (Supabase SQL Editor: Save this query as "0090_application_entry_aggregator")
--
-- 8 Dec 2026. New applications added by SSI GLOBAL staff use the same format as the existing ones.
-- The existing applications are student-sheet records (student_university_preferences): priority, aggregator,
-- received date and the guided workflow (Submitted → Offer → Fee → Visa). "New Application" created a CRM
-- application instead (status board, no aggregator, a different screen). add_application_record() now creates a
-- record of the existing kind, so it shows and works exactly like the others.
-- * Aggregator: "Direct" or the aggregator / application portal it goes through, chosen when adding and changeable
--   later (set_application_aggregator, history kept in the application's Log Activity).
-- * Same rules as the rest of the module: staff with Students or Applications (or Super Admin); duplicate of the same
--   student + university + course + intake refused; a retry never creates a second record; Application created is
--   credited to the employee who added it.
-- Partner logins keep the CRM application form (their applications are unchanged).
-- Safe to run more than once.

create or replace function public.add_application_record(p_student text, p_university_id text, p_university_name text, p_course_name text,
                                                         p_intake text, p_country text, p_aggregator text, p_priority text,
                                                         p_received date default null, p_request uuid default null)
returns text language plpgsql security definer set search_path = '' as $$
declare s record; uni text; uni_name text; ctry text; v_course text := nullif(btrim(coalesce(p_course_name, '')), '');
        v_intake text := nullif(btrim(coalesce(p_intake, '')), ''); agg text := nullif(btrim(coalesce(p_aggregator, '')), '');
        pid uuid; dup text; me uuid := public.my_employee_id(); today date := public.company_today();
begin
  if not public.can_edit_application_tracking() then raise exception 'You do not have permission to add applications'; end if;
  if p_request is not null then
    select id into pid from public.student_university_preferences where import_key = 'manual:' || p_request;
    if pid is not null then return 'p:' || pid; end if;            -- double click / retry: the same record
  end if;
  select * into s from public.students where id = p_student;
  if s.id is null then raise exception 'Choose a student'; end if;
  if nullif(btrim(coalesce(p_university_id, '')), '') is not null then
    select u.id, u.name, u.country into uni, uni_name, ctry from public.universities u where u.id = p_university_id;
    if uni is null then raise exception 'Unknown university'; end if;
  else
    uni_name := nullif(btrim(coalesce(p_university_name, '')), '');
  end if;
  if uni_name is null or char_length(uni_name) > 300 then raise exception 'Choose or enter the university'; end if;
  if v_course is null or char_length(v_course) > 300 then raise exception 'Enter the course'; end if;
  if v_intake is null or char_length(v_intake) > 60 then raise exception 'Enter the program intake'; end if;
  ctry := coalesce(nullif(btrim(coalesce(p_country, '')), ''), ctry);
  if char_length(coalesce(ctry, '')) > 80 then raise exception 'The country is too long'; end if;
  if agg is null then raise exception 'Choose Direct or the aggregator'; end if;
  if char_length(agg) > 200 then raise exception 'The aggregator name is too long'; end if;
  if lower(agg) = 'direct' then agg := 'Direct'; end if;
  if p_priority is null or not exists (select 1 from public.application_priorities where code = p_priority and active) then raise exception 'Choose the priority'; end if;
  if p_received is not null and p_received > today then raise exception 'The received date cannot be in the future'; end if;
  -- Same student, university, course and intake already recorded (either kind) — open that one instead.
  select r.record_id into dup from public.application_records r
  where r.student_id = p_student and lower(btrim(coalesce(r.university, ''))) = lower(uni_name)
    and lower(btrim(coalesce(r.programme, ''))) = lower(v_course)
    and coalesce(r.intake, '') = coalesce(public.norm_intake(v_intake), '') and r.stage <> 'dropped'
  limit 1;
  if dup is not null then raise exception 'This student already has an application for this university, course and intake. Open it from the list instead.' using errcode = 'P0002', detail = dup; end if;
  insert into public.student_university_preferences (student_id, is_primary, priority_source, priority, university_name, university_id, course_name,
                                                     program_intake, country, application_portal, received_on, application_submitted,
                                                     source, import_key, primary_set_by, primary_set_at)
  values (p_student,
          p_priority = 'priority_1' and not exists (select 1 from public.student_university_preferences x where x.student_id = p_student and x.is_primary),
          case when p_priority = 'priority_1' then '1' end, p_priority, uni_name, uni, v_course, v_intake, ctry, agg, coalesce(p_received, today), 'No',
          jsonb_build_object('entry', 'manual', 'by', auth.uid(), 'at', now()),
          'manual:' || coalesce(p_request, gen_random_uuid()), null, null)
  returning id into pid;
  insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
  values ('p:' || pid, p_student, 'created', null, agg, auth.uid(), 'Application added');
  perform public.record_work_activity(me, 'application_created', 'app-created:p:' || pid, 'student', p_student, null, p_student, s.partner_id, null, null, 1,
                                      left(uni_name || ' · ' || v_course, 300), jsonb_build_object('application', 'p:' || pid));
  return 'p:' || pid;
end $$;

create or replace function public.set_application_aggregator(p_record text, p_aggregator text, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare agg text := nullif(btrim(coalesce(p_aggregator, '')), ''); p record;
begin
  if not public.can_edit_application_tracking() then raise exception 'You do not have permission to update applications'; end if;
  if coalesce(p_record, '') !~ '^p:[0-9a-f-]{36}$' then raise exception 'The aggregator is kept on student-sheet applications only'; end if;
  if agg is null then raise exception 'Choose Direct or the aggregator'; end if;
  if char_length(agg) > 200 or char_length(coalesce(p_note, '')) > 2000 then raise exception 'Too long'; end if;
  if lower(agg) = 'direct' then agg := 'Direct'; end if;
  select * into p from public.student_university_preferences where id = substr(p_record, 3)::uuid for update;
  if p.id is null then raise exception 'Application not found'; end if;
  if p.application_portal is not distinct from agg then return; end if;
  update public.student_university_preferences set application_portal = agg where id = p.id;
  insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
  values (p_record, p.student_id, 'aggregator', p.application_portal, agg, auth.uid(), nullif(btrim(coalesce(p_note, '')), ''));
end $$;

revoke all on function public.add_application_record(text, text, text, text, text, text, text, text, date, uuid) from public, anon;
revoke all on function public.set_application_aggregator(text, text, text) from public, anon;
grant execute on function public.add_application_record(text, text, text, text, text, text, text, text, date, uuid) to authenticated;
grant execute on function public.set_application_aggregator(text, text, text) to authenticated;

-- Log Activity / Activity History: "Application added" and "Aggregator changed" (staff only, like priority and fee).
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.application_activity(text)'::regprocedure) INTO body;
  IF position('Aggregator changed' in body) = 0 THEN
    body := replace(body, $q$when 'follow_up' then 'Follow-up date set' else 'Priority changed' end,$q$,
      $q$when 'follow_up' then 'Follow-up date set' when 'aggregator' then 'Aggregator changed' when 'created' then 'Application added' else 'Priority changed' end,$q$);
    body := replace(body, $q$when l.field in ('submitted', 'refund', 'intake', 'university', 'follow_up') then initcap(replace(l.old_value, '_', ' '))$q$,
      $q$when l.field in ('aggregator', 'created') then l.old_value when l.field in ('submitted', 'refund', 'intake', 'university', 'follow_up') then initcap(replace(l.old_value, '_', ' '))$q$);
    body := replace(body, $q$when l.field in ('submitted', 'refund', 'intake', 'university', 'follow_up') then initcap(replace(l.new_value, '_', ' '))$q$,
      $q$when l.field in ('aggregator', 'created') then l.new_value when l.field in ('submitted', 'refund', 'intake', 'university', 'follow_up') then initcap(replace(l.new_value, '_', ' '))$q$);
    body := replace(body, $q$l.field in ('priority', 'fee', 'current', 'refund', 'follow_up')$q$, $q$l.field in ('priority', 'fee', 'current', 'refund', 'follow_up', 'aggregator', 'created')$q$);
    IF position('Aggregator changed' in body) = 0 OR position($q$when l.field in ('aggregator', 'created') then l.new_value$q$ in body) = 0
       OR position($q$'follow_up', 'aggregator', 'created')$q$ in body) = 0 THEN
      RAISE EXCEPTION 'application_activity was not patched as expected';
    END IF;
    EXECUTE body;
  END IF;
END $do$;
