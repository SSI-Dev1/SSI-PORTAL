// Leave Configuration (Admin, 0089): weekly offs and types of off, managed here instead of being fixed in code.
// * Weekly off rules apply to the company, an office location, a department, a shift or one employee, from a date.
//   The most specific rule in force on a day wins; with no rule, the employee's shift working days apply (as before).
//   A rule in force is never rewritten: a change starts from a date, so past attendance keeps the old weekly off.
//   Backdating or ending a rule in the past needs a reason; every change is in the audit log.
// * Types of off are leave types: paid (counted against the balance) or Loss of Pay. Whether a type is paid cannot
//   change once leave was taken with it.
// Attendance, leave days, calendars, LOP and payroll all read the same server rules (is_working_day, attendance_calendar).
// Only a Super Admin can change anything here; the database refuses everyone else.
import { useCallback, useEffect, useMemo, useState } from 'react';
import { CalendarOff, Palmtree, Plus, Settings2, XCircle } from 'lucide-react';
import { Alert, Badge, Button, Card, CardHeader, Checkbox, DatePicker, EmptyState, Field, Input, Modal, PageHeader, Segmented, Select, Table, Textarea } from '../../components/ui';
import { useToast } from '../../components/feedback';
import { supabase } from '../../auth/auth';
import { useStore } from '../../store/store';
import { companyDate, fmtDay } from '../../data/hr';
import { cn } from '../../lib/utils';

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
type Scope = 'company' | 'location' | 'department' | 'shift' | 'employee';
const SCOPES: { value: Scope; label: string }[] = [
  { value: 'company', label: 'Whole company' }, { value: 'location', label: 'Office location' }, { value: 'department', label: 'Department' },
  { value: 'shift', label: 'Shift' }, { value: 'employee', label: 'One employee' },
];

interface Rule { id: string; scope: Scope; scope_id: string | null; off_days: number[]; effective_from: string; effective_to: string | null; note: string | null; updated_at: string }
interface LeaveType {
  id: string; name: string; paid: boolean; annual_days: number; carry_forward: boolean; carry_forward_max: number | null; accrual: 'upfront' | 'monthly';
  requires_reason: boolean; active: boolean; description: string | null;
}
interface Opt { id: string; name: string }

const daysText = (d: number[]) => (d.length ? [...d].sort().map((x) => DAYS[x - 1]).join(', ') : 'No weekly off');

