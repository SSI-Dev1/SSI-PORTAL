// Log Activity for Students and Applications (0056, 0077). The options suggested, offer follow-up, case closure
// and note options are kept; Offer Chase and Follow-Up Done are added. An activity belongs to the student and,
// where chosen, one application (CRM or imported). Report credit happens on the server, once per activity:
// options suggested, completed offer follow-ups / Offer Chase (Offer Follow-Ups Completed), Follow-Up Done
// (Admission Follow-Up) and a case closure (once per application). Logged activities cannot be changed.
import { useCallback, useEffect, useMemo, useState } from 'react';
import { ClipboardList, History, Lock, Plus, RefreshCw, X } from 'lucide-react';
import { Alert, Badge, Button, Card, CardHeader, DatePicker, EmptyState, Field, Modal, Select, Textarea } from './ui';
import { useToast } from './feedback';
import { useStore } from '../store/store';
import { supabase } from '../auth/auth';
import { fmtDate, fmtWhen, today } from '../lib/agencies';
import { leadRpc } from '../lib/leads';
import { cn } from '../lib/utils';
import type { Application } from '../data/types';
import type { AppRecord } from '../lib/appRecords';

export type ActivityKind = 'course_options' | 'offer_followup' | 'case_closed' | 'note' | 'offer_chase' | 'followup_done';
/** Existing options first (unchanged), then the two from the Applications Portal specification. */
export const ACTIVITY_KIND: Record<ActivityKind, string> = {
  course_options: 'University / course options suggested', offer_followup: 'Offer follow-up', case_closed: 'Case closure', note: 'Note',
  offer_chase: 'Offer Chase', followup_done: 'Follow-Up Done',
};
const KIND_HINT: Partial<Record<ActivityKind, string>> = {
  offer_chase: 'Every offer follow-up action. Counts once in Offer Follow-Ups Completed.',
  followup_done: 'A completed admission / application follow-up. Counts once in Admission Follow-Up.',
  case_closed: 'Records the closure of this case for the report. The application\'s own status is not changed.',
};
const OUTCOME: Record<string, string> = { completed: 'Completed', pending: 'Pending', no_response: 'No response', withdrawn: 'Withdrawn', refused: 'Refused', deferred: 'Deferred' };

/** An application an activity can belong to: a CRM application or an imported one. */
export interface ActivityApp { key: string; label: string; applicationId: string | null; preferenceId: string | null }
export const activityAppsFrom = (records: AppRecord[], crm: Application[] = []): ActivityApp[] => {
  const out: ActivityApp[] = records.map((r) => ({
    key: r.application_id ?? `p:${r.preference_id}`, applicationId: r.application_id, preferenceId: r.application_id ? null : r.preference_id,
    label: `${r.application_ref ?? 'Imported'} · ${r.university ?? 'University'}${r.programme ? ` — ${r.programme}` : ''}`,
  }));
  for (const a of crm) if (!out.some((o) => o.applicationId === a.id)) out.push({ key: a.id, applicationId: a.id, preferenceId: null, label: `${a.ref} · ${a.status}` });
  return out;
};
export const activityAppOf = (r: AppRecord): ActivityApp => activityAppsFrom([r])[0];

/** Staff with Students or Applications (the server checks the same). */
export const canLogActivity = (s: { role: string; userRole?: string; permissions?: string[]; previewOf?: unknown } | null | undefined) =>
  !!s && s.role !== 'client' && !s.previewOf && (s.userRole === 'super_admin' || !!s.permissions?.some((p) => p === 'students' || p === 'applications'));

interface Row { id: number; student_id: string; application_id: string | null; preference_id: string | null; kind: ActivityKind; outcome: string | null; note: string | null; detail: { options?: { university_id: string; course_id: string | null }[] }; completed_on: string | null; employee_id: string | null; at: string }

