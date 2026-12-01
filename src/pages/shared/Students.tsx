import { useEffect, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import {
  Download, Eye, FilePlus2, FileSpreadsheet, FileText, Filter, History, ListChecks, MoreHorizontal, PauseCircle, Pencil, Plus, RotateCcw,
  Trash2, UserPlus, Users, XCircle,
} from 'lucide-react';
import { Alert, Avatar, Button, Card, DateRangePicker, EmptyState, Menu, PageHeader, Pagination, SearchInput, SelectMenu, Table } from '../../components/ui';
import { useConfirm, useToast } from '../../components/feedback';
import { StudentForm } from '../../components/forms/StudentForm';
import { ApplicationForm } from '../../components/forms/ApplicationForm';
import { useLookup, useScoped, useStore } from '../../store/store';
import type { Student, StudentStatus } from '../../data/types';
import { countryFlag, type Tone } from '../../lib/utils';
import { partnerCan, type PartnerPermission } from '../../auth/roles';
import { StudentImportDialog, canImportStudents } from '../../components/StudentImport';
import { RecordTaskModal, canRaiseRecordTasks } from '../../components/RecordTaskModal';
import { exportCsv } from '../../components/hr';
import { BreakdownCard, StatCard, TrackingBadge } from '../../components/RecordsUI';
import {
  MULTI, TRACKING_LABELS, fetchAllRecords, priorityLabel, splitMulti, studentNo, trackingLabel, useAppliedFilters, useFilterOptions, useStudentDashboard,
  type RecordFilters, type StudentRow,
} from '../../lib/appRecords';
import { BreakdownList } from '../../components/BreakdownList';

export const studentTone: Record<StudentStatus, Tone> = { Lead: 'blue', Active: 'green', Enrolled: 'navy', 'On Hold': 'amber' };

const PER_PAGE = 10;

export default function Students() {
  const scoped = useScoped();
  const lk = useLookup();
  const { actions, session, canDelete } = useStore();
  const toast = useToast();
  const confirm = useConfirm();
  const can = (p: PartnerPermission) => partnerCan(session, p);
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const staff = session?.role !== 'client';
  const fl = useAppliedFilters({ partner: params.get('partner') ?? '' });
  const { opts } = useFilterOptions();
  const dash = useStudentDashboard(fl.applied, fl.page, PER_PAGE);
  const [formOpen, setFormOpen] = useState(false);
  const [editing, setEditing] = useState<Student | undefined>();
  const [appFor, setAppFor] = useState<string | undefined>();
  const [importing, setImporting] = useState(false);
  const [taskFor, setTaskFor] = useState<StudentRow | null>(null);
  const [exporting, setExporting] = useState(false);
  // Breakdown drill-down: the applications behind one figure, with the page filters.
  const [drillOf, setDrillOf] = useState<{ title: string; filters: RecordFilters } | null>(null);
  const labels: Record<string, Record<string, string>> = {
    offer: { received: 'Total Offers Received', ...TRACKING_LABELS.offer }, current: TRACKING_LABELS.current, fee: TRACKING_LABELS.fee, visa: TRACKING_LABELS.visa,
  };
  const drill = (k: 'offer' | 'current' | 'fee' | 'visa', v: string, card: string) =>
    setDrillOf({ title: `${card} · ${labels[k][v] ?? v}`, filters: { ...fl.applied, [k]: v } });

  useEffect(() => {
    if (params.get('new') === '1') {
      setEditing(undefined);
      setFormOpen(true);
      params.delete('new');
      setParams(params, { replace: true });
    }
  }, [params, setParams]);

  const d = dash.data;
  const st = d?.stats;
  const base = st?.applications ?? 0;
  const pages = Math.max(1, Math.ceil((d?.total_students ?? 0) / PER_PAGE));
  const agentName = (r: { partner_internal: boolean; partner_name: string | null }) => (r.partner_internal ? 'Direct' : r.partner_name ?? '—');
  const filtered = Object.values(fl.applied).some(Boolean);

  const remove = async (id: string) => {
    const s = lk.student.get(id);
    if (!s) return;
    const name = `${s.firstName} ${s.lastName}`;
    const ok = await confirm({
      title: 'Delete student?',
      message: `${name} will be permanently removed. A student with applications cannot be deleted — delete the applications first.`,
      confirmLabel: 'Delete student',
      danger: true,
    });
    if (ok && (await actions.removeStudent(s.id))) { toast.success('Student deleted', name); void dash.reload(); }
  };

  const doExport = async () => {
    setExporting(true);
    const r = await fetchAllRecords('student_dashboard', fl.applied);
    setExporting(false);
    if (!r.ok) return toast.error('Export failed', r.error);
    if (!r.data.rows.length) return toast.info('Nothing to export', 'No students match the current filters.');
    exportCsv('students', (r.data.rows as StudentRow[]).map((x) => ({
      'Student ID': studentNo(x.student_no), Name: x.name, Email: x.email ?? '', Phone: x.phone ?? '', Country: x.country ?? '', Intake: x.intake ?? '',
      Applications: x.applications, 'Offer status': trackingLabel('offer', x.offer) ?? '', 'Current status': trackingLabel('current', x.current_status) ?? '',
      'Visa status': trackingLabel('visa', x.visa) ?? '', 'Partner / Agent': agentName(x), 'Student status': x.status,
    })));
  };

  return (
    <>
      <PageHeader
        title={scoped.isAdmin ? 'Students' : 'My Students'}
        subtitle={scoped.isAdmin ? 'Track and manage your student database.' : 'Manage your students and start new applications.'}
        actions={<>
          {canImportStudents(session) && <Button variant="secondary" icon={FileSpreadsheet} onClick={() => setImporting(true)}>Import students (Excel)</Button>}
          {can('students.add') && (
            <Button icon={UserPlus} onClick={() => { setEditing(undefined); setFormOpen(true); }}>Add Student</Button>
          )}
        </>}
      />

      {/* Filters (student sheet columns): chosen values apply with "Apply Filters"; search applies as you type. */}
      <Card className="mb-5 p-4">
        <div className="grid grid-cols-2 gap-2.5 sm:gap-3 lg:grid-cols-4">
          <MultiFilter label="All countries" value={fl.draft.country} onChange={(v) => fl.set('country', v)} options={opts?.countries ?? []} />
          <MultiFilter label="All intakes" value={fl.draft.student_intake} onChange={(v) => fl.set('student_intake', v)} options={opts?.student_intakes ?? []} />
          <DateRange label="Application receive date" from={fl.draft.recv_from} to={fl.draft.recv_to} onChange={(a, b) => { fl.set('recv_from', a); fl.set('recv_to', b); }} />
          <DateRange label="Application submitted date" from={fl.draft.sub_from} to={fl.draft.sub_to} onChange={(a, b) => { fl.set('sub_from', a); fl.set('sub_to', b); }} />
          {staff && (
            <MultiFilter label="Agent name" value={fl.draft.partner} onChange={(v) => fl.set('partner', v)}
              options={[{ value: 'direct', label: 'Direct' }, ...scoped.partners.filter((p) => !p.internal).map((p) => ({ value: p.id, label: p.name }))]} />
          )}
          <MultiFilter label="Aggregator" value={fl.draft.aggregator} onChange={(v) => fl.set('aggregator', v)} options={opts?.aggregators ?? []} />
          <MultiFilter label="Program intake" value={fl.draft.intake} onChange={(v) => fl.set('intake', v)} options={opts?.intakes ?? []} />
          <MultiFilter label="University" value={fl.draft.university} onChange={(v) => fl.set('university', v)} options={opts?.universities ?? []} />
          <MultiFilter label="Submitted / Not submitted" value={fl.draft.submitted} onChange={(v) => fl.set('submitted', v)}
            options={[{ value: 'yes', label: 'Submitted' }, { value: 'no', label: 'Not submitted' }]} />
          <MultiFilter label="Program title" value={fl.draft.programme} onChange={(v) => fl.set('programme', v)} options={opts?.programmes ?? []} />
          <DateRange label="Offer received date" from={fl.draft.offer_from} to={fl.draft.offer_to} onChange={(a, b) => { fl.set('offer_from', a); fl.set('offer_to', b); }} />
          <MultiFilter label="Current status" value={fl.draft.current} onChange={(v) => fl.set('current', v)}
            options={[...Object.entries(TRACKING_LABELS.current).map(([value, label]) => ({ value, label })), { value: 'none', label: 'Not recorded' }]} />
          <MultiFilter label="Paid status" value={fl.draft.fee} onChange={(v) => fl.set('fee', v)}
            options={[...Object.entries(TRACKING_LABELS.fee).map(([value, label]) => ({ value, label })), { value: 'none', label: 'Not recorded' }]} />
          <SelectMenu size="sm" aria-label="Deferred" value={fl.draft.deferred ?? ''} onChange={(v) => fl.set('deferred', v)} clearable placeholder="Deferred: All"
            options={[{ value: 'yes', label: 'Deferred' }, { value: 'no', label: 'Not deferred' }]} className="min-w-[9.5rem]"
            triggerClassName={fl.draft.deferred ? 'border-brand-300 bg-brand-50/50 font-medium text-rust dark:bg-brand-50/50' : 'font-medium'} />
          <div className="col-span-2 flex items-center gap-2 lg:col-span-2 lg:justify-end">
            <Button icon={Filter} onClick={fl.apply} variant={fl.dirty ? 'primary' : 'secondary'}>Apply Filters</Button>
            <Button variant="ghost" icon={RotateCcw} onClick={fl.reset}>Reset</Button>
          </div>
        </div>
        <p className="mt-2 text-[11px] text-ink-mute">Receive dates are kept for applications added from now on; submission and offer dates come from the sheet and are recorded automatically when an application is marked Submitted or an offer is recorded.</p>
      </Card>

      {dash.error && <Alert tone="error" className="mb-4">{dash.error}</Alert>}

      <div className="mb-5 grid grid-cols-2 gap-3 xl:grid-cols-4">
        <StatCard icon={Users} tone="teal" value={d ? d.total_students : null} label="Total Students" hint="Unique students — one per student, however many applications" />
        <StatCard icon={FileText} tone="green" value={st ? st.submitted : null} label="Applications Submitted" active={fl.applied.submitted === 'yes'}
          onClick={() => fl.quick('submitted', fl.applied.submitted === 'yes' ? '' : 'yes')} hint="Applications sent to the university, including any later put on hold or dropped" />
        <StatCard icon={PauseCircle} tone="amber" value={st ? st.on_hold : null} label="Applications On Hold" active={fl.applied.status === 'on_hold'}
          onClick={() => fl.quick('status', fl.applied.status === 'on_hold' ? '' : 'on_hold')} />
        <StatCard icon={XCircle} tone="red" value={st ? st.dropped : null} label="Applications Dropped" active={fl.applied.status === 'dropped'}
          onClick={() => fl.quick('status', fl.applied.status === 'dropped' ? '' : 'dropped')} />
      </div>


      <div className="mb-5 grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <BreakdownCard title="Offer Status" base={base} onPick={(k) => drill('offer', k, 'Offer Status')} items={[
          { key: 'received', label: 'Total Offers Received', value: st?.offer.received ?? 0, color: 'blue' },
          { key: 'unconditional', label: 'Unconditional Offer', value: st?.offer.unconditional ?? 0, color: 'green' },
          { key: 'conditional', label: 'Conditional Offer', value: st?.offer.conditional ?? 0, color: 'orange' },
          { key: 'waiting', label: 'Offer Waiting', value: st?.offer.waiting ?? 0, color: 'violet' },
          { key: 'rejected', label: 'Offer Rejected / Ineligible', value: st?.offer.rejected ?? 0, color: 'red' },
        ]} />
        <BreakdownCard title="Current Status" base={base} onPick={(k) => drill('current', k, 'Current Status')} items={[
          { key: 'will_proceed', label: 'Offer Received & Will Proceed', value: st?.current.will_proceed ?? 0, color: 'blue' },
          { key: 'offer_waiting', label: 'Offer Waiting', value: st?.current.offer_waiting ?? 0, color: 'green' },
          { key: 'deferred_with_offer', label: 'Deferred With Offer', value: st?.current.deferred_with_offer ?? 0, color: 'orange' },
          { key: 'deferred_without_offer', label: 'Deferred Without Offer', value: st?.current.deferred_without_offer ?? 0, color: 'violet' },
          { key: 'on_hold_with_offer', label: 'On Hold With Offer', value: st?.current.on_hold_with_offer ?? 0, color: 'teal' },
        ]} />
        <BreakdownCard title="Fee Payment Status" base={base} onPick={(k) => drill('fee', k, 'Fee Payment Status')} items={[
          { key: 'initial_paid', label: 'Deposit Paid', value: st?.fee.initial_paid ?? 0, color: 'blue' },
          { key: 'full_paid', label: 'Full Fee Paid', value: st?.fee.full_paid ?? 0, color: 'green' },
        ]} footnote={base ? `Bars show the share of the ${base.toLocaleString()} applications in view. Click a figure to see the applications.` : undefined} />
        <BreakdownCard title="Visa Status" base={base} onPick={(k) => drill('visa', k, 'Visa Status')} items={[
          ...(['cas_waiting', 'acceptance_waiting', 'cas_processing', 'cas_received'] as const)
            .filter((k) => (st?.visa as Record<string, number> | undefined)?.[k])
            .map((k) => ({ key: k, label: TRACKING_LABELS.visa[k], value: (st?.visa as Record<string, number>)[k], color: 'teal' as const })),
          { key: 'processing', label: 'Visa Processing', value: st?.visa.processing ?? 0, color: 'blue' },
          { key: 'submitted', label: 'Visa Submitted', value: st?.visa.submitted ?? 0, color: 'green' },
          { key: 'received', label: 'Visa Received', value: st?.visa.received ?? 0, color: 'orange' },
          { key: 'rejected', label: 'Visa Rejection', value: st?.visa.rejected ?? 0, color: 'violet' },
          { key: 'resubmission', label: 'Visa Resubmission', value: st?.visa.resubmission ?? 0, color: 'red' },
        ]} />
      </div>

      <Card>
        <div className="flex flex-col gap-3 p-4 lg:flex-row lg:items-center">
          <h2 className="flex items-center gap-2 font-display text-base font-semibold text-heading">
            <Users className="h-4 w-4 text-rust" /> Students {d && <span className="text-ink-mute">({d.total_students.toLocaleString()})</span>}
          </h2>
          <div className="flex flex-1 flex-col gap-2 sm:flex-row lg:justify-end">
            <SearchInput value={fl.search} onChange={fl.setSearch} placeholder="Search by name, email, phone, passport or student ID…" className="lg:w-96" />
            <Button variant="secondary" icon={Download} loading={exporting} onClick={() => void doExport()}>Export</Button>
          </div>
        </div>
        {d && d.rows.length === 0 ? (
          <EmptyState
            icon={Users}
            title={filtered ? 'No students match your filters' : 'No students yet'}
            description={filtered ? 'Try a different search or reset the filters.' : 'Add your first student to start building applications.'}
            action={can('students.add') ? <Button icon={Plus} onClick={() => setFormOpen(true)}>Add Student</Button> : undefined}
          />
        ) : (
          <div className={dash.loading && d ? 'opacity-60 transition' : 'transition'} aria-busy={dash.loading}>
            <Table compact head={['Name', 'Country', 'Intake', 'Application(s)', 'Offer Status', 'Current Status', 'Visa Status', 'Partner', '']}>
              {!d && Array.from({ length: 5 }, (_, i) => (
                <tr key={i}><td colSpan={9} className="px-5 py-4"><div className="h-5 animate-pulse rounded bg-canvas" /></td></tr>
              ))}
              {d?.rows.map((s) => (
                <tr key={s.id} className="group cursor-pointer transition hover:bg-brand-50/30" onClick={() => navigate(`${scoped.base}/students/${s.id}`)}>
                  <td className="px-3.5 py-3">
                    <div className="flex items-center gap-3">
                      <Avatar name={s.name} size={36} />
                      <div className="min-w-0">
                        <div className="font-semibold text-heading group-hover:text-rust">{s.name}</div>
                        <div className="truncate text-xs text-ink-mute">{studentNo(s.student_no)} · {s.email}</div>
                      </div>
                    </div>
                  </td>
                  <td className="whitespace-nowrap px-3.5 py-3 text-ink-soft">{s.country ? `${countryFlag[s.country] ?? ''} ${s.country}` : '—'}</td>
                  <td className="whitespace-nowrap px-3.5 py-3 text-ink-soft">{s.intake ?? '—'}</td>
                  <td className="px-3.5 py-3 font-semibold text-heading" title={s.lead_university ?? undefined}>{s.applications}</td>
                  <td className="px-3.5 py-3"><TrackingBadge kind="offer" code={s.offer} /></td>
                  <td className="px-3.5 py-3"><TrackingBadge kind="current" code={s.current_status} /></td>
                  <td className="px-3.5 py-3"><TrackingBadge kind="visa" code={s.visa} /></td>
                  <td className="max-w-[180px] truncate px-3.5 py-3 text-ink-soft">{agentName(s)}</td>
                  <td className="sticky right-0 bg-surface px-3 py-3" onClick={(e) => e.stopPropagation()}>
                    <Menu
                      trigger={() => (
                        <button type="button" aria-label="Student actions" className="rounded-lg p-1.5 text-ink-mute hover:bg-canvas hover:text-heading">
                          <MoreHorizontal className="h-4 w-4" />
                        </button>
                      )}
                      items={[
                        { label: 'View student details', icon: Eye, onClick: () => navigate(`${scoped.base}/students/${s.id}`) },
                        { label: 'Application history', icon: History, onClick: () => navigate(`${scoped.base}/students/${s.id}#applications`) },
                        ...(can('students.edit') && lk.student.get(s.id) ? [{ label: 'Edit student', icon: Pencil, onClick: () => { setEditing(lk.student.get(s.id)); setFormOpen(true); } }] : []),
                        ...(can('applications.create') ? [{ label: 'New application', icon: FilePlus2, onClick: () => setAppFor(s.id) }] : []),
                        ...(canRaiseRecordTasks(session) ? [{ label: 'Assign task or escalate', icon: ListChecks, onClick: () => setTaskFor(s) }] : []),
                        ...(canDelete ? [{ label: 'Delete', icon: Trash2, onClick: () => void remove(s.id), danger: true }] : []),
                      ]}
                    />
                  </td>
                </tr>
              ))}
            </Table>
            <Pagination page={fl.page} pages={pages} onPage={fl.setPage} total={d?.total_students ?? 0} label="students" />
          </div>
        )}
      </Card>
      {fl.applied.priority && (
        <p className="mt-2 text-xs text-ink-mute">Showing students with a “{priorityLabel(opts, fl.applied.priority === 'none' ? null : fl.applied.priority)}” application.</p>
      )}

      <BreakdownList title={drillOf?.title ?? null} filters={drillOf?.filters ?? {}} base={scoped.base} onClose={() => setDrillOf(null)} />
      {importing && <StudentImportDialog onClose={() => setImporting(false)} />}
      <StudentForm open={formOpen} onClose={() => setFormOpen(false)} student={editing} onSaved={(id) => { void dash.reload(); if (!editing) navigate(`${scoped.base}/students/${id}`); }} />
      <ApplicationForm open={!!appFor} onClose={() => setAppFor(undefined)} studentId={appFor} onSaved={() => navigate(`${scoped.base}/applications`)} />
      <RecordTaskModal open={!!taskFor} onClose={() => setTaskFor(null)} studentId={taskFor?.id} recordLabel={taskFor ? `Student · ${taskFor.name}` : ''} />
    </>
  );
}