export default function LeaveSettings() {
  const toast = useToast();
  const { session } = useStore();
  const admin = session?.userRole === 'super_admin';
  const [rules, setRules] = useState<Rule[] | null>(null);
  const [types, setTypes] = useState<LeaveType[] | null>(null);
  const [depts, setDepts] = useState<Opt[]>([]);
  const [shifts, setShifts] = useState<(Opt & { working_days: number[] })[]>([]);
  const [emps, setEmps] = useState<Opt[]>([]);
  const [locations, setLocations] = useState<string[]>([]);
  const [error, setError] = useState('');
  const [editRule, setEditRule] = useState<Partial<Rule> | null>(null);
  const [ending, setEnding] = useState<Rule | null>(null);
  const [editType, setEditType] = useState<Partial<LeaveType> | null>(null);
  const today = companyDate(new Date());

  const load = useCallback(async () => {
    if (!supabase) return;
    const [r, t, d, s, e] = await Promise.all([
      supabase.from('weekly_off_rules').select('*').order('effective_from', { ascending: false }),
      supabase.from('leave_types').select('*').order('name'),
      supabase.from('departments').select('id,name').eq('active', true).order('name'),
      supabase.from('shifts').select('id,name,working_days').order('name'),
      supabase.from('employees').select('id,work_location,profiles!inner(full_name,status)').neq('employment_status', 'Resigned'),
    ]);
    if (r.error || t.error) { setError(r.error ? 'Weekly-off rules are not set up on the server yet (migration 0089).' : 'Types of off could not be loaded.'); }
    else setError('');
    setRules((r.data ?? []) as Rule[]);
    setTypes((t.data ?? []) as LeaveType[]);
    setDepts((d.data ?? []) as Opt[]);
    setShifts((s.data ?? []) as (Opt & { working_days: number[] })[]);
    const er = (e.data ?? []) as unknown as { id: string; work_location: string | null; profiles: { full_name: string; status: string } | { full_name: string; status: string }[] }[];
    const prof = (x: (typeof er)[number]) => (Array.isArray(x.profiles) ? x.profiles[0] : x.profiles);
    setEmps(er.filter((x) => prof(x)?.status === 'active').map((x) => ({ id: x.id, name: prof(x)?.full_name ?? 'Employee' })).sort((a, b) => a.name.localeCompare(b.name)));
    setLocations([...new Set(er.map((x) => x.work_location?.trim()).filter(Boolean) as string[])].sort());
  }, []);
  useEffect(() => { void load(); }, [load]);

  const scopeName = useCallback((r: Pick<Rule, 'scope' | 'scope_id'>) => {
    if (r.scope === 'company') return 'Whole company';
    const pick = (l: Opt[]) => l.find((x) => x.id === r.scope_id)?.name ?? r.scope_id;
    const label = SCOPES.find((s) => s.value === r.scope)?.label ?? r.scope;
    return `${label}: ${r.scope === 'department' ? pick(depts) : r.scope === 'shift' ? pick(shifts) : r.scope === 'employee' ? pick(emps) : r.scope_id}`;
  }, [depts, shifts, emps]);

  const state = (r: Rule) => (r.effective_from > today ? 'Upcoming' : r.effective_to && r.effective_to < today ? 'Ended' : 'In force');
  const sorted = useMemo(() => [...(rules ?? [])].sort((a, b) => (state(a) === 'Ended' ? 1 : 0) - (state(b) === 'Ended' ? 1 : 0) || b.effective_from.localeCompare(a.effective_from)),
    [rules]); // eslint-disable-line react-hooks/exhaustive-deps

  const rpc = async (fn: string, args: Record<string, unknown>, ok: string) => {
    if (!supabase) return false;
    const { error: e } = await supabase.rpc(fn, args);
    if (e) { toast.error('Not saved', e.message); return false; }
    toast.success(ok); void load(); return true;
  };

  return (
    <>
      <PageHeader title="Leave Configuration" subtitle="Weekly offs and types of off. Attendance, leave, calendars, Loss of Pay and payroll follow these settings. Every change is audited." />
      {!admin && <Alert tone="info" className="mb-4">Only Admin can change the leave configuration. You can view it.</Alert>}
      {error && <Alert tone="warning" className="mb-4">{error}</Alert>}

      <Card className="mb-5">
        <CardHeader title="Weekly off" subtitle="The most specific rule in force on a day applies: employee › shift › department › office location › whole company. Without a rule, the shift's working days apply."
          action={admin ? <Button size="sm" icon={Plus} onClick={() => setEditRule({ scope: 'company', scope_id: null, off_days: [7], effective_from: today, note: '' })}>Add weekly off</Button> : undefined} />
        {rules === null ? <p className="px-5 pb-5 text-sm text-ink-soft">Loading…</p> : sorted.length === 0 ? (
          <EmptyState icon={CalendarOff} title="No weekly-off rule yet" description={`Weekly offs come from each shift's working days: ${shifts.map((s) => `${s.name} — off ${daysText([1, 2, 3, 4, 5, 6, 7].filter((d) => !s.working_days.includes(d)))}`).join('; ') || '—'}.`} />
        ) : (
          <Table head={['Applies to', 'Weekly off', 'From', 'Until', 'Status', 'Note', '']}>
            {sorted.map((r) => (
              <tr key={r.id} className={cn(state(r) === 'Ended' && 'opacity-60')}>
                <td className="font-medium text-heading">{scopeName(r)}</td>
                <td>{daysText(r.off_days)}</td>
                <td className="whitespace-nowrap">{fmtDay(r.effective_from)}</td>
                <td className="whitespace-nowrap">{r.effective_to ? fmtDay(r.effective_to) : '—'}</td>
                <td><Badge tone={state(r) === 'In force' ? 'green' : state(r) === 'Upcoming' ? 'blue' : 'slate'}>{state(r)}</Badge></td>
                <td className="max-w-[16rem] break-words text-xs text-ink-soft">{r.note ?? ''}</td>
                <td className="whitespace-nowrap text-right">
                  {admin && state(r) === 'Upcoming' && <Button size="sm" variant="secondary" icon={Settings2} onClick={() => setEditRule(r)}>Edit</Button>}
                  {admin && state(r) === 'In force' && <Button size="sm" variant="secondary" icon={Plus} onClick={() => setEditRule({ scope: r.scope, scope_id: r.scope_id, off_days: r.off_days, effective_from: today, note: '' })}>Change from a date</Button>}
                  {admin && state(r) !== 'Ended' && <Button size="sm" variant="ghost" icon={XCircle} className="ml-1" onClick={() => setEnding(r)}>{state(r) === 'Upcoming' ? 'Remove' : 'Deactivate'}</Button>}
                </td>
              </tr>
            ))}
          </Table>
        )}
        <p className="px-5 py-3 text-xs text-ink-mute">A weekly off is never counted as absent or Loss of Pay. Holidays and the monthly Saturday off (Holiday Calendar) still apply on top. Past days keep the weekly off that was in force then.</p>
      </Card>

      <Card>
        <CardHeader title="Types of off" subtitle="Paid types are counted against the leave balance; Loss of Pay types are unpaid and counted in LOP."
          action={admin ? <Button size="sm" icon={Plus} onClick={() => setEditType({ name: '', paid: true, annual_days: 0, carry_forward: false, carry_forward_max: null, accrual: 'upfront', requires_reason: true, active: true, description: '' })}>Add type of off</Button> : undefined} />
        {types === null ? <p className="px-5 pb-5 text-sm text-ink-soft">Loading…</p> : (
          <Table head={['Type', 'Treatment', 'Days / leave year', 'Unused days', 'Reason', 'Status', '']}>
            {types.map((t) => (
              <tr key={t.id} className={cn(!t.active && 'opacity-60')}>
                <td><div className="font-medium text-heading">{t.name}</div>{t.description && <div className="text-xs text-ink-soft">{t.description}</div>}</td>
                <td><Badge tone={t.paid ? 'green' : 'amber'}>{t.paid ? 'Paid · from balance' : 'Loss of Pay'}</Badge></td>
                <td>{t.paid ? `${t.annual_days}${t.accrual === 'monthly' ? ' (monthly)' : ''}` : '—'}</td>
                <td>{t.paid ? (t.carry_forward ? `Carry forward${t.carry_forward_max != null ? ` (max ${t.carry_forward_max})` : ''}` : 'Lapse') : '—'}</td>
                <td>{t.requires_reason ? 'Required' : 'Optional'}</td>
                <td><Badge tone={t.active ? 'green' : 'slate'}>{t.active ? 'Active' : 'Inactive'}</Badge></td>
                <td className="text-right">{admin && <Button size="sm" variant="secondary" icon={Settings2} onClick={() => setEditType(t)}>Edit</Button>}</td>
              </tr>
            ))}
          </Table>
        )}
        <p className="px-5 py-3 text-xs text-ink-mute">Entitlement changes apply to future grants; existing balances and leave already taken are kept. Leave requests and calendars list only active types.</p>
      </Card>

      <RuleModal value={editRule} onClose={() => setEditRule(null)} today={today} depts={depts} shifts={shifts} emps={emps} locations={locations}
        onSave={async (r) => (await rpc('save_weekly_off_rule', { p_id: r.id ?? null, p_scope: r.scope, p_scope_id: r.scope === 'company' ? null : r.scope_id, p_off_days: r.off_days, p_effective_from: r.effective_from, p_note: r.note?.trim() || null }, 'Weekly off saved'))} />
      <EndModal value={ending} today={today} name={ending ? scopeName(ending) : ''} onClose={() => setEnding(null)}
        onSave={async (last, note) => (await rpc('end_weekly_off_rule', { p_id: ending!.id, p_last_day: last, p_note: note.trim() || null }, ending!.effective_from > today ? 'Rule removed' : 'Weekly off deactivated'))} />
      <TypeModal value={editType} onClose={() => setEditType(null)}
        onSave={async (t) => (await rpc('save_leave_type', { p_id: t.id ?? null, p_name: t.name?.trim(), p_paid: t.paid, p_annual_days: t.paid ? Number(t.annual_days) || 0 : 0, p_carry_forward: !!t.carry_forward,
          p_carry_forward_max: t.carry_forward && t.carry_forward_max != null ? Number(t.carry_forward_max) : null, p_accrual: t.accrual ?? 'upfront', p_requires_reason: t.requires_reason !== false,
          p_active: t.active !== false, p_description: t.description?.trim() || null }, t.id ? 'Type of off saved' : 'Type of off added'))} />
    </>
  );
}

