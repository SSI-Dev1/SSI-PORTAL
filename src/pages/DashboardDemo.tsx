// Development-only harness (route #/ui/dashboards, registered only when import.meta.env.DEV): the Students and
// Applications dashboards with clearly fake sample rows, answered in the browser, for layout and interaction checks
// without signing in. "?page=applications" shows the Applications dashboard. Excluded from production builds.
import { useEffect, useMemo, useState } from 'react';
import Students from './shared/Students';
import Applications from './shared/Applications';
import Assessments from './shared/Assessments';
import { StoreContext, useStore } from '../store/store';
import { setDemoDashboardApi, type AppRecord, type RecordFilters } from '../lib/appRecords';
import type { Session } from '../data/types';

const UNIS = ['Sample University A', 'Sample University B', 'Sample Institute C', 'Sample College D'];
const PROGS = ['MSc Sample Studies', 'MBA Sample', 'MSc Data Sample'];
const CODES = {
  offer: ['unconditional', 'conditional', 'waiting', 'rejected', null],
  current: ['will_proceed', 'offer_waiting', 'deferred_with_offer', 'deferred_without_offer', 'on_hold_with_offer', 'dropped_without_offer', null],
  fee: ['initial_paid', 'full_paid', 'not_paid', null, null],
  visa: ['processing', 'submitted', 'received', 'rejected', 'resubmission', null, null],
};
const pick = <T,>(a: T[], i: number) => a[i % a.length];

const RECORDS: AppRecord[] = Array.from({ length: 37 }, (_, i) => {
  const s = i % 23; // some students have two applications
  const cur = pick(CODES.current, i * 3);
  const sub = i % 5 !== 0;
  return {
    record_id: `p:demo-${i}`, source: i % 4 === 0 ? 'crm' : 'sheet', application_id: null, preference_id: null, application_ref: i % 4 === 0 ? `SSI-DEMO-${i}` : null,
    student_id: `demo-s${s}`, student_no: s + 1, student_name: `Sample Student ${String.fromCharCode(65 + (s % 26))}${s}`, student_email: `sample${s}@example.com`,
    student_phone: null, passport_no: null, partner_id: `demo-p${s % 4}`, partner_name: `Sample Agency ${s % 4}`, partner_internal: s % 4 === 3,
    university_id: null, university: pick(UNIS, i), country: pick(['United Kingdom', 'United Kingdom', 'Georgia', 'Germany'], i), programme: pick(PROGS, i),
    intake: pick(['Jan 2027', 'Sep 2026', 'Feb 2027'], i), applied_on: sub ? `2026-${String((i % 10) + 1).padStart(2, '0')}-1${i % 9}` : null,
    status_label: sub ? 'Application Submitted' : 'Pending Documents', priority: i % 6 === 5 ? 'other' : i % 9 === 4 ? null : 'priority_1',
    offer: pick(CODES.offer, i), current_status: cur, fee: pick(CODES.fee, i), visa: pick(CODES.visa, i), submitted: sub,
    stage: cur?.startsWith('dropped') ? 'dropped' : cur?.startsWith('on_hold') ? 'on_hold' : sub ? 'submitted' : 'pending', assigned_to: null,
  };
});

function filter(f: RecordFilters, rows = RECORDS) {
  const q = (f.search ?? '').toLowerCase();
  return rows.filter((r) => (!f.country || r.country === f.country) && (!f.intake || r.intake === f.intake)
    && (!f.from || (r.applied_on ?? '') >= f.from) && (!f.to || (r.applied_on ?? '9') <= f.to)
    && (!f.submitted || r.submitted === (f.submitted === 'yes')) && (!f.priority || (f.priority === 'none' ? !r.priority : r.priority === f.priority))
    && (!f.status || r.stage === f.status || r.status_label === f.status) && (!f.partner || r.partner_id === f.partner)
    && (!f.university || r.university === f.university) && (!f.programme || r.programme === f.programme) && (!f.student || r.student_id === f.student)
    && (!q || `${r.student_name} ${r.student_email} stu${String(r.student_no).padStart(6, '0')}`.toLowerCase().includes(q)));
}
const count = (rows: AppRecord[], k: keyof AppRecord, v: unknown) => rows.filter((r) => r[k] === v).length;
function stats(rows: AppRecord[], f: RecordFilters) {
  const prio: Record<string, number> = {};
  filter({ ...f, priority: '' }).forEach((r) => { prio[r.priority ?? 'none'] = (prio[r.priority ?? 'none'] ?? 0) + 1; });
  return {
    total: rows.length, students: new Set(rows.map((r) => r.student_id)).size, submitted: rows.filter((r) => r.submitted).length,
    pending: count(rows, 'stage', 'pending'), on_hold: count(rows, 'stage', 'on_hold'), dropped: count(rows, 'stage', 'dropped'),
    offer: { received: rows.filter((r) => r.offer === 'unconditional' || r.offer === 'conditional').length, unconditional: count(rows, 'offer', 'unconditional'),
      conditional: count(rows, 'offer', 'conditional'), waiting: count(rows, 'offer', 'waiting'), rejected: count(rows, 'offer', 'rejected') },
    current: Object.fromEntries(CODES.current.filter(Boolean).map((c) => [c, count(rows, 'current_status', c)])),
    fee: { initial_paid: count(rows, 'fee', 'initial_paid'), full_paid: count(rows, 'fee', 'full_paid'), not_paid: count(rows, 'fee', 'not_paid') },
    visa: Object.fromEntries(CODES.visa.filter(Boolean).map((c) => [c, count(rows, 'visa', c)])),
    priority: prio,
  };
}

