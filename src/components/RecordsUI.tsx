// Shared pieces of the Students and Applications dashboards (0070).
import { useState, type ReactNode } from 'react';
import { Link } from 'react-router-dom';
import { ArrowRight, ClipboardList, ExternalLink, History, ListChecks, MessageSquare, type LucideIcon } from 'lucide-react';
import { Badge, Button, Card, Field, Input, Modal, Select, SelectMenu, Textarea, type SelectOption } from './ui';
import { supabase } from '../auth/auth';
import { ApplicationActivityModal } from './ApplicationActivity';
import { GuidedWorkflow } from './GuidedWorkflow';
import { LogActivityModal, activityAppOf, canLogActivity } from './StudentActivity';
import { useChat } from '../store/chat';
import { useToast } from './feedback';
import { cn, countryFlag, formatDate } from '../lib/utils';
import {
  TRACKING_LABELS, TRACKING_TONE, priorityLabel, reasonFor, setTracking, studentNo, threadOf, trackingLabel,
  type AppRecord, type FilterOptions, type TrackingKind,
} from '../lib/appRecords';
import { RecordTaskHistory, RecordTaskModal, canRaiseRecordTasks } from './RecordTaskModal';
import { useStore } from '../store/store';

/** Staff who may change priority / offer / current / fee / visa (server checks again: Students or Applications). */
export const canEditTracking = (s: { role: string; userRole?: string; permissions?: string[]; previewOf?: unknown } | null | undefined) =>
  !!s && s.role !== 'client' && !s.previewOf && (s.userRole === 'super_admin' || !!s.permissions?.some((p) => p === 'students' || p === 'applications'));

const TONES: Record<string, string> = {
  blue: 'from-sky-500/15 to-sky-500/5 text-sky-600 dark:text-sky-300',
  green: 'from-emerald-500/15 to-emerald-500/5 text-emerald-600 dark:text-emerald-300',
  amber: 'from-amber-500/20 to-amber-500/5 text-amber-600 dark:text-amber-300',
  violet: 'from-violet-500/15 to-violet-500/5 text-violet-600 dark:text-violet-300',
  red: 'from-red-500/15 to-red-500/5 text-red-600 dark:text-red-300',
  teal: 'from-teal-500/15 to-teal-500/5 text-teal-600 dark:text-teal-300',
};

export function StatCard({ icon: Icon, value, label, tone, active, onClick, hint, sub }: {
  icon: LucideIcon; value: number | null; label: string; tone: keyof typeof TONES; active?: boolean; onClick?: () => void; hint?: string;
  /** A second figure under the label (e.g. unique students behind the applications). */
  sub?: string | null;
}) {
  const Tag = onClick ? 'button' : 'div';
  return (
    <Tag type={onClick ? 'button' : undefined} onClick={onClick} title={hint} aria-pressed={onClick ? !!active : undefined}
      className={cn('group flex items-center gap-2.5 rounded-2xl border bg-gradient-to-br px-3 py-3 text-left shadow-card transition sm:gap-3 sm:px-4 sm:py-3.5',
        TONES[tone], onClick && 'hover:-translate-y-0.5', active ? 'border-rust ring-2 ring-brand/25' : 'border-line')}>
      <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full bg-surface/80 shadow-sm sm:h-11 sm:w-11"><Icon className="h-4 w-4 sm:h-5 sm:w-5" /></span>
      <span className="min-w-0 flex-1">
        <span className="block font-display text-2xl font-semibold leading-tight text-heading tabular-nums">{value === null ? '—' : value.toLocaleString('en-IN')}</span>
        <span className="block text-xs font-medium leading-tight text-ink-soft">{label}</span>
        {sub && <span className="mt-0.5 block text-[11px] leading-tight text-ink-mute">{sub}</span>}
      </span>
      {onClick && <ArrowRight className="hidden h-4 w-4 shrink-0 opacity-60 transition group-hover:translate-x-0.5 sm:block" />}
    </Tag>
  );
}

