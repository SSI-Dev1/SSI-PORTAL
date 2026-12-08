// Students and Applications dashboards (0070): one list of applications — CRM applications plus the
// imported spreadsheet applications — counted and paged on the server, under each user's own access
// rules. Realtime events only mean "something changed"; the numbers are always re-read.
import { useCallback, useEffect, useRef, useState } from 'react';
import { supabase } from '../auth/auth';
import { hasCached, trackRefresh, useCached } from './pageCache';
import type { Tone } from './utils';

export type TrackingKind = 'offer' | 'current' | 'fee' | 'visa' | 'stage';

export interface AppRecord {
  record_id: string;
  source: 'crm' | 'sheet';
  application_id: string | null;
  preference_id: string | null;
  application_ref: string | null;
  student_id: string;
  student_no: number | null;
  student_name: string;
  student_email: string | null;
  student_phone: string | null;
  passport_no: string | null;
  partner_id: string | null;
  partner_name: string | null;
  partner_internal: boolean;
  university_id: string | null;
  university: string | null;
  country: string | null;
  programme: string | null;
  intake: string | null;
  applied_on: string | null;
  status_label: string;
  priority: string | null;
  offer: string | null;
  current_status: string | null;
  fee: string | null;
  visa: string | null;
  submitted: boolean;
  stage: 'submitted' | 'pending' | 'on_hold' | 'dropped';
  assigned_to: string | null;
  /** 0081 */
  aggregator?: string | null;
  offer_on?: string | null;
  submitted_on?: string | null;
  received_on?: string | null;
  student_intake?: string | null;
  /** 0082 guided workflow */
  deferred?: boolean;
  follow_up_on?: string | null;
  refund_status?: 'completed' | 'pending' | null;
  submitted_answer?: string | null;
  pending_documents?: string | null;
}

/** Conversation / activity id of an application (0076): the CRM application id, or 'p:<imported application id>'. */
export const threadOf = (r: Pick<AppRecord, 'application_id' | 'preference_id'>) => r.application_id ?? `p:${r.preference_id}`;

export interface Breakdown {
  offer: Record<string, number>;
  current: Record<string, number>;
  fee: Record<string, number>;
  visa: Record<string, number>;
  priority: Record<string, number>;
}
export interface AppDashboard extends Breakdown {
  total: number;
  students: number;
  submitted: number;
  pending: number;
  on_hold: number;
  dropped: number;
  rows: AppRecord[];
}
export interface StudentRow {
  id: string;
  student_no: number | null;
  name: string;
  email: string | null;
  phone: string | null;
  partner_id: string | null;
  partner_name: string | null;
  partner_internal: boolean;
  country: string | null;
  intake: string | null;
  applications: number;
  /** 0088: applications marked Priority 1. */
  priority_1?: number;
  offer: string | null;
  current_status: string | null;
  visa: string | null;
  lead_university: string | null;
  lead_status: string | null;
  status: string;
  created_at: string;
}
export interface StudentDashboard {
  total_students: number;
  rows: StudentRow[];
  stats: Breakdown & { applications: number; submitted: number; on_hold: number; dropped: number; pending: number };
}
export interface FilterOptions {
  countries: string[];
  intakes: string[];
  universities: string[];
  programmes: string[];
  statuses: string[];
  agents: { id: string; name: string }[];
  priorities: { code: string; label: string; active: boolean }[];
  /** 0081 */
  aggregators?: string[];
  student_intakes?: string[];
}

/** Filters as the server reads them (empty string = not set). */
export interface RecordFilters {
  country?: string;
  intake?: string;
  from?: string;
  to?: string;
  submitted?: string; // 'yes' | 'no' (several joined with MULTI)
  priority?: string;
  status?: string;
  partner?: string;
  university?: string;
  programme?: string;
  /** 0081 Students filters (several values joined with MULTI). */
  student_intake?: string;
  aggregator?: string;
  current?: string;
  fee?: string;
  recv_from?: string;
  recv_to?: string;
  sub_from?: string;
  sub_to?: string;
  offer_from?: string;
  offer_to?: string;
  /** 0082: 'yes' = deferred applications only */
  deferred?: string;
  /** 0083: breakdown drill-down */
  offer?: string;
  visa?: string;
  search?: string;
  /** One student's applications (student details page). */
  student?: string;
}
/** Several chosen values of one filter, kept as one string in the filter state and sent to the server as a list. */
export const MULTI = '\u001f';
export const splitMulti = (v: string | undefined) => (v ? v.split(MULTI).filter(Boolean) : []);
export const cleanFilters = (f: RecordFilters) =>
  Object.fromEntries(Object.entries(f).filter(([, v]) => typeof v === 'string' && v.trim() !== '')
    .map(([k, v]) => [k, (v as string).includes(MULTI) ? splitMulti(v as string) : (v as string).trim()]));