const api = (fn: string, args: Record<string, unknown>) => {
  const f = (args.f ?? {}) as RecordFilters;
  const off = Number(args.p_offset ?? 0);
  const lim = Number(args.p_limit ?? 10);
  if (fn === 'application_filter_options') {
    return {
      countries: [...new Set(RECORDS.map((r) => r.country!))].sort(), intakes: ['Sep 2026', 'Jan 2027', 'Feb 2027'], universities: UNIS, programmes: PROGS,
      statuses: ['Application Submitted', 'Pending Documents'], agents: [0, 1, 2, 3].map((n) => ({ id: `demo-p${n}`, name: `Sample Agency ${n}` })),
      priorities: [{ code: 'priority_1', label: 'Priority 1', active: true }, { code: 'other', label: 'Other option', active: true }],
    };
  }
  if (fn === 'application_dashboard') {
    const rows = filter(f);
    return { ...stats(rows, f), rows: rows.slice(off, off + lim) };
  }
  if (fn === 'student_dashboard') {
    const { search, partner, ...af } = f;
    const all = filter({ search, partner }, RECORDS);
    const rec = filter(af, all);
    const anyApp = Object.values(af).some(Boolean);
    const ids = [...new Set((anyApp ? rec : all).map((r) => r.student_id))];
    const rows = ids.map((id) => {
      const mine = RECORDS.filter((r) => r.student_id === id);
      const lead = mine.find((r) => r.priority === 'priority_1') ?? mine[0];
      return { id, student_no: lead.student_no, name: lead.student_name, email: lead.student_email, phone: null, partner_id: lead.partner_id, partner_name: lead.partner_name,
        partner_internal: lead.partner_internal, country: lead.country, intake: lead.intake, applications: mine.length, offer: lead.offer,
        current_status: lead.current_status, visa: lead.visa, lead_university: lead.university, lead_status: lead.status_label, status: 'Active', created_at: '2026-11-01' };
    });
    const inView = rec.filter((r) => ids.includes(r.student_id));
    const st = stats(inView, af);
    return { total_students: ids.length, rows: rows.slice(off, off + lim), stats: { ...st, applications: inView.length } };
  }
  return null;
};

export default function DashboardDemo() {
  const page = new URLSearchParams(window.location.hash.split('?')[1] ?? '').get('page') ?? 'students';
  const [ready, setReady] = useState(false);
  useEffect(() => { setDemoDashboardApi(api); setReady(true); return () => setDemoDashboardApi(null); }, []);
  const real = useStore();
  const store = useMemo(() => ({
    ...real,
    session: { userId: 'demo-user', email: '', partnerModules: [], employee: true, role: 'admin', userRole: 'super_admin', name: 'Sample Admin', title: 'Super Admin',
      permissions: ['applications', 'students'] } as unknown as Session,
  }), [real]);
  if (!ready) return null;
  return (
    <StoreContext.Provider value={store}>
        <div className="min-h-screen bg-canvas px-4 py-6 sm:px-6 lg:px-10">
          <p className="mb-4 rounded-xl border border-dashed border-line px-3 py-2 text-xs text-ink-mute">Development harness — sample data only, no server.</p>
          {page === 'applications' ? <Applications /> : page === 'assessments' ? <Assessments /> : <Students />}
        </div>
    </StoreContext.Provider>
  );
}
