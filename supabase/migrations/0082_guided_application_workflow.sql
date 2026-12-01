-- 0082_guided_application_workflow.sql — run after 0081_student_filters.sql
-- (Supabase SQL Editor: Save this query as "0082_guided_application_workflow")
--
-- Applications: guided workflow and automatic Current Status (1 Dec 2026).
-- Stages open one after another: 1 Submitted / Not Submitted → 2 On Hold / Pending / Offer Waiting (submitted only)
-- → 3 Offer Decision (COL / UCOL / Rejected) → 4 Fee Payment (Not Paid / Deposit Paid) → 5 Visa Status (only after a
-- deposit) → Visa Rejected: Resubmission or Refund (Yes = Refund Completed / No = follow-up). Hold and Dropped are
-- available at any stage; changing the intake or the university is too.
-- * Prompts are enforced on the server: On Hold needs a follow-up date; Pending and a Conditional Offer need the
--   documents and a follow-up date; a rejected offer, dropping and a refund that is not completed need a reason or a
--   follow-up date.
-- * The order is enforced on the server for every application (also direct tracking changes): an offer needs a
--   submitted application, a fee status needs an offer (COL / UCOL), a visa status needs a deposit paid.
--   Existing values are kept as they are; only new changes are checked.
-- * Current Status is set by the system from the last update (offer → Offer Received & Will Proceed, Offer Waiting,
--   hold / drop with or without an offer, deferred with or without an offer on an intake change, rejected offer,
--   every visa status, refund completed). It can no longer be chosen by hand on an imported application.
-- * An intake change marks the application Deferred for good (badge + filter) and logs the intake it came from. A
--   visa-rejected application whose intake or university changes goes back to Visa Processing.
-- Safe to run more than once.

-- =============================================================== fields
alter table public.student_university_preferences add column if not exists follow_up_date date;
alter table public.student_university_preferences add column if not exists follow_up_note text check (char_length(follow_up_note) <= 1000);
alter table public.student_university_preferences add column if not exists refund_status text check (refund_status in ('completed', 'pending'));
alter table public.student_university_preferences add column if not exists deferred boolean not null default false;
alter table public.student_university_preferences add column if not exists deferred_intakes text[] not null default '{}';