export const studentNo = (n: number | null | undefined) => (n ? `STU${String(n).padStart(6, '0')}` : '—');

export const TRACKING_LABELS: Record<TrackingKind, Record<string, string>> = {
  offer: { unconditional: 'Unconditional', conditional: 'Conditional', waiting: 'Offer Waiting', rejected: 'Rejected / Ineligible' },
  current: {
    will_proceed: 'Offer Received & Will Proceed', offer_waiting: 'Offer Waiting', deferred_with_offer: 'Deferred With Offer',
    deferred_without_offer: 'Deferred Without Offer', on_hold_with_offer: 'On Hold With Offer', on_hold_without_offer: 'On Hold Without Offer',
    dropped_with_offer: 'Dropped With Offer', dropped_without_offer: 'Dropped Without Offer', rejected: 'Offer Rejected / Ineligible',
    // 0082: the visa stages and refund become the current status
    cas_waiting: 'CAS Waiting', acceptance_waiting: 'Acceptance Waiting', cas_processing: 'CAS Processing', cas_received: 'CAS Received',
    visa_processing: 'Visa Processing', visa_submitted: 'Visa Submitted', visa_received: 'Visa Received', visa_rejected: 'Visa Rejected',
    visa_resubmission: 'Visa Resubmission', refund_completed: 'Refund Completed',
  },
  fee: { not_paid: 'Not Paid', initial_paid: 'Deposit Paid', full_paid: 'Full Fee Paid' },
  // 0077: CAS stages first (Applications Portal specification), then the existing visa outcomes (unchanged).
  visa: { cas_waiting: 'CAS Waiting', acceptance_waiting: 'Acceptance Waiting', cas_processing: 'CAS Processing', cas_received: 'CAS Received',
          processing: 'Visa Processing', submitted: 'Visa Submitted', received: 'Visa Received', rejected: 'Visa Rejection', resubmission: 'Visa Resubmission' },
  stage: { submitted: 'Submitted', pending: 'Pending', on_hold: 'On Hold', dropped: 'Dropped' },
};
export const TRACKING_TONE: Record<TrackingKind, Record<string, Tone>> = {
  offer: { unconditional: 'green', conditional: 'amber', waiting: 'blue', rejected: 'red' },
  current: {
    will_proceed: 'green', offer_waiting: 'blue', deferred_with_offer: 'amber', deferred_without_offer: 'amber', on_hold_with_offer: 'navy',
    on_hold_without_offer: 'navy', dropped_with_offer: 'red', dropped_without_offer: 'red', rejected: 'red',
    cas_waiting: 'slate', acceptance_waiting: 'slate', cas_processing: 'blue', cas_received: 'teal', visa_processing: 'blue', visa_submitted: 'navy',
    visa_received: 'green', visa_rejected: 'red', visa_resubmission: 'amber', refund_completed: 'slate',
  },
  fee: { not_paid: 'slate', initial_paid: 'amber', full_paid: 'green' },
  visa: { cas_waiting: 'slate', acceptance_waiting: 'slate', cas_processing: 'blue', cas_received: 'teal', processing: 'blue', submitted: 'navy', received: 'green', rejected: 'red', resubmission: 'amber' },
  stage: { submitted: 'green', pending: 'amber', on_hold: 'navy', dropped: 'red' },
};
// Unknown kinds or codes fall back to the raw value (never crash a screen on a new field).
export const trackingLabel = (k: TrackingKind, code: string | null | undefined) => (code ? TRACKING_LABELS[k]?.[code] ?? code : null);