/** Several values of one filter (sheet column); stored joined in the filter state. */
function MultiFilter({ label, value, onChange, options }: { label: string; value?: string; onChange: (v: string) => void; options: (string | { value: string; label: string })[] }) {
  const opts = options.map((o) => (typeof o === 'string' ? { value: o, label: o } : o));
  const sel = splitMulti(value);
  return (
    <SelectMenu multiple size="sm" aria-label={label} value={sel} onChange={(v) => onChange(v.join(MULTI))} options={opts} placeholder={label} clearable
      className="min-w-[9.5rem]" triggerClassName={sel.length ? 'border-brand-300 bg-brand-50/50 font-medium text-rust dark:bg-brand-50/50' : 'font-medium'}
      renderValue={(s) => <span className={s.length ? 'truncate' : 'truncate text-ink-soft'}>{s.length === 0 ? label : s.length === 1 ? s[0].label : `${label}: ${s.length}`}</span>} />
  );
}

function DateRange({ label, from, to, onChange }: { label: string; from?: string; to?: string; onChange: (from: string, to: string) => void }) {
  return (
    <div className="col-span-2 sm:col-span-1"><DateRangePicker className="w-full" aria-label={`${label} range`} placeholder={label} from={from ?? ''} to={to ?? ''}
      onChange={(r) => onChange(r.from, r.to)} /></div>
  );
}