-- Current Status: the visa stages and refund completed become current statuses too (earlier codes unchanged).
create or replace function public.tracking_codes(p_kind text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_kind
    when 'offer' then array['unconditional', 'conditional', 'waiting', 'rejected']
    when 'current' then array['will_proceed', 'offer_waiting', 'deferred_with_offer', 'deferred_without_offer', 'on_hold_with_offer',
                              'on_hold_without_offer', 'dropped_with_offer', 'dropped_without_offer', 'rejected',
                              'cas_waiting', 'acceptance_waiting', 'cas_processing', 'cas_received', 'visa_processing', 'visa_submitted',
                              'visa_received', 'visa_rejected', 'visa_resubmission', 'refund_completed']
    when 'fee' then array['not_paid', 'initial_paid', 'full_paid']
    when 'visa' then array['cas_waiting', 'acceptance_waiting', 'cas_processing', 'cas_received',
                           'processing', 'submitted', 'received', 'rejected', 'resubmission']
    when 'stage' then array['submitted', 'pending', 'on_hold', 'dropped']
    end;
$$;
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.tracking_label(text, text)'::regprocedure) INTO body;
  IF position('current:visa_processing' in body) = 0 THEN
    body := replace(body, $q$when 'fee:not_paid' then 'Not Paid'$q$,
      $q$when 'current:cas_waiting' then 'CAS Waiting'
    when 'current:acceptance_waiting' then 'Acceptance Waiting'
    when 'current:cas_processing' then 'CAS Processing'
    when 'current:cas_received' then 'CAS Received'
    when 'current:visa_processing' then 'Visa Processing'
    when 'current:visa_submitted' then 'Visa Submitted'
    when 'current:visa_received' then 'Visa Received'
    when 'current:visa_rejected' then 'Visa Rejected'
    when 'current:visa_resubmission' then 'Visa Resubmission'
    when 'current:refund_completed' then 'Refund Completed'
    when 'fee:not_paid' then 'Not Paid'$q$);
    body := replace(body, $q$when 'fee:initial_paid' then 'Initial Fee Paid'$q$, $q$when 'fee:initial_paid' then 'Deposit Paid'$q$);
    EXECUTE body;
  END IF;
END $do$;

-- =============================================================== records (columns added at the end)
create or replace view public.application_records with (security_invoker = true) as
  select 'a:' || a.id as record_id, 'crm'::text as source, a.id as application_id, null::uuid as preference_id, a.ref as application_ref,
         a.student_id, s.student_no, btrim(s.first_name || ' ' || s.last_name) as student_name, s.email as student_email,
         s.phone as student_phone, s.passport_no, a.partner_id, o.name as partner_name, coalesce(o.internal, false) as partner_internal,
         a.university_id, u.name as university, public.norm_country(u.country) as country, c.name as programme,
         public.norm_intake(a.intake) as intake, a.applied_at::date as applied_on, a.status as status_label,
         a.priority,
         coalesce(a.offer_code, case a.status when 'Unconditional Offer' then 'unconditional' when 'Conditional Offer' then 'conditional'
                                              when 'Offer Pending' then 'waiting' end) as offer,
         a.current_code as current_status,
         a.fee_code as fee,
         coalesce(a.visa_code, case a.status when 'Visa Lodged' then 'submitted' when 'Visa Granted' then 'received'
                                             when 'Visa Refused' then 'rejected' end) as visa,
         a.status not in ('Draft', 'Pending Assessment') as submitted,
         case when a.current_code like 'dropped%' then 'dropped' when a.current_code like 'on_hold%' then 'on_hold'
              when a.status not in ('Draft', 'Pending Assessment') then 'submitted' else 'pending' end as stage,
         a.assigned_to,
         -- 0081: Students filters (sheet K / M / Q, receive date, student intake E)
         null::text as aggregator,
         (select min((t.e ->> 'at')::timestamptz at time zone 'Asia/Kolkata')::date from jsonb_array_elements(a.timeline) t(e)
          where t.e ->> 'status' in ('Conditional Offer', 'Unconditional Offer')) as offer_on,
         (select min((t.e ->> 'at')::timestamptz at time zone 'Asia/Kolkata')::date from jsonb_array_elements(a.timeline) t(e)
          where t.e ->> 'status' not in ('Draft', 'Pending Assessment')) as submitted_on,
         (a.applied_at at time zone 'Asia/Kolkata')::date as received_on,
         public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)) as student_intake,
         -- 0082: guided workflow
         false as deferred, null::date as follow_up_on, null::text as refund_status, null::text as submitted_answer, null::text as pending_documents
  from public.applications a
  join public.students s on s.id = a.student_id
  left join public.partners o on o.id = a.partner_id
  left join public.universities u on u.id = a.university_id
  left join public.courses c on c.id = a.course_id
  union all
  select 'p:' || p.id, 'sheet', null, p.id, null,
         p.student_id, s.student_no, btrim(s.first_name || ' ' || s.last_name), s.email, s.phone, s.passport_no,
         s.partner_id, o.name, coalesce(o.internal, false),
         p.university_id, coalesce(u.name, p.university_name), public.norm_country(coalesce(p.country, u.country)), p.course_name,
         public.norm_intake(p.program_intake), p.submission_date, coalesce(p.application_status, 'Not recorded'),
         p.priority, p.offer_code, p.current_code, p.fee_code, p.visa_code,
         lower(btrim(coalesce(p.application_submitted, ''))) in ('yes', 'y') or p.stage_code = 'submitted',
         case when p.stage_code = 'dropped' or p.current_code like 'dropped%' then 'dropped'
              when p.stage_code = 'on_hold' or p.current_code like 'on_hold%' then 'on_hold'
              when lower(btrim(coalesce(p.application_submitted, ''))) in ('yes', 'y') or p.stage_code = 'submitted' then 'submitted'
              else 'pending' end,
         null::uuid,
         nullif(btrim(p.application_portal), ''), p.offer_status_date, p.submission_date, p.received_on,
         public.norm_intake(coalesce(s.priority_intake, s.preferred_intake)),
         p.deferred, p.follow_up_date, p.refund_status, nullif(btrim(p.application_submitted), ''), p.pending_documents
  from public.student_university_preferences p
  join public.students s on s.id = p.student_id
  left join public.partners o on o.id = s.partner_id
  left join public.universities u on u.id = p.university_id
  where p.application_id is null;
revoke all on public.application_records from anon, authenticated;
grant select on public.application_records to authenticated;

-- Deferred filter (yes / no) on both lists.
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.app_records_filtered(jsonb)'::regprocedure) INTO body;
  IF position('deferred' in body) = 0 THEN
    body := replace(body, $q$    and (nullif(f ->> 'student', '') is null or r.student_id = f ->> 'student')$q$,
      $q$    and (nullif(f ->> 'deferred', '') is null or r.deferred = ((f ->> 'deferred') = 'yes'))
    and (nullif(f ->> 'student', '') is null or r.student_id = f ->> 'student')$q$);
    EXECUTE body;
  END IF;
