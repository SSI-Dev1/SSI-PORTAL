// University Partnerships (Partnership Officer workspace): a manual record of each university /
// institution being approached, with free-text notes and an update history. Saved through
// save_university_partnership / add_university_partnership_note (0044); first contact, meeting
// fixed, onboarded, closed and completed follow-ups count in the Daily Work Report once each.
import { useEffect, useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { ArrowLeftRight, CalendarCheck, CalendarClock, CalendarPlus, CheckCircle2, Trash2, GraduationCap, Landmark, ListChecks, MapPin, Pencil, Phone, PhoneCall, Plus, Presentation, Footprints, RefreshCw, StickyNote, Users } from 'lucide-react';
import { Alert, Badge, Button, Card, DatePicker, TimePicker, EmptyState, Field, FilterSelect, Input, Modal, PageHeader, Pagination, SearchInput, Select, Table, Textarea, usePaged } from '../../components/ui';
import { useToast } from '../../components/feedback';
import { useStore } from '../../store/store';
import { supabase } from '../../auth/auth';
import { hasCached, trackRefresh, useCached } from '../../lib/pageCache';
import { matches } from '../../lib/utils';
import { agencyAccess, agencyManager, fmtDate, fmtWhen, rpc, today } from '../../lib/agencies';
import { RecordTaskHistory, RecordTaskModal, canRaiseRecordTasks } from '../../components/RecordTaskModal';
import { PermanentDeleteDialog } from '../../components/PermanentDelete';
import { useScoped } from '../../store/store';

// Partnership stages of the process flow (0088), in order.
type UpStatus = 'connected' | 'prospective' | 'contract_pending' | 'onboarded' | 'closed';
const STATUS: Record<UpStatus, { label: string; hint: string; tone: 'slate' | 'blue' | 'violet' | 'orange' | 'amber' | 'green' | 'red' }> = {
  connected: { label: 'Connected', hint: 'Initial connection', tone: 'blue' },
  prospective: { label: 'Prospective', hint: 'Potential partnership', tone: 'violet' },
  contract_pending: { label: 'Contract Pending', hint: 'Agreement in progress', tone: 'amber' },
  onboarded: { label: 'University Onboarded', hint: 'Partner active', tone: 'green' },
  closed: { label: 'Closed', hint: 'Not proceeding', tone: 'red' },
};
// 0092: Not recorded (new, not tried yet) → Not connected → Connected.
type Connection = 'not_recorded' | 'not_connected' | 'connected';
const CONNECTION: Record<Connection, { label: string; tone: 'slate' | 'green' }> = {
  not_recorded: { label: 'Not recorded', tone: 'slate' }, not_connected: { label: 'Not connected', tone: 'slate' }, connected: { label: 'Connected', tone: 'green' },
};
const stageOf = (s: string) => STATUS[s as UpStatus] ?? { label: s, hint: '', tone: 'slate' as const };
interface UniPartnership {
  id: string; reference: string; institution_name: string; university_id: string | null; country: string | null; city: string | null; contact_person: string | null;
  designation: string | null; email: string | null; phone: string | null; website: string | null; status: UpStatus; assigned_officer: string | null;
  follow_up_date: string | null; notes: string | null; created_by: string | null; created_at: string; updated_at: string;
  /** 0088 */ connection_status?: Connection;
  /** 0073 */ address?: string | null; partnership_details?: string | null;
}
interface UpNote {
  id: number; partnership_id: string; kind: string; note: string | null; detail: Record<string, unknown>; author: string | null; at: string;
  /** 0073: scheduled activities (follow-up, meeting, visit …) and their completion. */
  scheduled_at?: string | null; completed_at?: string | null;
}
// Log Activity of the process flow (0088): one button per action. Scheduled actions need a date and time.
type Action = 'follow_up' | 'follow_up_done' | 'call_attempt' | 'call_done' | 'meeting' | 'visit' | 'visit_done' | 'training' | 'note' | 'stage' | 'officer';
const ACTIONS: { id: Action; label: string; icon: typeof CalendarClock; schedule?: boolean; noteRequired?: boolean; done: string }[] = [
  { id: 'follow_up', label: 'Add Follow-up', icon: CalendarPlus, schedule: true, done: 'Follow-up added' },
  { id: 'follow_up_done', label: 'Follow-up Done', icon: CalendarCheck, done: 'Follow-up marked done' },
  { id: 'call_attempt', label: 'Call / Follow-up Attempt', icon: Phone, done: 'Attempt logged' },
  { id: 'call_done', label: 'Call Done', icon: PhoneCall, done: 'Call logged — marked Connected' },
  { id: 'meeting', label: 'Schedule Meeting (Direct / Online)', icon: Users, schedule: true, done: 'Meeting scheduled' },
  { id: 'visit', label: 'Schedule Visit', icon: MapPin, schedule: true, done: 'Visit scheduled' },
  { id: 'visit_done', label: 'Visit Done', icon: Footprints, done: 'Visit done logged' },
  { id: 'training', label: 'Schedule Training', icon: Presentation, schedule: true, done: 'Training scheduled' },
  { id: 'note', label: 'Add General Note', icon: StickyNote, noteRequired: true, done: 'Note added' },
  { id: 'stage', label: 'Change Stage', icon: RefreshCw, done: 'Stage changed' },
  { id: 'officer', label: 'Change Assigned Officer', icon: ArrowLeftRight, done: 'Officer changed' },
];

function useUniPartnerships(enabled: boolean) {
  const ck = enabled ? 'university_partnerships' : null; // page cache: shown at once on return, refreshed quietly
  const [rows, setRows] = useCached<UniPartnership[] | null>(ck, null);
  useEffect(() => {
    if (!supabase || !enabled) return;
    const sb = supabase;
    let alive = true;
    const load = (quiet = false) => {
      const call = sb.from('university_partnerships').select('*').order('updated_at', { ascending: false }).limit(2000)
        .then(({ data }) => { if (alive) setRows((data ?? []) as UniPartnership[]); });
      void (quiet ? trackRefresh(call) : call);
    };
    load(hasCached(ck));
    const ch = sb.channel(`uni-partnerships-${Math.random().toString(36).slice(2, 8)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'university_partnerships' }, () => load()).subscribe();
    return () => { alive = false; void sb.removeChannel(ch); };
  }, [enabled, ck, setRows]);
  return rows;
}

export default function UniversityPartnerships() {
  const { session, db } = useStore();
  const allowed = agencyAccess(session);
  const rows = useUniPartnerships(allowed);
  const [q, setQ] = useState('');
  const [status, setStatus] = useState('');
  const [officer, setOfficer] = useState('');
  const [form, setForm] = useState<{ p?: UniPartnership } | null>(null);
  const [params, setParams] = useSearchParams();
  const [openId, setOpenId] = useState<string | null>(params.get('open'));
  // Notification links: university-partnerships?open=<id>
  useEffect(() => { const o = params.get('open'); if (o) { setOpenId(o); params.delete('open'); setParams(params, { replace: true }); } }, [params, setParams]);
  const shown = useMemo(() => (rows ?? []).filter((r) => (!status || r.status === status) && (!officer || (r.assigned_officer ?? 'none') === officer)
    && matches(q, r.institution_name, r.country ?? '', r.contact_person ?? '', r.email ?? '', r.reference)), [rows, q, status, officer]);
  const paged = usePaged(shown, 20, `${q}|${status}|${officer}`);
  // Officer-wise dashboard: universities per officer and stage (follows the search and stage filter, not the officer filter).
  const byOfficer = useMemo(() => {
    const m = new Map<string, Record<string, number>>();
    for (const r of rows ?? []) {
      const k = r.assigned_officer ?? 'none';
      const c = m.get(k) ?? {};
      c[r.status] = (c[r.status] ?? 0) + 1; c.total = (c.total ?? 0) + 1;
      if (r.follow_up_date && r.follow_up_date <= today() && !['onboarded', 'closed'].includes(r.status)) c.due = (c.due ?? 0) + 1;
      m.set(k, c);
    }
    return [...m.entries()].sort((a, b) => (b[1].total ?? 0) - (a[1].total ?? 0));
  }, [rows]);
  const staffName = (id: string | null) => (id ? db.staff.find((s) => s.id === id)?.fullName ?? (id === session?.userId ? session?.name : 'Employee') : '—');
  const open = openId ? rows?.find((r) => r.id === openId) ?? null : null;
  if (!allowed) return <Card><EmptyState icon={GraduationCap} title="University Partnerships are not available" description="Ask an administrator for the Agencies & proposals permission." /></Card>;
  return (
    <>
      <PageHeader title="University Partnerships" subtitle="Universities and institutions you are approaching, recorded by hand with notes and history."
        actions={<Button icon={Plus} onClick={() => setForm({})}>Add university</Button>} />
      {byOfficer.length > 0 && (
        <Card className="mb-4 overflow-x-auto">
          <div className="px-4 pt-4 text-sm font-semibold text-heading">Officer-wise dashboard</div>
          <Table className="hr-table" head={['Officer', ...(Object.keys(STATUS) as UpStatus[]).map((k) => STATUS[k].label), 'Follow-ups due', 'Total']}>
            {byOfficer.map(([k, c]) => (
              <tr key={k} className="cursor-pointer" onClick={() => setOfficer(officer === k ? '' : k)}>
                <td className={`text-sm ${officer === k ? 'font-semibold text-rust' : 'font-medium text-heading'}`}>{k === 'none' ? 'Not assigned' : staffName(k)}</td>
                {(Object.keys(STATUS) as UpStatus[]).map((s) => <td key={s} className="text-sm tabular-nums">{c[s] ?? 0}</td>)}
                <td className={`text-sm tabular-nums ${c.due ? 'font-semibold text-red-600 dark:text-red-400' : ''}`}>{c.due ?? 0}</td>
                <td className="text-sm font-semibold tabular-nums text-heading">{c.total ?? 0}</td>
              </tr>
            ))}
          </Table>
        </Card>
      )}
      <Card>
        <div className="flex flex-wrap items-center gap-2 border-b border-line p-4">
          <SearchInput value={q} onChange={setQ} placeholder="Search university, country, contact…" className="w-full sm:w-72" />
          <FilterSelect label="Stage" value={status} onChange={setStatus} options={[{ value: '', label: 'All stages' }, ...(Object.keys(STATUS) as UpStatus[]).map((k) => ({ value: k, label: STATUS[k].label }))]} />
          <FilterSelect label="Officer" value={officer} onChange={setOfficer} options={[{ value: '', label: 'All officers' }, ...byOfficer.map(([k]) => ({ value: k, label: k === 'none' ? 'Not assigned' : staffName(k) }))]} />
          <span className="ml-auto text-xs text-ink-mute">{rows ? `${shown.length} of ${rows.length}` : ''}</span>
        </div>
        {!rows ? <p className="p-6 text-sm text-ink-soft" role="status">Loading…</p> : shown.length === 0 ? (
          <EmptyState icon={GraduationCap} title={rows.length ? 'Nothing matches' : 'No university partnerships yet'}
            action={!rows.length ? <Button icon={Plus} onClick={() => setForm({})}>Add university</Button> : undefined} />
        ) : (
          <>
            <Table className="hr-table" head={['University / institution', 'Contact', 'Connection', 'Stage', 'Officer', 'Follow-up', 'Updated', '']}>
              {paged.rows.map((r) => {
                const due = r.follow_up_date && r.follow_up_date <= today() && !['onboarded', 'closed'].includes(r.status);
                return (
                  <tr key={r.id} className="cursor-pointer" onClick={() => setOpenId(r.id)}>
                    <td className="min-w-[200px]"><div className="font-medium text-heading">{r.institution_name}</div><div className="text-xs text-ink-mute">{r.reference}{r.country ? ` · ${r.country}` : ''}</div></td>
                    <td className="text-sm">{r.contact_person ?? '—'}{r.designation ? <span className="text-ink-mute"> · {r.designation}</span> : null}<div className="text-xs text-ink-mute">{[r.email, r.phone].filter(Boolean).join(' · ') || '—'}</div></td>
                    <td><Badge tone={CONNECTION[r.connection_status ?? 'not_connected'].tone}>{CONNECTION[r.connection_status ?? 'not_connected'].label}</Badge></td>
                    <td><Badge tone={stageOf(r.status).tone}>{stageOf(r.status).label}</Badge></td>
                    <td className="text-sm">{staffName(r.assigned_officer)}</td>
                    <td className={`whitespace-nowrap text-sm ${due ? 'font-semibold text-red-600 dark:text-red-400' : ''}`}>{fmtDate(r.follow_up_date)}</td>
                    <td className="whitespace-nowrap text-sm">{fmtWhen(r.updated_at)}</td>
                    <td><Button size="sm" variant="ghost" onClick={(e) => { e.stopPropagation(); setOpenId(r.id); }}>Open</Button></td>
                  </tr>
                );
              })}
            </Table>
            <Pagination page={paged.page} pages={paged.pages} onPage={paged.setPage} total={shown.length} label="universities" />
          </>
        )}
      </Card>
      {form && <PartnershipForm p={form.p} onClose={() => setForm(null)} onSaved={(id) => { setForm(null); setOpenId(id); }} />}
      {open && !form && <PartnershipProfile p={open} staffName={staffName} onClose={() => setOpenId(null)} onEdit={() => setForm({ p: open })} />}
    </>
  );
}

function PartnershipForm({ p, onClose, onSaved }: { p?: UniPartnership; onClose: () => void; onSaved: (id: string) => void }) {
  const toast = useToast();
  const { db } = useStore();
  const [f, setF] = useState({
    institution_name: p?.institution_name ?? '', university_id: p?.university_id ?? '', country: p?.country ?? '', city: p?.city ?? '', contact_person: p?.contact_person ?? '',
    designation: p?.designation ?? '', email: p?.email ?? '', phone: p?.phone ?? '', website: p?.website ?? '', status: (p?.status ?? 'prospective') as UpStatus, connection_status: (p?.connection_status ?? (p ? 'not_connected' : 'not_recorded')) as Connection,
    follow_up_date: p?.follow_up_date ?? '', notes: p?.notes ?? '',
  });
  const [extra, setExtra] = useState({ address: p?.address ?? '', partnership_details: p?.partnership_details ?? '' });
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const [req] = useState(() => crypto.randomUUID());
  const set = (k: keyof typeof f) => (e: { target: { value: string } }) => setF((x) => ({ ...x, [k]: e.target.value }));
  // Optional link to an existing Education Provider (no second university list is created).
  const providers = useMemo(() => [...db.universities].sort((a, b) => a.name.localeCompare(b.name)), [db.universities]);
  const pickProvider = (id: string) => {
    const u = providers.find((x) => x.id === id);
    setF((x) => ({ ...x, university_id: id, institution_name: x.institution_name || u?.name || '', country: x.country || u?.country || '' }));
  };
  const save = async () => {
    if (busy) return;
    if (f.institution_name.trim().length < 2) return setErr('Enter the university / institution name.');
    if (f.email.trim() && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(f.email.trim())) return setErr('Enter a valid email address, or leave it empty.');
    // Onboarded universities become Education Providers, which need a country.
    if (f.status === 'onboarded' && !f.country.trim() && !f.university_id) return setErr('Enter the country before marking it Onboarded — it is added to Education Providers.');
    setBusy(true); setErr('');
    const r = await rpc<{ id: string }>('save_university_partnership', { p_id: p?.id ?? null, p: { ...f, note: note.trim() || null }, p_request: p ? null : req });
    if (r.ok && (extra.address !== (p?.address ?? '') || extra.partnership_details !== (p?.partnership_details ?? ''))) {
      const x = await rpc('save_university_partnership_extra', { p_id: r.data.id, p_address: extra.address, p_details: extra.partnership_details });
      if (!x.ok) toast.error('Address / partnership details not saved', x.error);
    }
    setBusy(false);
    if (!r.ok) return setErr(r.error.replace(/^MISSING: /, ''));
    toast.success(p ? 'University partnership updated' : 'University partnership added'); onSaved(r.data.id);
  };
  return (
    <Modal open onClose={onClose} size="lg" title={p ? 'Edit university partnership' : 'Add university partnership'} subtitle={p?.reference} dirty
      footer={<><Button variant="ghost" onClick={onClose}>Cancel</Button><Button disabled={busy} onClick={() => void save()}>{busy ? 'Saving…' : 'Save'}</Button></>}>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="University / institution name" required className="sm:col-span-2"><Input value={f.institution_name} onChange={set('institution_name')} maxLength={200} autoFocus={!p} /></Field>
        {providers.length > 0 && (
          <Field label="Linked Education Provider" hint="Optional — links this record to the existing provider" className="sm:col-span-2">
            <Select value={f.university_id} onChange={(e) => pickProvider(e.target.value)}>
              <option value="">Not linked</option>
              {providers.map((u) => <option key={u.id} value={u.id}>{u.name} · {u.country}</option>)}
            </Select>
          </Field>
        )}
        <Field label="Country"><Input value={f.country} onChange={set('country')} maxLength={80} /></Field>
        <Field label="City"><Input value={f.city} onChange={set('city')} maxLength={80} /></Field>
        <Field label="Contact person"><Input value={f.contact_person} onChange={set('contact_person')} maxLength={120} /></Field>
        <Field label="Designation"><Input value={f.designation} onChange={set('designation')} maxLength={120} /></Field>
        <Field label="Email"><Input type="email" value={f.email} onChange={set('email')} maxLength={200} /></Field>
        <Field label="Phone"><Input value={f.phone} onChange={set('phone')} maxLength={40} inputMode="tel" /></Field>
        <Field label="Website"><Input value={f.website} onChange={set('website')} maxLength={300} /></Field>
        <Field label="Address" className="sm:col-span-2"><Input value={extra.address} onChange={(e) => setExtra((x) => ({ ...x, address: e.target.value }))} maxLength={500} /></Field>
        <Field label="Partnership details" hint="Programmes, terms, recruitment scope" className="sm:col-span-2">
          <Textarea rows={3} value={extra.partnership_details} onChange={(e) => setExtra((x) => ({ ...x, partnership_details: e.target.value }))} maxLength={4000} />
        </Field>
        <Field label="Connection status">
          <Select value={f.connection_status} onChange={(e) => setF((x) => ({ ...x, connection_status: e.target.value as Connection }))}>{(Object.keys(CONNECTION) as Connection[]).map((k) => <option key={k} value={k}>{CONNECTION[k].label}</option>)}</Select>
        </Field>
        <Field label="Partnership stage">
          <Select value={f.status} onChange={(e) => setF((x) => ({ ...x, status: e.target.value as UpStatus }))}>{(Object.keys(STATUS) as UpStatus[]).map((k) => <option key={k} value={k}>{STATUS[k].label} — {STATUS[k].hint}</option>)}</Select>
        </Field>
        <Field label="Follow-up date"><DatePicker value={f.follow_up_date} onChange={(v) => setF((x) => ({ ...x, follow_up_date: v }))} min={p ? undefined : today()} /></Field>
        <Field label="Notes" hint="Free text — background, terms discussed, next steps" className="sm:col-span-2"><Textarea rows={5} value={f.notes} onChange={set('notes')} maxLength={8000} /></Field>
        <Field label={p ? 'Update note (added to the history)' : 'First history note'} className="sm:col-span-2"><Textarea rows={2} value={note} onChange={(e) => setNote(e.target.value)} maxLength={4000} /></Field>
      </div>
      <p className="mt-3 text-xs text-ink-mute">Moving past Prospective, University Onboarded and Closed count once in your Daily Work Report. Onboarded universities appear in Education Providers automatically.</p>
      {err && <Alert tone="error" className="mt-3">{err}</Alert>}
    </Modal>
  );
}

function PartnershipProfile({ p, staffName, onClose, onEdit }: { p: UniPartnership; staffName: (id: string | null) => string; onClose: () => void; onEdit: () => void }) {
  const toast = useToast();
  const { session, db } = useStore();
  const { base } = useScoped();
  const navigate = useNavigate();
  const [notes, setNotes] = useState<UpNote[] | null>(null);
  const [action, setAction] = useState<Action | null>(null);
  const [value, setValue] = useState('');
  const [note, setNote] = useState('');
  const [date, setDate] = useState('');
  const [time, setTime] = useState('');
  const [busy, setBusy] = useState(false);
  const [req, setReq] = useState(() => crypto.randomUUID());
  const [task, setTask] = useState(false);
  const [taskRev, setTaskRev] = useState(0);
  const [doneFor, setDoneFor] = useState<UpNote | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [outcome, setOutcome] = useState('');
  useEffect(() => {
    if (!supabase) return;
    const sb = supabase;
    let alive = true;
    const load = () => void sb.from('university_partnership_notes').select('*').eq('partnership_id', p.id).order('at', { ascending: false }).limit(300)
      .then(({ data }) => alive && setNotes((data ?? []) as UpNote[]));
    load();
    const ch = sb.channel(`up-notes-${p.id}-${Math.random().toString(36).slice(2, 7)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'university_partnership_notes', filter: `partnership_id=eq.${p.id}` }, load).subscribe();
    return () => { alive = false; void sb.removeChannel(ch); };
  }, [p.id]);
  const a = ACTIONS.find((x) => x.id === action) ?? null;
  const isManager = agencyManager(session);
  const scheduled = date ? new Date(`${date}T${time || '10:00'}:00+05:30`).toISOString() : null;
  const openAction = (id: Action) => { setAction(id); setNote(''); setDate(''); setTime(''); setValue(''); setReq(crypto.randomUUID()); };
  const valid = !!a && (!a.schedule || !!date) && (!a.noteRequired || !!note.trim())
    && (a.id !== 'meeting' || value === 'direct' || value === 'online')
    && (a.id !== 'stage' || (!!value && value !== p.status && (value !== 'closed' || !!note.trim()))) && (a.id !== 'officer' || (!!value && value !== p.assigned_officer));
  const add = async () => {
    if (busy || !a || !valid) return;
    setBusy(true);
    const r = await rpc('university_partnership_action', { p_id: p.id, p_action: a.id, p_note: note.trim() || null, p_scheduled: a.schedule ? scheduled : null,
      p_value: a.id === 'stage' || a.id === 'officer' || a.id === 'meeting' ? value : null, p_request: req });
    setBusy(false);
    if (!r.ok) return toast.error('Not saved', r.error);
    toast.success(a.done);
    setAction(null);
  };
  const officers = useMemo(() => [...db.staff].sort((x, y) => x.fullName.localeCompare(y.fullName)), [db.staff]);
  const stages = (notes ?? []).filter((n) => n.kind === 'status' || n.kind === 'created');
  const complete = async () => {
    if (!doneFor) return;
    const r = await rpc('complete_university_activity', { p_note_id: doneFor.id, p_outcome: outcome.trim() || null });
    if (!r.ok) return toast.error('Not saved', r.error);
    setDoneFor(null); setOutcome(''); toast.success('Marked as done');
  };
  const KIND: Record<string, string> = {
    created: 'Added', status: 'Stage changed', edited: 'Details updated', note: 'General note', follow_up_done: 'Follow-up done', provider_linked: 'Education Provider',
    follow_up: 'Follow-up', meeting: 'Work meeting', visit: 'Visit', training: 'Training', call: 'Call', email: 'Email', other: 'Other activity',
    call_attempt: 'Call / follow-up attempt', call_done: 'Call done', visit_done: 'Visit done', officer: 'Assigned officer changed', connection: 'Connection status',
  };
  const detailText = (n: UpNote) => {
    const d = n.detail ?? {};
    if (n.kind === 'status' && typeof d.to === 'string') return `${typeof d.from === 'string' ? `${stageOf(d.from).label} → ` : ''}${stageOf(d.to).label}`;
    if (n.kind === 'officer') return `${typeof d.from === 'string' ? staffName(d.from) : '—'} → ${typeof d.to === 'string' ? staffName(d.to) : '—'}`;
    if (n.kind === 'connection' && typeof d.to === 'string') return CONNECTION[d.to as Connection]?.label ?? d.to;
    if (n.kind === 'meeting' && (d.mode === 'direct' || d.mode === 'online')) return d.mode === 'direct' ? 'Direct' : 'Online';
    return '';
  };
  const upcoming = (notes ?? []).filter((n) => n.scheduled_at && !n.completed_at).sort((x, y) => x.scheduled_at!.localeCompare(y.scheduled_at!));
  const provider = p.university_id ? db.universities.find((u) => u.id === p.university_id) : undefined;
  return (
    <Modal open onClose={onClose} size="xl" title={p.institution_name}
      subtitle={<span className="flex flex-wrap items-center gap-2">{p.reference}<Badge tone={CONNECTION[p.connection_status ?? 'not_connected'].tone}>{CONNECTION[p.connection_status ?? 'not_connected'].label}</Badge><Badge tone={stageOf(p.status).tone}>{stageOf(p.status).label}</Badge></span>}
      headerActions={canRaiseRecordTasks(session) ? <Button size="sm" variant="secondary" icon={ListChecks} onClick={() => setTask(true)}>Assign or escalate</Button> : undefined}
      footer={<>
        {session?.userRole === 'super_admin' && !session?.previewOf && <Button variant="ghost" icon={Trash2} className="text-red-600 sm:mr-auto" onClick={() => setDeleting(true)}>Delete</Button>}
        <Button variant="ghost" onClick={onClose}>Close</Button><Button variant="secondary" icon={Pencil} onClick={onEdit}>Edit</Button></>}>
      <div className="grid gap-5 md:grid-cols-5">
        <div className="space-y-4 md:col-span-3">
          {p.university_id && (
            <button type="button" onClick={() => navigate(`${base}/providers?q=${encodeURIComponent(provider?.name ?? p.institution_name)}`)}
              className="flex w-full items-center gap-2 rounded-2xl border border-emerald-300 bg-emerald-50/50 px-4 py-2.5 text-left text-sm dark:bg-emerald-500/10">
              <Landmark className="h-4 w-4 shrink-0 text-emerald-600" />
              <span className="min-w-0 flex-1 text-heading">In Education Providers{provider ? `: ${provider.name} (${provider.country})` : ''}</span>
            </button>
          )}
          <dl className="grid gap-x-6 gap-y-3 rounded-2xl border border-line p-4 text-sm sm:grid-cols-2">
            {([['Country', [p.city, p.country].filter(Boolean).join(', ')], ['Contact person', p.contact_person], ['Designation', p.designation], ['Email', p.email], ['Phone', p.phone],
              ['Website', p.website], ['Address', p.address ?? null], ['Assigned officer', staffName(p.assigned_officer)], ['Follow-up', fmtDate(p.follow_up_date)]] as [string, string | null][]).map(([k, v]) => (
              <div key={k} className="min-w-0"><dt className="text-[11px] font-semibold uppercase tracking-wider text-ink-mute">{k}</dt><dd className="mt-0.5 break-words text-heading">{v || <span className="text-ink-mute">—</span>}</dd></div>
            ))}
          </dl>
          {p.partnership_details && <div><h3 className="mb-1 text-sm font-semibold text-heading">Partnership details</h3><p className="whitespace-pre-wrap rounded-2xl bg-canvas p-3 text-sm text-ink-soft">{p.partnership_details}</p></div>}
          {p.notes && <div><h3 className="mb-1 text-sm font-semibold text-heading">Notes</h3><p className="whitespace-pre-wrap rounded-2xl bg-canvas p-3 text-sm text-ink-soft">{p.notes}</p></div>}
          <section className="rounded-2xl border border-line p-4">
            <h3 className="mb-3 text-sm font-semibold text-heading">Log activity</h3>
            <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
              {ACTIONS.filter((x) => x.id !== 'officer' || isManager).map((x) => (
                <button key={x.id} type="button" onClick={() => openAction(x.id)}
                  className="flex items-center gap-2 rounded-xl border border-line px-3 py-2 text-left text-sm font-medium text-heading transition hover:border-rust hover:bg-canvas">
                  <x.icon className="h-4 w-4 shrink-0 text-rust" />{x.label}
                </button>
              ))}
            </div>
          </section>
          {canRaiseRecordTasks(session) && <RecordTaskHistory partnershipId={p.id} rev={taskRev} />}
        </div>
        <div className="space-y-4 md:col-span-2">
          {upcoming.length > 0 && (
            <section>
              <h3 className="mb-2 text-sm font-semibold text-heading">Scheduled</h3>
              <ul className="space-y-2">{upcoming.map((n) => {
                const due = new Date(n.scheduled_at!).getTime() < Date.now();
                return (
                  <li key={n.id} className={`rounded-xl border p-3 text-sm ${due ? 'border-amber-300 bg-amber-50/60 dark:bg-amber-500/10' : 'border-line'}`}>
                    <div className="flex items-start justify-between gap-2">
                      <div className="min-w-0"><div className="font-medium text-heading">{KIND[n.kind] ?? n.kind} · {fmtWhen(n.scheduled_at!)}{due ? ' · due' : ''}</div>
                        {n.note && <div className="whitespace-pre-wrap text-ink-soft">{n.note}</div>}</div>
                      <Button size="sm" variant="ghost" icon={CheckCircle2} onClick={() => { setDoneFor(n); setOutcome(''); }}>Done</Button>
                    </div>
                  </li>
                );
              })}</ul>
            </section>
          )}
          {stages.length > 0 && (
            <section>
              <h3 className="mb-2 text-sm font-semibold text-heading">Stage history</h3>
              <ol className="space-y-1.5">{stages.map((n) => (
                <li key={n.id} className="flex flex-wrap items-center gap-2 text-sm">
                  <Badge tone={stageOf(String((n.kind === 'created' ? n.detail?.status : n.detail?.to) ?? '')).tone}>{stageOf(String((n.kind === 'created' ? n.detail?.status : n.detail?.to) ?? '')).label}</Badge>
                  <span className="text-xs text-ink-mute">{fmtWhen(n.at)} · {staffName(n.author)}</span>
                </li>
              ))}</ol>
            </section>
          )}
          <section>
            <h3 className="mb-2 text-sm font-semibold text-heading">Activity history</h3>
            {!notes ? <p className="text-sm text-ink-soft">Loading…</p> : notes.length === 0 ? <p className="text-sm text-ink-soft">Nothing yet.</p> : (
              <ol className="max-h-[460px] overflow-y-auto pr-1">{notes.map((n) => (
                <li key={n.id} className="border-l-2 border-line py-2 pl-4">
                  <div className="text-sm font-medium text-heading">{KIND[n.kind] ?? n.kind}{detailText(n) ? `: ${detailText(n)}` : ''}
                    {n.scheduled_at && <span className="font-normal text-ink-soft"> · {n.completed_at ? 'done' : 'scheduled'} {fmtWhen(n.scheduled_at)}</span>}</div>
                  {n.note && <div className="whitespace-pre-wrap text-sm text-ink-soft">{n.note}</div>}
                  {typeof n.detail?.outcome === 'string' && <div className="text-sm text-emerald-700 dark:text-emerald-300">Outcome: {n.detail.outcome}</div>}
                  <div className="text-xs text-ink-mute">{fmtWhen(n.at)} · {staffName(n.author)}</div>
                </li>
              ))}</ol>
            )}
          </section>
        </div>
      </div>
      {doneFor && (
        <Modal open onClose={() => setDoneFor(null)} size="sm" title={`Mark ${KIND[doneFor.kind]?.toLowerCase() ?? 'activity'} as done`}
          footer={<><Button variant="ghost" onClick={() => setDoneFor(null)}>Cancel</Button><Button icon={CheckCircle2} onClick={() => void complete()}>Mark done</Button></>}>
          <Field label="Outcome (optional)"><Textarea rows={3} value={outcome} onChange={(e) => setOutcome(e.target.value)} maxLength={2000} /></Field>
        </Modal>
      )}
      {a && (
        <Modal open onClose={() => setAction(null)} size="sm" title={a.label} subtitle={p.institution_name}
          footer={<><Button variant="ghost" onClick={() => setAction(null)}>Cancel</Button><Button icon={a.icon} disabled={busy || !valid} onClick={() => void add()}>{busy ? 'Saving…' : 'Save'}</Button></>}>
          <div className="space-y-3">
            {a.schedule && (
              <div className="grid gap-3 sm:grid-cols-2">
                <Field label="Date" required><DatePicker value={date} onChange={setDate} min={today()} /></Field>
                <Field label="Time (IST)"><TimePicker value={time} onChange={setTime} /></Field>
              </div>
            )}
            {a.id === 'follow_up_done' && <p className="text-sm text-ink-soft">{upcoming.some((n) => n.kind === 'follow_up') ? 'Closes the earliest open follow-up.' : 'No follow-up is open — this is logged as a completed follow-up.'}</p>}
            {a.id === 'call_done' && p.connection_status !== 'connected' && <p className="text-sm text-ink-soft">The university is marked Connected.</p>}
            {a.id === 'meeting' && (
              <Field label="Meeting type" required>
                <Select value={value} onChange={(e) => setValue(e.target.value)}><option value="">Choose</option>
                  <option value="direct">Direct</option><option value="online">Online</option></Select>
              </Field>
            )}
            {a.id === 'stage' && (
              <Field label="New stage" required>
                <Select value={value} onChange={(e) => setValue(e.target.value)}><option value="">Choose</option>
                  {(Object.keys(STATUS) as UpStatus[]).map((k) => <option key={k} value={k} disabled={k === p.status}>{STATUS[k].label} — {STATUS[k].hint}</option>)}</Select>
              </Field>
            )}
            {a.id === 'officer' && (
              <Field label="Assign to" required>
                <Select value={value} onChange={(e) => setValue(e.target.value)} searchable={officers.length > 8}><option value="">Choose</option>
                  {officers.map((o) => <option key={o.id} value={o.id} disabled={o.id === p.assigned_officer}>{o.fullName}</option>)}</Select>
              </Field>
            )}
            <Field label={a.id === 'stage' && value === 'closed' ? 'Why is it not proceeding?' : a.noteRequired ? 'Note' : 'Note (optional)'} required={a.noteRequired || (a.id === 'stage' && value === 'closed')}>
              <Textarea rows={3} value={note} onChange={(e) => setNote(e.target.value)} maxLength={4000} />
            </Field>
          </div>
        </Modal>
      )}
      {deleting && <PermanentDeleteDialog kind="uni_partnership" ids={[p.id]} onClose={() => setDeleting(false)} onDeleted={() => { setDeleting(false); toast.success('University partnership deleted', p.institution_name); onClose(); }} />}
      <RecordTaskModal open={task} onClose={() => setTask(false)} partnershipId={p.id} recordLabel={`University Partnership ${p.reference} · ${p.institution_name}`} onSaved={() => setTaskRev((n) => n + 1)} />
    </Modal>
  );
}