const BAR: Record<string, string> = {
  blue: 'bg-sky-500', green: 'bg-emerald-500', amber: 'bg-amber-500', violet: 'bg-violet-500', red: 'bg-red-500', teal: 'bg-teal-500', navy: 'bg-indigo-500', orange: 'bg-orange-500',
};

export interface BreakdownItem { key: string; label: string; value: number; color: keyof typeof BAR }

/** Analytics card: one row per value, bar relative to the card's base (total applications in view). */
export function BreakdownCard({ title, items, base, onPick, active, footnote }: {
  title: string; items: BreakdownItem[]; base: number; onPick?: (key: string) => void; active?: string; footnote?: ReactNode;
}) {
  return (
    <Card className="p-4">
      <div className="mb-3 flex items-center justify-between gap-2">
        <h3 className="font-display text-[15px] font-semibold text-heading">{title}</h3>
      </div>
      <ul className="space-y-2.5">
        {items.map((it) => {
          const pct = base > 0 ? Math.min(100, Math.round((it.value / base) * 100)) : 0;
          const inner = (
            <>
              <span className="flex items-center justify-between gap-2 text-[13px]">
                <span className={cn('truncate', active === it.key ? 'font-semibold text-rust' : 'text-ink-soft')}>{it.label}</span>
                <span className="font-semibold tabular-nums text-heading">{it.value.toLocaleString('en-IN')}</span>
              </span>
              <span className="mt-1 block h-1.5 overflow-hidden rounded-full bg-canvas" aria-hidden>
                <span className={cn('block h-full rounded-full transition-all', BAR[it.color])} style={{ width: `${pct}%` }} />
              </span>
            </>
          );
          return (
            <li key={it.key} title={`${it.value} of ${base} applications (${pct}%)`}>
              {onPick ? <button type="button" className="block w-full text-left" onClick={() => onPick(it.key)}>{inner}</button> : inner}
            </li>
          );
        })}
      </ul>
      {footnote && <p className="mt-3 text-[11px] text-ink-mute">{footnote}</p>}
    </Card>
  );
}

export function TrackingBadge({ kind, code }: { kind: TrackingKind; code: string | null | undefined }) {
  if (!code) return <span className="text-ink-mute">—</span>;
  return <Badge tone={TRACKING_TONE[kind]?.[code] ?? 'slate'}>{trackingLabel(kind, code)}</Badge>;
}

export function PriorityBadge({ opts, code }: { opts: FilterOptions | null; code: string | null | undefined }) {
  if (!code) return <span className="text-xs text-ink-mute">Not set</span>;
  return <Badge tone={code === 'priority_1' ? 'orange' : 'slate'}>{priorityLabel(opts, code)}</Badge>;
}

/** Priority selector: "All Applications" always first, then each category with its count. */
export function PrioritySelector({ opts, distribution, value, onChange, unit = 'applications' }: {
  opts: FilterOptions | null; distribution: Record<string, number> | undefined; value: string; onChange: (v: string) => void; unit?: string;
}) {
  const dist = distribution ?? {};
  const all = Object.values(dist).reduce((a, b) => a + b, 0);
  const cats = [...(opts?.priorities ?? []).filter((p) => p.active || dist[p.code]).map((p) => ({ code: p.code, label: p.label })),
    ...(dist.none ? [{ code: 'none', label: 'Not set' }] : [])];
  const chip = (code: string, label: string, n: number) => (
    <button key={code || 'all'} type="button" role="radio" aria-checked={value === code} onClick={() => onChange(code)}
      className={cn('flex shrink-0 items-center gap-2 rounded-xl border px-3 py-2 text-[13px] font-semibold transition',
        value === code ? 'border-rust bg-brand-50/70 text-rust ring-1 ring-rust dark:bg-brand-500/10' : 'border-line bg-surface text-ink-soft hover:border-brand-200 hover:text-heading')}>
      {label}<span className={cn('rounded-md px-1.5 text-[11px] tabular-nums', value === code ? 'bg-rust/10' : 'bg-canvas')}>{n.toLocaleString('en-IN')}</span>
    </button>
  );
  return (
    <div className="mb-4">
      <div className="mb-1.5 flex items-center justify-between gap-2">
        <span className="text-xs font-semibold uppercase tracking-wide text-ink-mute">Application priority</span>
        {all > 0 && <span className="hidden text-[11px] text-ink-mute sm:block">Distribution across {all.toLocaleString('en-IN')} {unit}</span>}
      </div>
      <div className="-mx-1 flex gap-2 overflow-x-auto px-1 pb-1" role="radiogroup" aria-label="Application priority">
        {chip('', 'All Applications', all)}
        {cats.map((c) => chip(c.code, c.label, dist[c.code] ?? 0))}
      </div>
      {all > 0 && (
        <div className="mt-2 flex h-1.5 overflow-hidden rounded-full bg-canvas" aria-hidden>
          {cats.map((c, i) => <span key={c.code} className={cn('h-full', ['bg-orange-500', 'bg-slate-400', 'bg-sky-500', 'bg-violet-500', 'bg-teal-500'][i % 5])}
            style={{ width: `${((dist[c.code] ?? 0) / all) * 100}%` }} />)}
        </div>
      )}
    </div>
  );
}

