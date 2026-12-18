// Building blocks shared by the Employee (work), Manager (team) and HR screens:
// daily report form and detail, approval queues, the punch card and small helpers.
// Every action is a database function (useHR().call) that re-checks permission and policy.
import { WorkTimeline, useWorkTimeline, type TimelineRow } from './WorkTimeline';
import { buildReportView } from '../lib/dailyReport';
import { downloadReportPdf } from '../lib/reportPdf';
import type { PendingWork } from '../lib/agencies';
import { useEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import { useNavigate } from 'react-router-dom';
import {
  AlertTriangle,
  CheckCircle2,
  Clock,
  Download,
  FileText,
  Inbox,
  ExternalLink,
  MapPin,
  MapPinOff,
  Printer,
  Plus,
  type LucideIcon,
  FileDown,
} from 'lucide-react';
import { Alert, Badge, Button, Card, CardHeader, EmptyState, Field, Input, Modal, Select, Tabs, Textarea, TimePicker } from './ui';
import { useConfirm, useToast } from './feedback';
import { useHR, useHRLookup } from '../store/hr';
import { useScoped, useStore } from '../store/store';
import { supabase } from '../auth/auth';
import { cn, formatDateTime, type Tone } from '../lib/utils';
import {
  CORRECTION_LABEL,
  companyDate,
  companyInstant,
  companyTime,
  fmtDay,
  hm,
  type AttendanceDay,
  type DailyReport,
  type MetricSource,
  type MetricValue,
  type ReportStatus,
  type ReportTemplate,
  type RequestStatus,
  type TemplateSection,
} from '../data/hr';

export const reportTone: Record<ReportStatus, Tone> = { Draft: 'slate', Submitted: 'blue', Reviewed: 'violet', 'Correction Requested': 'amber', Approved: 'green' };
export const requestTone: Record<RequestStatus, Tone> = { Pending: 'amber', Approved: 'green', Rejected: 'red', Cancelled: 'slate' };
export const stateTone: Record<string, Tone> = { 'Not Checked In': 'slate', 'Checked In': 'green', 'On Break': 'amber', 'Checked Out': 'navy', 'Missing Punch-out': 'red', 'Auto Clock-Out': 'red' };

// ------------------------------------------------------------------ export

/** Downloads rows as CSV (opens in Excel). */
export function exportCsv(filename: string, rows: Record<string, unknown>[]) {
  if (!rows.length) return;
  const head = Object.keys(rows[0]);
  const esc = (v: unknown) => {
    const s = v == null ? '' : String(v);
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const csv = '﻿' + [head.join(','), ...rows.map((r) => head.map((h) => esc(r[h])).join(','))].join('\n');
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8' }));
  a.download = `${filename}-${companyDate()}.csv`;
  a.click();
  URL.revokeObjectURL(a.href);
}

export function ExportButtons({ filename, rows }: { filename: string; rows: () => Record<string, unknown>[] }) {
  const toast = useToast();
  return (
    <>
      <Button variant="secondary" icon={Download} onClick={() => {
        const r = rows();
        if (!r.length) return toast.info('Nothing to export', 'No rows match the current filters.');
        exportCsv(filename, r);
        toast.success('Exported', `${r.length} row(s) downloaded for Excel.`);
      }}>Excel (CSV)</Button>
      <Button variant="secondary" icon={Printer} onClick={() => window.print()}>Print / PDF</Button>
    </>
  );
}

// ------------------------------------------------------------------ small pieces

export function KPI({ label, value, hint, icon: Icon, tone = 'navy', onClick }: { label: string; value: ReactNode; hint?: ReactNode; icon: LucideIcon; tone?: 'navy' | 'orange' | 'green' | 'red' | 'amber'; onClick?: () => void }) {
  const tones = {
    navy: 'bg-navy-50 text-navy dark:bg-white/5 dark:text-white',
    orange: 'bg-brand-50 text-rust dark:bg-brand-500/10 dark:text-brand-300',
    green: 'bg-emerald-50 text-emerald-600 dark:bg-emerald-500/10 dark:text-emerald-300',
    red: 'bg-red-50 text-red-600 dark:bg-red-500/10 dark:text-red-300',
    amber: 'bg-amber-50 text-amber-600 dark:bg-amber-500/10 dark:text-amber-300',
  };
  const Tag = onClick ? 'button' : 'div';
  return (
    <Tag type={onClick ? 'button' : undefined} onClick={onClick} className={cn('flex items-center gap-3 rounded-2xl border border-line bg-surface p-4 text-left shadow-sm', onClick && 'transition hover:border-brand-300')}>
      <span className={cn('flex h-10 w-10 shrink-0 items-center justify-center rounded-xl', tones[tone])}><Icon className="h-5 w-5" /></span>
      <span className="min-w-0">
        <span className="block font-display text-xl font-semibold leading-tight text-heading">{value}</span>
        <span className="block text-xs leading-snug text-ink-soft">{label}</span>
        {hint && <span className="block truncate text-[11px] text-ink-mute">{hint}</span>}
      </span>
    </Tag>
  );
}

// ------------------------------------------------------------------ daily report form

export interface ReportDraft { notes: Record<string, string> }

/**
 * Report sections. Counts are not typed in: each one is computed on the server from the
 * employee's recorded work (CRM actions + Quick Log) or current assigned workload, and opens
 * the activities behind it. Only the written summaries are editable.
 */
export function ReportForm({ template, draft, onChange, readOnly, metrics, sources, onShow, onLog }: {
  template: { id: string; sections: TemplateSection[] };
  draft: ReportDraft;
  onChange: (d: ReportDraft) => void;
  readOnly?: boolean;
  metrics: Record<string, MetricValue | number | undefined>;
  sources: MetricSource[];
  onShow: (fieldKey: string, label: string) => void;
  onLog?: (fieldKey: string) => void;
}) {
  const { data } = useHR();
  return (
    <div className="space-y-5">
      {template.sections.map((s, si) => {
        const counts = s.fields.filter((f) => f.type === 'count');
        const texts = s.fields.filter((f) => f.type === 'text');
        return (
          <section key={s.id} className="rounded-2xl border border-line bg-surface p-4 sm:p-5">
            <h3 className="mb-4 flex items-center gap-2 font-display text-[15px] font-semibold text-heading">
              <span className="flex h-6 w-6 items-center justify-center rounded-lg bg-brand-50 text-xs font-bold text-rust dark:bg-brand-500/10">{si + 1}</span>
              {s.title}
            </h3>
            {counts.length > 0 && (
              <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                {counts.map((f) => {
                  const m = metrics[f.key];
                  const value = typeof m === 'number' ? m : m?.value ?? 0;
                  const src = sources.find((x) => x.templateId === template.id && x.fieldKey === f.key);
                  // Workload and pending figures are current counters, not work done on the day.
                  const workload = src?.kind === 'workload' || src?.kind === 'pending';
                  const loggable = !workload && (src?.activityTypes ?? []).some((t) => data.activityTypes.find((x) => x.id === t)?.source === 'logged');
                  const fromCrm = !workload && (src?.activityTypes ?? []).some((t) => data.activityTypes.find((x) => x.id === t)?.source === 'crm');
                  return (
                    <div key={f.key} className="flex items-center gap-3 rounded-xl border border-line bg-canvas/50 px-3.5 py-3">
                      <button type="button" onClick={() => onShow(f.key, f.label)} className="min-w-0 flex-1 text-left focus:outline-none focus-visible:ring-2 focus-visible:ring-brand/50 rounded-md" title="See the work behind this figure">
                        <span className="block text-[13px] font-semibold leading-snug text-heading">{f.label}</span>
                        <span className="mt-1 flex flex-wrap items-center gap-1">
                          <Badge tone={workload ? 'navy' : 'orange'}>{src?.kind === 'pending' ? 'Open now' : workload ? 'Current workload' : 'Auto'}</Badge>
                          {fromCrm && <span className="text-[10.5px] text-ink-mute">from CRM</span>}
                          {loggable && <span className="text-[10.5px] text-ink-mute">{fromCrm ? '+ quick log' : 'quick log'}</span>}
                        </span>
                      </button>
                      <span className={cn('font-display text-2xl font-semibold tabular-nums', value ? 'text-heading' : 'text-ink-mute')}>{value}</span>
                      {loggable && onLog && !readOnly && (
                        <button type="button" onClick={() => onLog(f.key)} aria-label={`Log ${f.label}`} title="Log work done outside the CRM"
                          className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-line bg-surface text-brand-600 transition hover:border-brand-300 hover:bg-brand-50 focus:outline-none focus-visible:ring-2 focus-visible:ring-brand/50 dark:text-brand-300 dark:hover:bg-brand-500/10">
                          <Plus className="h-4 w-4" />
                        </button>
                      )}
                    </div>
                  );
                })}
              </div>
            )}
            {texts.length > 0 && (
              <div className={cn('grid gap-4 sm:grid-cols-2', counts.length > 0 && 'mt-4')}>
                {texts.map((f) => (
                  <Field key={f.key} label={f.label}>
                    <Textarea
                      value={draft.notes[f.key] ?? ''}
                      readOnly={readOnly}
                      maxLength={5000}
                      rows={4}
                      onChange={(e) => onChange({ ...draft, notes: { ...draft.notes, [f.key]: e.target.value } })}
                    />
                  </Field>
                ))}
              </div>
            )}
          </section>
        );
      })}
    </div>
  );
}

const PENDING_HELP: Record<string, string> = {
  agency_attempts: 'Contact attempts you logged that no call or completed follow-up has resolved yet.',
  agency_not_connected: 'Your agencies whose contact status is still Not recorded (closed, inactive and onboarded agencies excluded).',
  agency_followups: 'Your follow-ups, meetings and visits due on or before this day and not done yet, plus contact attempts from earlier days that no call, completed follow-up or Connected has resolved.',
  uni_not_recorded: 'Your university partnerships whose status is still Not recorded (onboarded and closed ones excluded).',
  uni_followups: 'Your university follow-ups due on or before this day and not done yet, plus call attempts from earlier days not resolved yet.',
  linkedin_not_connected: 'Your LinkedIn prospects that were attempted and are not Connected yet.',
  linkedin_not_responded: 'Your LinkedIn prospects that were followed up and have not responded yet.',
  linkedin_pending: 'Your LinkedIn prospects still Not recorded or Not connected (closed and converted ones excluded). A name-only prospect counts straight away.',
  linkedin_followups: 'Your LinkedIn prospects with a follow-up due on or before this day.',
};

interface FigureRow {
  activity_id?: number; occurred_at?: string; what?: string; why?: string | null; source?: string; student_id: string | null; student: string | null; student_no: number | null;
  application: string | null; from_value?: string | null; to_value?: string | null; note?: string | null; quantity?: number; voided?: boolean; state?: string; why_q?: string;
  record_id?: string; record_kind?: string | null; record_name?: string | null; link?: string | null; done_by?: string | null;
}

/** The work behind one report figure (0084): when, what, why it counts, which student and application, before → after,
 *  with corrections. Team figures list the applications behind them. */
export function MetricActivitiesModal({ open, onClose, label, metric, employeeId, canVoid, template, date, fieldKey }: {
  open: boolean; onClose: () => void; label: string; metric?: MetricValue; employeeId?: string; canVoid?: boolean;
  template?: string; date?: string; fieldKey?: string;
}) {
  const { call } = useHR();
  const { db } = useStore();
  const scoped = useScoped();
  const navigate = useNavigate();
  const [voiding, setVoiding] = useState<{ id: string; reason: string } | null>(null);
  const [rows, setRows] = useState<FigureRow[] | null>(null);
  const [rev, setRev] = useState(0);
  const ids = (metric?.activity_ids ?? []).map(Number);
  const idKey = ids.join(',');
  // Open figures (team queues and personal counters) list the records behind them (0096).
  const queue = metric?.kind === 'pending' && !!template && !!date && !!fieldKey;
  useEffect(() => {
    if (!open || !supabase) { setRows(null); return; }
    let alive = true;
    setRows(null);
    const req = queue
      ? supabase.rpc('report_queue_details', { p_template: template, p_date: date, p_field: fieldKey, ...(employeeId ? { p_emp: employeeId } : {}) })
      : metric?.kind === 'workload' ? null : supabase.rpc('report_activity_details', { p_ids: idKey ? idKey.split(',').map(Number) : [] });
    if (!req) { setRows([]); return; }
    void req.then(({ data }) => {
      if (!alive) return;
      setRows(((data ?? []) as (FigureRow & { why: string | null })[]).map((r) => (queue ? { ...r, why_q: r.why ?? undefined, why: null } : r)));
    });
    return () => { alive = false; };
  }, [open, queue, template, date, fieldKey, idKey, metric?.kind, rev, employeeId]);
  const apps = (metric?.application_ids ?? []).map((id) => db.applications.find((a) => a.id === id)).filter(Boolean);
  const student = (id: string | null) => {
    const st = db.students.find((x) => x.id === id);
    return st ? `${st.firstName} ${st.lastName}` : null;
  };
  // Where a row opens (0085): the record the work was on. Team queue rows open the student or application.
  const linkOf = (r: FigureRow): string | null => r.link
    ?? (queue && r.record_id?.startsWith('a:') ? `applications?open=${r.record_id.slice(2)}` : queue && r.student_id ? `students/${r.student_id}#applications` : null);
  const open_ = (r: FigureRow) => { const l = linkOf(r); if (l) { onClose(); navigate(`${scoped.base}/${l}`); } };
  const who = (r: FigureRow) => r.student ? `${r.student}${r.student_no ? ` · STU${String(r.student_no).padStart(6, '0')}` : ''}` : null;
  return (
    <Modal open={open} onClose={onClose} size="lg" title={label}
      subtitle={metric?.kind === 'workload' ? 'Current workload — applications assigned to you right now'
        : metric?.kind === 'pending' ? 'Open right now — the records behind this figure and why each counts'
        : metric?.team ? `${metric?.value ?? 0} recorded by the team this day — each line shows the record, the change and who recorded it`
        : `${metric?.value ?? 0} from the work recorded for this day — each line shows the record and the change that counted`}>
      {queue && metric?.kind === 'pending' && PENDING_HELP[metric.pending ?? ''] && <p className="mb-3 text-sm text-ink-soft">{PENDING_HELP[metric.pending ?? '']}</p>}
      {metric?.kind === 'pending' && !queue ? (
        <p className="text-sm text-ink-soft">{PENDING_HELP[metric.pending ?? ''] ?? 'Open items.'} <b className="text-heading">{metric.value}</b> open now. They are listed in your task queue on the Dashboard and in the Agency List.</p>
      ) : metric?.kind === 'workload' ? (
        apps.length === 0 ? <EmptyState icon={Inbox} title="Nothing in this stage" /> : (
          <ul className="divide-y divide-line">
            {apps.map((a) => a && (
              <li key={a.id} className="flex items-center justify-between gap-3 py-2.5 text-sm">
                <span><b className="text-heading">{a.ref}</b> · {student(a.studentId) ?? 'Student'}</span>
                <Badge tone="slate">{a.status}</Badge>
              </li>
            ))}
          </ul>
        )
      ) : rows === null ? (
        <div className="space-y-2" aria-busy="true">{Array.from({ length: 3 }, (_, i) => <div key={i} className="h-14 animate-pulse rounded-xl bg-canvas" />)}</div>
      ) : rows.length === 0 ? (
        <EmptyState icon={Inbox} title={queue ? 'Nothing open' : 'No recorded work yet'} description={queue ? undefined : 'CRM actions you take and work you log appear here automatically.'} />
      ) : (
        <ul className="divide-y divide-line">
          {rows.map((r, i) => (
            <li key={r.activity_id ?? `${r.student_id}-${i}`} className={cn('flex flex-wrap items-start justify-between gap-3 py-3 text-sm', r.voided && 'opacity-50')}>
              <div className={cn('min-w-0 flex-1', linkOf(r) && '-mx-2 cursor-pointer rounded-lg px-2 hover:bg-canvas')} role={linkOf(r) ? 'link' : undefined}
                tabIndex={linkOf(r) ? 0 : undefined} onClick={() => open_(r)} onKeyDown={(e) => { if (e.key === 'Enter') open_(r); }}
                title={linkOf(r) ? 'Open this record' : undefined}>
                <div className="flex flex-wrap items-center gap-2">
                  {queue ? <span className="font-semibold text-heading">{r.record_kind && r.record_kind !== 'Application' && r.record_kind !== 'Escalation' ? r.record_name : who(r) ?? r.record_name ?? 'Student'}</span>
                    : <span className="font-semibold text-heading">{r.what}{(r.quantity ?? 1) > 1 && <span className="text-ink-soft"> × {r.quantity}</span>}</span>}
                  {r.occurred_at && <span className="text-xs text-ink-mute">{companyTime(r.occurred_at)} · {r.source === 'crm' ? 'Recorded from the CRM' : 'Logged'}</span>}
                  {queue && r.record_kind && r.record_kind !== 'Application' && r.record_kind !== 'Escalation' && <span className="text-xs text-ink-mute">{r.record_kind}</span>}
                  {queue && r.state && <Badge tone="slate">{r.state}</Badge>}
                  {!queue && metric?.team && r.done_by && <span className="text-xs text-ink-soft">by {r.done_by}</span>}
                  {r.voided && <Badge tone="slate">Removed</Badge>}
                </div>
                {!queue && (r.record_name || who(r)) && (
                  <div className="mt-0.5 flex flex-wrap items-center gap-1.5 text-[13px] text-heading">
                    {r.record_kind && r.record_kind !== 'Student' && <span className="text-xs text-ink-mute">{r.record_kind}:</span>}
                    <span className={cn(linkOf(r) && 'font-medium text-rust')}>{r.record_kind === 'Student' || r.record_kind === 'Application' ? (who(r) ?? r.record_name) : r.record_name ?? who(r)}</span>
                    {r.record_kind && r.record_kind !== 'Student' && r.record_kind !== 'Application' && who(r) && <span className="text-xs text-ink-soft">· {who(r)}</span>}
                    {linkOf(r) && <ExternalLink className="h-3 w-3 text-ink-mute" aria-hidden />}
                  </div>
                )}
                {queue && linkOf(r) && <div className="text-xs font-medium text-rust">Open →</div>}
                {r.application && <div className="text-xs text-ink-soft">{r.application}</div>}
                {(r.from_value || r.to_value) && <div className="mt-0.5 text-xs text-ink-soft">Changed: <span className="line-through decoration-ink-mute/40">{r.from_value ?? '—'}</span> → <b className="text-heading">{r.to_value ?? '—'}</b></div>}
                {(r.why || r.why_q) && <div className="mt-0.5 text-xs text-ink-mute">Why it counts: {r.why ?? r.why_q}</div>}
                {r.note && <div className="mt-0.5 text-xs text-ink-mute">“{r.note}”</div>}
              </div>
              {!queue && canVoid && r.activity_id && !r.voided && (r.source === 'logged' || employeeId !== undefined) && (
                <Button size="sm" variant="secondary" onClick={() => setVoiding({ id: String(r.activity_id), reason: '' })}>Correct</Button>
              )}
            </li>
          ))}
        </ul>
      )}
      <Modal open={!!voiding} onClose={() => setVoiding(null)} size="sm" title="Correct this activity" subtitle="It stops counting and is kept in the history with your reason."
        footer={<><Button variant="secondary" onClick={() => setVoiding(null)}>Cancel</Button>
          <Button disabled={(voiding?.reason.trim().length ?? 0) < 3} onClick={async () => {
            if (!voiding) return;
            const r = await call('void_work_activity', { p_id: Number(voiding.id), p_reason: voiding.reason }, { refresh: ['activities'], success: 'Activity corrected' });
            if (r.ok) { setVoiding(null); setRev((n) => n + 1); }
          }}>Remove from report</Button></>}>
        <Field label="Reason" required><Input value={voiding?.reason ?? ''} onChange={(e) => setVoiding((v) => (v ? { ...v, reason: e.target.value } : v))} placeholder="e.g. Logged twice by mistake" /></Field>
      </Modal>
    </Modal>
  );
}

/** Quick Log: record work done outside the CRM (calls, meetings, LinkedIn, training…). */
export function QuickLogModal({ open, onClose, types }: { open: boolean; onClose: () => void; types: string[] }) {
  const { data, call } = useHR();
  const options = data.activityTypes.filter((t) => t.source === 'logged' && (types.length === 0 || types.includes(t.id)));
  const [type, setType] = useState('');
  const [qty, setQty] = useState('1');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const rid = useRef<string>('');
  useEffect(() => {
    if (open) {
      setType(options[0]?.id ?? '');
      setQty('1');
      setNote('');
      rid.current = crypto.randomUUID();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, types.join()]);
  const submit = async () => {
    setBusy(true);
    const r = await call('log_work_activity', { p_type: type, p_quantity: Number(qty), p_note: note || null, p_request_id: rid.current },
      { refresh: ['activities'], success: 'Work logged', successDetail: 'Your daily report updates automatically.' });
    setBusy(false);
    if (r.ok) onClose();
  };
  return (
    <Modal open={open} onClose={onClose} size="sm" title="Log work" subtitle="For work done outside the CRM. CRM actions are recorded automatically."
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button disabled={busy || !type || !(Number(qty) >= 1)} onClick={submit}>{busy ? 'Saving…' : 'Log work'}</Button></>}>
      <div className="space-y-4">
        <Field label="What did you do?" required>
          <Select value={type} onChange={(e) => setType(e.target.value)} searchable={options.length > 8}>
            {options.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
          </Select>
        </Field>
        <Field label="How many?" required><Input inputMode="numeric" value={qty} onChange={(e) => setQty(e.target.value.replace(/\D/g, '').slice(0, 3))} /></Field>
        <Field label="Note (optional)"><Input value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Agencies in Kochi" maxLength={500} /></Field>
      </div>
    </Modal>
  );
}

// ------------------------------------------------------------------ report detail + review

export function ReportDetailModal({ report, onClose, canReview }: { report?: DailyReport; onClose: () => void; canReview?: boolean }) {
  const { data, call } = useHR();
  const lk = useHRLookup();
  const [comment, setComment] = useState('');
  const [busy, setBusy] = useState(false);
  const [events, setEvents] = useState<{ action: string; at: string; actorId: string | null; comment: string | null }[]>([]);
  const live = data.reports.find((r) => r.id === report?.id) ?? report;
  const tpl: ReportTemplate | undefined = data.templates.find((t) => t.id === live?.templateId && t.version === live?.templateVersion);
  // The day's recorded work behind the figures (live data; the submitted figures stay as submitted).
  const timeline = useWorkTimeline(live?.reportDate ?? '', live?.employeeId, live?.updatedAt);
  // The same report data as the employee's screen and PDF: the submitted snapshot when there is one.
  const snapshot = Array.isArray(live?.timelineSnapshot) ? (live!.timelineSnapshot as TimelineRow[]) : null;
  const reportView = live && tpl ? buildReportView({
    template: tpl, metrics: live.metricDetails && Object.keys(live.metricDetails).length ? live.metricDetails : live.metrics, notes: live.notes,
    employee: lk.name(live.employeeId), designation: lk.designation.get(live.designationId)?.name ?? live.designationId,
    department: live.departmentId ? lk.department.get(live.departmentId)?.name ?? null : null, date: live.reportDate, status: live.status,
    submittedAt: live.submittedAt, live: live.status === 'Draft' || live.status === 'Correction Requested', timeline: snapshot ?? timeline.rows,
    pending: (live.pendingSnapshot ?? null) as PendingWork | null,
  }) : null;
  const [pdfBusy, setPdfBusy] = useState(false);
  useEffect(() => {
    setComment('');
    if (!report) return;
    let alive = true;
    void import('../auth/auth').then(async ({ supabase }) => {
      if (!supabase) return;
      const { data: ev } = await supabase.from('daily_report_events').select('action, at, actor_id, comment').eq('report_id', report.id).order('at');
      if (alive) setEvents((ev ?? []).map((e) => ({ action: e.action, at: e.at, actorId: e.actor_id, comment: e.comment })));
    });
    return () => {
      alive = false;
    };
  }, [report?.id, live?.updatedAt]);
  const act = async (action: 'review' | 'approve' | 'request_correction') => {
    if (!live) return;
    setBusy(true);
    const r = await call('review_daily_report', { p_id: live.id, p_action: action, p_comment: comment || null }, {
      refresh: ['reports'], success: action === 'approve' ? 'Report approved' : action === 'review' ? 'Marked as reviewed' : 'Correction requested',
    });
    setBusy(false);
    if (r.ok) setComment('');
  };
  const st = live?.status;
  return (
    <Modal
      open={!!live}
      onClose={onClose}
      size="wide"
      title={live ? `${lk.name(live.employeeId)} · ${fmtDay(live.reportDate)}` : ''}
      subtitle={live ? `${lk.designation.get(live.designationId)?.name ?? live.designationId}${live.departmentId ? ` · ${lk.department.get(live.departmentId)?.name ?? ''}` : ''} · reports to ${lk.name(live.managerId)}` : undefined}
      footer={canReview && live && st !== 'Draft' && st !== 'Correction Requested' ? (
        <div className="flex w-full flex-col gap-3 sm:flex-row sm:items-end">
          <Field label="Comment" className="flex-1"><Input value={comment} onChange={(e) => setComment(e.target.value)} placeholder="Required when requesting a correction" /></Field>
          <div className="flex flex-wrap gap-2">
            <Button variant="secondary" disabled={busy} onClick={() => act('request_correction')}>Request correction</Button>
            {st === 'Submitted' && <Button variant="secondary" disabled={busy} onClick={() => act('review')}>Mark reviewed</Button>}
            {(st === 'Submitted' || st === 'Reviewed') && <Button disabled={busy} icon={CheckCircle2} onClick={() => act('approve')}>Approve</Button>}
          </div>
        </div>
      ) : undefined}
    >
      {live && (
        <div className="space-y-5">
          <div className="flex flex-wrap items-center gap-2 text-sm">
            <Badge tone={reportTone[live.status]} dot>{live.status}</Badge>
            {live.submittedAt && <span className="text-ink-soft">Submitted {formatDateTime(live.submittedAt)}</span>}
            {live.reviewedAt && <span className="text-ink-soft">· {live.status === 'Correction Requested' ? 'Returned' : 'Reviewed'} by {lk.name(live.reviewedBy)}</span>}
          </div>
          {live.reviewComment && <Alert tone={live.status === 'Correction Requested' ? 'warning' : 'info'} title="Reviewer comment">{live.reviewComment}</Alert>}
          <div className="flex justify-end">
            <Button size="sm" variant="secondary" icon={FileDown} disabled={!reportView || pdfBusy} loading={pdfBusy}
              onClick={async () => { if (!reportView) return; setPdfBusy(true); try { await downloadReportPdf(reportView); } finally { setPdfBusy(false); } }}>Download PDF</Button>
          </div>
          <WorkTimeline rows={snapshot ?? timeline.rows} error={snapshot ? undefined : timeline.error} title={snapshot ? 'Recorded work that day (as submitted)' : 'Recorded work that day (live)'} />
          {reportView && (reportView.pending?.length || reportView.pendingNotes.length) ? (
            <Card><CardHeader title="Pending work (as submitted)" />
              <ul className="space-y-1.5 px-5 pb-5 text-sm">
                {(reportView.pending ?? []).map((i, n) => <li key={n} className="flex justify-between gap-3"><span className="text-heading">{i.title}</span><span className={i.overdue ? 'text-xs font-semibold text-red-600' : 'text-xs text-ink-mute'}>{i.overdue ? 'Overdue · ' : ''}{i.when}</span></li>)}
                {reportView.pendingNotes.map((n) => <li key={n} className="text-xs text-ink-soft">{n}</li>)}
              </ul></Card>
          ) : null}
          {tpl ? (
            tpl.sections.map((s) => (
              <section key={s.id} className="rounded-2xl border border-line p-4">
                <h4 className="mb-3 font-display text-sm font-semibold text-heading">{s.title}</h4>
                <dl className="grid gap-x-6 gap-y-2 sm:grid-cols-2">
                  {s.fields.map((f) => (
                    <div key={f.key} className={cn(f.type === 'text' ? 'sm:col-span-2' : 'flex items-baseline justify-between gap-3 border-b border-dashed border-line pb-1.5')}>
                      <dt className={cn('text-[13px] text-ink-soft', f.type === 'text' && 'text-[11px] font-semibold uppercase tracking-wider text-ink-mute')}>{f.label}</dt>
                      <dd className={cn('text-heading', f.type === 'count' ? 'font-semibold tabular-nums' : 'mt-1 whitespace-pre-line text-sm')}>
                        {f.type === 'count' ? (live.metrics[f.key] ?? <span className="font-normal text-ink-mute">—</span>) : live.notes[f.key] || <span className="italic text-ink-mute">Not provided</span>}
                        {f.type === 'count' && live.sources[f.key] === 'crm' && <Badge tone="teal" className="ml-2">CRM</Badge>}
                      </dd>
                    </div>
                  ))}
                </dl>
              </section>
            ))
          ) : (
            <p className="text-ink-mute">Template not available.</p>
          )}
          {events.length > 0 && (
            <section>
              <h4 className="mb-2 font-display text-sm font-semibold text-heading">History</h4>
              <ol className="space-y-1.5 text-[13px] text-ink-soft">
                {events.map((e, i) => (
                  <li key={i}><span className="font-medium text-heading">{e.action.replace(/_/g, ' ')}</span> · {lk.name(e.actorId)} · {formatDateTime(e.at)}{e.comment ? ` — ${e.comment}` : ''}</li>
                ))}
              </ol>
            </section>
          )}
        </div>
      )}
    </Modal>
  );
}

// ------------------------------------------------------------------ approvals

type ApprovalKind = 'leave' | 'early' | 'corrections' | 'reports';

/** Pending requests the signed-in user may decide (database decides who sees what). */
export function ApprovalsPanel({ kinds = ['leave', 'early', 'corrections', 'reports'], onlyTeam }: { kinds?: ApprovalKind[]; onlyTeam?: boolean }) {
  const { data, call } = useHR();
  const lk = useHRLookup();
  const { session } = useStore();
  const confirm = useConfirm();
  const me = session?.userId;
  const hr = session?.userRole === 'super_admin' || (session?.permissions ?? []).includes('hr');
  const teamIds = useMemo(() => {
    const ids = new Set<string>();
    const walk = (m: string) => data.employees.filter((e) => e.reportingManagerId === m && !ids.has(e.id)).forEach((e) => { ids.add(e.id); walk(e.id); });
    if (me) walk(me);
    return ids;
  }, [data.employees, me]);
  const mine = (emp: string) => emp !== me && (onlyTeam ? teamIds.has(emp) : true);
  const leave = data.leaveRequests.filter((r) => r.status === 'Pending' && mine(r.employeeId));
  const early = data.earlyCheckouts.filter((r) => r.status === 'Pending' && mine(r.employeeId));
  const corr = data.corrections.filter((r) => r.status === 'Pending' && mine(r.employeeId));
  const reps = data.reports.filter((r) => (r.status === 'Submitted' || r.status === 'Reviewed') && mine(r.employeeId));
  const counts: Record<ApprovalKind, number> = { leave: leave.length, early: early.length, corrections: corr.length, reports: reps.length };
  const labels: Record<ApprovalKind, string> = { leave: 'Leave', early: 'Early checkout', corrections: 'Attendance corrections', reports: 'Daily reports' };
  const [tab, setTab] = useState<ApprovalKind>(kinds[0]);
  const [viewing, setViewing] = useState<DailyReport>();
  const [override, setOverride] = useState<{ id: string; reason: string } | null>(null);
  const usedThisMonth = (emp: string, date: string) =>
    data.earlyCheckouts.filter((x) => x.employeeId === emp && x.status === 'Approved' && x.workDate.slice(0, 7) === date.slice(0, 7)).length;
  const limit = Number((data.settings.find((s) => s.key === 'early_checkout_monthly_limit')?.value as number | undefined) ?? 2);

  const decide = async (fn: string, id: string, approve: boolean, refresh: ('leaveRequests' | 'balances' | 'earlyCheckouts' | 'corrections' | 'attendance')[], extra: Record<string, unknown> = {}) => {
    let comment: string | null = null;
    if (!approve) {
      const ok = await confirm({ title: 'Reject this request?', message: 'The employee is notified.', confirmLabel: 'Reject', danger: true });
      if (!ok) return;
      comment = 'Rejected';
    }
    await call(fn, { p_id: id, p_approve: approve, p_comment: comment, ...extra }, { refresh, success: approve ? 'Approved' : 'Rejected' });
  };

  const Row = ({ who, title, sub, children }: { who: string; title: ReactNode; sub?: ReactNode; children: ReactNode }) => (
    <li className="flex flex-col gap-3 py-3 sm:flex-row sm:items-center sm:justify-between">
      <div className="min-w-0">
        <div className="font-semibold text-heading">{lk.name(who)}</div>
        <div className="text-sm text-ink-soft">{title}</div>
        {sub && <div className="mt-0.5 text-xs text-ink-mute">{sub}</div>}
      </div>
      <div className="flex shrink-0 gap-2">{children}</div>
    </li>
  );

  return (
    <Card className="p-5">
      <Tabs value={tab} onChange={setTab} className="mb-2" tabs={kinds.map((k) => ({ value: k, label: labels[k], count: counts[k] }))} />
      {counts[tab] === 0 ? (
        <EmptyState icon={Inbox} title="Nothing waiting" description="New requests appear here automatically." />
      ) : (
        <ul className="divide-y divide-line">
          {tab === 'leave' && leave.map((r) => (
            <Row key={r.id} who={r.employeeId}
              title={`${lk.leaveType.get(r.leaveType)?.name ?? r.leaveType} · ${fmtDay(r.startDate)}${r.endDate !== r.startDate ? ` – ${fmtDay(r.endDate)}` : ''}${r.halfDaySession ? ` · ${r.halfDaySession === 'morning' ? 'Morning Leave' : 'Afternoon Leave'}` : ''} · ${String(Number(r.days))} day(s)`}
              sub={<>
                {lk.department.get(lk.employee.get(r.employeeId)?.departmentId ?? '')?.name ?? 'No department'}
                {(() => { const b = data.balances.find((x) => x.employeeId === r.employeeId && x.leaveType === r.leaveType); return b ? ` · ${b.available + b.pending} ${b.name} left before this request` : lk.leaveType.get(r.leaveType)?.paid === false ? ' · unpaid (Loss of Pay)' : ''; })()}
                {` · ${r.reason ? `Reason: ${r.reason}` : 'No reason given'}`}
                {r.managerApprovedAt ? ` · approved by manager ${lk.name(r.managerApprovedBy)}, waiting for HR` : ''}
              </>}>
              <Button size="sm" variant="secondary" onClick={() => decide('decide_leave', r.id, false, ['leaveRequests', 'balances'])}>Reject</Button>
              <Button size="sm" disabled={!!r.managerApprovedAt && !hr} onClick={() => decide('decide_leave', r.id, true, ['leaveRequests', 'balances'])}>Approve</Button>
            </Row>
          ))}
          {tab === 'early' && early.map((r) => {
            const used = usedThisMonth(r.employeeId, r.workDate);
            return (
              <Row key={r.id} who={r.employeeId} title={`Leave at ${companyTime(r.requestedTime)} on ${fmtDay(r.workDate)}`} sub={<>Reason: {r.reason} · {used}/{limit} used this month</>}>
                <Button size="sm" variant="secondary" onClick={() => decide('decide_early_checkout', r.id, false, ['earlyCheckouts'])}>Reject</Button>
                {used >= limit ? (
                  hr ? <Button size="sm" variant="secondary" icon={AlertTriangle} onClick={() => setOverride({ id: r.id, reason: '' })}>Exception…</Button> : <Badge tone="red">Limit reached</Badge>
                ) : (
                  <Button size="sm" onClick={() => decide('decide_early_checkout', r.id, true, ['earlyCheckouts', 'attendance'])}>Approve</Button>
                )}
              </Row>
            );
          })}
          {tab === 'corrections' && corr.map((r) => (
            <Row key={r.id} who={r.employeeId} title={`${CORRECTION_LABEL[r.correctionType]} · ${fmtDay(r.workDate)}`}
              sub={<>
                {r.requestedInAt && `In → ${companyTime(r.requestedInAt)} `}{r.requestedOutAt && `Out → ${companyTime(r.requestedOutAt)} `}
                {r.requestedBreakMinutes != null && `Break → ${r.requestedBreakMinutes} min `}· {r.reason}
                {r.original && ` · recorded: in ${companyTime(r.original.punch_in_at as string)}, out ${companyTime(r.original.punch_out_at as string)}`}
              </>}>
              <Button size="sm" variant="secondary" onClick={() => decide('decide_attendance_correction', r.id, false, ['corrections'])}>Reject</Button>
              <Button size="sm" onClick={() => decide('decide_attendance_correction', r.id, true, ['corrections', 'attendance'])}>Approve</Button>
            </Row>
          ))}
          {tab === 'reports' && reps.map((r) => (
            <Row key={r.id} who={r.employeeId} title={`${lk.designation.get(r.designationId)?.name ?? ''} · ${fmtDay(r.reportDate)}`} sub={<Badge tone={reportTone[r.status]}>{r.status}</Badge>}>
              <Button size="sm" icon={FileText} onClick={() => setViewing(r)}>Open</Button>
            </Row>
          ))}
        </ul>
      )}
      <ReportDetailModal report={viewing} onClose={() => setViewing(undefined)} canReview />
      <Modal open={!!override} onClose={() => setOverride(null)} size="sm" title="Approve beyond the monthly limit"
        subtitle="This exception is recorded in the audit log with your reason."
        footer={<><Button variant="secondary" onClick={() => setOverride(null)}>Cancel</Button>
          <Button disabled={(override?.reason.trim().length ?? 0) < 5} onClick={async () => {
            if (!override) return;
            const r = await call('decide_early_checkout', { p_id: override.id, p_approve: true, p_comment: null, p_override: true, p_override_reason: override.reason }, { refresh: ['earlyCheckouts', 'attendance'], success: 'Exception approved' });
            if (r.ok) setOverride(null);
          }}>Approve exception</Button></>}>
        <Field label="Reason for the exception" required><Textarea rows={3} value={override?.reason ?? ''} onChange={(e) => setOverride((o) => (o ? { ...o, reason: e.target.value } : o))} /></Field>
      </Modal>
    </Card>
  );
}

// ------------------------------------------------------------------ punch card

type Loc = { status: 'captured'; latitude: number; longitude: number; accuracy: number | null; captured_at: string } | { status: 'denied' | 'unavailable' };

/** Asks the browser for the current position once (only when the employee presses a punch button). */
function captureLocation(): Promise<Loc> {
  return new Promise((resolve) => {
    if (!('geolocation' in navigator)) return resolve({ status: 'unavailable' });
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ status: 'captured', latitude: p.coords.latitude, longitude: p.coords.longitude, accuracy: p.coords.accuracy ?? null, captured_at: new Date(p.timestamp).toISOString() }),
      (e) => resolve({ status: e.code === e.PERMISSION_DENIED ? 'denied' : 'unavailable' }),
      { enableHighAccuracy: true, timeout: 12000, maximumAge: 0 },
    );
  });
}