function RuleModal({ value, onClose, onSave, today, depts, shifts, emps, locations }: {
  value: Partial<Rule> | null; onClose: () => void; onSave: (r: Partial<Rule>) => Promise<boolean>; today: string;
  depts: Opt[]; shifts: Opt[]; emps: Opt[]; locations: string[];
}) {
  const [r, setR] = useState<Partial<Rule>>({});
  const [busy, setBusy] = useState(false);
  useEffect(() => { if (value) setR({ ...value }); }, [value]);
  const back = !!r.effective_from && r.effective_from < today;
  const opts = r.scope === 'department' ? depts : r.scope === 'shift' ? shifts : r.scope === 'employee' ? emps : r.scope === 'location' ? locations.map((l) => ({ id: l, name: l })) : [];
  const valid = !!r.scope && (r.scope === 'company' || !!r.scope_id) && !!r.effective_from && (r.off_days?.length ?? 0) <= 6 && (!back || (r.note?.trim().length ?? 0) >= 10);
  return (
    <Modal open={!!value} onClose={onClose} title={r.id ? 'Edit weekly off' : 'Add weekly off'} subtitle="Applies from the start date; days before keep the weekly off in force then."
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button loading={busy} disabled={!valid || busy} onClick={async () => { setBusy(true); const ok = await onSave(r); setBusy(false); if (ok) onClose(); }}>Save weekly off</Button></>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Applies to" required className="sm:col-span-2">
          <Select value={r.scope ?? 'company'} onChange={(e) => setR({ ...r, scope: e.target.value as Scope, scope_id: null })} aria-label="Applies to">
            {SCOPES.map((s) => <option key={s.value} value={s.value}>{s.label}</option>)}
          </Select>
        </Field>
        {r.scope && r.scope !== 'company' && (
          <Field label={SCOPES.find((s) => s.value === r.scope)?.label ?? ''} required className="sm:col-span-2">
            <Select value={r.scope_id ?? ''} onChange={(e) => setR({ ...r, scope_id: e.target.value || null })} aria-label="Choose">
              <option value="">Choose…</option>
              {opts.map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}
            </Select>
          </Field>
        )}
        <Field label="Weekly off days" className="sm:col-span-2" hint="Choose none for no weekly off. At least one working day must remain.">
          <div className="flex flex-wrap gap-1.5">
            {DAYS.map((d, i) => {
              const on = (r.off_days ?? []).includes(i + 1);
              return <button key={d} type="button" aria-pressed={on} onClick={() => setR({ ...r, off_days: on ? (r.off_days ?? []).filter((x) => x !== i + 1) : [...(r.off_days ?? []), i + 1].sort() })}
                className={cn('rounded-lg border px-3 py-1.5 text-xs font-semibold', on ? 'border-rust bg-brand-50 text-rust dark:bg-brand-500/10' : 'border-line text-ink-soft')}>{d}</button>;
            })}
          </div>
        </Field>
        <Field label="Starts on" required hint={r.effective_from ? fmtDay(r.effective_from) : undefined}>
          <DatePicker value={r.effective_from ?? ''} clearable={false} onChange={(v) => setR({ ...r, effective_from: v })} />
        </Field>
        <Field label="Reason / note" required={back} hint={back ? 'Starts in the past: attendance already recorded changes. At least 10 characters.' : 'Optional'} className="sm:col-span-2">
          <Textarea rows={2} maxLength={1000} value={r.note ?? ''} onChange={(e) => setR({ ...r, note: e.target.value })} />
        </Field>
        {back && <Alert tone="warning" className="sm:col-span-2">Days from {fmtDay(r.effective_from!)} until today will be recalculated with this weekly off (attendance, leave days, LOP). The change is recorded in the audit log.</Alert>}
      </div>
    </Modal>
  );
}