/** Editable priority / offer / current / fee / visa (and the stage of a spreadsheet application). */
export function TrackingEditor({ record, opts, onSaved }: { record: AppRecord; opts: FilterOptions | null; onSaved?: () => void }) {
  const { session } = useStore();
  const toast = useToast();
  const [busy, setBusy] = useState('');
  const editable = canEditTracking(session);
  const fields: { field: TrackingKind | 'priority'; label: string; value: string | null; options: SelectOption[] }[] = [
    { field: 'priority', label: 'Priority', value: record.priority, options: (opts?.priorities ?? []).filter((p) => p.active || p.code === record.priority).map((p) => ({ value: p.code, label: p.label })) },
    ...(record.source === 'sheet' ? [{ field: 'stage' as const, label: 'Application status', value: record.stage, options: Object.entries(TRACKING_LABELS.stage).map(([value, label]) => ({ value, label })) }] : []),
    ...(['offer', 'current', 'fee', 'visa'] as const).map((k) => ({
      field: k, label: { offer: 'Offer status', current: 'Current status', fee: 'Fee payment', visa: 'Visa status' }[k],
      value: k === 'offer' ? record.offer : k === 'current' ? record.current_status : k === 'fee' ? record.fee : record.visa,
      options: Object.entries(TRACKING_LABELS[k]).map(([value, label]) => ({ value, label })),
    })),
  ];
  // Dropped needs a reason, On Hold asks for one; it is kept in the application's Log Activity.
  const [ask, setAsk] = useState<{ field: TrackingKind | 'priority'; v: string; need: 'required' | 'optional'; note: string } | null>(null);
  const save = async (field: TrackingKind | 'priority', v: string, note?: string) => {
    const need = reasonFor(field, v || null);
    if (need && note === undefined) { setAsk({ field, v, need, note: '' }); return; }
    setBusy(field);
    const r = await setTracking(record.record_id, field, v || null, note);
    setBusy('');
    if (!r.ok) { toast.error('Not saved', r.error); return; }
    setAsk(null);
    if (r.data.changed) { toast.success('Updated', `${fields.find((f) => f.field === field)?.label} saved`); onSaved?.(); }
  };
  const askLabel = ask ? fields.find((f) => f.field === ask.field)?.options.find((o) => o.value === ask.v)?.label : '';
  return (
    <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
      {fields.map((f) => (
        <div key={f.field}>
          <div className="mb-1 text-xs font-medium text-ink-soft">{f.label}</div>
          {editable ? (
            <SelectMenu size="sm" aria-label={f.label} value={f.value ?? ''} onChange={(v) => void save(f.field, v)} clearable={f.field !== 'stage'}
              options={f.options} placeholder="Not recorded" disabled={busy === f.field} />
          ) : (
            <div className="text-sm">{f.field === 'priority' ? <PriorityBadge opts={opts} code={f.value} /> : <TrackingBadge kind={f.field as TrackingKind} code={f.value} />}</div>
          )}
        </div>
      ))}
      <Modal open={!!ask} onClose={() => setAsk(null)} size="sm" title={`Change to “${askLabel}”`} subtitle={`${studentNo(record.student_no)} · ${record.student_name}`}
        footer={<>
          <Button variant="secondary" onClick={() => setAsk(null)}>Cancel</Button>
          <Button loading={!!busy} disabled={!!ask && ask.need === 'required' && ask.note.trim().length < 5}
            onClick={() => ask && void save(ask.field, ask.v, ask.note)}>Save</Button>
        </>}>
        <Field label={ask?.need === 'required' ? 'Reason (required)' : 'Reason (optional)'} hint="Recorded in the application's Log Activity with your name and the time.">
          <Textarea rows={3} maxLength={2000} autoFocus value={ask?.note ?? ''} onChange={(e) => setAsk((x) => (x ? { ...x, note: e.target.value } : x))}
            placeholder="e.g. Student decided not to proceed with the application." />
        </Field>
      </Modal>
    </div>
  );
}