export const priorityLabel = (opts: FilterOptions | null, code: string | null | undefined) =>
  code ? opts?.priorities.find((p) => p.code === code)?.label ?? code : 'Not set';

function useRealtimeBump(tables: string[], onChange: () => void) {
  const cb = useRef(onChange);
  cb.current = onChange;
  const key = tables.join(',');
  useEffect(() => {
    if (!supabase) return;
    const sb = supabase;
    let t: ReturnType<typeof setTimeout> | undefined;
    const soon = () => { clearTimeout(t); t = setTimeout(() => cb.current(), 600); };
    const ch = sb.channel(`dash-${key}-${Math.random().toString(36).slice(2, 7)}`);
    for (const table of key.split(',')) ch.on('postgres_changes', { event: '*', schema: 'public', table }, soon);
    ch.subscribe();
    return () => { clearTimeout(t); void sb.removeChannel(ch); };
  }, [key]);
}

const LIVE_TABLES = ['applications', 'student_university_preferences', 'students', 'application_priorities'];
/** Development harness only (#/ui/dashboards): answers the dashboard calls without a server. */
type DemoApi = (fn: string, args: Record<string, unknown>) => unknown;
let demoApi: DemoApi | null = null;
export const setDemoDashboardApi = (api: DemoApi | null) => { demoApi = api; };

async function rpc<T>(fn: string, args: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; error: string }> {
  if (demoApi) return { ok: true, data: demoApi(fn, args) as T };
  if (!supabase) return { ok: false, error: 'Not configured' };
  const { data, error } = await supabase.rpc(fn, args);
  return error ? { ok: false, error: error.message } : { ok: true, data: data as T };
}
const missing = (e: string) => (/does not exist|schema cache|Could not find the function/.test(e) ? 'Run migration 0070 to see this dashboard.' : e);

/** One dashboard call (stats + one page). Re-reads on realtime changes, keeping the previous numbers on screen meanwhile. */
function useDashboardCall<T>(fn: string, filters: RecordFilters, page: number, perPage: number) {
  const key = JSON.stringify(cleanFilters(filters));
  // Kept per filters + page: going back to this page shows the last result at once and refreshes quietly.
  const ck = demoApi ? null : `${fn}:${key}:${page}:${perPage}`;
  const [data, setData] = useCached<T | null>(ck, null, true);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const seq = useRef(0);
  const load = useCallback(async () => {
    const n = ++seq.current;
    const had = hasCached(ck);
    if (!had) setLoading(true);
    const call = rpc<T>(fn, { f: JSON.parse(key), p_offset: (page - 1) * perPage, p_limit: perPage });
    const r = await (had ? trackRefresh(call) : call);
    if (n !== seq.current) return; // a newer request replaced this one
    setLoading(false);
    if (!r.ok) { setError(missing(r.error)); return; }
    setError('');
    setData(r.data);
  }, [fn, key, page, perPage, ck, setData]);
  useEffect(() => { void load(); }, [load]);
  useRealtimeBump(LIVE_TABLES, () => void load());
  return { data, error, loading: loading && !hasCached(ck), reload: load };
}

export const useApplicationDashboard = (f: RecordFilters, page: number, perPage = 10) =>
  useDashboardCall<AppDashboard>('application_dashboard', f, page, perPage);
export const useStudentDashboard = (f: RecordFilters, page: number, perPage = 10) =>
  useDashboardCall<StudentDashboard>('student_dashboard', f, page, perPage);

export function useFilterOptions() {
  const [opts, setOpts] = useCached<FilterOptions | null>(demoApi ? null : 'application_filter_options', null);
  const load = useCallback(async () => {
    const call = rpc<FilterOptions>('application_filter_options', {});
    const r = await (hasCached('application_filter_options') ? trackRefresh(call) : call);
    if (r.ok && r.data) setOpts(r.data);
  }, [setOpts]);
  useEffect(() => { void load(); }, [load]);
  useRealtimeBump(['application_priorities'], () => void load());
  return { opts, reload: load };
}

export async function fetchAllRecords(fn: 'application_dashboard' | 'student_dashboard', f: RecordFilters) {
  return rpc<AppDashboard & StudentDashboard>(fn, { f: cleanFilters(f), p_offset: 0, p_limit: 5000 });
}