function EndModal({ value, today, name, onClose, onSave }: { value: Rule | null; today: string; name: string; onClose: () => void; onSave: (last: string, note: string) => Promise<boolean> }) {
  const [last, setLast] = useState(today);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => { if (value) { setLast(today); setNote(''); } }, [value, today]);
  if (!value) return null;
  const upcoming = value.effective_from > today;
  const back = last < today;
  const valid = upcoming || (!!last && last >= value.effective_from && (!back || note.trim().length >= 10));
  return (
    <Modal open onClose={onClose} size="sm" title={upcoming ? 'Remove this weekly off?' : 'Deactivate this weekly off'} subtitle={`${name} · ${daysText(value.off_days)}`}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button variant={upcoming ? 'danger' : 'primary'} loading={busy} disabled={!valid || busy} onClick={async () => { setBusy(true); const ok = await onSave(last, note); setBusy(false); if (ok) onClose(); }}>{upcoming ? 'Remove' : 'Deactivate'}</Button></>}>
      {upcoming ? <p className="text-sm text-ink-soft">It has not started yet, so it is removed. The rule it replaced runs on.</p> : (
        <div className="space-y-4">
          <Field label="Last day of this weekly off" required hint="Days up to and including this date keep it.">
            <DatePicker value={last} min={value.effective_from} clearable={false} onChange={setLast} />
          </Field>
          <Field label="Reason" required={back} hint={back ? 'Ending in the past changes attendance already recorded. At least 10 characters.' : 'Optional'}>
            <Textarea rows={2} maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} />
          </Field>
        </div>
      )}
    </Modal>
  );
}

