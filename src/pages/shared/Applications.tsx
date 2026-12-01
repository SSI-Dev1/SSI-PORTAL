import { useEffect, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import {
  ArrowUpRight, CheckCircle2, ClipboardList, Clock, Download, Eye, FilePlus2, FileStack, FileText, Filter, FolderOpen, History, MessageSquare, MoreHorizontal, PauseCircle,
  RotateCcw, Trash2, UserPlus, XCircle,
} from 'lucide-react';
import { Alert, Avatar, Badge, Button, Card, DateRangePicker, EmptyState, FilterSelect, Menu, PageHeader, Pagination, SearchInput, Segmented, Table } from '../../components/ui';
import { useToast } from '../../components/feedback';
import { ApplicationForm } from '../../components/forms/ApplicationForm';
import { ApplicationDetailsModal } from '../../components/ApplicationDetailsModal';
import { ChatButton } from '../../components/ApplicationChat';
import { ApplicationActivityModal } from '../../components/ApplicationActivity';
import { LogActivityModal, activityAppOf, canLogActivity } from '../../components/StudentActivity';
import { useChat } from '../../store/chat';
import { useLookup, useScoped, useStore } from '../../store/store';
import { APP_STATUSES } from '../../data/types';
import { appStatusColor, cn, countryFlag, formatDate, fullName } from '../../lib/utils';
import { partnerCan } from '../../auth/roles';
import { RecordTaskModal, canRaiseRecordTasks } from '../../components/RecordTaskModal';
import { exportCsv } from '../../components/hr';
import { useConfirm } from '../../components/feedback';
import { PermanentDeleteDialog } from '../../components/PermanentDelete';
import { PriorityBadge, PrioritySelector, SheetApplicationModal, StatCard, TrackingBadge } from '../../components/RecordsUI';
import {
  TRACKING_LABELS, fetchAllRecords, priorityLabel, studentNo, threadOf, trackingLabel, useAppliedFilters, useApplicationDashboard, useFilterOptions,
  type AppRecord,
} from '../../lib/appRecords';

const PER_PAGE = 10;
const recordLabel = (r: AppRecord) =>
  `${r.application_ref ?? studentNo(r.student_no)} · ${r.student_name} — ${r.university ?? 'University'}${r.programme ? ` · ${r.programme}` : ''}`;

export default function Applications() {
  const scoped = useScoped();
  const lk = useLookup();
  const { actions, session, canDelete } = useStore();
  const confirm = useConfirm();
  const [deletingSheet, setDeletingSheet] = useState<AppRecord | null>(null);
  const toast = useToast();
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const staff = session?.role !== 'client';
  const fl = useAppliedFilters({ status: params.get('status') ?? '' });
  const { opts } = useFilterOptions();
  const dash = useApplicationDashboard(fl.applied, fl.page, PER_PAGE);
  const [view, setView] = useState<'list' | 'board'>('list');
  const [formOpen, setFormOpen] = useState(false);
  const [openId, setOpenId] = useState<string | undefined>(params.get('open') ?? undefined);
  const [sheet, setSheet] = useState<AppRecord | null>(null);
  const [taskFor, setTaskFor] = useState<{ r: AppRecord; mode: 'task' | 'escalation' } | null>(null);
  const [activityFor, setActivityFor] = useState<AppRecord | null>(null);
  const [logFor, setLogFor] = useState<AppRecord | null>(null);
  const [dragId, setDragId] = useState<string>();
  const [exporting, setExporting] = useState(false);
  const { openChat } = useChat();

  useEffect(() => {
    const o = params.get('open');
    const n = params.get('new');
    const c = params.get('chat');
    if (o) setOpenId(o);
    if (n) setFormOpen(true);
    if (c) openChat(c);
    if (o || n || c) {
      params.delete('open');
      params.delete('new');
      params.delete('chat');
      setParams(params, { replace: true });
    }
  }, [params, setParams, openChat]);

  const d = dash.data;
  const pages = Math.max(1, Math.ceil((d?.total ?? 0) / PER_PAGE));
  const agentName = (r: AppRecord) => (r.partner_internal ? 'Direct' : r.partner_name ?? '—');
  const statusOptions = [
    ...Object.entries(TRACKING_LABELS.stage).map(([value, label]) => ({ value, label })),
    ...(opts?.statuses ?? []).filter((s) => !Object.values(TRACKING_LABELS.stage).includes(s)).map((s) => ({ value: s, label: s })),
  ];
  const filtered = Object.values(fl.applied).some(Boolean);
  const open = (r: AppRecord) => (r.application_id ? setOpenId(r.application_id) : setSheet(r));
  const quickStage = (s: string) => fl.quick('status', fl.applied.status === s ? '' : s);

  const removeRecord = async (r: AppRecord) => {
    if (!r.application_id) { setDeletingSheet(r); return; }
    const ok = await confirm({
      title: 'Delete application?',
      message: `${r.application_ref ?? 'This application'} · ${r.student_name} — ${r.university ?? ''} will be permanently removed with its messages, documents and history. This cannot be undone.`,
      confirmLabel: 'Delete application', danger: true,
    });
    if (!ok) return;
    if (await actions.removeApplication(r.application_id)) { toast.success('Application deleted', r.student_name); void dash.reload(); }
  };

  const doExport = async () => {
    setExporting(true);
    const r = await fetchAllRecords('application_dashboard', fl.applied);
    setExporting(false);
    if (!r.ok) return toast.error('Export failed', r.error);
    const rows = r.data.rows as AppRecord[];
    if (!rows.length) return toast.info('Nothing to export', 'No applications match the current filters.');
    exportCsv('applications', rows.map((x) => ({
      'Student ID': studentNo(x.student_no), 'Student name': x.student_name, 'Application ref': x.application_ref ?? '', Source: x.source === 'crm' ? 'CRM' : 'Imported',
      'Agent name': agentName(x), Country: x.country ?? '', University: x.university ?? '', Programme: x.programme ?? '', Intake: x.intake ?? '',
      'Application date': x.applied_on ?? '', 'Application status': x.status_label, Stage: trackingLabel('stage', x.stage) ?? '',
      Priority: x.priority ? priorityLabel(opts, x.priority) : '', 'Offer status': trackingLabel('offer', x.offer) ?? '',
      'Current status': trackingLabel('current', x.current_status) ?? '', 'Fee payment': trackingLabel('fee', x.fee) ?? '', 'Visa status': trackingLabel('visa', x.visa) ?? '',
    })));
  };

  return (
    <>
      <PageHeader
        title="Applications"
        subtitle={scoped.isAdmin ? 'Track and manage all student applications.' : 'Follow each application from submission to visa.'}
        actions={
          <>
            <Segmented value={view} onChange={setView} options={[{ value: 'list', label: 'List' }, { value: 'board', label: 'Board' }]} />
            {partnerCan(session, 'applications.create') && <Button icon={FilePlus2} onClick={() => setFormOpen(true)}>New Application</Button>}
          </>
        }
      />

      {view === 'list' && (
        <>
          <Card className="mb-5 p-4">
            <div className="grid grid-cols-2 gap-2.5 sm:gap-3 lg:grid-cols-4">
              <FilterSelect label="All countries" value={fl.draft.country ?? ''} onChange={(v) => fl.set('country', v)} options={opts?.countries ?? []} />
              {staff && <FilterSelect label="All agents" value={fl.draft.partner ?? ''} onChange={(v) => fl.set('partner', v)}
                options={(opts?.agents ?? []).map((a) => ({ value: a.id, label: lk.partner.get(a.id)?.internal ? 'Direct' : a.name }))} />}
              <FilterSelect label="All universities" value={fl.draft.university ?? ''} onChange={(v) => fl.set('university', v)} options={opts?.universities ?? []} />
              <FilterSelect label="All programmes" value={fl.draft.programme ?? ''} onChange={(v) => fl.set('programme', v)} options={opts?.programmes ?? []} />
              <FilterSelect label="All intakes" value={fl.draft.intake ?? ''} onChange={(v) => fl.set('intake', v)} options={opts?.intakes ?? []} />
              <div className="col-span-2 sm:col-span-1"><DateRangePicker className="w-full" aria-label="Application date" placeholder="Application date" from={fl.draft.from ?? ''} to={fl.draft.to ?? ''}
                onChange={(r) => { fl.set('from', r.from); fl.set('to', r.to); }} /></div>
              <FilterSelect label="All statuses" value={fl.draft.status ?? ''} onChange={(v) => fl.set('status', v)} options={statusOptions} />
              <FilterSelect label="All priorities" value={fl.draft.priority ?? ''} onChange={(v) => fl.set('priority', v)}
                options={[...(opts?.priorities ?? []).map((p) => ({ value: p.code, label: p.label })), { value: 'none', label: 'Not set' }]} />
              <SearchInput value={fl.search} onChange={fl.setSearch} placeholder="Search by student ID or name…" className="col-span-2" />
              <div className="col-span-2 flex items-center gap-2 lg:justify-end">
                <Button icon={Filter} onClick={fl.apply} variant={fl.dirty ? 'primary' : 'secondary'}>Apply Filters</Button>
                <Button variant="ghost" icon={RotateCcw} onClick={fl.reset}>Reset</Button>
              </div>
            </div>
          </Card>

          {dash.error && <Alert tone="error" className="mb-4">{dash.error}</Alert>}

          <div className="mb-5 grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-5">
            <StatCard icon={FileText} tone="blue" value={d ? d.total : null} label="Total Applications" active={!fl.applied.status} onClick={() => fl.quick('status', '')}
              sub={d ? `${d.students.toLocaleString()} unique student${d.students === 1 ? '' : 's'}` : null}
              hint="Every application counts once; a student with several applications is one student" />
            <StatCard icon={CheckCircle2} tone="green" value={d ? d.submitted : null} label="Submitted" active={fl.applied.status === 'submitted'} onClick={() => quickStage('submitted')}
              hint="Sent to the university; the Submitted filter lists those still active" />
            <StatCard icon={Clock} tone="amber" value={d ? d.pending : null} label="Pending" active={fl.applied.status === 'pending'} onClick={() => quickStage('pending')} />
            <StatCard icon={PauseCircle} tone="violet" value={d ? d.on_hold : null} label="On Hold" active={fl.applied.status === 'on_hold'} onClick={() => quickStage('on_hold')} />
            <StatCard icon={XCircle} tone="red" value={d ? d.dropped : null} label="Dropped" active={fl.applied.status === 'dropped'} onClick={() => quickStage('dropped')} />
          </div>

          <PrioritySelector opts={opts} distribution={d?.priority} value={fl.applied.priority ?? ''} onChange={(v) => fl.quick('priority', v)} />

          <Card>
            <div className="flex items-center gap-3 p-4">
              <h2 className="flex items-center gap-2 font-display text-base font-semibold text-heading">
                <FileStack className="h-4 w-4 text-rust" /> Applications List {d && <span className="text-ink-mute">({d.total.toLocaleString()} application{d.total === 1 ? '' : 's'} · {d.students.toLocaleString()} student{d.students === 1 ? '' : 's'})</span>}
              </h2>
              <Button className="ml-auto" variant="secondary" icon={Download} loading={exporting} onClick={() => void doExport()}>Export</Button>
            </div>
            {d && d.rows.length === 0 ? (
              <EmptyState icon={FileStack} title={filtered ? 'No applications match your filters' : 'No applications yet'}
                description={filtered ? 'Adjust or reset the filters to see more.' : 'Create your first application to start tracking.'}
                action={partnerCan(session, 'applications.create') ? <Button icon={FilePlus2} onClick={() => setFormOpen(true)}>New Application</Button> : undefined} />
            ) : (
              <div className={dash.loading && d ? 'opacity-60 transition' : 'transition'} aria-busy={dash.loading}>
                <Table compact head={['Student ID', 'Student Name', ...(staff ? ['Agent Name'] : []), 'Country', 'University', 'Programme', 'Intake', 'Status', 'Priority', '']}>
                  {!d && Array.from({ length: 6 }, (_, i) => (
                    <tr key={i}><td colSpan={10} className="px-5 py-4"><div className="h-5 animate-pulse rounded bg-canvas" /></td></tr>
                  ))}
                  {d?.rows.map((r) => (
                    <tr key={r.record_id} onClick={() => open(r)} className="group cursor-pointer transition hover:bg-brand-50/30">
                      <td className="whitespace-nowrap px-3.5 py-3 font-semibold text-heading">{studentNo(r.student_no)}
                        {r.application_ref && <div className="text-[11px] font-normal text-ink-mute">{r.application_ref}</div>}</td>
                      <td className="px-3.5 py-3">
                        <div className="flex items-center gap-2.5">
                          <Avatar name={r.student_name} size={30} />
                          <span className="whitespace-nowrap font-semibold text-heading group-hover:text-rust">{r.student_name}</span>
                        </div>
                      </td>
                      {staff && <td className="max-w-[160px] truncate px-3.5 py-3 text-ink-soft">{agentName(r)}</td>}
                      <td className="whitespace-nowrap px-3.5 py-3 text-ink-soft">{r.country ? `${countryFlag[r.country] ?? ''} ${r.country}` : '—'}</td>
                      <td className="max-w-[220px] px-3.5 py-3"><div className="line-clamp-2 text-heading">{r.university ?? '—'}</div></td>
                      <td className="max-w-[200px] px-3.5 py-3"><div className="line-clamp-2 text-ink-soft">{r.programme ?? '—'}</div></td>
                      <td className="whitespace-nowrap px-3.5 py-3 text-ink-soft">{r.intake ?? '—'}</td>
                      <td className="px-3.5 py-3">
                        <TrackingBadge kind="stage" code={r.stage} />{r.deferred && <Badge tone="violet" className="ml-1">Deferred</Badge>}
                        <div className="mt-0.5 max-w-[160px] truncate text-[11px] text-ink-mute" title={r.status_label}>{r.status_label}</div>
                      </td>
                      <td className="px-3.5 py-3"><PriorityBadge opts={opts} code={r.priority} /></td>
                      <td className="sticky right-0 bg-surface px-3 py-3.5" onClick={(e) => e.stopPropagation()}>
                        <div className="flex items-center gap-1">
                          <ChatButton applicationId={threadOf(r)} />
                          <Menu
                            trigger={() => (
                              <button type="button" aria-label="Application actions" className="rounded-lg p-1.5 text-ink-mute hover:bg-canvas hover:text-heading">
                                <MoreHorizontal className="h-4 w-4" />
                              </button>
                            )}
                            items={[
                              { label: 'View Application', icon: Eye, onClick: () => open(r) },
                              { label: 'Messages', icon: MessageSquare, onClick: () => openChat(threadOf(r)) },
                              ...(canLogActivity(session) ? [{ label: 'Log Activity', icon: ClipboardList, onClick: () => setLogFor(r) }] : []),
                              { label: 'Activity History', icon: History, onClick: () => setActivityFor(r) },
                              ...(canRaiseRecordTasks(session) ? [
                                { label: 'Assign to junior', icon: UserPlus, onClick: () => setTaskFor({ r, mode: 'task' }) },
                                { label: 'Escalate to senior', icon: ArrowUpRight, onClick: () => setTaskFor({ r, mode: 'escalation' }) },
                              ] : []),
                              { label: 'Documents', icon: FolderOpen, onClick: () => navigate(`${scoped.base}/students/${r.student_id}#documents`) },
                              // Admin only (server-checked): CRM applications use the existing delete; imported rows the deletion framework.
                              ...(canDelete ? [{ label: 'Delete', icon: Trash2, danger: true, onClick: () => void removeRecord(r) }] : []),
                            ]}
                          />
                        </div>
                      </td>
                    </tr>
                  ))}
                </Table>
                <Pagination page={fl.page} pages={pages} onPage={fl.setPage} total={d?.total ?? 0} label="applications" />
              </div>
            )}
          </Card>
        </>
      )}

      {view === 'board' && (
        <Card>
          <div className="overflow-x-auto p-4">
            <p className="mb-3 text-xs text-ink-mute">The board shows CRM applications by status.{scoped.isAdmin && ' Drag a card to another column to change its status.'}</p>
            <div className="flex gap-3">
              {APP_STATUSES.map((col) => {
                const items = scoped.applications.filter((a) => a.status === col);
                return (
                  <div key={col} onDragOver={(e) => scoped.isAdmin && e.preventDefault()}
                    onDrop={() => {
                      if (!dragId || !scoped.isAdmin) return;
                      const app = scoped.applications.find((a) => a.id === dragId);
                      if (app && app.status !== col) {
                        actions.setApplicationStatus(dragId, col);
                        toast.success('Status updated', `${app.ref} → ${col}`);
                      }
                      setDragId(undefined);
                    }}
                    className="flex w-64 shrink-0 flex-col rounded-2xl bg-canvas p-2.5">
                    <div className="mb-2 flex items-center gap-2 px-1.5 py-1">
                      <span className="h-2 w-2 rounded-full" style={{ background: appStatusColor[col] }} />
                      <span className="text-[13px] font-semibold text-heading">{col}</span>
                      <span className="ml-auto rounded-full bg-surface px-2 text-xs font-semibold text-ink-soft">{items.length}</span>
                    </div>
                    <div className="flex max-h-[560px] flex-col gap-2 overflow-y-auto">
                      {items.map((a) => {
                        const s = lk.student.get(a.studentId);
                        const u = lk.university.get(a.universityId);
                        return (
                          <div key={a.id} className="relative">
                            <button type="button" draggable={scoped.isAdmin} onDragStart={() => setDragId(a.id)} onClick={() => setOpenId(a.id)}
                              className={cn('w-full rounded-xl border border-line bg-surface p-3 text-left shadow-sm transition hover:-translate-y-0.5 hover:shadow-card', dragId === a.id && 'opacity-50')}>
                              <div className="flex items-center gap-2">
                                <Avatar name={fullName(s)} size={26} />
                                <span className="truncate text-sm font-semibold text-heading">{fullName(s)}</span>
                              </div>
                              <div className="mt-2 truncate text-xs text-ink-soft">{countryFlag[u?.country ?? '']} {u?.name}</div>
                              <div className="mt-1 text-[11px] text-ink-mute">{a.intake} · {a.ref} · {formatDate(a.appliedAt)}</div>
                            </button>
                            <ChatButton applicationId={a.id} className="absolute bottom-2 right-2 h-8 w-8" />
                          </div>
                        );
                      })}
                      {items.length === 0 && <div className="rounded-xl border border-dashed border-line px-3 py-6 text-center text-xs text-ink-mute">No applications</div>}
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        </Card>
      )}

      <ApplicationForm open={formOpen} onClose={() => setFormOpen(false)} onSaved={(id) => { void dash.reload(); setOpenId(id); }} />
      <ApplicationDetailsModal app={scoped.applications.find((a) => a.id === openId)} onClose={() => setOpenId(undefined)} />
      {deletingSheet && <PermanentDeleteDialog kind="imported_application" ids={[deletingSheet.preference_id!]} onClose={() => setDeletingSheet(null)}
        onDeleted={() => { setDeletingSheet(null); void dash.reload(); }} />}
      <SheetApplicationModal record={sheet} opts={opts} base={scoped.base} onClose={() => setSheet(null)} onSaved={() => void dash.reload()} />
      <ApplicationActivityModal threadId={activityFor ? threadOf(activityFor) : null} onClose={() => setActivityFor(null)}
        label={activityFor ? recordLabel(activityFor) : ''} onLog={canLogActivity(session) && activityFor ? () => { setLogFor(activityFor); setActivityFor(null); } : undefined} />
      {logFor && <LogActivityModal studentId={logFor.student_id} apps={[]} fixed={activityAppOf(logFor)} title="Log Activity" onClose={() => setLogFor(null)} />}
      <RecordTaskModal open={!!taskFor} onClose={() => setTaskFor(null)} initialMode={taskFor?.mode}
        studentId={taskFor?.r.application_id || taskFor?.r.preference_id ? undefined : taskFor?.r.student_id} applicationId={taskFor?.r.application_id ?? undefined}
        preferenceId={taskFor?.r.application_id ? undefined : taskFor?.r.preference_id ?? undefined}
        recordLabel={taskFor ? recordLabel(taskFor.r) : ''} />
    </>
  );
}
