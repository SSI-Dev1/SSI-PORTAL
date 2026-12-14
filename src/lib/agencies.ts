// Agency outreach (0034): prospects, their activity, proposals and MOUs. Everything is read
// through RLS (an officer sees the agencies assigned to them or that they created; registration
// managers see all) and written only through the database functions / agency-proposal function.
import { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react';
import { supabase } from '../auth/auth';
import { hasCached, trackRefresh, useCached } from './pageCache';
import { serverMessage } from '../data/hr';
import { canManageRegistrations } from '../auth/roles';
import type { Session } from '../data/types';

export type ContactStatus = 'unknown' | 'not_connected' | 'connected';
export type Stage = 'new_prospect' | 'follow_up_required' | 'discussion' | 'proposal_sent' | 'proposal_confirmed' | 'mou_sent' | 'registration_pending'
  | 'registration_submitted' | 'under_review' | 'approved' | 'onboarded' | 'inactive' | 'closed';
export type ProposalStatus = 'draft' | 'pending_approval' | 'sending' | 'sent' | 'delivery_failed' | 'awaiting_confirmation' | 'confirmed' | 'declined'
  | 'expired' | 'superseded' | 'cancelled';
type Tone = 'slate' | 'blue' | 'amber' | 'green' | 'red' | 'violet' | 'orange' | 'navy';

export interface Agency {
  id: string; reference: string; company_name: string | null; contact_name: string | null; phone: string | null; email: string | null; country: string | null;
  notes: string | null; contact_status: ContactStatus; contact_changed_by: string | null; contact_changed_at: string | null; first_connected_at: string | null;
  stage: Stage; stage_changed_at: string | null; assigned_officer: string | null; last_contact_at: string | null; next_follow_up: string | null;
  selected_tier: string | null; registration_id: string | null; partner_id: string | null; created_by: string | null; created_at: string; updated_at: string;
  first_contact_at?: string | null; source?: 'manual' | 'import' | 'linkedin'; import_id?: string | null; source_row?: number | null; source_status?: string | null;
  source_values?: Record<string, unknown> | null; historical_onboarded?: boolean; needs_reconciliation?: boolean; reconciliation_note?: string | null;
  /** 0055: historical onboarding review. */
  onboarding_type?: 'normal' | 'historical' | null; historical_status?: 'requested' | 'approved' | 'flagged' | 'declined' | null; historical_request_note?: string | null;
  historical_reason?: string | null; historical_reviewed_at?: string | null; historical_original_date?: string | null; historical_evidence?: string | null;
  agency_type?: AgencyType | null; agency_type_changed_by?: string | null; agency_type_changed_at?: string | null;
  sub_officer?: string | null; sub_officer_since?: string | null;
}

// ------------------------------------------------------------------ Agency Type (0043)
/** Domestic / International, chosen by a user; NULL in the database = Not Classified (never inferred). */
export type AgencyType = 'domestic' | 'international';
export type AgencyTypeFilter = '' | AgencyType | 'unclassified';
export const AGENCY_TYPE: Record<AgencyType | 'unclassified', { label: string; tone: Tone }> = {
  domestic: { label: 'Domestic', tone: 'navy' }, international: { label: 'International', tone: 'orange' }, unclassified: { label: 'Not Classified', tone: 'slate' },
};
export const TYPE_FILTERS: { value: AgencyTypeFilter; label: string }[] = [
  { value: '', label: 'All types' }, { value: 'domestic', label: 'Domestic' }, { value: 'international', label: 'International' }, { value: 'unclassified', label: 'Not Classified' },
];
export const typeKey = (t: string | null | undefined): AgencyType | 'unclassified' => (t === 'domestic' || t === 'international' ? t : 'unclassified');
/** Same rule as partnership_onboarding_summary(p_type): '' = every agency. */
export const matchesType = (t: string | null | undefined, f: AgencyTypeFilter) => !f || typeKey(t) === f;
export interface ProposalUniversity {
  record_id: string; university: string; country: string; study_level: string | null; variant: string | null; intake: string | null;
  commission_kind: 'percent' | 'amount'; commission_value: number | string; currency: string | null; conditions: string | null;
}
export interface Proposal {
  id: string; reference: string; prospect_id: string; status: ProposalStatus; company_name: string; recipient_name: string; recipient_email: string; country: string;
  arrangement: { kind: 'tier' | 'custom'; tier_id?: string; tier_label: string; universities: ProposalUniversity[] };
  terms_title: string; terms_body: string; message: string | null; expires_at: string | null; created_by: string | null; created_at: string;
  approved_by: string | null; approved_at: string | null; sent_by: string | null; sent_at: string | null; email_status: 'not_sent' | 'accepted' | 'delivered' | 'failed';
  email_detail: string | null; first_viewed_at: string | null; confirmed_at: string | null; confirmed_name: string | null; declined_at: string | null;
  decline_reason: string | null; updated_at: string;
}
export interface AgencyActivity { id: number; prospect_id: string; kind: string; note: string | null; detail: Record<string, unknown>; actor: string | null; at: string }
export interface Mou { id: string; prospect_id: string; reference: string | null; sent_on: string; sent_by: string | null; status: 'sent' | 'signed' | 'cancelled'; signed_on: string | null; note: string | null }
export interface Terms { id: number; title: string; body: string; active: boolean; created_at: string }
export interface Registration { id: string; reference: string; status: string; link_status: string; submitted_at: string | null; activated_at: string | null }

export const CONTACT: Record<ContactStatus, { label: string; tone: Tone }> = {
  unknown: { label: 'Not recorded', tone: 'slate' }, not_connected: { label: 'Not connected', tone: 'amber' }, connected: { label: 'Connected', tone: 'green' },
};
export const STAGE: Record<Stage, { label: string; tone: Tone }> = {
  new_prospect: { label: 'New prospect', tone: 'slate' }, follow_up_required: { label: 'Follow-up required', tone: 'amber' },
  discussion: { label: 'Discussion in progress', tone: 'blue' }, proposal_sent: { label: 'Proposal sent', tone: 'orange' },
  proposal_confirmed: { label: 'Proposal confirmed', tone: 'violet' }, mou_sent: { label: 'MOU sent', tone: 'violet' },
  registration_pending: { label: 'Registration pending', tone: 'amber' }, registration_submitted: { label: 'Registration submitted', tone: 'orange' },
  under_review: { label: 'Under admin review', tone: 'violet' }, approved: { label: 'Approved', tone: 'green' }, onboarded: { label: 'Onboarded', tone: 'navy' },
  inactive: { label: 'Inactive', tone: 'slate' }, closed: { label: 'Closed / Rejected', tone: 'red' },
};
export const STAGE_ORDER = Object.keys(STAGE) as Stage[];
/** Stages a person may set; the rest follow the proposal, MOU and registration events. */
export const MANUAL_STAGES: Stage[] = ['new_prospect', 'follow_up_required', 'discussion', 'inactive', 'closed'];
export const PROPOSAL: Record<ProposalStatus, { label: string; tone: Tone }> = {
  draft: { label: 'Draft', tone: 'slate' }, pending_approval: { label: 'Needs commission approval', tone: 'amber' }, sending: { label: 'Sending', tone: 'blue' },
  sent: { label: 'Sent', tone: 'blue' }, delivery_failed: { label: 'Delivery failed', tone: 'red' }, awaiting_confirmation: { label: 'Awaiting confirmation', tone: 'orange' },
  confirmed: { label: 'Confirmed', tone: 'green' }, declined: { label: 'Declined', tone: 'red' }, expired: { label: 'Expired', tone: 'slate' },
  superseded: { label: 'Superseded', tone: 'slate' }, cancelled: { label: 'Cancelled', tone: 'slate' },
};
export const EMAIL: Record<Proposal['email_status'], string> = {
  not_sent: 'Not sent', accepted: 'Accepted by the email service (delivery not yet confirmed)', delivered: 'Delivered', failed: 'Delivery failed',
};
export const REGISTRATION: Record<string, { label: string; tone: Tone }> = {
  link_generated: { label: 'Link sent', tone: 'slate' }, in_progress: { label: 'Filling in', tone: 'blue' }, submitted: { label: 'Submitted', tone: 'orange' },
  in_review: { label: 'Under review', tone: 'violet' }, changes_requested: { label: 'Changes requested', tone: 'amber' }, approved: { label: 'Approved', tone: 'green' },
  rejected: { label: 'Rejected', tone: 'red' }, activated: { label: 'Activated', tone: 'navy' },
};
export const ACTIVITY: Record<string, string> = {
  created: 'Agency added', edited: 'Details edited', contact_status: 'Contact status changed', stage: 'Stage changed', call: 'Call done',
  agency_type: 'Agency Type set', sub_officer_changed: 'Sub Officer changed', schedule_meeting: 'Meeting scheduled', visit: 'Partner visited', task_cancelled: 'Follow-up / meeting cancelled', meeting: 'Meeting recorded', follow_up_done: 'Follow-up completed', follow_up: 'Follow-up scheduled', note: 'Note added',
  proposal_prepared: 'Proposal prepared', proposal_needs_approval: 'Proposal waiting for commission approval', proposal_approved: 'Custom commission approved',
  proposal_rejected: 'Custom commission rejected', proposal_sent: 'Proposal emailed', proposal_failed: 'Proposal email failed', proposal_cancelled: 'Proposal cancelled',
  proposal_confirmed: 'Proposal confirmed by the agency', proposal_declined: 'Proposal declined by the agency', proposal_expired: 'Proposal expired',
  mou_sent: 'MOU sent', mou_signed: 'MOU signed', mou_cancelled: 'MOU cancelled', registration_link: 'Registration link issued',
  registration_submitted: 'Registration submitted', registration_resubmitted: 'Registration corrected', registration_in_review: 'Registration under review',
  registration_changes_requested: 'Registration changes requested', registration_approved: 'Registration approved', registration_rejected: 'Registration rejected',
  registration_activated: 'Partner account activated', registration_in_progress: 'Agency started the registration form',
  contact_attempt: 'Contact attempt', imported: 'Imported from a spreadsheet', converted_from_linkedin: 'Moved from LinkedIn Outreach',
  linked_from_linkedin: 'LinkedIn prospect linked to this agency', historical_requested: 'Historical onboarding review requested',
  historical_approved: 'Historical onboarding approved by an administrator', historical_flagged: 'Historical onboarding flagged for verification',
  historical_declined: 'Historical onboarding declined', linkedin_unlinked: 'LinkedIn contact moved to its own agency', partner_created: 'Partner added', mou_email_accepted: 'MOU emailed', mou_email_failed: 'MOU email failed',
  mou_email_not_configured: 'MOU not emailed — no MOU published', registration_email_accepted: 'Registration form emailed',
  registration_email_failed: 'Registration email failed', reconciled: 'Reconciled by an administrator', assigned: 'Officer assigned',
  reactivated: 'Reopened', officer_changed: 'Officer changed', contact_status_corrected: 'Contact status corrected by an administrator',
};
/** Stage label, marking onboarded agencies that have no verified partner account. */
export const stageLabel = (a: Agency) => (a.stage === 'onboarded' && !a.partner_id ? 'Onboarded (historical)' : STAGE[a.stage].label);

export const agencyName = (a: Pick<Agency, 'company_name' | 'contact_name' | 'phone' | 'reference'>) => a.company_name || a.contact_name || a.phone || a.reference;
export const isOpenFollowUp = (a: Agency) => !!a.next_follow_up && !['onboarded', 'closed', 'inactive'].includes(a.stage);
export const today = () => new Date(Date.now() + 5.5 * 3_600_000).toISOString().slice(0, 10);   // company day (IST)

/** Partnership Officer workspace: outreach permission, but no student / application work. */
export function partnershipFocused(s: Session | null) {
  return !!s && s.role !== 'client' && s.userRole !== 'super_admin' && s.permissions.includes('agency_outreach')
    && !s.permissions.includes('students') && !s.permissions.includes('applications');
}
export const agencyAccess = (s: Session | null) => !!s && s.role !== 'client' && (s.userRole === 'super_admin' || canManageRegistrations(s) || s.permissions.includes('agency_outreach'));
export const agencyManager = (s: Session | null) => !!s && s.role !== 'client' && (s.userRole === 'super_admin' || canManageRegistrations(s));

export async function rpc<T = unknown>(fn: string, args: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; error: string }> {
  if (!supabase) return { ok: false, error: 'Not configured' };
  const { data, error } = await supabase.rpc(fn, args);
  if (error && /schema cache|does not exist/i.test(error.message)) return { ok: false, error: 'Agencies are not set up on the server yet (run migration 0034).' };
  return error ? { ok: false, error: serverMessage(error).replace(/^MISSING:\s*/, '') } : { ok: true, data: data as T };
}

/** Sends through the agency-proposal function; the browser never sees the link token. */
export async function sendProposal(proposalId: string): Promise<{ ok: boolean; message: string }> {
  if (!supabase) return { ok: false, message: 'Not configured' };
  const { data, error } = await supabase.functions.invoke('agency-proposal', { body: { action: 'send', proposalId } });
  if (error) {
    let msg = 'The proposal could not be sent. Please try again.';
    try {
      const body = (await (error as { context?: Response }).context?.json()) as { error?: string; code?: string } | undefined;
      msg = body?.code === 'NOT_FOUND' ? 'The proposal email service is not set up on the server yet (agency-proposal function). Ask your administrator to deploy it.' : body?.error ?? msg;
    } catch { /* keep default */ }
    return { ok: false, message: msg };
  }
  return { ok: !!(data as { ok?: boolean })?.ok, message: 'Proposal emailed. It is waiting for the agency to confirm.' };
}

export interface AgencyData { agencies: Agency[]; proposals: Proposal[]; mous: Mou[]; activities: AgencyActivity[]; registrations: Registration[];
  /** Harness only: sample commission options and terms for the proposal form. */
  demoOptions?: unknown[]; demoTerms?: Terms | null; demoLinkedIn?: LinkedInProspect[] }

/** Sample data for the dev harness (#/ui/hr/agencies); never used in the app itself. */
export const AgencyDemo = createContext<AgencyData | null>(null);

const PROPOSAL_COLUMNS = 'id, reference, prospect_id, status, company_name, recipient_name, recipient_email, country, arrangement, terms_title, terms_body, message, expires_at, created_by, created_at, approved_by, approved_at, sent_by, sent_at, email_status, email_detail, first_viewed_at, confirmed_at, confirmed_name, declined_at, decline_reason, updated_at';
type AgencyTable = 'agency_prospects' | 'agency_proposals' | 'agency_mous' | 'agency_activities';
const AGENCY_TABLES: AgencyTable[] = ['agency_prospects', 'agency_proposals', 'agency_mous', 'agency_activities'];
const AGENCY_LOAD_TIMEOUT_MS = 20_000;
const emptyAgencyData = (): AgencyData => ({ agencies: [], proposals: [], mous: [], activities: [], registrations: [] });

/** All agency data the signed-in user may see, kept live through realtime. */
export function useAgencyData(enabled = true) {
  const demo = useContext(AgencyDemo);
  // Page cache: re-opening Agencies shows the last data at once and refreshes quietly.
  const ck = demo || !enabled ? null : 'agencies:data';
  const [data, setData] = useCached<AgencyData | null>(ck, demo);
  const [error, setError] = useState<string | null>(null);
  const dataRef = useRef<AgencyData | null>(demo);
  dataRef.current = data;
  /** Loads the given tables (all by default). A realtime change reloads only its own table. */
  const load = useCallback(async (only?: AgencyTable[]) => {
    if (demo) { setData(demo); return; }
    if (!supabase || !enabled) { setData(emptyAgencyData()); return; }
    const sb = supabase;
    const tables = only?.length && dataRef.current ? only : AGENCY_TABLES;
    const query = (t: AgencyTable) => {
      if (t === 'agency_prospects') return sb.from(t).select('*').order('updated_at', { ascending: false }).limit(5000);
      if (t === 'agency_proposals') return sb.from(t).select(PROPOSAL_COLUMNS).order('created_at', { ascending: false }).limit(5000);
      if (t === 'agency_mous') return sb.from(t).select('*').order('sent_on', { ascending: false }).limit(5000);
      return sb.from(t).select('*').order('at', { ascending: false }).limit(300);
    };
    let res: { data: unknown; error: { message: string } | null }[];
    try {
      res = await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error('timeout')), AGENCY_LOAD_TIMEOUT_MS);
        Promise.all(tables.map((t) => query(t))).then((v) => { clearTimeout(timer); resolve(v as typeof res); }, (e) => { clearTimeout(timer); reject(e); });
      });
    } catch (e) {
      // Network failure or timeout: keep what is on screen, stop the spinner, offer a retry.
      setError((e as Error)?.message === 'timeout' ? 'Agencies took too long to load. Check your connection and try again.' : 'Agencies could not be loaded. Check your connection and try again.');
      setData((d) => d ?? emptyAgencyData());
      return;
    }
    const byTable = new Map(tables.map((t, i) => [t, res[i]]));
    const failed = res.find((r) => r.error);
    if (failed?.error) {
      const pe = byTable.get('agency_prospects')?.error;
      setError(pe && /agency_prospects/.test(pe.message) ? 'Run migration 0034 to enable Agencies.' : 'Agencies could not be loaded. Please try again.');
      setData((d) => d ?? emptyAgencyData());
      return;
    }
    const prev = dataRef.current ?? emptyAgencyData();
    const agencies = byTable.has('agency_prospects') ? ((byTable.get('agency_prospects')!.data ?? []) as Agency[]) : prev.agencies;
    let registrations = prev.registrations;
    if (byTable.has('agency_prospects')) {
      const regIds = agencies.map((x) => x.registration_id).filter(Boolean) as string[];
      // Registrations are readable only by registration managers; officers see the stage instead.
      const r = regIds.length ? await sb.from('partner_registrations').select('id, reference, status, link_status, submitted_at, activated_at').in('id', regIds) : { data: [] };
      registrations = (r.data ?? []) as Registration[];
    }
    setError(null);
    setData({
      agencies,
      proposals: byTable.has('agency_proposals') ? ((byTable.get('agency_proposals')!.data ?? []) as Proposal[]) : prev.proposals,
      mous: byTable.has('agency_mous') ? ((byTable.get('agency_mous')!.data ?? []) as Mou[]) : prev.mous,
      activities: byTable.has('agency_activities') ? ((byTable.get('agency_activities')!.data ?? []) as AgencyActivity[]) : prev.activities,
      registrations,
    });
  }, [enabled, demo, setData]);
  useEffect(() => {
    void (hasCached(ck) ? trackRefresh(load()) : load());
    if (!supabase || !enabled || demo) return;
    const sb = supabase;
    let t: ReturnType<typeof setTimeout> | undefined;
    const pending = new Set<AgencyTable>();
    const soon = (table?: AgencyTable) => {
      if (table) pending.add(table); else AGENCY_TABLES.forEach((x) => pending.add(x));
      clearTimeout(t);
      t = setTimeout(() => { const only = [...pending]; pending.clear(); void load(only); }, 250);
    };
    const ch = sb.channel(`agencies-${Math.random().toString(36).slice(2, 8)}`);
    for (const table of AGENCY_TABLES) ch.on('postgres_changes', { event: '*', schema: 'public', table }, () => soon(table));
    ch.subscribe();
    // Back after a while: reconcile anything missed. A quick tab switch downloads nothing.
    let hiddenAt = 0;
    const onFocus = () => {
      if (document.visibilityState === 'hidden') { hiddenAt = Date.now(); return; }
      if (hiddenAt && Date.now() - hiddenAt >= 60_000) soon();
      hiddenAt = 0;
    };
    document.addEventListener('visibilitychange', onFocus);
    return () => { clearTimeout(t); document.removeEventListener('visibilitychange', onFocus); void sb.removeChannel(ch); };
  }, [load, enabled, demo]);
  const reload = useCallback(() => load(), [load]);
  return { data, error, reload };
}