function TypeModal({ value, onClose, onSave }: { value: Partial<LeaveType> | null; onClose: () => void; onSave: (t: Partial<LeaveType>) => Promise<boolean> }) {
  const [t, setT] = useState<Partial<LeaveType>>({});
  const [busy, setBusy] = useState(false);
  useEffect(() => { if (value) setT({ ...value }); }, [value]);
  const valid = (t.name?.trim().length ?? 0) >= 2;
  return (
    <Modal open={!!value} onClose={onClose} title={t.id ? `Edit ${value?.name ?? 'type of off'}` : 'Add type of off'}
      footer={<><Button variant="secondary" onClick={onClose}>Cancel</Button><Button loading={busy} disabled={!valid || busy} onClick={async () => { setBusy(true); const ok = await onSave(t); setBusy(false); if (ok) onClose(); }}>Save</Button></>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Name" required className="sm:col-span-2"><Input maxLength={60} value={t.name ?? ''} onChange={(e) => setT({ ...t, name: e.target.value })} placeholder="e.g. Compensatory Off" /></Field>
        <Field label="Description" hint="Optional" className="sm:col-span-2"><Input maxLength={500} value={t.description ?? ''} onChange={(e) => setT({ ...t, description: e.target.value })} /></Field>
        <Field label="Treatment in attendance and payroll" className="sm:col-span-2" hint={t.id ? 'Fixed once leave was taken with this type — add a new type to change it.' : undefined}>
          <Segmented options={[{ value: 'paid', label: 'Paid · counted against the balance' }, { value: 'lop', label: 'Loss of Pay (unpaid)' }]} value={t.paid === false ? 'lop' : 'paid'}
            onChange={(v) => setT({ ...t, paid: v === 'paid' })} />
        </Field>
        {t.paid !== false && (
          <>
            <Field label="Days per leave year"><Input inputMode="decimal" value={String(t.annual_days ?? 0)} onChange={(e) => setT({ ...t, annual_days: Number(e.target.value.replace(/[^\d.]/g, '')) || 0 })} /></Field>
            <Field label="Accrual"><Segmented options={[{ value: 'upfront', label: 'Start of year' }, { value: 'monthly', label: 'Monthly' }]} value={t.accrual ?? 'upfront'} onChange={(v) => setT({ ...t, accrual: v as LeaveType['accrual'] })} /></Field>
            <Field label="Unused days"><Segmented options={[{ value: 'lapse', label: 'Lapse' }, { value: 'carry', label: 'Carry forward' }]} value={t.carry_forward ? 'carry' : 'lapse'} onChange={(v) => setT({ ...t, carry_forward: v === 'carry' })} /></Field>
            {t.carry_forward && (
              <Field label="Carry-forward limit" hint="Empty = no limit">
                <Input inputMode="decimal" value={t.carry_forward_max == null ? '' : String(t.carry_forward_max)} onChange={(e) => setT({ ...t, carry_forward_max: e.target.value === '' ? null : Number(e.target.value.replace(/[^\d.]/g, '')) })} />
              </Field>
            )}
          </>
        )}
        <div className="space-y-2 sm:col-span-2">
          <Checkbox checked={t.requires_reason !== false} onCheckedChange={(v) => setT({ ...t, requires_reason: v })} label="Reason required when applying" />
          <Checkbox checked={t.active !== false} onCheckedChange={(v) => setT({ ...t, active: v })} label="Active (employees can apply for it)" />
        </div>
        {!t.id && <Alert tone="info" className="sm:col-span-2"><Palmtree className="mr-1 inline h-4 w-4" />Employees receive the yearly days of a new paid type automatically for the current leave year (prorated if set).</Alert>}
      </div>
    </Modal>
  );
}
