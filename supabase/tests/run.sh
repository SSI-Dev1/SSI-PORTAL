#!/usr/bin/env bash
# Runs the migrations and security tests against a throwaway local PostgreSQL.
# Requires PostgreSQL 15+ binaries (initdb, pg_ctl, psql) on PATH.
set -euo pipefail
# A valid locale for the whole server lifetime (macOS postmaster refuses to start otherwise).
export LC_ALL=C
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
PORT="${PGTEST_PORT:-54329}"
trap 'pg_ctl -D "$DIR" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$DIR"' EXIT

initdb -D "$DIR" -U postgres --auth=trust --locale=C -E UTF8 >/dev/null
pg_ctl -D "$DIR" -o "-p $PORT -k $DIR -c listen_addresses=''" -l "$DIR/log" start >/dev/null
PGOPTIONS="-c client_min_messages=warning" && export PGOPTIONS
PSQL=(psql -h "$DIR" -p "$PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -q)

"${PSQL[@]}" -f tests/00_supabase_stub.sql
"${PSQL[@]}" -f migrations/0001_crm_auth_and_rls.sql
"${PSQL[@]}" -f migrations/0002_security_hardening.sql
"${PSQL[@]}" -f migrations/0003_remove_mfa_requirement.sql
"${PSQL[@]}" -f migrations/0004_account_management.sql
"${PSQL[@]}" -f migrations/0005_realtime_notifications.sql
"${PSQL[@]}" -f migrations/0006_realtime_catalogue.sql
"${PSQL[@]}" -f migrations/0007_course_catalogue.sql
"${PSQL[@]}" -f migrations/0008_import_oxford_direct_fy27.sql
"${PSQL[@]}" -f migrations/0009_application_duplicates.sql
"${PSQL[@]}" -f migrations/0010_course_source_fields.sql
"${PSQL[@]}" -f migrations/0011_import_course_finder_uea.sql
"${PSQL[@]}" -f migrations/0012_hr_foundation.sql
"${PSQL[@]}" -f migrations/0013_attendance.sql
"${PSQL[@]}" -f migrations/0014_leave.sql
"${PSQL[@]}" -f migrations/0015_daily_reports.sql
"${PSQL[@]}" -f migrations/0016_attendance_parity.sql
"${PSQL[@]}" -f migrations/0017_work_activities.sql
"${PSQL[@]}" -f migrations/0018_application_chat.sql
"${PSQL[@]}" -f migrations/0019_advanced_course_search.sql
"${PSQL[@]}" -f migrations/0020_application_chat_all_portals.sql
"${PSQL[@]}" -f migrations/0021_attendance_auto_close.sql
"${PSQL[@]}" -f migrations/0022_partner_team.sql
"${PSQL[@]}" -f migrations/0023_half_day_leave_lop.sql
"${PSQL[@]}" -f migrations/0024_account_credentials.sql
"${PSQL[@]}" -f migrations/0025_hr_org_structure.sql
"${PSQL[@]}" -f migrations/0026_hr_leave_record_workforce_calendar.sql
"${PSQL[@]}" -f migrations/0027_hr_work_assets_documents.sql
"${PSQL[@]}" -f migrations/0028_employee_self_service.sql
"${PSQL[@]}" -f migrations/0029_commission_management.sql
"${PSQL[@]}" -f migrations/0030_partner_registration.sql
"${PSQL[@]}" -f migrations/0031_commission_partner_view_bulk.sql
"${PSQL[@]}" -f migrations/0032_partner_commission_preview.sql
"${PSQL[@]}" -f migrations/0033_partner_first_login.sql
"${PSQL[@]}" -f migrations/0034_agency_outreach.sql
"${PSQL[@]}" -f migrations/0035_agency_import.sql
"${PSQL[@]}" -f migrations/0036_partnership_settings_fix.sql
"${PSQL[@]}" -f migrations/0037_hide_commission_tiers.sql
"${PSQL[@]}" -f migrations/0038_proposal_custom_items.sql
"${PSQL[@]}" -f migrations/0039_linkedin_outreach_onboarding.sql
"${PSQL[@]}" -f migrations/0040_agency_officer_contact_directory.sql
"${PSQL[@]}" -f migrations/0041_linkedin_profile_conversion.sql
"${PSQL[@]}" -f migrations/0042_historical_onboarding.sql
"${PSQL[@]}" -f migrations/0043_agency_type.sql
"${PSQL[@]}" -f migrations/0044_partnership_reporting.sql
"${PSQL[@]}" -f migrations/0045_sub_officer_attribution.sql
"${PSQL[@]}" -f migrations/0046_linkedin_pending_fix.sql
"${PSQL[@]}" -f migrations/0047_partner_success.sql
"${PSQL[@]}" -f migrations/0048_linkedin_reporting.sql
"${PSQL[@]}" -f migrations/0049_reset_clears_temp_password.sql
"${PSQL[@]}" -f migrations/0050_linkedin_match_and_rls_speed.sql
"${PSQL[@]}" -f migrations/0051_officer_add_partner.sql
"${PSQL[@]}" -f migrations/0052_work_report_automation.sql
"${PSQL[@]}" -f migrations/0053_permanent_deletion.sql
"${PSQL[@]}" -f migrations/0054_registration_agreements.sql
"${PSQL[@]}" -f migrations/0055_report_snapshots_historical_onboarding.sql
"${PSQL[@]}" -f migrations/0056_lead_management.sql
"${PSQL[@]}" -f migrations/0057_user_preferences.sql
"${PSQL[@]}" -f migrations/0058_assignment_delete_tasks.sql
"${PSQL[@]}" -f migrations/0059_record_tasks_escalation.sql
"${PSQL[@]}" -f migrations/0060_client_reconciliation.sql
"${PSQL[@]}" -f migrations/0061_student_import.sql
"${PSQL[@]}" -f migrations/0062_historical_verify.sql
"${PSQL[@]}" -f migrations/0063_normal_onboarding.sql
"${PSQL[@]}" -f migrations/0064_onboarded_client_sync.sql
"${PSQL[@]}" -f migrations/0065_historical_onboarding_mou.sql
"${PSQL[@]}" -f migrations/0066_students_view.sql
"${PSQL[@]}" -f migrations/0067_po_students_global_assign.sql
"${PSQL[@]}" -f migrations/0068_onboarding_portal_commission.sql
"${PSQL[@]}" -f migrations/0069_standard_onboarding_signing.sql
"${PSQL[@]}" -f migrations/0070_students_applications_dashboard.sql
"${PSQL[@]}" -f migrations/0071_application_messaging_files.sql
"${PSQL[@]}" -f migrations/0072_onboarding_approval_assignment.sql
"${PSQL[@]}" -f migrations/0073_providers_leads_universities.sql
"${PSQL[@]}" -f migrations/0074_profile_assessment.sql
"${PSQL[@]}" -f migrations/0075_mou_master_template_delete.sql
"${PSQL[@]}" -f migrations/0076_application_threads_activity.sql
"${PSQL[@]}" -f migrations/0077_log_activity_stage_a.sql
"${PSQL[@]}" -f migrations/0078_application_report_feeds.sql
"${PSQL[@]}" -f migrations/0079_hierarchy_tasks.sql
"${PSQL[@]}" -f migrations/0080_org_countersignature.sql
"${PSQL[@]}" -f migrations/0081_student_filters.sql
"${PSQL[@]}" -f migrations/0082_guided_application_workflow.sql
"${PSQL[@]}" -f migrations/0083_breakdown_filters.sql
"${PSQL[@]}" -f migrations/0084_report_figure_details.sql
"${PSQL[@]}" -f migrations/0085_report_figure_links.sql
"${PSQL[@]}" -f migrations/0086_catalogue_version.sql
"${PSQL[@]}" -f migrations/0087_filter_options_speed.sql
"${PSQL[@]}" -f migrations/0088_registrations_students_escalation_universities.sql
"${PSQL[@]}" -f migrations/0089_role_matrix_leave_config_timeline.sql
"${PSQL[@]}" -f migrations/0090_application_entry_aggregator.sql
"${PSQL[@]}" -f migrations/0091_fast_employee_visibility.sql
"${PSQL[@]}" -f migrations/0092_partnership_officer_report.sql
"${PSQL[@]}" -f migrations/0093_student_agency_list.sql
"${PSQL[@]}" -f migrations/0094_client_delete_and_internal_records.sql
"${PSQL[@]}" -f migrations/0095_registration_delete_after_client.sql
"${PSQL[@]}" -f migrations/0096_team_report_figures.sql
"${PSQL[@]}" -f migrations/0097_sub_officer_clients_any_stage.sql
"${PSQL[@]}" -f seed.sql
"${PSQL[@]}" -f tests/10_rls_tests.sql
"${PSQL[@]}" -f tests/20_account_tests.sql
"${PSQL[@]}" -f tests/30_realtime_tests.sql
"${PSQL[@]}" -f tests/40_catalogue_tests.sql
"${PSQL[@]}" -f tests/50_application_tests.sql
"${PSQL[@]}" -f tests/60_course_source_tests.sql
"${PSQL[@]}" -f tests/70_hr_tests.sql
"${PSQL[@]}" -f tests/80_attendance_parity_tests.sql
"${PSQL[@]}" -f tests/90_work_activity_tests.sql
"${PSQL[@]}" -f tests/95_application_chat_tests.sql
"${PSQL[@]}" -f tests/96_course_search_tests.sql
"${PSQL[@]}" -f tests/97_application_chat_portals_tests.sql
"${PSQL[@]}" -f tests/98_attendance_auto_close_tests.sql
"${PSQL[@]}" -f tests/99_partner_team_tests.sql
"${PSQL[@]}" -f tests/100_half_day_leave_tests.sql
"${PSQL[@]}" -f tests/110_account_credentials_tests.sql
"${PSQL[@]}" -f tests/120_hr_org_structure_tests.sql
"${PSQL[@]}" -f tests/130_hr_leave_record_calendar_tests.sql
"${PSQL[@]}" -f tests/140_hr_work_assets_documents_tests.sql
"${PSQL[@]}" -f tests/150_employee_self_service_tests.sql
"${PSQL[@]}" -f tests/160_commission_tests.sql
"${PSQL[@]}" -f tests/170_partner_registration_tests.sql
"${PSQL[@]}" -f tests/180_commission_bulk_tests.sql
"${PSQL[@]}" -f tests/190_commission_tab_tests.sql
"${PSQL[@]}" -f tests/200_partner_first_login_tests.sql
"${PSQL[@]}" -f tests/210_agency_outreach_tests.sql
"${PSQL[@]}" -f tests/220_agency_import_tests.sql
"${PSQL[@]}" -f tests/230_safe_update_tests.sql
"${PSQL[@]}" -f tests/240_hide_tier_tests.sql
"${PSQL[@]}" -f tests/250_proposal_custom_items_tests.sql
"${PSQL[@]}" -f tests/260_linkedin_onboarding_tests.sql
"${PSQL[@]}" -f tests/270_agency_officer_contact_directory_tests.sql
"${PSQL[@]}" -f tests/280_linkedin_profile_conversion_tests.sql
"${PSQL[@]}" -f tests/290_historical_onboarding_tests.sql
"${PSQL[@]}" -f tests/300_agency_type_tests.sql
"${PSQL[@]}" -f tests/310_partnership_reporting_tests.sql
"${PSQL[@]}" -f tests/320_sub_officer_tests.sql
"${PSQL[@]}" -f tests/330_linkedin_pending_tests.sql
"${PSQL[@]}" -f tests/340_partner_success_tests.sql
"${PSQL[@]}" -f tests/350_linkedin_reporting_tests.sql
"${PSQL[@]}" -f tests/360_rls_speed_tests.sql
"${PSQL[@]}" -f tests/370_officer_add_partner_tests.sql
"${PSQL[@]}" -f tests/380_permanent_deletion_tests.sql
"${PSQL[@]}" -f tests/390_registration_agreement_tests.sql
"${PSQL[@]}" -f tests/400_historical_onboarding_tests.sql
"${PSQL[@]}" -f tests/410_lead_management_tests.sql
"${PSQL[@]}" -f tests/420_user_preferences_tests.sql
"${PSQL[@]}" -f tests/430_assignment_delete_tasks_tests.sql
"${PSQL[@]}" -f tests/440_record_tasks_escalation_tests.sql
"${PSQL[@]}" -f tests/450_client_reconciliation_tests.sql
"${PSQL[@]}" -f tests/460_student_import_tests.sql
"${PSQL[@]}" -f tests/470_historical_verify_tests.sql
"${PSQL[@]}" -f tests/480_normal_onboarding_tests.sql
"${PSQL[@]}" -f tests/490_onboarded_client_sync_tests.sql
"${PSQL[@]}" -f tests/500_historical_mou_tests.sql
"${PSQL[@]}" -f tests/510_students_view_tests.sql
"${PSQL[@]}" -f tests/520_global_assign_tests.sql
"${PSQL[@]}" -f tests/530_onboarding_portal_tests.sql
"${PSQL[@]}" -f tests/540_standard_onboarding_tests.sql
"${PSQL[@]}" -f tests/550_students_apps_dashboard_tests.sql
"${PSQL[@]}" -f tests/560_application_messaging_files_tests.sql
"${PSQL[@]}" -f tests/570_onboarding_approval_assignment_tests.sql
"${PSQL[@]}" -f tests/580_providers_leads_universities_tests.sql
"${PSQL[@]}" -f tests/590_profile_assessment_tests.sql
"${PSQL[@]}" -f tests/600_mou_master_template_delete_tests.sql
"${PSQL[@]}" -f tests/610_application_threads_activity_tests.sql
"${PSQL[@]}" -f tests/620_log_activity_stage_a_tests.sql
"${PSQL[@]}" -f tests/630_application_report_feeds_tests.sql
"${PSQL[@]}" -f tests/640_hierarchy_tasks_tests.sql
"${PSQL[@]}" -f tests/650_org_countersignature_tests.sql
"${PSQL[@]}" -f tests/660_student_filters_tests.sql
"${PSQL[@]}" -f tests/670_guided_workflow_tests.sql
"${PSQL[@]}" -f tests/680_student_application_counts_tests.sql
"${PSQL[@]}" -f tests/690_breakdown_filters_tests.sql
"${PSQL[@]}" -f tests/700_report_figure_details_tests.sql
"${PSQL[@]}" -f tests/710_report_figure_links_tests.sql
"${PSQL[@]}" -f tests/720_catalogue_version_tests.sql
"${PSQL[@]}" -f tests/730_filter_options_speed_tests.sql
"${PSQL[@]}" -f tests/740_registrations_students_escalation_universities_tests.sql
"${PSQL[@]}" -f tests/750_role_matrix_leave_config_timeline_tests.sql
"${PSQL[@]}" -f tests/760_application_entry_aggregator_tests.sql
"${PSQL[@]}" -f tests/770_fast_employee_visibility_tests.sql
"${PSQL[@]}" -f tests/780_partnership_officer_report_tests.sql
"${PSQL[@]}" -f tests/790_student_agency_list_tests.sql
"${PSQL[@]}" -f tests/800_client_delete_internal_records_tests.sql
"${PSQL[@]}" -f tests/810_registration_delete_after_client_tests.sql
"${PSQL[@]}" -f tests/820_team_report_figures_tests.sql
"${PSQL[@]}" -f tests/830_sub_officer_clients_tests.sql
# Optional: an extra local-only SQL file (e.g. a real-data import check that is never committed).
if [ -n "${EXTRA_SQL:-}" ]; then "${PSQL[@]}" -f "$EXTRA_SQL"; fi
# Optional: dump the imported CourseFinder records for scripts/verify-coursefinder.py.
if [ -n "${CATALOGUE_DUMP:-}" ]; then
  "${PSQL[@]}" -At -c "select jsonb_build_object(
      'university', (select to_jsonb(u) from public.universities u where name = 'University of East Anglia'),
      'courses', (select jsonb_agg(to_jsonb(c) || jsonb_build_object('intake_rows',
          (select coalesce(jsonb_agg(jsonb_build_object('month', i.intake_month, 'year', i.intake_year, 'deadline', i.application_deadline, 'notes', i.notes, 'status', i.status) order by i.intake_year, i.intake_month), '[]')
           from public.course_intakes i where i.course_id = c.id)))
        from public.courses c join public.universities u on u.id = c.university_id where u.name = 'University of East Anglia'))" > "$CATALOGUE_DUMP"
fi