END $do$;

-- =============================================================== order rules on every tracking change
create or replace function public.application_step_check(p_record text, p_field text, p_value text)
returns void language plpgsql stable security definer set search_path = '' as $$
declare r record;
begin
  if p_value is null or p_field not in ('offer', 'fee', 'visa', 'current') then return; end if;
  select * into r from public.application_records x where x.record_id = p_record;
  if r.record_id is null then return; end if;
  if p_field = 'current' and r.source = 'sheet' and coalesce(current_setting('ssi.workflow', true), '') <> 'on' then
    raise exception 'Current Status is set automatically from the workflow';
  end if;
  if p_field = 'offer' and not coalesce(r.submitted, false) then
    raise exception 'Mark the application Submitted before recording an offer';
  end if;
  if p_field = 'fee' and coalesce(r.offer, '') not in ('conditional', 'unconditional') then
    raise exception 'Record a Conditional or Unconditional offer before the fee payment';
  end if;
  if p_field = 'visa' and coalesce(r.fee, '') not in ('initial_paid', 'full_paid') then
    raise exception 'The visa stage opens once the deposit is paid';
  end if;
end $$;
revoke all on function public.application_step_check(text, text, text) from public, anon, authenticated;

DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.set_application_tracking(text, text, text, text)'::regprocedure) INTO body;
  IF position('application_step_check' in body) = 0 THEN
    body := replace(body, $q$  if old is not distinct from v then return jsonb_build_object('changed', false); end if;$q$,
      $q$  if old is not distinct from v then return jsonb_build_object('changed', false); end if;
  perform public.application_step_check(p_record, p_field, v);$q$);
    EXECUTE body;
  END IF;
END $do$;