const Row = ({ label, children }: { label: string; children: ReactNode }) => (
  <div className="flex items-start justify-between gap-3 border-b border-line/70 py-2 text-sm last:border-0">
    <span className="text-ink-soft">{label}</span><span className="text-right font-medium text-heading">{children}</span>
  </div>
);

/** Imported (spreadsheet) application: full details, tracking, assign / escalate, link to the student. */
export function SheetApplicationModal({ record, opts, base, onClose, onSaved }: {
  record: AppRecord | null; opts: FilterOptions | null; base: string; onClose: () => void; onSaved?: () => void;
}) {
  const { session } = useStore();
  const { openChat } = useChat();
  const [task, setTask] = useState(false);
  const [activity, setActivity] = useState(false);
  const [logOpen, setLogOpen] = useState(false);
  const [aggOpen, setAggOpen] = useState(false);
  if (!record) return null;
  const thread = threadOf(record);
  const label = `${record.student_name} — ${record.university ?? 'University'}${record.programme ? ` · ${record.programme}` : ''}`;
  return (
    <>
      <Modal open onClose={onClose} size="lg" title={record.student_name} subtitle={`${studentNo(record.student_no)} · application`}
        headerActions={<>
          <Button size="sm" variant="secondary" icon={MessageSquare} onClick={() => openChat(thread)}>Messages</Button>
          {canLogActivity(session) && <Button size="sm" variant="secondary" icon={ClipboardList} onClick={() => setLogOpen(true)}>Log Activity</Button>}
          <Button size="sm" variant="secondary" icon={History} onClick={() => setActivity(true)}>Activity History</Button>
          {canRaiseRecordTasks(session) && <Button size="sm" variant="secondary" icon={ListChecks} onClick={() => setTask(true)}>Assign Task or Escalate</Button>}
        </>}
        footer={<>
          <Link to={`${base}/students/${record.student_id}`} className="mr-auto inline-flex items-center gap-1.5 text-sm font-semibold text-rust hover:underline">
            Open student profile <ExternalLink className="h-3.5 w-3.5" />
          </Link>
          <Button variant="secondary" onClick={onClose}>Close</Button>
        </>}>
        <div className="grid gap-5 md:grid-cols-2">
          <div>
            <Row label="University">{record.university ?? '—'}</Row>
            <Row label="Programme">{record.programme ?? '—'}</Row>
            <Row label="Country">{record.country ? `${countryFlag[record.country] ?? ''} ${record.country}` : '—'}</Row>
            <Row label="Intake">{record.intake ?? '—'}</Row>
            <Row label="Agent">{record.partner_internal ? 'Direct' : record.partner_name ?? '—'}</Row>
            <Row label="Applied through">
              {record.aggregator ?? 'Not recorded'}
              {canEditTracking(session) && <button type="button" onClick={() => setAggOpen(true)} className="ml-2 text-xs font-semibold text-rust hover:underline">Change</button>}
            </Row>
            <Row label="Submitted">{record.submitted ? `Yes${record.applied_on ? ` · ${formatDate(record.applied_on)}` : ''}` : 'No'}</Row>
            <Row label="Status in the sheet">{record.status_label}</Row>
          </div>
          <div className="rounded-xl border border-line bg-canvas/40 p-3 text-xs text-ink-soft">
            Its university and course are kept as written (from the student data import or as entered when it was added).
            Use Messages to talk to the agent and share documents for this application; Log Activity shows its full history.
          </div>
        </div>
        <h4 className="mb-2 mt-6 text-sm font-semibold text-heading">Application workflow</h4>
        <GuidedWorkflow recordId={record.record_id} initial={record} opts={opts} editable={canEditTracking(session)} onSaved={onSaved} />
        <h4 className="mb-2 mt-6 text-sm font-semibold text-heading">Assignment and escalation history</h4>
        <RecordTaskHistory studentId={record.student_id} />
      </Modal>
      <RecordTaskModal open={task} onClose={() => setTask(false)} preferenceId={record.preference_id} recordLabel={label} onSaved={onSaved} />
      {aggOpen && <AggregatorModal record={record} known={opts?.aggregators ?? []} onClose={() => setAggOpen(false)} onSaved={onSaved} />}
      <ApplicationActivityModal threadId={activity ? thread : null} label={`${studentNo(record.student_no)} · ${label}`} onClose={() => setActivity(false)}
        onLog={canLogActivity(session) ? () => { setActivity(false); setLogOpen(true); } : undefined} />
      {logOpen && <LogActivityModal studentId={record.student_id} apps={[]} fixed={activityAppOf(record)} title="Log Activity" onClose={() => setLogOpen(false)} />}
    </>
  );
}

