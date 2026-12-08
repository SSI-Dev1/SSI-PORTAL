// Profile Assessment (final specification, 0074): a student profile recorded before (or without) a student
// record — same fields as Add Student, none mandatory — with documents, an activity log, Assign / Escalate
// and "Move to Applications", which creates or links the student (never a duplicate) and keeps the history.
// Earlier eligibility requests (student + course) are listed here too and keep their review.
import { useCallback, useEffect, useMemo, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { ArrowRight, Trash2, ClipboardCheck, FilePlus2, FileUp, ListChecks, Pencil, Plus, StickyNote } from 'lucide-react';
import {
  Alert, Avatar, Badge, Button, Card, DatePicker, EmptyState, Field, FilterSelect, Input, Modal, PageHeader, Pagination, SearchInput, Select, SelectMenu,
  Table, Tabs, Textarea, usePaged,
} from '../../components/ui';
import { useToast } from '../../components/feedback';
import { ApplicationForm } from '../../components/forms/ApplicationForm';
import { useLookup, useScoped, useStore } from '../../store/store';
import type { AssessmentStatus, StudyLevel } from '../../data/types';
import { COUNTRIES, INTAKES } from '../../data/seed';
import { cn, countryFlag, formatDate, matches, timeAgo, type Tone } from '../../lib/utils';
import { supabase } from '../../auth/auth';
import { hasCached, trackRefresh, useCached } from '../../lib/pageCache';
import { RecordTaskHistory, RecordTaskModal, canRaiseRecordTasks } from '../../components/RecordTaskModal';
import { AttachmentCard, OptionalDocumentsPicker } from '../../components/AppFilesUI';
import { PermanentDeleteDialog } from '../../components/PermanentDelete';
import { uploadAssessmentFile, useApplicationFiles, type PendingFile } from '../../lib/appFiles';

const tone: Record<AssessmentStatus, Tone> = { Pending: 'amber', 'In Review': 'blue', Eligible: 'green', 'Not Eligible': 'red' };
const STATUSES: AssessmentStatus[] = ['Pending', 'In Review', 'Eligible', 'Not Eligible'];
const LEVELS: StudyLevel[] = ['Foundation', 'Diploma', 'Undergraduate', 'Postgraduate', 'PhD'];

interface Profile {
  firstName?: string; lastName?: string; email?: string; phone?: string; dob?: string; gender?: string; nationality?: string; passportNo?: string; address?: string;
  qualification?: string; institution?: string; gpa?: string; graduationYear?: string; englishTest?: string; englishScore?: string;
  preferredCountries?: string[]; preferredLevel?: string; preferredIntake?: string; budget?: string; workExperience?: string; remarks?: string;
}
interface Row {
  id: string; reference: string | null; partner_id: string; student_id: string | null; course_id: string | null; university_id: string | null;
  status: AssessmentStatus; notes: string | null; profile: Profile; requested_at: string; updated_at: string | null; application_id: string | null; moved_at: string | null;
}
interface Activity { id: number; kind: string; note: string | null; detail: Record<string, unknown>; scheduled_at: string | null; author: string | null; at: string }

async function call<T>(fn: string, args: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; error: string }> {
  if (!supabase) return { ok: false, error: 'Not configured' };
  const { data, error } = await supabase.rpc(fn, args);
  return error ? { ok: false, error: error.message.replace(/^MISSING: /, '') } : { ok: true, data: data as T };
}

function useAssessments() {
  const [rows, setRows] = useCached<Row[] | null>('assessments', null); // page cache: shown at once on return
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    if (!supabase) { setRows([]); return; }
    const call = supabase.from('assessments').select('*').order('requested_at', { ascending: false }).limit(2000);
    const { data, error: e } = await (hasCached('assessments') ? trackRefresh(call) : call);
    if (e) { setError(/profile|schema cache/.test(e.message) ? 'Run migration 0074 to use Profile Assessment.' : e.message); setRows([]); return; }
    setError('');
    setRows(((data ?? []) as Row[]).map((r) => ({ ...r, profile: r.profile ?? {} })));
  }, [setRows]);
  useEffect(() => {
    void load();
    if (!supabase) return;
    const sb = supabase;
    const ch = sb.channel(`assessments-${Math.random().toString(36).slice(2, 7)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'assessments' }, () => void load()).subscribe();
    return () => { void sb.removeChannel(ch); };
  }, [load]);
  return { rows, error, reload: load };
}

export default function Assessments() {
  const scoped = useScoped();
  const lk = useLookup();
  const { session } = useStore();
  const { rows, error, reload } = useAssessments();
  const [tab, setTab] = useState<'all' | AssessmentStatus>('all');
  const [q, setQ] = useState('');
  const [agent, setAgent] = useState('');
  const [form, setForm] = useState<{ row?: Row } | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const staff = session?.role !== 'client';
  const nameOf = useCallback((r: Row) => {
    const s = r.student_id ? lk.student.get(r.student_id) : undefined;
    const n = s ? `${s.firstName} ${s.lastName}` : [r.profile.firstName, r.profile.lastName].filter(Boolean).join(' ');
    return n.trim() || r.profile.email || r.reference || 'Unnamed profile';
  }, [lk]);
  const list = useMemo(() => (rows ?? [])
    .filter((r) => tab === 'all' || r.status === tab)
    .filter((r) => !agent || r.partner_id === agent)
    .filter((r) => matches(q, nameOf(r), r.profile.email, r.profile.phone, r.profile.passportNo, r.reference ?? undefined, r.course_id ? lk.course.get(r.course_id)?.name : '')),
  [rows, tab, agent, q, nameOf, lk]);
  const paged = usePaged(list, 15, `${tab}|${agent}|${q}`);
  const count = (s: AssessmentStatus) => (rows ?? []).filter((r) => r.status === s).length;
  const open = openId ? rows?.find((r) => r.id === openId) ?? null : null;

  return (
    <>
      <PageHeader title="Profile Assessment"
        subtitle="Record a student's profile with whatever details are available — nothing is mandatory — then move it to Applications when ready."
        actions={<Button icon={Plus} onClick={() => setForm({})}>Add Profile Assessment</Button>} />
      {error && <Alert tone="warning" className="mb-4">{error}</Alert>}
      <Tabs className="mb-4" value={tab} onChange={setTab}
        tabs={[{ value: 'all', label: 'All', count: rows?.length ?? 0 }, ...STATUSES.map((s) => ({ value: s, label: s, count: count(s) }))]} />
      <Card>
        <div className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center">
          <SearchInput value={q} onChange={setQ} placeholder="Search name, email, phone, passport or reference…" className="sm:w-96" />
          {staff && <FilterSelect label="All agents" value={agent} onChange={setAgent} options={scoped.partners.map((p) => ({ value: p.id, label: p.internal ? 'Direct' : p.name }))} />}
        </div>
        {!rows ? <p className="p-6 text-sm text-ink-soft" role="status">Loading…</p> : list.length === 0 ? (
          <EmptyState icon={ClipboardCheck} title={rows.length ? 'No profiles match' : 'No profile assessments yet'}
            description={rows.length ? 'Change the search or filters.' : 'Add a profile with whatever details you have.'}
            action={!rows.length ? <Button icon={Plus} onClick={() => setForm({})}>Add Profile Assessment</Button> : undefined} />
        ) : (
          <>
            <Table head={['Student', 'Contact', 'Study plans', ...(staff ? ['Agent'] : []), 'Status', 'Updated']}>
              {paged.rows.map((r) => {
                const c = r.course_id ? lk.course.get(r.course_id) : undefined;
                const u = r.university_id ? lk.university.get(r.university_id) : c ? lk.university.get(c.universityId) : undefined;
                const partner = lk.partner.get(r.partner_id);
                return (
                  <tr key={r.id} className="group cursor-pointer hover:bg-brand-50/30" onClick={() => setOpenId(r.id)}>
                    <td className="px-5 py-3"><div className="flex items-center gap-3"><Avatar name={nameOf(r)} size={34} />
                      <div className="min-w-0"><div className="truncate font-semibold text-heading group-hover:text-rust">{nameOf(r)}</div>
                        <div className="text-xs text-ink-mute">{r.reference ?? 'Eligibility request'}</div></div></div></td>
                    <td className="max-w-[200px] px-5 py-3 text-ink-soft"><div className="truncate">{r.profile.email ?? '—'}</div><div className="truncate text-xs">{r.profile.phone ?? ''}</div></td>
                    <td className="max-w-[240px] px-5 py-3"><div className="truncate text-heading">{c?.name ?? r.profile.preferredLevel ?? '—'}</div>
                      <div className="truncate text-xs text-ink-mute">{u ? `${countryFlag[u.country] ?? ''} ${u.name}` : (r.profile.preferredCountries ?? []).join(', ')}</div></td>
                    {staff && <td className="px-5 py-3 text-ink-soft">{partner?.internal ? 'Direct' : partner?.name ?? '—'}</td>}
                    <td className="px-5 py-3"><div className="flex flex-wrap gap-1"><Badge tone={tone[r.status]} dot>{r.status}</Badge>
                      {r.application_id && <Badge tone="navy">In Applications</Badge>}</div></td>
                    <td className="whitespace-nowrap px-5 py-3 text-ink-soft">{timeAgo(r.updated_at ?? r.requested_at)}</td>
                  </tr>
                );
              })}
            </Table>
            <Pagination page={paged.page} pages={paged.pages} onPage={paged.setPage} total={list.length} label="profiles" />
          </>
        )}
      </Card>
      {form && <AssessmentForm row={form.row} onClose={() => setForm(null)} onSaved={(id) => { setForm(null); void reload(); setOpenId(id); }} />}
      {open && !form && <AssessmentDetail row={open} name={nameOf(open)} onClose={() => setOpenId(null)} onEdit={() => setForm({ row: open })} onChanged={() => void reload()} />}
    </>
  );
}

// ------------------------------------------------------------------ form (nothing mandatory)
function AssessmentForm({ row, onClose, onSaved }: { row?: Row; onClose: () => void; onSaved: (id: string) => void }) {
  const scoped = useScoped();
  const { session } = useStore();
  const toast = useToast();
  const staff = session?.role !== 'client';
  const [p, setP] = useState<Profile>(row?.profile ?? {});
  const [courseId, setCourseId] = useState(row?.course_id ?? '');
  const [partnerId, setPartnerId] = useState(row?.partner_id ?? 'direct');
  const [notes, setNotes] = useState(row?.notes ?? '');
  const [docs, setDocs] = useState<PendingFile[]>([]);
  const [step, setStep] = useState(0);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const [req] = useState(() => crypto.randomUUID());
  const set = <K extends keyof Profile>(k: K, v: Profile[K]) => setP((x) => ({ ...x, [k]: v }));
  const txt = (k: keyof Profile, label: string, extra?: { type?: string; wide?: boolean; max?: number }) => (
    <Field label={label} className={extra?.wide ? 'sm:col-span-2' : undefined}>
      <Input type={extra?.type} value={(p[k] as string | undefined) ?? ''} maxLength={extra?.max ?? 200} onChange={(e) => set(k, e.target.value as never)} />
    </Field>
  );
  const courseOptions = useMemo(() => scoped.courses.map((c) => ({ value: c.id, label: `${c.name} · ${scoped.universities.find((u) => u.id === c.universityId)?.name ?? ''}` }))
    .sort((a, b) => a.label.localeCompare(b.label)), [scoped.courses, scoped.universities]);
  const save = async () => {
    if (busy) return;
    if (p.email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(p.email.trim())) return setErr('This email address does not look right — correct it or leave it empty.');
    setBusy(true); setErr('');
    const r = await call<{ id: string }>('save_profile_assessment', {
      p_id: row?.id ?? null, p: { profile: p, course_id: courseId || null, partner_id: staff ? partnerId : null, notes }, p_request: row ? null : req,
    });
    if (!r.ok) { setBusy(false); return setErr(r.error); }
    const failed: string[] = [];
    for (const d of docs) { try { await uploadAssessmentFile(r.data.id, d); } catch { failed.push(d.docName || d.file.name); } }
    setBusy(false);
    if (failed.length) toast.error('Some documents were not uploaded', `${failed.join(', ')} — upload them from the profile.`);
    toast.success(row ? 'Profile updated' : 'Profile assessment saved');
    onSaved(r.data.id);
  };
  const steps = ['Personal & contact', 'Academic', 'Study plans', 'Documents'];
  return (
    <Modal open onClose={onClose} size="lg" title={row ? 'Edit profile assessment' : 'Add profile assessment'} dirty
      subtitle="Every field is optional — save what you have now and add the rest later."
      footer={<>
        <Button variant="secondary" onClick={step === 0 ? onClose : () => setStep(step - 1)}>{step === 0 ? 'Cancel' : 'Back'}</Button>
        {step < steps.length - 1 && <Button variant="navy" onClick={() => setStep(step + 1)}>Continue</Button>}
        <Button onClick={() => void save()} loading={busy} disabled={busy}>Save</Button>
      </>}>
      <div className="mb-5 flex flex-wrap gap-2" role="tablist">
        {steps.map((s, i) => (
          <button key={s} type="button" role="tab" aria-selected={i === step} onClick={() => setStep(i)}
            className={cn('rounded-full border px-3 py-1 text-xs font-semibold', i === step ? 'border-rust bg-rust text-white' : 'border-line text-ink-soft hover:text-heading')}>{i + 1}. {s}</button>
        ))}
      </div>
      {step === 0 && (
        <div className="grid gap-3 sm:grid-cols-2">
          {txt('firstName', 'First name')}{txt('lastName', 'Last name')}
          {txt('email', 'Email', { type: 'email' })}{txt('phone', 'Phone')}
          <Field label="Date of birth"><DatePicker value={p.dob ?? ''} onChange={(v) => set('dob', v)} /></Field>
          <Field label="Gender"><Select value={p.gender ?? ''} onChange={(e) => set('gender', e.target.value)}><option value="">Not given</option>{['Female', 'Male', 'Other'].map((g) => <option key={g}>{g}</option>)}</Select></Field>
          {txt('nationality', 'Nationality')}{txt('passportNo', 'Passport number')}
          {txt('address', 'Address', { wide: true, max: 2000 })}
          {staff && (
            <Field label="Agent" hint="Direct when SSI GLOBAL recorded the student itself" className="sm:col-span-2">
              <Select value={partnerId} onChange={(e) => setPartnerId(e.target.value)} disabled={!!row?.student_id}>
                <option value="direct">Direct (SSI GLOBAL)</option>
                {scoped.partners.filter((o) => !o.internal && o.id !== 'direct').map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}
              </Select>
            </Field>
          )}
        </div>
      )}
      {step === 1 && (
        <div className="grid gap-3 sm:grid-cols-2">
          {txt('qualification', 'Highest qualification')}{txt('institution', 'Institution')}
          {txt('gpa', 'GPA / percentage')}{txt('graduationYear', 'Graduation year')}
          <Field label="English test"><Select value={p.englishTest ?? ''} onChange={(e) => set('englishTest', e.target.value)}><option value="">Not given</option>{['IELTS', 'PTE', 'TOEFL', 'Duolingo', 'Not taken'].map((t) => <option key={t}>{t}</option>)}</Select></Field>
          {txt('englishScore', 'English score')}
          {txt('workExperience', 'Work experience', { wide: true, max: 2000 })}
        </div>
      )}
      {step === 2 && (
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Preferred countries" className="sm:col-span-2">
            <div className="flex flex-wrap gap-2">
              {COUNTRIES.map((c) => {
                const on = (p.preferredCountries ?? []).includes(c);
                return <button key={c} type="button" aria-pressed={on} onClick={() => set('preferredCountries', on ? (p.preferredCountries ?? []).filter((x) => x !== c) : [...(p.preferredCountries ?? []), c])}
                  className={cn('rounded-xl border px-3 py-1.5 text-sm', on ? 'border-rust bg-brand-50 text-rust dark:bg-brand-500/10' : 'border-line text-ink-soft')}>{countryFlag[c]} {c}</button>;
              })}
            </div>
          </Field>
          <Field label="Study level"><Select value={p.preferredLevel ?? ''} onChange={(e) => set('preferredLevel', e.target.value)}><option value="">Not given</option>{LEVELS.map((l) => <option key={l}>{l}</option>)}</Select></Field>
          <Field label="Intake"><Select value={p.preferredIntake ?? ''} onChange={(e) => set('preferredIntake', e.target.value)}><option value="">Not given</option>{INTAKES.map((l) => <option key={l}>{l}</option>)}</Select></Field>
          {txt('budget', 'Budget')}
          <Field label="Intended course (optional)" className="sm:col-span-2">
            <SelectMenu value={courseId} onChange={setCourseId} options={courseOptions} searchable clearable placeholder="Choose a course" aria-label="Intended course" />
          </Field>
          {txt('remarks', 'Other information', { wide: true, max: 2000 })}
          {staff && <Field label="Assessment notes" className="sm:col-span-2"><Textarea rows={3} value={notes} maxLength={4000} onChange={(e) => setNotes(e.target.value)} /></Field>}
        </div>
      )}
      {step === 3 && <OptionalDocumentsPicker value={docs} onChange={setDocs} hint="Optional · passport, transcripts, test results… up to 10 MB each" />}
      {err && <Alert tone="error" className="mt-4">{err}</Alert>}
    </Modal>
  );
}

// ------------------------------------------------------------------ details
const ACT: Record<string, string> = {
  created: 'Profile added', edited: 'Profile updated', status: 'Status changed', call: 'Call', email: 'Email', meeting: 'Meeting', follow_up: 'Follow-up',
  whatsapp: 'WhatsApp', note: 'Note', other: 'Other', student_created: 'Student created', student_linked: 'Linked to existing student',
  moved_to_application: 'Moved to Applications', document: 'Document added',
};

function AssessmentDetail({ row, name, onClose, onEdit, onChanged }: { row: Row; name: string; onClose: () => void; onEdit: () => void; onChanged: () => void }) {
  const { session, db, actions } = useStore();
  const scoped = useScoped();
  const lk = useLookup();
  const toast = useToast();
  const navigate = useNavigate();
  const staff = session?.role !== 'client';
  const reviewer = session?.userRole === 'super_admin' || (session?.permissions ?? []).includes('assessments');
  const [acts, setActs] = useState<Activity[] | null>(null);
  const [kind, setKind] = useState('note');
  const [note, setNote] = useState('');
  const [when, setWhen] = useState('');
  const [req, setReq] = useState(() => crypto.randomUUID());
  const [status, setStatus] = useState<AssessmentStatus>(row.status);
  const [reviewNote, setReviewNote] = useState(row.notes ?? '');
  const [docs, setDocs] = useState<PendingFile[]>([]);
  const [busy, setBusy] = useState('');
  const [task, setTask] = useState(false);
  const [taskRev, setTaskRev] = useState(0);
  const [appFor, setAppFor] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);
  const files = useApplicationFiles({ assessmentId: row.id });
  useEffect(() => {
    if (!supabase) return;
    const sb = supabase;
    let alive = true;
    const load = () => void sb.from('assessment_activities').select('*').eq('assessment_id', row.id).order('at', { ascending: false }).limit(200)
      .then(({ data }) => { if (alive) setActs((data ?? []) as Activity[]); });
    load();
    const ch = sb.channel(`assessment-acts-${row.id}-${Math.random().toString(36).slice(2, 6)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'assessment_activities', filter: `assessment_id=eq.${row.id}` }, load).subscribe();
    return () => { alive = false; void sb.removeChannel(ch); };
  }, [row.id]);
  const course = row.course_id ? lk.course.get(row.course_id) : undefined;
  const uni = row.university_id ? lk.university.get(row.university_id) : course ? lk.university.get(course.universityId) : undefined;
  const staffName = (id: string | null) => (id ? db.staff.find((x) => x.id === id)?.fullName ?? (id === session?.userId ? session?.name : 'User') : 'System');
  const p = row.profile;
  const addActivity = async () => {
    if (!note.trim() || busy) return;
    setBusy('act');
    const r = await call('log_assessment_activity', { p_id: row.id, p_kind: kind, p_note: note.trim(), p_scheduled: when ? new Date(`${when}T10:00:00+05:30`).toISOString() : null, p_request: req });
    setBusy('');
    if (!r.ok) return toast.error('Not saved', r.error);
    setNote(''); setWhen(''); setReq(crypto.randomUUID()); toast.success(`${ACT[kind]} logged`);
  };
  const saveReview = async () => {
    if (!supabase) return;
    setBusy('review');
    const { error } = await supabase.from('assessments').update({ status, notes: reviewNote }).eq('id', row.id);
    setBusy('');
    if (error) return toast.error('Not saved', error.message);
    toast.success(`Marked ${status}`); onChanged();
  };
  const uploadDocs = async () => {
    setBusy('docs');
    const failed: string[] = [];
    for (const d of docs) { try { await uploadAssessmentFile(row.id, d); } catch (e) { failed.push(`${d.docName}: ${(e as Error).message}`); } }
    setBusy('');
    if (failed.length) toast.error('Not uploaded', failed.join(' · ')); else toast.success('Documents uploaded');
    setDocs([]); void files.reload();
  };
  // Move to Applications: create / link the student first, then the existing Add Application form.
  const move = async () => {
    if (row.application_id) { navigate(`${scoped.base}/applications?open=${row.application_id}`); return; }
    setBusy('move');
    const r = await call<{ student_id: string; created: boolean }>('move_assessment_to_student', { p_id: row.id });
    if (!r.ok) { setBusy(''); return toast.error('Not moved yet', r.error); }
    await actions.reload(['students']);
    setBusy('');
    toast.success(r.data.created ? 'Student created' : 'Linked to the existing student', 'Now choose the university, course and intake.');
    setAppFor(r.data.student_id);
    onChanged();
  };
  const linked = async (appId: string) => {
    const r = await call('link_assessment_application', { p_id: row.id, p_app: appId });
    if (!r.ok) toast.error('Application created, but not linked to the assessment', r.error);
    else toast.success('Moved to Applications', 'The assessment and its documents are now with the application.');
    setAppFor(null); onChanged();
  };
  const show = (label: string, v?: string | null) => (
    <div className="min-w-0"><dt className="text-[11px] font-semibold uppercase tracking-wider text-ink-mute">{label}</dt><dd className="mt-0.5 break-words text-sm text-heading">{v || <span className="text-ink-mute">—</span>}</dd></div>
  );
  return (
    <Modal open onClose={onClose} size="xl" title={name}
      subtitle={<span className="flex flex-wrap items-center gap-2">{row.reference ?? 'Eligibility request'}<Badge tone={tone[row.status]} dot>{row.status}</Badge>{row.application_id && <Badge tone="navy">In Applications</Badge>}</span>}
      headerActions={staff && canRaiseRecordTasks(session) ? <Button size="sm" variant="secondary" icon={ListChecks} onClick={() => setTask(true)}>Assign or escalate</Button> : undefined}
      footer={<>
        {session?.userRole === 'super_admin' && !session?.previewOf && <Button variant="ghost" icon={Trash2} className="text-red-600 sm:mr-auto" onClick={() => setDeleting(true)}>Delete</Button>}
        <Button variant="ghost" onClick={onClose}>Close</Button>
        {!row.application_id && <Button variant="secondary" icon={Pencil} onClick={onEdit}>Edit profile</Button>}
        {row.student_id && <Button variant="secondary" onClick={() => navigate(`${scoped.base}/students/${row.student_id}`)}>Open student</Button>}
        <Button icon={row.application_id ? ArrowRight : FilePlus2} loading={busy === 'move'} onClick={() => void move()}>{row.application_id ? 'Open application' : 'Move to Applications'}</Button>
      </>}>
      <div className="grid gap-5 lg:grid-cols-5">
        <div className="space-y-4 lg:col-span-3">
          <dl className="grid gap-x-6 gap-y-3 rounded-2xl border border-line p-4 sm:grid-cols-2">
            {show('Email', p.email)}{show('Phone', p.phone)}{show('Date of birth', p.dob ? formatDate(p.dob) : null)}{show('Nationality', p.nationality)}
            {show('Passport', p.passportNo)}{show('Gender', p.gender)}{show('Qualification', [p.qualification, p.institution].filter(Boolean).join(' · '))}
            {show('GPA / year', [p.gpa, p.graduationYear].filter(Boolean).join(' · '))}{show('English', [p.englishTest, p.englishScore].filter(Boolean).join(' '))}
            {show('Countries', (p.preferredCountries ?? []).join(', '))}{show('Level / intake', [p.preferredLevel, p.preferredIntake].filter(Boolean).join(' · '))}
            {show('Intended course', course ? `${course.name}${uni ? ` · ${uni.name}` : ''}` : null)}
            {show('Agent', lk.partner.get(row.partner_id)?.internal ? 'Direct' : lk.partner.get(row.partner_id)?.name)}{show('Budget', p.budget)}
            {p.address && <div className="sm:col-span-2">{show('Address', p.address)}</div>}
            {p.workExperience && <div className="sm:col-span-2">{show('Work experience', p.workExperience)}</div>}
            {p.remarks && <div className="sm:col-span-2">{show('Other information', p.remarks)}</div>}
          </dl>
          {staff && reviewer && (
            <section className="rounded-2xl border border-brand-200 bg-brand-50/40 p-4 dark:border-brand-500/30 dark:bg-brand-500/10">
              <h3 className="mb-2 text-sm font-semibold text-heading">Assessment review</h3>
              <div className="grid gap-3 sm:grid-cols-3">
                <Field label="Status"><Select value={status} onChange={(e) => setStatus(e.target.value as AssessmentStatus)}>{STATUSES.map((s) => <option key={s}>{s}</option>)}</Select></Field>
                <Field label="Notes" className="sm:col-span-2"><Input value={reviewNote} maxLength={4000} onChange={(e) => setReviewNote(e.target.value)} /></Field>
              </div>
              <div className="mt-2 flex justify-end"><Button size="sm" loading={busy === 'review'} disabled={status === row.status && reviewNote === (row.notes ?? '')} onClick={() => void saveReview()}>Save review</Button></div>
            </section>
          )}
          {!reviewer && row.notes && <p className="rounded-2xl bg-canvas p-3 text-sm text-ink-soft">“{row.notes}”</p>}
          <section className="rounded-2xl border border-line p-4">
            <h3 className="mb-2 text-sm font-semibold text-heading">Documents</h3>
            {files.rows === null ? <p className="text-sm text-ink-mute">Loading…</p> : files.rows.length === 0 ? <p className="mb-3 text-sm text-ink-mute">No documents yet.</p> : (
              <div className="mb-3 grid gap-2 md:grid-cols-2">{files.rows.map((f) => <AttachmentCard key={f.id} file={f} studentName={name} />)}</div>
            )}
            <OptionalDocumentsPicker compact value={docs} onChange={setDocs} />
            {docs.length > 0 && <div className="mt-2 flex justify-end"><Button size="sm" icon={FileUp} loading={busy === 'docs'} onClick={() => void uploadDocs()}>Upload {docs.length}</Button></div>}
          </section>
          {staff && canRaiseRecordTasks(session) && <RecordTaskHistory assessmentId={row.id} rev={taskRev} />}
        </div>
        <div className="space-y-4 lg:col-span-2">
          <section className="rounded-2xl border border-line p-4">
            <h3 className="mb-2 text-sm font-semibold text-heading">Log activity</h3>
            <div className="grid gap-2 sm:grid-cols-2">
              <Select aria-label="Activity" value={kind} onChange={(e) => setKind(e.target.value)}>
                {['call', 'email', 'meeting', 'follow_up', 'whatsapp', 'note', 'other'].map((k) => <option key={k} value={k}>{ACT[k]}</option>)}
              </Select>
              <DatePicker value={when} onChange={setWhen} placeholder="Date (optional)" />
              <div className="sm:col-span-2"><Textarea rows={3} aria-label="Activity note" placeholder="What happened or what is planned…" value={note} maxLength={4000} onChange={(e) => setNote(e.target.value)} /></div>
            </div>
            <div className="mt-2 flex justify-end"><Button size="sm" icon={StickyNote} disabled={!note.trim()} loading={busy === 'act'} onClick={() => void addActivity()}>Log</Button></div>
          </section>
          <section>
            <h3 className="mb-2 text-sm font-semibold text-heading">Activity history</h3>
            {!acts ? <p className="text-sm text-ink-mute">Loading…</p> : acts.length === 0 ? <p className="text-sm text-ink-mute">Nothing yet.</p> : (
              <ol className="max-h-[460px] overflow-y-auto pr-1">{acts.map((a) => (
                <li key={a.id} className="border-l-2 border-line py-2 pl-4">
                  <div className="text-sm font-medium text-heading">{ACT[a.kind] ?? a.kind}{a.kind === 'status' && typeof a.detail?.to === 'string' ? `: ${a.detail.to}` : ''}
                    {a.scheduled_at && <span className="font-normal text-ink-soft"> · {formatDate(a.scheduled_at)}</span>}</div>
                  {a.note && <div className="whitespace-pre-wrap text-sm text-ink-soft">{a.note}</div>}
                  <div className="text-xs text-ink-mute">{timeAgo(a.at)} · {staffName(a.author)}</div>
                </li>
              ))}</ol>
            )}
          </section>
        </div>
      </div>
      {deleting && <PermanentDeleteDialog kind="assessment" ids={[row.id]} onClose={() => setDeleting(false)} onDeleted={() => { setDeleting(false); toast.success('Profile assessment deleted', name); onChanged(); onClose(); }} />}
      <RecordTaskModal open={task} onClose={() => setTask(false)} assessmentId={row.id} recordLabel={`Profile Assessment · ${name}`} onSaved={() => setTaskRev((n) => n + 1)} />
      {appFor && <ApplicationForm crm open onClose={() => setAppFor(null)} studentId={appFor} courseId={row.course_id ?? undefined} onSaved={(id) => void linked(id)} />}
    </Modal>
  );
}