-- =============================================================== the workflow (imported applications)
-- One step at a time; prompts checked here; tracking changes go through set_application_tracking (history, report
-- feeds, dates); Current Status follows automatically.
create or replace function public.set_application_workflow(p_record text, p_action text, p_value text default null, p_note text default null,
                                                           p_follow_up date default null, p_documents text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare pid uuid; p public.student_university_preferences; v text := nullif(btrim(coalesce(p_value, '')), ''); n text := nullif(btrim(coalesce(p_note, '')), '');
        docs text := nullif(btrim(coalesce(p_documents, '')), ''); sub boolean; has_offer boolean; cur text; today date := public.company_today();
begin
  if not public.can_edit_application_tracking() then raise exception 'You do not have permission to update application tracking'; end if;
  if p_record not like 'p:%' then raise exception 'CRM applications follow their status'; end if;
  begin pid := substr(p_record, 3)::uuid; exception when invalid_text_representation then raise exception 'Application not found'; end;
  select * into p from public.student_university_preferences where id = pid for update;
  if p.id is null then raise exception 'Application not found'; end if;
  if char_length(coalesce(n, '')) > 2000 or char_length(coalesce(docs, '')) > 1000 then raise exception 'The text is too long'; end if;
  if p_follow_up is not null and p_follow_up < today then raise exception 'The follow-up date cannot be in the past'; end if;
  perform set_config('ssi.workflow', 'on', true);
  sub := lower(btrim(coalesce(p.application_submitted, ''))) in ('yes', 'y') or coalesce(p.stage_code, '') = 'submitted';
  has_offer := coalesce(p.offer_code, '') in ('conditional', 'unconditional');

  if p_action = 'submitted' then                                   -- Stage 1
    if coalesce(v, '') not in ('yes', 'no') then raise exception 'Choose Submitted or Not Submitted'; end if;
    if v = 'no' and (has_offer or coalesce(p.offer_code, '') in ('waiting', 'rejected')) then raise exception 'An application with an offer decision was submitted'; end if;
    update public.student_university_preferences set application_submitted = case when v = 'yes' then 'Yes' else 'No' end where id = pid;
    insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
    values (p_record, p.student_id, 'submitted', case when sub then 'yes' when p.application_submitted is not null then 'no' end, v, auth.uid(), n);
    if v = 'yes' then perform public.set_application_tracking(p_record, 'stage', 'submitted', n);
    elsif p.stage_code = 'submitted' then perform public.set_application_tracking(p_record, 'stage', null, n); end if;

  elsif p_action = 'status' then                                   -- Stage 2
    if p.application_submitted is null and not sub then raise exception 'Choose Submitted or Not Submitted first'; end if;
    if v = 'on_hold' then
      if p_follow_up is null then raise exception 'Add the follow-up date'; end if;
      perform public.set_application_tracking(p_record, 'stage', 'on_hold', n);
      cur := case when has_offer then 'on_hold_with_offer' else 'on_hold_without_offer' end;
    elsif v = 'pending' then
      if docs is null then raise exception 'Mention the pending documents'; end if;
      if p_follow_up is null then raise exception 'Add the follow-up date'; end if;
      update public.student_university_preferences set pending_documents = docs where id = pid;
      perform public.set_application_tracking(p_record, 'stage', 'pending', coalesce(n, 'Pending: ' || docs));
    elsif v = 'offer_waiting' then
      if not sub then raise exception 'Offer Waiting is for a submitted application'; end if;
      if p.stage_code is distinct from 'submitted' then perform public.set_application_tracking(p_record, 'stage', 'submitted', n); end if;
      perform public.set_application_tracking(p_record, 'offer', 'waiting', n);
      cur := 'offer_waiting';
    else raise exception 'Choose On Hold, Pending or Offer Waiting'; end if;

  elsif p_action = 'offer' then                                    -- Stage 3
    if p.offer_code is null then raise exception 'Set Offer Waiting first'; end if;
    if v = 'conditional' then
      if docs is null then raise exception 'Mention the pending documents for the conditional offer'; end if;
      if p_follow_up is null then raise exception 'Add the follow-up date'; end if;
      update public.student_university_preferences set pending_documents = docs where id = pid;
      perform public.set_application_tracking(p_record, 'offer', 'conditional', coalesce(n, 'Pending: ' || docs));
      cur := 'will_proceed';
    elsif v = 'unconditional' then
      perform public.set_application_tracking(p_record, 'offer', 'unconditional', n);
      cur := 'will_proceed';
    elsif v = 'rejected' then
      if char_length(coalesce(n, '')) < 5 then raise exception 'Give the reason the offer was rejected / the student is ineligible'; end if;
      perform public.set_application_tracking(p_record, 'offer', 'rejected', n);
      cur := 'rejected';
    else raise exception 'Choose COL, UCOL or Offer Rejected / Ineligible'; end if;
    if p.stage_code is distinct from 'submitted' and v in ('conditional', 'unconditional') then perform public.set_application_tracking(p_record, 'stage', 'submitted', null); end if;

  elsif p_action = 'fee' then                                      -- Stage 4
    if coalesce(v, '') not in ('not_paid', 'initial_paid', 'full_paid') then raise exception 'Choose Not Paid or Deposit Paid'; end if;
    perform public.set_application_tracking(p_record, 'fee', v, n);

  elsif p_action = 'visa' then                                     -- Stage 5
    perform public.set_application_tracking(p_record, 'visa', v, n);
    cur := case v when 'processing' then 'visa_processing' when 'submitted' then 'visa_submitted' when 'received' then 'visa_received'
                  when 'rejected' then 'visa_rejected' when 'resubmission' then 'visa_resubmission' else v end;
    if v <> 'rejected' then update public.student_university_preferences set refund_status = null where id = pid and refund_status is not null; end if;

  elsif p_action = 'refund' then                                   -- Visa Rejected → Refund
    if p.visa_code is distinct from 'rejected' then raise exception 'Refund is for a rejected visa'; end if;
    if v = 'yes' then
      update public.student_university_preferences set refund_status = 'completed' where id = pid;
      cur := 'refund_completed';
    elsif v = 'no' then
      if p_follow_up is null then raise exception 'Add the follow-up date'; end if;
      update public.student_university_preferences set refund_status = 'pending' where id = pid;
    else raise exception 'Choose Yes or No'; end if;
    insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
    values (p_record, p.student_id, 'refund', p.refund_status, case when v = 'yes' then 'completed' else 'pending' end, auth.uid(), n);

  elsif p_action = 'hold' then                                     -- global
    if p_follow_up is null then raise exception 'Add the follow-up date'; end if;
    perform public.set_application_tracking(p_record, 'stage', 'on_hold', n);
    cur := case when has_offer then 'on_hold_with_offer' else 'on_hold_without_offer' end;

  elsif p_action = 'drop' then                                     -- global
    if char_length(coalesce(n, '')) < 5 then raise exception 'Give the reason for dropping the application'; end if;
    perform public.set_application_tracking(p_record, 'stage', 'dropped', n);
    cur := case when has_offer then 'dropped_with_offer' else 'dropped_without_offer' end;

  elsif p_action = 'intake' then                                   -- deferral
    if v is null or char_length(v) > 60 then raise exception 'Enter the new intake'; end if;
    if public.norm_intake(v) is not distinct from public.norm_intake(p.program_intake) then raise exception 'That is the current intake'; end if;
    update public.student_university_preferences set program_intake = v, program_intake_month = null, deferred = true,
      deferred_intakes = deferred_intakes || coalesce(p.program_intake, '') where id = pid;
    insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
    values (p_record, p.student_id, 'intake', p.program_intake, v, auth.uid(), n);
    cur := case when has_offer then 'deferred_with_offer' else 'deferred_without_offer' end;
    if coalesce(p.visa_code, '') = 'rejected' then
      perform public.set_application_tracking(p_record, 'visa', 'processing', 'Re-application after a new intake');
      update public.student_university_preferences set refund_status = null where id = pid;
    end if;

  elsif p_action = 'university' then                               -- re-application
    if v is null or char_length(v) > 300 then raise exception 'Enter the new university'; end if;
    if lower(v) = lower(coalesce(p.university_name, '')) then raise exception 'That is the current university'; end if;
    update public.student_university_preferences set university_name = v,
      university_id = (select u.id from public.universities u where lower(u.name) = lower(v) limit 1) where id = pid;
    insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
    values (p_record, p.student_id, 'university', p.university_name, v, auth.uid(), n);
    if coalesce(p.visa_code, '') = 'rejected' then
      perform public.set_application_tracking(p_record, 'visa', 'processing', 'Re-application at another university');
      update public.student_university_preferences set refund_status = null where id = pid;
      cur := 'visa_processing';
    end if;

  elsif p_action = 'follow_up' then
    if p_follow_up is null then raise exception 'Add the follow-up date'; end if;
  else
    raise exception 'Unknown step';
  end if;

  if p_follow_up is not null or p_action in ('status', 'hold', 'follow_up', 'offer', 'refund') then
    update public.student_university_preferences set follow_up_date = p_follow_up, follow_up_note = coalesce(n, docs) where id = pid
      and (follow_up_date is distinct from p_follow_up or p_follow_up is not null);
    if p_follow_up is not null then
      insert into public.application_tracking_log (record_id, student_id, field, old_value, new_value, changed_by, note)
      values (p_record, p.student_id, 'follow_up', p.follow_up_date::text, p_follow_up::text, auth.uid(), coalesce(n, docs));
    end if;
  end if;
  if cur is not null then perform public.set_application_tracking(p_record, 'current', cur, case when cur like 'dropped%' then n end); end if;
  perform set_config('ssi.workflow', '', true);
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.set_application_workflow(text, text, text, text, date, text) from public, anon;
grant execute on function public.set_application_workflow(text, text, text, text, date, text) to authenticated;

-- =============================================================== Log Activity wording for the new steps
DO $do$
DECLARE body text;
BEGIN
  SELECT pg_get_functiondef('public.application_activity(text)'::regprocedure) INTO body;
  IF position('Follow-up date set' in body) = 0 THEN
    body := replace(body, $q$when 'current' then 'Current status changed' when 'fee' then 'Payment status changed' else 'Priority changed' end,$q$,
      $q$when 'current' then 'Current status changed' when 'fee' then 'Payment status changed' when 'submitted' then 'Submission updated'
                                     when 'refund' then 'Refund updated' when 'intake' then 'Intake changed (deferred)' when 'university' then 'University changed'
                                     when 'follow_up' then 'Follow-up date set' else 'Priority changed' end,$q$);
    body := replace(body, $q$else public.tracking_label(l.field, l.old_value) end,$q$,
      $q$when l.field in ('submitted', 'refund', 'intake', 'university', 'follow_up') then initcap(replace(l.old_value, '_', ' ')) else public.tracking_label(l.field, l.old_value) end,$q$);
    body := replace(body, $q$else public.tracking_label(l.field, l.new_value) end,$q$,
      $q$when l.field in ('submitted', 'refund', 'intake', 'university', 'follow_up') then initcap(replace(l.new_value, '_', ' ')) else public.tracking_label(l.field, l.new_value) end,$q$);
    body := replace(body, $q$l.field in ('priority', 'fee', 'current')$q$, $q$l.field in ('priority', 'fee', 'current', 'refund', 'follow_up')$q$);
    body := replace(body, $q$(staff or l.field in ('stage', 'offer', 'visa'))$q$, $q$(staff or l.field in ('stage', 'offer', 'visa', 'submitted', 'intake', 'university'))$q$);
    EXECUTE body;
  END IF;
END $do$;