export const latestProposal = (proposals: Proposal[], agencyId: string) => proposals.find((p) => p.prospect_id === agencyId) ?? null;
export const fmtDate = (d: string | null | undefined) => (d ? new Date(d.length === 10 ? `${d}T00:00:00` : d).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' }) : '—');
export const fmtWhen = (d: string | null | undefined) => (d ? new Date(d).toLocaleString('en-GB', { dateStyle: 'medium', timeStyle: 'short' }) : '—');

/** Filters used by the dashboard cards and the list. */
export type AgencyFilter = 'all' | 'connected' | 'not_connected' | 'unknown' | 'new_added' | 'reconcile' | 'new_contacted' | 'proposal_sent' | 'proposal_confirmed' | 'mou_sent' | 'onboarded' | 'inactive'
  | 'closed' | 'follow_up' | 'registration_pending' | 'historical_requests' | 'historical_candidates';
export const FILTERS: { value: AgencyFilter; label: string }[] = [
  { value: 'all', label: 'All agencies' }, { value: 'connected', label: 'Connected' }, { value: 'not_connected', label: 'Not connected' },
  { value: 'unknown', label: 'Contact not recorded' }, { value: 'new_added', label: 'Added this month' },
  { value: 'new_contacted', label: 'Contacted this month' }, { value: 'follow_up', label: 'Follow-up required' },
  { value: 'proposal_sent', label: 'Proposal sent' }, { value: 'proposal_confirmed', label: 'Proposal confirmed' }, { value: 'mou_sent', label: 'MOU sent' },
  { value: 'registration_pending', label: 'Registration in progress' }, { value: 'onboarded', label: 'Onboarded' }, { value: 'inactive', label: 'Inactive' },
  { value: 'closed', label: 'Closed' }, { value: 'reconcile', label: 'Needs reconciliation' },
  { value: 'historical_requests', label: 'Historical onboarding requests' }, { value: 'historical_candidates', label: 'Possible historical onboarding' },
];
const inMonth = (d: string | null | undefined, month: string) => !!d && new Date(new Date(d).getTime() + 5.5 * 3_600_000).toISOString().slice(0, 7) === month;
export function matchesFilter(a: Agency, f: AgencyFilter, d: AgencyData): boolean {
  const month = today().slice(0, 7);
  switch (f) {
    case 'all': return true;
    case 'connected': return a.contact_status === 'connected';
    case 'not_connected': return a.contact_status === 'not_connected';
    case 'unknown': return a.contact_status === 'unknown';
    case 'new_added': return a.source !== 'import' && inMonth(a.created_at, month);
    case 'new_contacted': return inMonth(a.first_contact_at ?? a.first_connected_at, month);
    case 'reconcile': return !!a.needs_reconciliation;
    // Pipeline filters: agencies currently at that stage (imported or live), not actions taken today.
    case 'proposal_sent': return a.stage === 'proposal_sent';
    case 'proposal_confirmed': return a.stage === 'proposal_confirmed' || d.proposals.some((p) => p.prospect_id === a.id && p.status === 'confirmed' && a.stage === 'proposal_confirmed');
    case 'mou_sent': return a.stage === 'mou_sent';
    case 'registration_pending': return ['registration_pending', 'registration_submitted', 'under_review', 'approved'].includes(a.stage);
    case 'onboarded': return a.stage === 'onboarded';
    case 'inactive': return a.stage === 'inactive';
    case 'closed': return a.stage === 'closed';
    case 'follow_up': return a.stage === 'follow_up_required' || isOpenFollowUp(a);
    // Review queue, and records that may predate the portal (imported, or proposal / MOU stages without a portal registration).
    case 'historical_requests': return a.historical_status === 'requested' || a.historical_status === 'flagged';
    case 'historical_candidates': return a.stage !== 'onboarded' && a.stage !== 'closed' && !a.registration_id
      && (a.source === 'import' || a.historical_status === 'requested' || a.historical_status === 'flagged' || ['proposal_sent', 'proposal_confirmed', 'mou_sent'].includes(a.stage));
  }
}

// ------------------------------------------------------------------ onboarding emails (0039)
export interface AgencyEmail { id: number; prospect_id: string; proposal_id: string | null; kind: 'mou' | 'registration'; status: 'accepted' | 'delivered' | 'failed' | 'not_configured';
  detail: string | null; attempts: number; updated_at: string }
export const EMAIL_STATE: Record<AgencyEmail['status'], { label: string; tone: Tone }> = {
  accepted: { label: 'Sent (not yet delivered)', tone: 'blue' }, delivered: { label: 'Delivered', tone: 'green' }, failed: { label: 'Failed', tone: 'red' },
  not_configured: { label: 'No MOU published', tone: 'amber' },
};

/** Retries the MOU or registration email through the agency-proposal function. */
export async function resendAgencyEmail(prospectId: string, kind: 'mou' | 'registration'): Promise<{ ok: boolean; message: string }> {
  if (!supabase) return { ok: false, message: 'Not configured' };
  const { error } = await supabase.functions.invoke('agency-proposal', { body: { action: 'resend', prospectId, kind } });
  if (!error) return { ok: true, message: kind === 'mou' ? 'MOU email sent.' : 'A new registration link was emailed.' };
  let msg = 'The email could not be sent. Please try again.';
  try {
    const body = (await (error as { context?: Response }).context?.json()) as { error?: string; code?: string } | undefined;
    msg = body?.code === 'NOT_FOUND' ? 'The email service is not set up on the server yet (agency-proposal function).' : body?.error ?? msg;
  } catch { /* keep default */ }
  return { ok: false, message: msg };
}

// ------------------------------------------------------------------ LinkedIn outreach (0039)
// ------------------------------------------------------------------ agency tasks (0044)
/** A follow-up, meeting or visit: one row for its whole life (carried to the next working day while open). */
export interface AgencyTask {
  id: string; prospect_id: string; kind: 'follow_up' | 'meeting' | 'visit'; due_date: string; due_time: string | null; attendee: string | null;
  location: string | null; note: string | null; status: 'open' | 'done' | 'cancelled'; assigned_to: string | null; created_by: string | null; created_at: string;
  completed_at: string | null; completed_by: string | null; carried_over_to: string | null; carry_count: number;
}
export const TASK_KIND: Record<AgencyTask['kind'], string> = { follow_up: 'Follow-up', meeting: 'Meeting', visit: 'Visit' };
export const fmtTime = (t: string | null | undefined) => {
  if (!t) return '';
  const [h, m] = t.split(':').map(Number);
  return `${h % 12 || 12}:${String(m).padStart(2, '0')} ${h < 12 ? 'AM' : 'PM'}`;
};
export interface MyTaskItem {
  id: string; title: string; description: string | null; priority: 'High' | 'Medium' | 'Normal'; due_date: string; planned_date: string | null;
  related: string | null; notes: string | null; status: string; manual: boolean; origin: 'pending_work' | 'tomorrows_plan' | null; overdue: boolean; created_at: string;
}
export interface PendingWork {
  date: string;
  tasks?: { id: string; kind: AgencyTask['kind']; prospect_id: string; agency: string; reference: string; due_date: string; due_time: string | null; attendee: string | null; note: string | null; overdue: boolean; carry_count: number }[];
  linkedin?: { id: string; name: string; reference: string; due_date: string; overdue: boolean; contact_status?: ContactStatus; auto?: boolean }[];
  linkedin_pending_contacts?: number; not_connected?: number; open_attempts?: number;
  /** 0056: lead follow-ups due today or earlier, lead queues, Tomorrow's Plan and open support requests. */
  leads?: { id: string; lead_id: string; name: string; reference: string; due_date: string; due_time: string | null; note: string | null; overdue: boolean; carry_count: number }[];
  lead_pending?: number; lead_no_response?: number; next_day?: string;
  tomorrow?: { title: string; reference: string | null; due_date: string; due_time: string | null; note: string | null; task_id?: string; manual?: boolean; priority?: string }[];
  /** 0058: the employee's open tasks actionable on this day (manual ones flagged) — the same rows as My Assigned Tasks. */
  my_tasks?: MyTaskItem[];
  support?: { id: string; title: string; created_at: string; escalated: boolean }[];
}

export type LinkedInStatus = 'not_contacted' | 'contacted' | 'responded' | 'interested' | 'not_interested' | 'converted';
export interface LinkedInProspect {
  id: string; reference: string; name: string; company_name: string | null; phone: string | null; email: string | null; linkedin_url: string | null; notes: string | null;
  status: LinkedInStatus; last_contact_at: string | null; next_follow_up: string | null; assigned_to: string | null; agency_id: string | null; converted_at: string | null;
  created_by: string | null; created_at: string; updated_at: string;
  /** 0041: recorded only by an explicit choice; separate from the outreach progress and any agency stage. */
  contact_status?: ContactStatus; contact_changed_by?: string | null; contact_changed_at?: string | null; converted_by?: string | null;
  conversion_pending?: boolean;
  next_follow_up_auto?: boolean;
  /** 0048: the one current pipeline stage (authoritative). */
  pipeline_stage?: LinkedInStage; stage_changed_by?: string | null; stage_changed_at?: string | null;
}
export type LinkedInStage = 'pending' | 'not_responded' | 'positive' | 'closed';
export const LI_STAGE: Record<LinkedInStage, { label: string; tone: Tone; hint: string }> = {
  pending: { label: 'Pending', tone: 'slate', hint: 'Not attempted yet' },
  not_responded: { label: 'Not responded', tone: 'amber', hint: 'Follow-up made, no response yet' },
  positive: { label: 'Positive response', tone: 'green', hint: 'Interested — moves to the Agency List' },
  closed: { label: 'Closed', tone: 'red', hint: 'Not proceeding; history kept' },
};
/** Stage with a fallback for rows saved before 0048. */
export const liStage = (p: Pick<LinkedInProspect, 'pipeline_stage' | 'status'>): LinkedInStage => p.pipeline_stage
  ?? (p.status === 'not_contacted' ? 'pending' : p.status === 'interested' || p.status === 'converted' ? 'positive' : p.status === 'not_interested' ? 'closed' : 'not_responded');
/** Contact status may only move forward (Not recorded → Not connected → Connected) except for a Super Admin correction. */
export const contactAllowed = (from: ContactStatus, to: ContactStatus) => from !== 'connected' && !(from === 'not_connected' && to === 'unknown');
export interface LinkedInActivity { id: number; prospect_id: string; kind: string; note: string | null; detail: Record<string, unknown>; actor: string | null; at: string }
export const LI_STATUS: Record<LinkedInStatus, { label: string; tone: Tone }> = {
  not_contacted: { label: 'No outreach yet', tone: 'slate' }, contacted: { label: 'Outreach sent', tone: 'blue' }, responded: { label: 'Responded', tone: 'violet' },
  interested: { label: 'Positive response', tone: 'green' }, not_interested: { label: 'Closed', tone: 'red' }, converted: { label: 'Converted to agency', tone: 'navy' },
};
export const LI_ACTIVITY: Record<string, string> = {
  created: 'Prospect added', edited: 'Details edited', contacted: 'Connection contacted', follow_up: 'Follow-up message sent', call_done: 'Call done', response: 'Response received',
  interested: 'Positive response', not_interested: 'Not interested', note: 'Note', follow_up_date: 'Follow-up scheduled', converted: 'Moved to the Agency List',
  contact_status: 'Contact status changed', contact_correction: 'Contact status corrected (Super Admin)', stage: 'Stage changed',
};

export function useLinkedIn(enabled = true) {
  const demo = useContext(AgencyDemo)?.demoLinkedIn;
  const lk = demo || !enabled ? null : 'linkedin:rows';
  const [rows, setRows] = useCached<LinkedInProspect[] | null>(lk, demo ?? null);
  const [error, setError] = useState<string | null>(null);
  const load = useCallback(async () => {
    if (demo) { setRows(demo); return; }
    if (!supabase || !enabled) { setRows([]); return; }
    const sb = supabase;
    let res: { data: unknown; error: { message: string } | null };
    try {
      res = await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error('timeout')), AGENCY_LOAD_TIMEOUT_MS);
        sb.from('linkedin_prospects').select('*').order('updated_at', { ascending: false }).limit(5000)
          .then((v) => { clearTimeout(timer); resolve(v as typeof res); }, (err) => { clearTimeout(timer); reject(err); });
      });
    } catch {
      setError('Prospects could not be loaded. Check your connection and try again.');
      setRows((r) => r ?? []);
      return;
    }
    const e = res.error;
    if (e) { setError(/linkedin_prospects/.test(e.message) ? 'Run migration 0039 to enable LinkedIn Outreach.' : 'Prospects could not be loaded.'); setRows((r) => r ?? []); return; }
    setError(null); setRows((res.data ?? []) as LinkedInProspect[]);
  }, [enabled, demo, setRows]);
  useEffect(() => {
    void (hasCached(lk) ? trackRefresh(load()) : load());
    if (!supabase || !enabled || demo) return;
    const sb = supabase;
    let t: ReturnType<typeof setTimeout> | undefined;
    const soon = () => { clearTimeout(t); t = setTimeout(() => void load(), 250); };
    const ch = sb.channel(`linkedin-${Math.random().toString(36).slice(2, 8)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'linkedin_prospects' }, soon)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'linkedin_activities' }, soon).subscribe();
    let hiddenAt = 0;
    const onFocus = () => {
      if (document.visibilityState === 'hidden') { hiddenAt = Date.now(); return; }
      if (hiddenAt && Date.now() - hiddenAt >= 60_000) soon();
      hiddenAt = 0;
    };
    document.addEventListener('visibilitychange', onFocus);
    return () => { clearTimeout(t); document.removeEventListener('visibilitychange', onFocus); void sb.removeChannel(ch); };
  }, [load, enabled, demo]);
  return { rows, error, reload: load };
}

/** LinkedIn Pending contact: not attempted yet (current stage Pending) — same rule as the Daily Work Report. */
export const liPendingContact = (p: Pick<LinkedInProspect, 'pipeline_stage' | 'status'>) => p.status !== 'converted' && liStage(p) === 'pending';
/** LinkedIn Not responded: attempted, no response yet (current stage). */
export const liNotResponded = (p: Pick<LinkedInProspect, 'pipeline_stage' | 'status'>) => p.status !== 'converted' && liStage(p) === 'not_responded';
/** LinkedIn follow-up due on or before today (one outstanding follow-up per prospect). */
export const liFollowUpDue = (p: { next_follow_up: string | null; status: LinkedInStatus }) =>
  !!p.next_follow_up && p.next_follow_up <= today() && p.status !== 'converted' && p.status !== 'not_interested';