export function useMyToday() {
  const { data } = useHR();
  const { session } = useStore();
  const today = companyDate();
  return useMemo(() => {
    const mine = data.attendance.filter((a) => a.employeeId === session?.userId);
    return mine.find((a) => a.workDate === today) ?? mine.find((a) => a.state === 'Checked In' || a.state === 'On Break');
  }, [data.attendance, session?.userId, today]);
}

// In-flight clock action, shared by every clock control on the page (header pill and punch
// card), like BEClock in Broken English Studio: while a tap is running every control shows
// progress and is locked, and right after a change they stay locked for a moment so a repeated
// tap cannot hit the new button. Controls only change after the database has saved the action.
type ClockKind = 'in' | 'out' | 'break_start' | 'break_end';
let clockSnap: { busy: ClockKind | null; slow: boolean; coolingDown: boolean; locMsg: string | null } = { busy: null, slow: false, coolingDown: false, locMsg: null };
const clockListeners = new Set<() => void>();
const setClock = (patch: Partial<typeof clockSnap>) => {
  clockSnap = { ...clockSnap, ...patch };
  clockListeners.forEach((l) => l());
};
const subscribeClock = (l: () => void) => {
  clockListeners.add(l);
  return () => clockListeners.delete(l);
};

/** Today's attendance, live worked time and the clock actions (one implementation for every control). */
export function useClockFlow() {
  const { data, call, load, now, setting } = useHR();
  const { session } = useStore();
  const toast = useToast();
  const confirm = useConfirm();
  const today = useMyToday();
  const clock = useSyncExternalStore(subscribeClock, () => clockSnap);
  const [tick, setTick] = useState(0);
  const policy = setting<string>('location_policy', 'optional');
  const open = today && (today.state === 'Checked In' || today.state === 'On Break');
  const openBreak = useMemo(() => (today ? data.breaks.find((b) => b.sessionId === today.id && !b.endAt) : undefined), [data.breaks, today]);
  useEffect(() => {
    if (!open) return;
    const t = window.setInterval(() => setTick((n) => n + 1), 1000);
    return () => window.clearInterval(t);
  }, [open]);
  // The day ends at its cutoff (midnight, or the overnight shift's cutoff): the server closes the
  // session; re-read so the timer stops and Clock In comes back, even before the realtime event.
  const cutoffMs = today?.cutoffAt ? new Date(today.cutoffAt).getTime() : null;
  const pastCutoff = !!open && cutoffMs !== null && now().getTime() >= cutoffMs;
  useEffect(() => {
    if (pastCutoff) void load(['attendance', 'breaks']);
  }, [pastCutoff, load]);
  // Live figures from server timestamps and the server clock offset.
  const live = useMemo(() => {
    if (!today?.effIn) return null;
    const end = today.effOut ? new Date(today.effOut) : now();
    const gross = (end.getTime() - new Date(today.effIn).getTime()) / 60000;
    const closedBreaks = data.breaks.filter((b) => b.sessionId === today.id && b.endAt).reduce((s, b) => s + (new Date(b.endAt!).getTime() - new Date(b.startAt).getTime()) / 60000, 0);
    const running = openBreak ? (now().getTime() - new Date(openBreak.startAt).getTime()) / 60000 : 0;
    const brk = today.state === 'Checked Out' ? today.breakMinutes : closedBreaks + running;
    return { gross, brk, net: Math.max(0, gross - brk), running };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [today, data.breaks, openBreak, now, tick]);

  // One request id per tap: a retry after a dropped connection (or a second tab) replays the
  // first result on the server instead of acting twice.
  const run = async (kind: ClockKind, loc: unknown, success: string) => {
    setClock({ busy: kind, slow: false });
    const slowTimer = window.setTimeout(() => setClock({ slow: true }), 4000);
    const id = crypto.randomUUID();
    const args = { p_kind: kind, p_request_id: id, p_location: loc };
    let r = await call('clock_action', args, { quiet: true });
    if (!r.ok && /fetch|network|timeout|load failed/i.test(r.error)) r = await call('clock_action', args, { quiet: true });
    await load(['attendance', 'breaks']);
    window.clearTimeout(slowTimer);
    setClock({ busy: null, slow: false, coolingDown: true });
    window.setTimeout(() => setClock({ coolingDown: false }), 1200);
    if (r.ok) toast.success(success, companyTime(now()));
    else toast.error('Not saved', r.error);
    return r;
  };

  /** Is today a day off for me? Returns its label (holiday name, Saturday off…) or null. */
  const dayOffLabel = async () => {
    if (!supabase || !session) return null;
    const d = companyDate(now());
    const hol = data.holidays.find((h) => h.active && h.holidayDate === d);
    const { data: working } = await supabase.rpc('is_working_day', { p_emp: session.userId, p_date: d });
    if (working !== false) return null;
    if (hol) return `Holiday · ${hol.name}`;
    const cal = data.calendar.find((c) => c.workDate === d);
    return cal?.kind === 'saturday_off' ? 'Saturday off' : 'Weekly off';
  };

  const punch = async (fn: 'punch_in' | 'punch_out', opts: { skipDayOffCheck?: boolean } = {}) => {
    if (clockSnap.busy || clockSnap.coolingDown) return;
    if (fn === 'punch_in' && !opts.skipDayOffCheck) {
      // Same as Broken English Studio: clocking in on a holiday / weekly off is allowed, but confirmed first.
      const off = await dayOffLabel();
      if (off) {
        const ok = await confirm({ title: 'Clock in on a day off?', message: `${off} — no clock-in is needed. Clock in only if you are actually working today.`, confirmLabel: 'Clock in' });
        if (!ok) return;
      }
    }
    if (fn === 'punch_out' && live && today && live.net < today.requiredMinutes) {
      const hasApproval = data.earlyCheckouts.some((e) => e.employeeId === today.employeeId && e.workDate === today.workDate && e.status === 'Approved');
      const ok = await confirm({
        title: 'Clock out before completing your hours?',
        message: `You have worked ${hm(live.net)} of ${hm(today.requiredMinutes)}.${hasApproval ? ' Your early checkout is approved.' : ' This will be marked as an early checkout. Request approval first if this is an emergency.'}`,
        confirmLabel: 'Clock out',
      });
      if (!ok) return;
    }
    setClock({ busy: fn === 'punch_in' ? 'in' : 'out', locMsg: null });
    const loc = await captureLocation();
    if (loc.status !== 'captured') {
      setClock({ locMsg: loc.status === 'denied'
        ? policy === 'required' ? 'Location permission is off. Your company requires location to punch — allow it in the browser settings, or request an attendance correction.' : 'Location permission is off — punched without location' + (policy === 'approval' ? '; HR will verify this punch.' : '.')
        : 'Location is unavailable on this device — punched without location' + (policy === 'approval' ? '; HR will verify this punch.' : '.') });
    }
    const r = await run(fn === 'punch_in' ? 'in' : 'out', loc, fn === 'punch_in' ? 'Clocked in' : 'Clocked out');
    if (!r.ok && /location/i.test(r.error)) setClock({ locMsg: r.error });
    return r;
  };
  const brk = async (fn: 'break_start' | 'break_end') => {
    if (clockSnap.busy || clockSnap.coolingDown) return;
    await run(fn, {}, fn === 'break_start' ? 'Break started' : 'Break ended');
  };
  return { today, live, openBreak, clock, punch, brk, dayOffLabel, now };
}

/** Today's attendance (read-only): the actions live in the top navigation (AttendanceControl). */
export function PunchCard({ compact }: { compact?: boolean }) {
  const { today, live, openBreak, clock, now } = useClockFlow();
  const locMsg = clock.locMsg;
  const state = today?.state ?? 'Not Checked In';
  const pct = live && today ? Math.min(100, (live.net / Math.max(1, today.requiredMinutes)) * 100) : 0;
  return (
    <Card className={cn('overflow-hidden', compact ? 'p-5' : 'p-6')}>
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <div className="flex items-center gap-2 text-xs font-semibold uppercase tracking-wider text-ink-mute"><Clock className="h-3.5 w-3.5" /> Today · {fmtDay(companyDate(now()))}</div>
          <div className="mt-2 flex items-center gap-2">
            <Badge tone={stateTone[state]} dot>{state}</Badge>
            {today?.late && <Badge tone="amber">Late</Badge>}
            {today?.earlyCheckout && today.state === 'Checked Out' && <Badge tone={today.earlyCheckoutId ? 'blue' : 'red'}>{today.earlyCheckoutId ? 'Early (approved)' : 'Early checkout'}</Badge>}
          </div>
        </div>
        <div className="text-right">
          <div className="font-display text-3xl font-semibold tabular-nums text-heading">{live ? hm(live.net) : '0h 00m'}</div>
          <div className="text-xs text-ink-soft">net of {hm(today?.requiredMinutes ?? 480)} required</div>
        </div>
      </div>
      <div className="mt-4 h-2 overflow-hidden rounded-full bg-canvas"><div className="h-full rounded-full bg-gradient-to-r from-brand to-rust transition-all" style={{ width: `${pct}%` }} /></div>
      <dl className="mt-4 grid grid-cols-3 gap-3 text-sm">
        <div><dt className="text-xs text-ink-mute">In</dt><dd className="font-semibold text-heading">{companyTime(today?.effIn)}</dd></div>
        <div><dt className="text-xs text-ink-mute">Break</dt><dd className="font-semibold text-heading">{live ? hm(live.brk) : '—'}{openBreak && <span className="ml-1 text-xs font-normal text-amber-600">running</span>}</dd></div>
        <div><dt className="text-xs text-ink-mute">Out</dt><dd className="font-semibold text-heading">{companyTime(today?.effOut)}</dd></div>
      </dl>
      <p className="mt-4 text-[12px] text-ink-soft">Clock In, breaks and Clock Out are in the attendance control at the top of every page.</p>
      <p className="mt-3 flex items-start gap-1.5 text-[11px] text-ink-mute">
        {locMsg ? <MapPinOff className="mt-px h-3.5 w-3.5 shrink-0 text-amber-500" /> : <MapPin className="mt-px h-3.5 w-3.5 shrink-0" />}
        {locMsg ?? 'Your location is requested only when you punch in or out — never in the background. Times come from the server.'}
      </p>
    </Card>
  );
}

// ------------------------------------------------------------------ attendance table

const REVIEW_LABEL: Record<NonNullable<AttendanceDay['reviewStatus']>, { label: string; tone: Tone }> = {
  pending_review: { label: 'Pending review', tone: 'amber' },
  corrected: { label: 'Correction approved', tone: 'green' },
  reviewed: { label: 'Reviewed · not credited', tone: 'slate' },
};

export function AttendanceTable({ rows, showName, onVerify, onReopen, onReview, onCorrect }: {
  rows: AttendanceDay[]; showName?: boolean; onVerify?: (id: string) => void; onReopen?: (a: AttendanceDay) => void;
  /** HR / manager: settle an automatically closed day. */
  onReview?: (a: AttendanceDay) => void;
  /** Employee: request a correction for an automatically closed day. */
  onCorrect?: (a: AttendanceDay) => void;
}) {
  const lk = useHRLookup();
  if (!rows.length) return <EmptyState icon={Clock} title="No attendance in this period" />;
  return (
    <div className="overflow-x-auto">
      <table className="w-full min-w-[760px] text-sm">
        <thead>
          <tr className="border-b border-line text-left text-[11px] font-semibold uppercase tracking-wider text-ink-mute">
            {showName && <th className="py-2.5 pr-3">Employee</th>}
            <th className="py-2.5 pr-3">Date</th><th className="pr-3">In</th><th className="pr-3">Out</th><th className="pr-3 text-right">Gross</th>
            <th className="pr-3 text-right">Break</th><th className="pr-3 text-right">Net</th><th className="pr-3 text-right">Below</th><th className="pr-3 text-right">Extra</th><th className="pr-3">Status</th><th>Location</th>{(onReopen || onReview || onCorrect) && <th />}
          </tr>
        </thead>
        <tbody className="divide-y divide-line">
          {rows.map((a) => (
            <tr key={a.id}>
              {showName && <td className="py-2.5 pr-3 font-medium text-heading">{lk.name(a.employeeId)}</td>}
              <td className="py-2.5 pr-3 whitespace-nowrap">{fmtDay(a.workDate)}</td>
              <td className="pr-3 tabular-nums">{companyTime(a.effIn)}{a.correctedInAt && <span title={`Recorded ${companyTime(a.punchInAt)}`} className="ml-1 text-[10px] text-teal-600">corr.</span>}</td>
              <td className="pr-3 tabular-nums">
                {a.outKind === 'auto'
                  ? <span title={`${a.closureNote ?? 'Automatic clock-out'} · cutoff ${companyTime(a.autoClosedAt ?? a.cutoffAt)}`} className="text-red-600">{companyTime(a.autoClosedAt ?? a.cutoffAt)}<span className="ml-1 text-[10px]">auto</span></span>
                  : companyTime(a.effOut)}
                {a.correctedOutAt && <span title={a.punchOutAt ? `Recorded ${companyTime(a.punchOutAt)}` : a.autoClosedAt ? `Automatic clock-out at ${companyTime(a.autoClosedAt)}` : 'No clock-out recorded'} className="ml-1 text-[10px] text-teal-600">corr.</span>}
                {a.outKind === 'manual' && <span className="ml-1 text-[10px] text-ink-mute">manual</span>}
              </td>
              <td className="pr-3 text-right tabular-nums">{hm(a.grossMinutes)}</td>
              <td className="pr-3 text-right tabular-nums">{hm(a.breakMinutes)}</td>
              <td className="pr-3 text-right font-semibold tabular-nums text-heading">
                {a.outKind === 'auto' && a.unverifiedMinutes > 0
                  ? <span title={`Recorded ${hm(a.recordedMinutes)} until the automatic cutoff — unverified, not counted as work`}>{hm(0)}<span className="block text-[10px] font-normal text-amber-600">{hm(a.unverifiedMinutes)} unverified</span></span>
                  : hm(a.netMinutes)}
              </td>
              <td className="pr-3 text-right tabular-nums">{a.shortMinutes ? <span className="text-red-600" title={`Below the ${hm(a.requiredMinutes)} day`}>{hm(a.shortMinutes)}</span> : '—'}</td>
              <td className="pr-3 text-right tabular-nums">{a.extraMinutes ? <span className="text-emerald-600">+{hm(a.extraMinutes)}</span> : '—'}</td>
              <td className="pr-3">
                <span className="flex flex-wrap gap-1">
                  <Badge tone={stateTone[a.state]}>{a.state}</Badge>
                  {a.late && <Badge tone="amber">Late</Badge>}
                  {a.earlyCheckout && <Badge tone={a.earlyCheckoutId ? 'blue' : 'red'}>{a.earlyCheckoutId ? 'Early ✓' : 'Early'}</Badge>}
                  {a.reopenedAt && <span title={`Re-opened by HR: ${a.reopenReason ?? ''}${a.previousPunchOutAt ? ` · earlier clock-out ${companyTime(a.previousPunchOutAt)}` : ''}`}><Badge tone="violet">Re-opened</Badge></span>}
                  {a.reviewStatus && <span title={a.closureNote ?? undefined}><Badge tone={REVIEW_LABEL[a.reviewStatus].tone}>{REVIEW_LABEL[a.reviewStatus].label}</Badge></span>}
                  {a.correctionPending && <Badge tone="blue">Correction requested</Badge>}
                </span>
              </td>
              <td className="text-xs text-ink-soft">
                {[a.locationStatusIn, a.locationStatusOut].every((x) => x === 'captured') ? 'Captured' : [a.locationStatusIn, a.locationStatusOut].filter(Boolean).join(' / ') || '—'}
                {onVerify && a.locationStatusIn && a.locationStatusIn !== 'captured' && !a.locationVerifiedAt && (
                  <button type="button" className="ml-2 font-semibold text-rust hover:underline" onClick={() => onVerify(a.id)}>Verify</button>
                )}
                {a.locationVerifiedAt && <span className="ml-1 text-emerald-600">verified</span>}
              </td>
              {(onReopen || onReview || onCorrect) && (
                <td className="pl-3 text-right">
                  <span className="inline-flex gap-1.5">
                    {onReview && a.reviewStatus === 'pending_review' && a.closedReason === 'auto_midnight' && !a.correctionPending && (
                      <Button size="sm" onClick={() => onReview(a)}>Review</Button>
                    )}
                    {onCorrect && a.outKind === 'auto' && a.reviewStatus === 'pending_review' && !a.correctionPending && (
                      <Button size="sm" variant="secondary" onClick={() => onCorrect(a)}>Request correction</Button>
                    )}
                    {onReopen && a.punchInAt && (a.state === 'Checked Out' || a.state === 'Missing Punch-out') && (!a.cutoffAt || new Date(a.cutoffAt).getTime() > Date.now()) && (
                      <Button size="sm" variant="secondary" onClick={() => onReopen(a)}>Re-open</Button>
                    )}
                  </span>
                </td>
              )}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

// ------------------------------------------------------------------ correction + early checkout requests

export function CorrectionRequestModal({ open, onClose, date }: { open: boolean; onClose: () => void; date?: string }) {
  const { call } = useHR();
  const [d, setD] = useState({ date: date ?? companyDate(), type: 'missed_punch_out' as keyof typeof CORRECTION_LABEL, inT: '', outT: '', brk: '', reason: '', details: '' });
  const initial = useRef(date);
  useEffect(() => {
    if (open) setD({ date: date ?? initial.current ?? companyDate(), type: 'missed_punch_out', inT: '', outT: '', brk: '', reason: '', details: '' });
  }, [open, date]);
  const [busy, setBusy] = useState(false);
  const needsIn = d.type === 'missed_punch_in' || d.type === 'technical';
  const needsOut = d.type === 'missed_punch_out' || d.type === 'missed_punch_in' || d.type === 'technical';
  const submit = async () => {
    setBusy(true);
    const r = await call('request_attendance_correction', {
      p_date: d.date, p_type: d.type,
      p_in: needsIn && d.inT ? companyInstant(d.date, d.inT) : null,
      p_out: needsOut && d.outT ? companyInstant(d.date, d.outT) : null,
      p_break_minutes: d.type === 'break_timing' || (d.type === 'technical' && d.brk) ? Number(d.brk || 0) : null,
      p_reason: d.reason, p_details: d.details || null,
    }, { refresh: ['corrections'], success: 'Correction requested', successDetail: 'Your manager or HR will review it.' });
    setBusy(false);
    if (r.ok) onClose();
  };
  return (
    <Modal open={open} onClose={onClose} title="Request attendance correction" subtitle="Your recorded times are kept; the corrected times apply only after approval."
      dirty={!!(d.reason || d.inT || d.outT)} footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button disabled={busy || d.reason.trim().length < 3} onClick={submit}>Submit request</Button></>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Attendance date" required><Input type="date" value={d.date} max={companyDate()} onChange={(e) => setD({ ...d, date: e.target.value })} /></Field>
        <Field label="Correction type" required>
          <div className="grid grid-cols-2 gap-1.5">
            {(Object.keys(CORRECTION_LABEL) as (keyof typeof CORRECTION_LABEL)[]).map((k) => (
              <button key={k} type="button" onClick={() => setD({ ...d, type: k })} className={cn('rounded-lg border px-2 py-1.5 text-xs font-semibold transition', d.type === k ? 'border-rust bg-brand-50 text-rust dark:bg-brand-500/10' : 'border-line text-ink-soft')}>{CORRECTION_LABEL[k]}</button>
            ))}
          </div>
        </Field>
        {needsIn && <Field label="Correct punch-in time" required={d.type === 'missed_punch_in'}><TimePicker value={d.inT} onChange={(v) => setD({ ...d, inT: v })} /></Field>}
        {needsOut && <Field label="Correct punch-out time" required={d.type === 'missed_punch_out'}><TimePicker value={d.outT} onChange={(v) => setD({ ...d, outT: v })} /></Field>}
        {(d.type === 'break_timing' || d.type === 'technical') && (
          <Field label="Correct total break (minutes)" required={d.type === 'break_timing'}><Input inputMode="numeric" value={d.brk} onChange={(e) => setD({ ...d, brk: e.target.value.replace(/\D/g, '').slice(0, 3) })} /></Field>
        )}
        <Field label="Reason" required className="sm:col-span-2"><Input value={d.reason} onChange={(e) => setD({ ...d, reason: e.target.value })} placeholder="e.g. Forgot to punch out after the client meeting" /></Field>
        <Field label="Supporting details (optional)" className="sm:col-span-2"><Textarea rows={3} value={d.details} onChange={(e) => setD({ ...d, details: e.target.value })} /></Field>
      </div>
    </Modal>
  );
}

export function EarlyCheckoutModal({ open, onClose }: { open: boolean; onClose: () => void }) {
  const { data, call, now, setting } = useHR();
  const { session } = useStore();
  const [time, setTime] = useState('');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (open) { setTime(''); setReason(''); }
  }, [open]);
  const limit = Number(setting<number>('early_checkout_monthly_limit', 2));
  const month = companyDate(now()).slice(0, 7);
  const used = data.earlyCheckouts.filter((e) => e.employeeId === session?.userId && e.status === 'Approved' && e.workDate.slice(0, 7) === month).length;
  const left = Math.max(0, limit - used);
  const submit = async () => {
    setBusy(true);
    const r = await call('request_early_checkout', { p_time: companyInstant(companyDate(now()), time), p_reason: reason }, { refresh: ['earlyCheckouts'], success: 'Early checkout requested', successDetail: 'Your manager will review it.' });
    setBusy(false);
    if (r.ok) onClose();
  };
  return (
    <Modal open={open} onClose={onClose} size="sm" title="Request early checkout" subtitle={`Emergencies only · manager approval required · ${left} of ${limit} left this month`}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button disabled={busy || !time || reason.trim().length < 5 || left === 0} onClick={submit}>Submit</Button></>}>
      {left === 0 ? (
        <Alert tone="warning" title="Monthly limit reached">You have used all {limit} early checkouts this month. Contact HR for exceptional cases.</Alert>
      ) : (
        <div className="space-y-4">
          <Field label="Leave at (today)" required><TimePicker value={time} onChange={setTime} /></Field>
          <Field label="Emergency reason" required><Textarea rows={3} value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
        </div>
      )}
    </Modal>
  );
}

// ------------------------------------------------------------------ review of an automatic clock-out

/** HR / manager settle an automatically closed day: set the actual finish time (applied as an approved
 *  correction, original kept) or confirm that no further time is credited. */
export function ReviewAutoCloseModal({ day, onClose }: { day: AttendanceDay | null; onClose: () => void }) {
  const { call } = useHR();
  const lk = useHRLookup();
  const [mode, setMode] = useState<'time' | 'none'>('time');
  const [out, setOut] = useState('');
  const [brk, setBrk] = useState('');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (day) { setMode('time'); setOut(''); setBrk(''); setNote(''); }
  }, [day]);
  if (!day) return null;
  const submit = async () => {
    setBusy(true);
    const r = await call('hr_resolve_auto_close', {
      p_session: day.id,
      p_out: mode === 'time' ? companyInstant(day.workDate, out) : null,
      p_break_minutes: mode === 'time' && brk ? Number(brk) : null,
      p_note: note,
    }, { refresh: ['attendance', 'corrections'], success: mode === 'time' ? 'Finish time applied' : 'Review recorded', successDetail: 'The original record is kept in the history.' });
    setBusy(false);
    if (r.ok) onClose();
  };
  return (
    <Modal open onClose={onClose} title="Review automatic clock-out"
      subtitle={`${lk.name(day.employeeId)} · ${fmtDay(day.workDate)} · in ${companyTime(day.effIn)} · auto-closed ${companyTime(day.autoClosedAt ?? day.cutoffAt)}`}
      dirty={!!(note || out)}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={busy || note.trim().length < 3 || (mode === 'time' && !out)} onClick={submit}>{mode === 'time' ? 'Apply finish time' : 'Confirm — no time credited'}</Button></>}>
      <Alert tone="warning" className="mb-4">{day.closureNote ?? 'Missed Manual Clock-Out — System Auto-Closed'}. Recorded {hm(day.recordedMinutes)} until the cutoff; none of it counts as work until you confirm the finish time.</Alert>
      <div className="mb-4 grid grid-cols-2 gap-1.5">
        {([['time', 'Set actual finish time'], ['none', 'No further time']] as const).map(([k, l]) => (
          <button key={k} type="button" onClick={() => setMode(k)} className={cn('rounded-lg border px-3 py-2 text-sm font-semibold transition', mode === k ? 'border-rust bg-brand-50 text-rust dark:bg-brand-500/10' : 'border-line text-ink-soft')}>{l}</button>
        ))}
      </div>
      <div className="grid gap-4 sm:grid-cols-2">
        {mode === 'time' && (
          <>
            <Field label="Actual finish time" required><TimePicker value={out} onChange={setOut} /></Field>
            <Field label="Total break (minutes, optional)"><Input inputMode="numeric" value={brk} onChange={(e) => setBrk(e.target.value.replace(/\D/g, '').slice(0, 3))} placeholder={String(day.breakMinutes)} /></Field>
          </>
        )}
        <Field label="Review note" required className="sm:col-span-2"><Textarea rows={2} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Confirmed with the team lead" /></Field>
      </div>
    </Modal>
  );
}
