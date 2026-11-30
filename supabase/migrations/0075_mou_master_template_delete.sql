-- 0075_mou_master_template_delete.sql — run after 0074_profile_assessment.sql
-- (Supabase SQL Editor: Save this query as "0075_mou_master_template_delete")
--
-- Urgent update (30 Nov 2026).
-- * MOU: the published master agreement (Agencies → Partner Registrations → agreement templates) is the MOU.
--   Each partner's MOU is generated from it with their registration details and signed online, so the old
--   "MOU email" step no longer blocks onboarding when a master agreement is published; it is shown as done
--   once the proposal is confirmed. Without a master agreement the step still says what to do.
-- * Admin (Super Admin) delete, through the existing deletion framework (preview, typed confirmation,
--   recent sign-in, audit log, never twice), for:
--     University Partnership — refused once linked to an Education Provider (unlink first);
--     Profile Assessment — the student and application made from it are kept, and its documents that
--       already belong to an application stay with that application;
--     Imported (spreadsheet) application — refused once it is linked to a CRM application.
--   CRM applications keep their existing Super Admin delete (0058), now also offered in the Applications list.
-- Safe to run more than once.

create or replace function public.agency_onboarding_progress(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare a record; p record; g record; ag record; em_mou record; em_reg record; o record; users int := 0; steps jsonb := '[]';
        historical boolean; tpl boolean; mou_doc boolean;
  -- step(key, label, state, detail): state done | current | blocked | waiting | skipped
begin
  if not public.agency_can_see(p_id) then raise exception 'Not allowed to view this agency'; end if;
  select * into a from public.agency_prospects where id = p_id;
  select * into p from public.agency_proposals where prospect_id = p_id order by created_at desc limit 1;
  select * into g from public.partner_registrations where id = a.registration_id;
  select * into ag from public.registration_agreements where registration_id = a.registration_id;
  select * into em_mou from public.agency_emails where prospect_id = p_id and kind = 'mou';
  select * into em_reg from public.agency_emails where prospect_id = p_id and kind = 'registration';
  select * into o from public.partners where id = a.partner_id;
  if o.id is not null then select count(*) into users from public.profiles where partner_id = o.id and status = 'active'; end if;
  historical := a.onboarding_type = 'historical' or a.historical_onboarded or (a.stage = 'onboarded' and a.registration_id is null);
  mou_doc := exists (select 1 from public.mou_documents where active);

  if historical then
    steps := steps || jsonb_build_object('key', 'historical', 'label', 'Historical onboarding verified',
      'state', case when a.historical_status = 'approved' or a.partner_id is not null then 'done' when a.historical_status = 'declined' then 'blocked'
                    when a.stage = 'onboarded' then 'current' else 'waiting' end,
      'detail', case when a.historical_status = 'approved' then 'Approved ' || to_char(a.historical_reviewed_at at time zone public.company_tz(), 'DD Mon YYYY')
                     when a.historical_status = 'declined' then 'Declined: ' || coalesce(a.historical_reason, '')
                     when a.historical_status = 'flagged' then 'Flagged for verification: ' || coalesce(a.historical_reason, '')
                     when a.historical_status = 'requested' then 'Review requested — waiting for an administrator'
                     when a.stage = 'onboarded' then 'Imported as onboarded — an administrator verifies it by reconciling it to Clients & Branches'
                     else 'Not onboarded' end);
  else
    steps := steps || jsonb_build_object('key', 'proposal_sent', 'label', 'Partnership proposal sent',
      'state', case when p.id is null then 'current' when p.status in ('sent', 'awaiting_confirmation', 'confirmed') or p.email_status in ('accepted', 'delivered') then 'done'
                    when p.status = 'delivery_failed' or p.email_status = 'failed' then 'blocked' when p.status in ('declined', 'expired', 'cancelled') then 'blocked' else 'current' end,
      'detail', case when p.id is null then 'No proposal yet'
                     when p.status = 'delivery_failed' or p.email_status = 'failed' then 'Proposal email failed: ' || coalesce(p.email_detail, 'no detail') || ' — use Send Proposal again'
                     when p.status in ('draft', 'pending_approval', 'sending') then 'Proposal ' || replace(p.status, '_', ' ')
                     when p.status in ('declined', 'expired', 'cancelled') then 'Proposal ' || p.status
                     else 'Sent ' || coalesce(to_char(p.sent_at at time zone public.company_tz(), 'DD Mon YYYY HH24:MI'), '') ||
                          case when p.email_status = 'delivered' then ' · delivered' when p.email_status = 'accepted' then ' · accepted by the email service' else '' end end);
    steps := steps || jsonb_build_object('key', 'proposal_confirmed', 'label', 'Proposal confirmed by the agency',
      'state', case when p.confirmed_at is not null then 'done' when p.id is not null and p.status in ('sent', 'awaiting_confirmation') then 'current' else 'waiting' end,
      'detail', case when p.confirmed_at is not null then 'Confirmed ' || to_char(p.confirmed_at at time zone public.company_tz(), 'DD Mon YYYY HH24:MI')
                     when p.id is not null and p.status in ('sent', 'awaiting_confirmation') then 'Waiting for the agency to open the proposal link and confirm' else null end);
    -- Final specification: the MOU is the master agreement, personalised and signed online in the registration
    -- form. A separate MOU email is only needed when no master agreement is published.
    if em_mou.status is distinct from 'accepted' and em_mou.status is distinct from 'delivered'
       and exists (select 1 from public.agreement_templates t where t.status = 'approved') then
      steps := steps || jsonb_build_object('key', 'mou_email', 'label', 'MOU',
        'state', case when p.confirmed_at is not null then 'done' else 'waiting' end,
        'detail', 'The complete MOU is generated from the published master agreement with the partner''s details and signed online in the registration form — no separate MOU email');
    else
    steps := steps || jsonb_build_object('key', 'mou_email', 'label', 'MOU email',
        'state', case when em_mou.status in ('accepted', 'delivered') then 'done' when em_mou.status in ('failed', 'not_configured') then 'blocked'
                      when p.confirmed_at is not null then 'current' else 'waiting' end,
        'detail', case when em_mou.status = 'delivered' then 'Delivered'
                       when em_mou.status = 'accepted' then 'Accepted by the email service (delivery not reported yet)'
                       when em_mou.status = 'not_configured' then 'Not sent: no MOU document is published — publish it in Agencies → Proposal terms & settings, then use Resend'
                       when em_mou.status = 'failed' then 'Failed: ' || coalesce(em_mou.detail, 'no detail') || ' — use Resend'
                       when p.confirmed_at is not null then case when mou_doc then 'No send attempt recorded — use Resend' else 'No MOU document is published' end
                       else 'Sent after the proposal is confirmed' end);
    end if;
    steps := steps || jsonb_build_object('key', 'registration_invited', 'label', 'Registration link issued and emailed',
      'state', case when g.id is not null and coalesce(em_reg.status, '') in ('accepted', 'delivered') then 'done'
                    when g.id is not null and g.status not in ('link_generated') then 'done'
                    when em_reg.status = 'failed' then 'blocked' when g.id is not null then 'current' when p.confirmed_at is not null then 'blocked' else 'waiting' end,
      'detail', case when em_reg.status = 'failed' then 'Registration email failed: ' || coalesce(em_reg.detail, 'no detail') || ' — use Resend'
                     when g.id is null and p.confirmed_at is not null then 'Confirmed, but no registration was issued — an administrator issues it from Partner Registrations'
                     when g.id is not null then 'Registration ' || g.reference || coalesce(' · email ' || em_reg.status, '') ||
                          case when g.link_expires_at < now() and g.status in ('link_generated', 'in_progress') then ' · link expired — use Resend' else '' end
                     else null end);
    steps := steps || jsonb_build_object('key', 'registration_submitted', 'label', 'Registration completed by the partner',
      'state', case when g.status in ('submitted', 'in_review', 'approved', 'activated') then 'done' when g.status = 'changes_requested' then 'current'
                    when g.status = 'rejected' then 'blocked' when g.id is not null then 'current' else 'waiting' end,
      'detail', case when g.submitted_at is not null then 'Submitted ' || to_char(g.submitted_at at time zone public.company_tz(), 'DD Mon YYYY HH24:MI')
                     when g.status = 'changes_requested' then 'Changes requested — waiting for the partner'
                     when g.first_opened_at is not null then 'Opened ' || to_char(g.first_opened_at at time zone public.company_tz(), 'DD Mon YYYY') || ', not submitted yet'
                     when g.id is not null then 'Link not opened yet' else null end);
    if g.id is not null and not g.agreement_required then
      steps := steps || jsonb_build_object('key', 'agreement', 'label', 'Partnership Agreement', 'state', 'skipped', 'detail', 'Not required for this registration (issued before agreements were introduced)');
    else
      tpl := exists (select 1 from public.agreement_templates t where t.status = 'approved' and t.agency_type = coalesce(ag.agency_type, a.agency_type));
      steps := steps || jsonb_build_object('key', 'agreement_issued', 'label', 'Agreement available to the partner',
        'state', case when ag.status in ('ready', 'partner_signed', 'pending_review', 'changes_requested', 'approved_for_countersign', 'countersigned', 'sent', 'completed') then 'done'
                      when ag.status in ('template_missing', 'annexure_missing') or (g.id is not null and (a.agency_type is null or not tpl)) then 'blocked'
                      when g.id is not null then 'current' else 'waiting' end,
        'detail', case when ag.status = 'annexure_missing' then 'Annexure A (commission rates) is missing — attach it in Partner Registrations → Agreement'
                       when a.agency_type is null and g.id is not null then 'Agency type not set — classify the agency as Domestic or International'
                       when (ag.status = 'template_missing' or g.id is not null) and not tpl then 'No approved ' || coalesce(ag.agency_type, a.agency_type, '') || ' agreement template — a Super Admin uploads and approves it'
                       when ag.status = 'not_generated' or (g.id is not null and ag.registration_id is null) then 'Generated when the partner opens the registration'
                       when ag.status is not null then 'Agreement ' || replace(ag.status, '_', ' ') else null end);
      steps := steps || jsonb_build_object('key', 'partner_signed', 'label', 'Partner-signed agreement uploaded',
        'state', case when ag.status in ('pending_review', 'approved_for_countersign', 'countersigned', 'sent', 'completed') then 'done'
                      when ag.status in ('ready', 'partner_signed', 'changes_requested') then 'current' when ag.status = 'rejected' then 'blocked' else 'waiting' end,
        'detail', case when ag.status = 'changes_requested' then 'Changes requested — waiting for a corrected upload'
                       when ag.status = 'ready' then 'Waiting for the partner to download, sign and upload the PDF'
                       when ag.status = 'partner_signed' then 'Uploaded — waiting for the partner to submit the registration' else null end);
      steps := steps || jsonb_build_object('key', 'ssi_review', 'label', 'SSI GLOBAL review',
        'state', case when ag.status in ('approved_for_countersign', 'countersigned', 'sent', 'completed') then 'done' when ag.status = 'pending_review' then 'current'
                      when ag.status = 'rejected' then 'blocked' else 'waiting' end,
        'detail', case when ag.status = 'pending_review' then 'Waiting for a registration manager to review the signed PDF' when ag.status = 'rejected' then 'Agreement rejected' else null end);
      steps := steps || jsonb_build_object('key', 'countersigned', 'label', 'Countersigned by SSI GLOBAL',
        'state', case when ag.countersigned_at is not null then 'done' when ag.status = 'approved_for_countersign' then 'current' else 'waiting' end,
        'detail', case when ag.countersigned_at is not null then 'Countersigned ' || to_char(ag.countersigned_at at time zone public.company_tz(), 'DD Mon YYYY')
                       when ag.status = 'approved_for_countersign' then 'Waiting for an authorised signatory to upload the countersigned PDF' else null end);
      steps := steps || jsonb_build_object('key', 'final_sent', 'label', 'Final agreement sent to the partner',
        'state', case when ag.sent_at is not null and coalesce(ag.email_status, 'accepted') = 'accepted' then 'done'
                      when ag.email_status in ('failed', 'not_configured') then 'blocked' when ag.countersigned_at is not null then 'current' else 'waiting' end,
        'detail', case when ag.email_status = 'failed' then 'Email failed: ' || coalesce(ag.email_detail, 'no detail') || ' — send it again'
                       when ag.email_status = 'not_configured' then 'Email service not configured' when ag.sent_at is not null then 'Sent ' || to_char(ag.sent_at at time zone public.company_tz(), 'DD Mon YYYY') else null end);
    end if;
    steps := steps || jsonb_build_object('key', 'approved', 'label', 'Registration approved',
      'state', case when g.status in ('approved', 'activated') then 'done' when g.status in ('submitted', 'in_review') then 'current' when g.status = 'rejected' then 'blocked' else 'waiting' end,
      'detail', case when g.reviewed_at is not null and g.status in ('approved', 'activated', 'rejected') then initcap(g.status) || ' ' || to_char(g.reviewed_at at time zone public.company_tz(), 'DD Mon YYYY')
                     when g.status in ('submitted', 'in_review') then 'Waiting for administrator review' else null end);
  end if;
  steps := steps || jsonb_build_object('key', 'onboarded', 'label', 'Business onboarded',
    'state', case when a.stage = 'onboarded' then 'done' else 'waiting' end,
    'detail', case when a.stage = 'onboarded' then coalesce(case when historical then 'Historical' else 'Through registration' end, '') else null end);
  steps := steps || jsonb_build_object('key', 'client', 'label', 'In Clients & Branches',
    'state', case when a.partner_id is not null then 'done' when a.stage = 'onboarded' then 'blocked' else 'waiting' end,
    'detail', case when a.partner_id is not null then o.name || case when o.onboarding_source = 'historical' then ' (historical client record)' else '' end
                   when a.stage = 'onboarded' then 'Onboarded but not linked to a client record — an administrator uses "Reconcile to Clients & Branches"' else null end);
  steps := steps || jsonb_build_object('key', 'portal', 'label', 'Partner portal access',
    'state', case when users > 0 and o.portal_enabled then 'done' when a.partner_id is not null then 'current' else 'waiting' end,
    'detail', case when users > 0 and o.portal_enabled then users || ' active login' || case when users = 1 then '' else 's' end
                   when a.partner_id is not null then 'Not activated — separate from business onboarding; only an administrator provisions it' else null end);
  return jsonb_build_object('agency_id', p_id, 'path', case when historical then 'historical' else 'normal' end, 'steps', steps);
end $$;

-- =============================================================== Admin delete: more record types
create or replace function public.deletion_preview(p_kind text, p_ids text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare out jsonb := '[]'; i text; blockers text[]; related jsonb; nm text; ref text; n bigint; r record; kept jsonb;
begin
  if p_kind not in ('provider', 'lead', 'uni_partnership', 'assessment', 'imported_application') then return public.deletion_preview_core(p_kind, p_ids); end if;
  if not public.is_super_admin() then raise exception 'Only a Super Admin can permanently delete records'; end if;
  if coalesce(cardinality(p_ids), 0) = 0 then raise exception 'Select at least one record'; end if;
  if cardinality(p_ids) > 100 then raise exception 'Delete at most 100 records at a time'; end if;
  foreach i in array (select array_agg(distinct x) from unnest(p_ids) x) loop
    blockers := '{}'; related := '{}'; kept := '{}';
    if p_kind = 'provider' then
      select * into r from public.universities where id = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := r.name; ref := r.country;
      select count(*) into n from public.applications where university_id = i;
      if n > 0 then blockers := blockers || format('%s application(s) use this provider — applications are never deleted with a provider.', n); end if;
      select count(*) into n from public.commission_records where university_id = i;
      if n > 0 then blockers := blockers || format('%s commission record(s) point at this provider. Remove them in Commission Management first.', n); end if;
      select count(*) into n from public.assessments a join public.courses c on c.id = a.course_id where c.university_id = i;
      if n > 0 then blockers := blockers || format('%s profile assessment(s) use its courses.', n); end if;
      related := jsonb_build_object('Courses', (select count(*) from public.courses where university_id = i),
                                    'Course intakes', (select count(*) from public.course_intakes ci join public.courses c on c.id = ci.course_id where c.university_id = i));
      kept := jsonb_build_object('University Partnership (unlinked)', (select count(*) from public.university_partnerships where university_id = i),
                                 'Student university choices (unlinked)', (select count(*) from public.student_university_preferences where university_id = i),
                                 'Tasks (unlinked)', (select count(*) from public.tasks where university_id = i));
    elsif p_kind = 'uni_partnership' then
      select * into r from public.university_partnerships where id::text = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := r.institution_name; ref := r.reference;
      if r.university_id is not null then
        blockers := blockers || format('Linked to the Education Provider "%s". Unlink it in the partnership (Edit → Linked Education Provider) or delete the provider first.', (select name from public.universities where id = r.university_id));
      end if;
      related := jsonb_build_object('Activity history', (select count(*) from public.university_partnership_notes where partnership_id = r.id));
      kept := jsonb_build_object('Tasks (unlinked)', (select count(*) from public.tasks where uni_partnership_id = r.id),
                                 'Daily Work Report entries (unchanged)', (select count(*) from public.work_activities where entity_type = 'university' and entity_id = r.id::text));
    elsif p_kind = 'assessment' then
      select * into r from public.assessments where id = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := public.assessment_display_name(i); ref := coalesce(r.reference, 'Eligibility request');
      related := jsonb_build_object('Activity history', (select count(*) from public.assessment_activities where assessment_id = i),
                                    'Documents not yet with an application', (select count(*) from public.application_files where assessment_id = i and application_id is null));
      kept := jsonb_build_object('Student made from it (kept)', case when r.student_id is not null then 1 else 0 end,
                                 'Application made from it (kept)', case when r.application_id is not null then 1 else 0 end,
                                 'Documents already with an application (kept)', (select count(*) from public.application_files where assessment_id = i and application_id is not null),
                                 'Tasks (unlinked)', (select count(*) from public.tasks where assessment_id = i));
    elsif p_kind = 'imported_application' then
      select p.*, s.first_name || ' ' || s.last_name as sname into r from public.student_university_preferences p join public.students s on s.id = p.student_id where p.id::text = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := r.sname || ' — ' || r.university_name; ref := coalesce(r.course_name, 'Imported application');
      if r.application_id is not null then blockers := blockers || 'Linked to a CRM application — delete or keep that application instead.'::text; end if;
      if r.is_primary then blockers := blockers || 'This is the student''s Priority 1 choice — make another choice primary first, or keep it.'::text; end if;
      related := '{}';
      kept := jsonb_build_object('Student (kept)', 1, 'Tracking history (kept)', (select count(*) from public.application_tracking_log where record_id = 'p:' || i));
    else
      select * into r from public.leads where id::text = i;
      if r.id is null then out := out || jsonb_build_object('id', i, 'exists', false, 'eligible', false, 'blockers', jsonb_build_array('Record not found (already deleted?)')); continue; end if;
      nm := coalesce(r.name, r.reference); ref := r.reference;
      related := jsonb_build_object('Lead activity history', (select count(*) from public.lead_activities where lead_id = r.id),
                                    'Lead follow-up tasks', (select count(*) from public.lead_tasks where lead_id = r.id));
      kept := jsonb_build_object('Student created from it (kept)', (select count(*) from public.students where lead_id = r.id),
                                 'Tasks (unlinked)', (select count(*) from public.tasks where lead_id = r.id));
    end if;
    out := out || jsonb_build_object('id', i, 'exists', true, 'name', nm, 'reference', ref, 'type', p_kind, 'related', related, 'kept', kept,
      'affected', 1 + coalesce((select sum(v::bigint) from jsonb_each_text(related) x(k, v)), 0),
      'blockers', to_jsonb(blockers), 'eligible', cardinality(blockers) = 0);
  end loop;
  return jsonb_build_object('kind', p_kind, 'items', out, 'count', jsonb_array_length(out),
    'eligible', (select count(*) from jsonb_array_elements(out) x where (x ->> 'eligible')::boolean),
    'confirm', case when jsonb_array_length(out) = 1 then out -> 0 ->> 'name' else 'DELETE ' || jsonb_array_length(out) end);
end $$;
revoke all on function public.deletion_preview(text, text[]) from public, anon;
grant execute on function public.deletion_preview(text, text[]) to authenticated;

create or replace function public.delete_records(p_kind text, p_ids text[], p_confirm text, p_include_logins boolean default false, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare pv jsonb; it jsonb; done jsonb := '[]'; skipped jsonb := '[]'; i text; me uuid := auth.uid();
begin
  if p_kind not in ('provider', 'lead', 'uni_partnership', 'assessment', 'imported_application') then return public.delete_records_core(p_kind, p_ids, p_confirm, p_include_logins, p_request); end if;
  if not public.is_super_admin() then raise exception 'Only a Super Admin can permanently delete records'; end if;
  if not public.recent_sign_in(12) then
    raise exception 'REAUTH: For your security, sign out and sign in again before permanently deleting records (your last sign-in was more than 12 hours ago).';
  end if;
  if p_request is not null and exists (select 1 from public.audit_log where action = 'record_deleted' and changes ->> 'request' = p_request::text) then
    return jsonb_build_object('repeated', true, 'deleted', (select jsonb_agg(entity_id) from public.audit_log where action = 'record_deleted' and changes ->> 'request' = p_request::text), 'skipped', '[]'::jsonb);
  end if;
  pv := public.deletion_preview(p_kind, p_ids);
  if btrim(coalesce(p_confirm, '')) is distinct from btrim(pv ->> 'confirm') then
    raise exception 'CONFIRM: Type % exactly to confirm.', pv ->> 'confirm';
  end if;
  for it in select * from jsonb_array_elements(pv -> 'items') loop
    i := it ->> 'id';
    if not (it ->> 'eligible')::boolean then
      skipped := skipped || jsonb_build_object('id', i, 'name', it ->> 'name', 'reasons', it -> 'blockers');
      continue;
    end if;
    if p_kind = 'provider' then
      delete from public.universities where id = i;            -- courses and intakes cascade; links are set to null
    elsif p_kind = 'uni_partnership' then
      delete from public.university_partnerships where id::text = i;   -- activity history cascades
    elsif p_kind = 'assessment' then
      -- Documents that already belong to an application stay with it.
      update public.application_files set assessment_id = null where assessment_id = i and application_id is not null;
      delete from public.assessments where id = i;              -- activities and its own documents cascade
    elsif p_kind = 'imported_application' then
      delete from public.student_university_preferences where id::text = i;
    else
      delete from public.leads where id::text = i;             -- activities and lead tasks cascade; students keep lead_id null
    end if;
    insert into public.audit_log (actor_id, actor_role, action, entity, entity_id, partner_id, changes)
    values (me, 'super_admin', 'record_deleted', p_kind, i, null,
            jsonb_build_object('name', it ->> 'name', 'reference', it ->> 'reference', 'related', it -> 'related', 'kept', it -> 'kept', 'request', p_request));
    done := done || jsonb_build_object('id', i, 'name', it ->> 'name');
  end loop;
  return jsonb_build_object('deleted', done, 'skipped', skipped);
end $$;
revoke all on function public.delete_records(text, text[], text, boolean, uuid) from public, anon;
grant execute on function public.delete_records(text, text[], text, boolean, uuid) to authenticated;