function useStudentActivities(studentId: string) {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    if (!supabase) return setRows([]);
    const { data, error: e } = await supabase.from('student_activities').select('*').eq('student_id', studentId).order('at', { ascending: false }).limit(200);
    if (e) { setError(/student_activities|schema cache/.test(e.message) ? 'Run migration 0056 to enable student activities.' : 'Activities could not be loaded.'); return; }
    setError(''); setRows((data ?? []) as Row[]);
  }, [studentId]);
  useEffect(() => {
    void load();
    if (!supabase) return;
    const sb = supabase;
    const ch = sb.channel(`stu-act-${studentId}-${Math.random().toString(36).slice(2, 6)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'student_activities', filter: `student_id=eq.${studentId}` }, () => void load()).subscribe();
    return () => { void sb.removeChannel(ch); };
  }, [load, studentId]);
  return { rows, error };
}

export function StudentActivityCard({ studentId, apps }: { studentId: string; apps: ActivityApp[] }) {
  const { db, session } = useStore();
  const { rows, error } = useStudentActivities(studentId);
  const [open, setOpen] = useState(false);
  const uni = (id: string) => db.universities.find((u) => u.id === id)?.name ?? 'University';
  const course = (id: string | null) => (id ? db.courses.find((c) => c.id === id)?.name ?? 'Course' : null);
  const staffName = (id: string | null) => (id ? db.staff.find((s) => s.id === id)?.fullName ?? (id === session?.userId ? session?.name : 'Employee') : '—');
  const appLabel = (r: Row) => apps.find((a) => (r.application_id ? a.applicationId === r.application_id : r.preference_id ? a.preferenceId === r.preference_id : false))?.label
    ?? (r.application_id || r.preference_id ? 'Application' : null);
  return (
    <Card className="lg:col-span-3">
      <CardHeader title="Student activity" subtitle="Options suggested, offer chases, follow-ups, offer follow-ups, case closures and notes logged by the team."
        action={canLogActivity(session) ? <Button size="sm" icon={Plus} onClick={() => setOpen(true)}>Log Student Activity</Button> : undefined} />
      <div className="px-5 pb-5">
        {error && <Alert tone="warning">{error}</Alert>}
        {!rows ? <p className="text-sm text-ink-soft" role="status">Loading…</p> : rows.length === 0 ? (
          <EmptyState icon={ClipboardList} title="Nothing logged yet" description="Log the options you share with the student, offer chases and follow-ups here." />
        ) : (
          <ol className="space-y-2">
            {rows.map((r) => (
              <li key={r.id} className="rounded-xl border border-line p-3">
                <div className="flex flex-wrap items-center gap-2 text-sm font-medium text-heading">{ACTIVITY_KIND[r.kind] ?? r.kind}
                  {r.outcome && <Badge tone={r.outcome === 'completed' ? 'green' : 'amber'}>{OUTCOME[r.outcome] ?? r.outcome}</Badge>}
                  {appLabel(r) && <span className="text-xs text-ink-mute">{appLabel(r)}</span>}</div>
                {r.detail?.options?.length ? (
                  <ul className="mt-1 list-inside list-disc text-sm text-ink-soft">{r.detail.options.map((o, i) => <li key={i}>{uni(o.university_id)}{course(o.course_id) ? ` — ${course(o.course_id)}` : ''}</li>)}</ul>
                ) : null}
                {r.note && <p className="mt-1 whitespace-pre-wrap break-words text-sm text-ink-soft">{r.note}</p>}
                <div className="mt-1 text-xs text-ink-mute">{staffName(r.employee_id)} · {fmtWhen(r.at)}{r.completed_on ? ` · done ${fmtDate(r.completed_on)}` : ''}</div>
              </li>
            ))}
          </ol>
        )}
      </div>
      {open && <LogActivityModal studentId={studentId} apps={apps} onClose={() => setOpen(false)} />}
    </Card>
  );
}

/** The Log Activity form (Students and Applications). `fixed`: opened from one application — it is preselected and locked. */
export function LogActivityModal({ studentId, apps, fixed, title = 'Log Student Activity', onClose, onSaved }: {
  studentId: string; apps: ActivityApp[]; fixed?: ActivityApp; title?: string; onClose: () => void; onSaved?: () => void;
}) {
  const { db } = useStore();
  const toast = useToast();
  const list = fixed ? [fixed] : apps;
  const [kind, setKind] = useState<ActivityKind>(fixed ? 'offer_chase' : 'course_options');
  const [app, setApp] = useState(fixed?.key ?? list[0]?.key ?? '');
  const [outcome, setOutcome] = useState('completed');
  const [note, setNote] = useState('');
  const [done, setDone] = useState(today());
  const [opts, setOpts] = useState<{ university_id: string; course_id: string }[]>([{ university_id: '', course_id: '' }]);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const [req] = useState(() => crypto.randomUUID());
  const unis = useMemo(() => [...db.universities].sort((a, b) => a.name.localeCompare(b.name)), [db.universities]);
  const needsApp = kind === 'offer_followup' || kind === 'case_closed' || kind === 'offer_chase';
  const optionalApp = kind === 'followup_done' || kind === 'note';
  const withApp = needsApp || (optionalApp && !!app);
  const hasOutcome = kind === 'offer_followup' || kind === 'case_closed';
  const outcomes = kind === 'case_closed' ? ['completed', 'withdrawn', 'refused', 'deferred'] : ['completed', 'pending', 'no_response'];
  const detailsRequired = kind === 'note' || kind === 'offer_chase' || kind === 'followup_done';
  const save = async () => {
    setErr('');
    const options = opts.filter((o) => o.university_id);
    if (kind === 'course_options' && !options.length) return setErr('Choose at least one university.');
    if (needsApp && !app) return setErr('Choose the application.');
    if (detailsRequired && !note.trim()) return setErr(kind === 'note' ? 'Write the note.' : 'Write what was done in Details.');
    const target = withApp ? list.find((a) => a.key === app) : undefined;
    setBusy(true);
    const r = await leadRpc('log_student_activity', {
      p_student: studentId, p_application: target?.applicationId ?? null, p_preference: target?.preferenceId ?? null, p_kind: kind,
      p_outcome: hasOutcome ? outcome : null, p_note: note || null, p_options: kind === 'course_options' ? options : null,
      p_completed: kind === 'note' ? null : done || null, p_request: req,
    });
    setBusy(false);
    if (!r.ok) return setErr(r.error);
    toast.success('Activity logged', kind === 'course_options' ? 'Counted as options suggested.' : kind === 'offer_chase' || (kind === 'offer_followup' && outcome === 'completed')
      ? 'Counted as a completed offer follow-up.' : kind === 'followup_done' ? 'Counted as an admission follow-up.' : undefined);
    onSaved?.();
    onClose();
  };
  return (
    <Modal open onClose={onClose} title={title} subtitle={fixed?.label} size="lg" dirty={!!note || opts.some((o) => o.university_id)}
      footer={<><Button variant="ghost" onClick={onClose}>Cancel</Button><Button disabled={busy} loading={busy} onClick={() => void save()}>Save</Button></>}>
      {err && <Alert tone="error" className="mb-3">{err}</Alert>}
      <div className="space-y-4">
        <Field label="Activity" hint={KIND_HINT[kind]}><Select value={kind} onChange={(e) => { setKind(e.target.value as ActivityKind); setOutcome('completed'); }}>
          {(Object.keys(ACTIVITY_KIND) as ActivityKind[]).map((k) => <option key={k} value={k}>{ACTIVITY_KIND[k]}</option>)}</Select></Field>
        {(needsApp || optionalApp) && !fixed && (list.length ? (
          <div className={cn('grid gap-4', hasOutcome && 'sm:grid-cols-2')}>
            <Field label={needsApp ? 'Application' : 'Application (optional)'} required={needsApp}><Select value={app} onChange={(e) => setApp(e.target.value)}>
              {!needsApp && <option value="">Whole student case</option>}
              {list.map((a) => <option key={a.key} value={a.key}>{a.label}</option>)}</Select></Field>
            {hasOutcome && <Field label="Outcome" required><Select value={outcome} onChange={(e) => setOutcome(e.target.value)}>
              {outcomes.map((o) => <option key={o} value={o}>{OUTCOME[o]}</option>)}</Select></Field>}
          </div>
        ) : needsApp ? <Alert tone="info">This student has no application yet.</Alert> : null)}
        {fixed && hasOutcome && <Field label="Outcome" required><Select value={outcome} onChange={(e) => setOutcome(e.target.value)}>
          {outcomes.map((o) => <option key={o} value={o}>{OUTCOME[o]}</option>)}</Select></Field>}
        {kind === 'course_options' && (
          <div className="space-y-2">
            {opts.map((o, i) => {
              const courses = db.courses.filter((c) => c.universityId === o.university_id);
              return (
                <div key={i} className="grid gap-2 sm:grid-cols-[1fr_1fr_auto]">
                  <Field label={i === 0 ? 'University' : undefined}><Select searchable value={o.university_id} onChange={(e) => setOpts(opts.map((x, j) => (j === i ? { university_id: e.target.value, course_id: '' } : x)))}>
                    <option value="">Choose university…</option>{unis.map((u) => <option key={u.id} value={u.id}>{u.name}</option>)}</Select></Field>
                  <Field label={i === 0 ? 'Course (optional)' : undefined}><Select searchable value={o.course_id} disabled={!o.university_id} onChange={(e) => setOpts(opts.map((x, j) => (j === i ? { ...x, course_id: e.target.value } : x)))}>
                    <option value="">Any course</option>{courses.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</Select></Field>
                  <div className="flex items-end">{opts.length > 1 && <Button size="sm" variant="ghost" icon={X} aria-label="Remove option" onClick={() => setOpts(opts.filter((_, j) => j !== i))} />}</div>
                </div>
              );
            })}
            {opts.length < 20 && <Button size="sm" variant="secondary" icon={Plus} onClick={() => setOpts([...opts, { university_id: '', course_id: '' }])}>Add another option</Button>}
          </div>
        )}
        {kind !== 'note' && <Field label="Date"><DatePicker value={done} onChange={setDone} max={today()} /></Field>}
        <Field label={kind === 'note' ? 'Note' : 'Details'} required={detailsRequired}><Textarea rows={3} value={note} onChange={(e) => setNote(e.target.value)} maxLength={4000}
          placeholder={kind === 'offer_chase' ? 'e.g. Emailed admissions for the offer letter; reply expected Friday.' : kind === 'followup_done' ? 'e.g. Called the student about the pending bank statement.' : undefined} /></Field>
      </div>
    </Modal>
  );
}

// ------------------------------------------------------------------ student history (read-only)
interface HistoryRow { at: string; kind: ActivityKind; title: string; outcome: string | null; actor: string; actor_role: string | null; note: string | null; application: string | null; completed_on: string | null }

export function StudentActivityHistoryModal({ studentId, label, open, onClose, onLog }: { studentId: string; label: string; open: boolean; onClose: () => void; onLog?: () => void }) {
  const [rows, setRows] = useState<HistoryRow[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    if (!open) return;
    setRows(null); setError('');
    if (!supabase) { setRows([]); setError('The activity history needs the live database.'); return; }
    const { data, error: e } = await supabase.rpc('student_activity_history', { p_student: studentId });
    if (e) { setRows([]); setError(/schema cache|Could not find the function/.test(e.message) ? 'Run migration 0077 to see the activity history.' : 'The activity history could not be loaded.'); return; }
    setRows((data ?? []) as HistoryRow[]);
  }, [open, studentId]);
  useEffect(() => { void load(); }, [load]);
  return (
    <Modal open={open} onClose={onClose} size="lg" title="Activity History" subtitle={label}
      headerActions={<>
        {onLog && <Button variant="secondary" size="sm" icon={Plus} onClick={onLog}>Log Activity</Button>}
        <Button variant="ghost" size="sm" icon={RefreshCw} onClick={() => void load()} aria-label="Refresh activity">Refresh</Button>
      </>}>
      {error && <Alert tone="error" className="mb-4">{error}</Alert>}
      {rows === null && <div className="space-y-3" aria-busy="true">{Array.from({ length: 4 }, (_, i) => <div key={i} className="h-14 animate-pulse rounded-xl bg-canvas" />)}</div>}
      {rows && rows.length === 0 && !error && <EmptyState icon={History} title="No activity yet" description="Logged activities for this student appear here." />}
      {rows && rows.length > 0 && (
        <>
          <p className="mb-4 flex items-center gap-1.5 text-xs text-ink-mute"><Lock className="h-3.5 w-3.5" /> Read-only · newest first · each application also has its own Log Activity</p>
          <ol className="relative space-y-3 border-l-2 border-line pl-6" aria-label="Student activity">
            {rows.map((a, i) => (
              <li key={`${a.at}-${i}`} className="relative">
                <span className="absolute -left-[37px] top-2 grid h-7 w-7 place-items-center rounded-full bg-brand-50 text-rust ring-4 ring-surface dark:bg-brand-500/15"><ClipboardList className="h-3.5 w-3.5" /></span>
                <div className={cn('rounded-xl border px-4 py-3', i === 0 ? 'border-brand-300 bg-brand-50/50 dark:border-brand-500/40 dark:bg-brand-500/10' : 'border-line')}>
                  <div className="flex flex-wrap items-center gap-2">
                    <span className="text-sm font-semibold text-heading">{a.title}</span>
                    {i === 0 && <Badge tone="orange">Latest</Badge>}
                    {a.outcome && <Badge tone={a.outcome === 'completed' ? 'green' : 'amber'}>{OUTCOME[a.outcome] ?? a.outcome}</Badge>}
                    <span className="ml-auto text-xs text-ink-mute">{fmtWhen(a.at)}</span>
                  </div>
                  {a.application && <div className="mt-0.5 text-xs font-medium text-ink-soft">{a.application}</div>}
                  <div className="mt-0.5 text-xs text-ink-soft">by {a.actor}{a.actor_role ? ` · ${a.actor_role}` : ''}{a.completed_on ? ` · done ${fmtDate(a.completed_on)}` : ''}</div>
                  {a.note && <div className="mt-1.5 whitespace-pre-wrap break-words rounded-lg bg-canvas px-3 py-2 text-xs text-ink-soft">{a.note}</div>}
                </div>
              </li>
            ))}
          </ol>
        </>
      )}
    </Modal>
  );
}