/** Change Direct / aggregator on an application (0090; history kept in its Activity History). */
function AggregatorModal({ record, known, onClose, onSaved }: { record: AppRecord; known: string[]; onClose: () => void; onSaved?: () => void }) {
  const toast = useToast();
  const list = [...new Set(known.filter((a) => a && a.toLowerCase() !== 'direct'))].sort((a, b) => a.localeCompare(b));
  const cur = record.aggregator ?? '';
  const [v, setV] = useState(cur && cur !== 'Direct' && !list.includes(cur) ? '__other__' : cur);
  const [other, setOther] = useState(cur && cur !== 'Direct' && !list.includes(cur) ? cur : '');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const value = v === '__other__' ? other.trim() : v;
  const save = async () => {
    if (!supabase || !value) return;
    setBusy(true);
    const { error } = await supabase.rpc('set_application_aggregator', { p_record: record.record_id, p_aggregator: value, p_note: note.trim() || null });
    setBusy(false);
    if (error) return toast.error('Not saved', error.message);
    toast.success('Updated', `Applied through: ${value}`);
    onSaved?.(); onClose();
  };
  return (
    <Modal open onClose={onClose} size="sm" title="Applied through" subtitle={`${record.university ?? 'Application'}${record.programme ? ` · ${record.programme}` : ''}`}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button loading={busy} disabled={!value || value === cur || busy} onClick={() => void save()}>Save</Button></>}>
      <div className="space-y-4">
        <Field label="Direct or aggregator" required>
          <Select value={v} onChange={(e) => setV(e.target.value)} aria-label="Direct or aggregator">
            <option value="">Select…</option>
            <option value="Direct">Direct</option>
            {list.map((a) => <option key={a} value={a}>{a}</option>)}
            <option value="__other__">Another aggregator…</option>
          </Select>
        </Field>
        {v === '__other__' && <Field label="Aggregator name" required><Input maxLength={200} value={other} onChange={(e) => setOther(e.target.value)} /></Field>}
        <Field label="Note" hint="Optional — kept in the Activity History"><Textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} /></Field>
      </div>
    </Modal>
  );
}