export const setTracking = (record: string, field: TrackingKind | 'priority', value: string | null, note?: string) =>
  rpc<{ changed: boolean }>('set_application_tracking', { p_record: record, p_field: field, p_value: value ?? '', ...(note?.trim() ? { p_note: note.trim() } : {}) });

/** 0076: a status that needs a reason (Dropped) or asks for one (On Hold); kept in the application's Log Activity. */
export const reasonFor = (field: TrackingKind | 'priority', v: string | null): 'required' | 'optional' | null => {
  if (!v) return null;
  if ((field === 'stage' && v === 'dropped') || (field === 'current' && v.startsWith('dropped'))) return 'required';
  if ((field === 'stage' && v === 'on_hold') || (field === 'current' && v.startsWith('on_hold'))) return 'optional';
  return null;
};

/** Pending filters until "Apply Filters"; search applies as you type (debounced). */
export function useAppliedFilters(initial: RecordFilters = {}) {
  const [draft, setDraft] = useState<RecordFilters>(initial);
  const [applied, setApplied] = useState<RecordFilters>(initial);
  const [search, setSearch] = useState(initial.search ?? '');
  const [page, setPage] = useState(1);
  useEffect(() => {
    const t = setTimeout(() => { setApplied((a) => (a.search === search ? a : { ...a, search })); setPage(1); }, 300);
    return () => clearTimeout(t);
  }, [search]);
  const apply = () => { setApplied({ ...draft, search }); setPage(1); };
  const reset = () => { setDraft({}); setSearch(''); setApplied({}); setPage(1); };
  /** Change one filter and apply at once (priority chips, stat cards). */
  const quick = (k: keyof RecordFilters, v: string) => { setDraft((d) => ({ ...d, [k]: v })); setApplied((a) => ({ ...a, [k]: v })); setPage(1); };
  const dirty = JSON.stringify(cleanFilters({ ...draft, search })) !== JSON.stringify(cleanFilters(applied));
  const set = (k: keyof RecordFilters, v: string) => setDraft((d) => ({ ...d, [k]: v }));
  return { draft, set, applied, apply, reset, quick, dirty, search, setSearch, page, setPage };
}

/** Tracking changes (priority, offer, current, fee, visa) of one student's applications — staff only. */
export interface TrackingLogRow { id: number; record_id: string; field: string; old_value: string | null; new_value: string | null; changed_by: string | null; changed_at: string }
export function useTrackingLog(studentId: string | undefined, enabled: boolean) {
  const [rows, setRows] = useState<TrackingLogRow[] | null>(null);
  const load = useCallback(async () => {
    if (!supabase || !studentId || !enabled) { setRows([]); return; }
    const { data } = await supabase.from('application_tracking_log').select('id, record_id, field, old_value, new_value, changed_by, changed_at')
      .eq('student_id', studentId).order('id', { ascending: false }).limit(100);
    setRows((data ?? []) as TrackingLogRow[]);
  }, [studentId, enabled]);
  useEffect(() => { void load(); }, [load]);
  useRealtimeBump(['application_tracking_log'], () => void load());
  return rows;
}

/** One application record by id ('a:<application>' or 'p:<sheet row>'), for the details views. */
export function useAppRecord(recordId: string | undefined) {
  const [rec, setRec] = useState<AppRecord | null>(null);
  const load = useCallback(async () => {
    if (!supabase || !recordId) { setRec(null); return; }
    const { data } = await supabase.from('application_records').select('*').eq('record_id', recordId).maybeSingle();
    setRec((data ?? null) as AppRecord | null);
  }, [recordId]);
  useEffect(() => { void load(); }, [load]);
  useRealtimeBump(['applications', 'student_university_preferences'], () => void load());
  return { rec, reload: load };
}

/** One application record (either kind) by its record id, e.g. right after adding it. */
export async function fetchRecord(recordId: string): Promise<AppRecord | null> {
  if (!supabase) return null;
  const { data } = await supabase.from('application_records').select('*').eq('record_id', recordId).maybeSingle();
  return (data ?? null) as AppRecord | null;
}
