import { useEffect, useState, type ReactNode } from 'react';
import { supabase } from '../../auth/auth';
import { Link, useLocation, useNavigate, useParams } from 'react-router-dom';
import {
  ArrowLeft,
  BookOpen,
  Building2,
  CalendarDays,
  ClipboardList,
  FilePlus2,
  FileText,
  FileUp,
  Globe2,
  GraduationCap,
  ListChecks,
  Mail,
  MapPin,
  Pencil,
  Phone,
  History,
  Trash2,
  User,
  Wallet,
} from 'lucide-react';
import { Avatar, Badge, Button, Card, CardHeader, EmptyState, Tabs } from '../../components/ui';
import { useConfirm, useToast } from '../../components/feedback';
import { StudentForm } from '../../components/forms/StudentForm';
import { ApplicationForm } from '../../components/forms/ApplicationForm';
import { DocumentUpload } from '../../components/forms/DocumentUpload';
import { ApplicationDetailsModal } from '../../components/ApplicationDetailsModal';
import { ChatButton } from '../../components/ApplicationChat';
import { ApplicationActivityModal } from '../../components/ApplicationActivity';
import { useLookup, useScoped, useStore } from '../../store/store';
import { countryFlag, fileSize, formatDate, fullName, timeAgo } from '../../lib/utils';
import { studentTone } from './Students';
import { docTone } from './Documents';
import { partnerCan } from '../../auth/roles';
import { LogActivityModal, StudentActivityCard, StudentActivityHistoryModal, activityAppsFrom, canLogActivity } from '../../components/StudentActivity';
import { UniversityPreferencesCard } from '../../components/StudentPreferences';
import { RecordTaskHistory, RecordTaskModal, canRaiseRecordTasks } from '../../components/RecordTaskModal';
import { PriorityBadge, SheetApplicationModal, TrackingBadge } from '../../components/RecordsUI';
import { AttachmentCard } from '../../components/AppFilesUI';
import { useApplicationFiles } from '../../lib/appFiles';
import { fetchRecord, priorityLabel, studentNo, threadOf, trackingLabel, useApplicationDashboard, useFilterOptions, useTrackingLog, type AppRecord, type TrackingKind } from '../../lib/appRecords';

type Tab = 'overview' | 'applications' | 'documents';

export default function StudentProfile() {
  const { id } = useParams();
  const scoped = useScoped();
  const lk = useLookup();
  const { actions, session, canDelete, db } = useStore();
  const navigate = useNavigate();
  const toast = useToast();
  const confirm = useConfirm();
  const location = useLocation();
  const [tab, setTab] = useState<Tab>(() => (['applications', 'documents'].includes(location.hash.slice(1)) ? (location.hash.slice(1) as Tab) : 'overview'));
  useEffect(() => { const h = location.hash.slice(1); if (h === 'applications' || h === 'documents') setTab(h); }, [location.hash]);
  // Every application of this student — CRM and imported — with offer, fee, visa and priority (0070).
  const recs = useApplicationDashboard({ student: id ?? '' }, 1, 200);
  const records = recs.data?.rows ?? [];
  const { opts } = useFilterOptions();
  const [sheet, setSheet] = useState<AppRecord | null>(null);
  const [activity, setActivity] = useState<AppRecord | null>(null);
  const [logOpen, setLogOpen] = useState(false);
  const [historyOpen, setHistoryOpen] = useState(false);
  const staffView = session?.role !== 'client';
  const log = useTrackingLog(id, staffView);
  const [edit, setEdit] = useState(false);
  const [newApp, setNewApp] = useState(false);
  const [upload, setUpload] = useState(false);
  const [openApp, setOpenApp] = useState<string>();
  const [taskOpen, setTaskOpen] = useState(false);
  const [taskRev, setTaskRev] = useState(0);
  // Agency, Main Officer and Sub Officer (0066), for anyone who may read this student.
  const [officers, setOfficers] = useState<{ partner: string | null; agency_reference: string | null; main_officer: string | null; sub_officer: string | null } | null>(null);
  useEffect(() => {
    if (!supabase || !id) return;
    let alive = true;
    void supabase.rpc('student_officers', { p_student: id }).then(({ data }) => { if (alive) setOfficers((data ?? null) as typeof officers); });
    return () => { alive = false; };
  }, [id]);

  const s = scoped.students.find((x) => x.id === id);
  if (!s)
    return (
      <Card>
        <EmptyState
          icon={User}
          title="Student not found"
          description="This student may have been removed, or belongs to another workspace."
          action={<Button onClick={() => navigate(`${scoped.base}/students`)}>Back to students</Button>}
        />
      </Card>
    );

  const apps = scoped.applications.filter((a) => a.studentId === s.id);
  const activityApps = activityAppsFrom(records, apps);
  const docs = scoped.documents.filter((d) => d.studentId === s.id);
  const partner = lk.partner.get(s.partnerId);

  const remove = async () => {
    const ok = await confirm({ title: 'Delete student?', message: `${fullName(s)} will be permanently removed. A student with applications cannot be deleted — delete the applications first.`, confirmLabel: 'Delete', danger: true });
    if (!ok) return;
    if (!(await actions.removeStudent(s.id))) return;
    toast.success('Student deleted');
    navigate(`${scoped.base}/students`);
  };

  return (
    <>
      <Link to={`${scoped.base}/students`} className="mb-4 inline-flex items-center gap-1.5 text-sm font-semibold text-ink-soft hover:text-rust">
        <ArrowLeft className="h-4 w-4" /> All students
      </Link>

      <Card className="relative mb-6 overflow-hidden">
        <div className="h-24 bg-gradient-to-r from-navy via-navy-600 to-navy-500">
          <div className="absolute right-10 top-[-60px] h-40 w-40 rotate-45 rounded-[32px] bg-brand/25" />
          <div className="absolute right-36 top-[-30px] h-28 w-28 rotate-45 rounded-[24px] bg-rust/30" />
        </div>
        <div className="flex flex-col gap-4 px-6 pb-6 sm:flex-row sm:items-end">
          <Avatar name={fullName(s)} size={84} className="-mt-6 ring-4 ring-surface" />
          <div className="min-w-0 flex-1">
            <div className="flex flex-wrap items-center gap-2">
              <h1 className="font-display text-2xl font-semibold text-heading">{fullName(s)}</h1>
              <Badge tone={studentTone[s.status]} dot>
                {s.status}
              </Badge>
            </div>
            <div className="mt-1 flex flex-wrap gap-x-5 gap-y-1 text-sm text-ink-soft">
              <span className="flex items-center gap-1.5"><Mail className="h-3.5 w-3.5" />{s.email}</span>
              <span className="flex items-center gap-1.5"><Phone className="h-3.5 w-3.5" />{s.phone}</span>
              {s.priorityIntake && <span className="flex items-center gap-1.5"><CalendarDays className="h-3.5 w-3.5" />Priority intake: {s.priorityIntake}</span>}
              {session?.role !== 'client' && s.agentNameSource && <span className="text-xs text-ink-mute" title="Agent name as written in the imported sheet">Sheet agent: {s.agentNameSource}</span>}
              {scoped.isAdmin && scoped.base === '/admin' && !partner?.internal ? (
                <Link to={`/admin/partners/${s.partnerId}`} className="flex items-center gap-1.5 hover:text-rust">
                  <Building2 className="h-3.5 w-3.5" />
                  {partner?.name}
                </Link>
              ) : session?.role !== 'client' && (
                <span className="flex items-center gap-1.5"><Building2 className="h-3.5 w-3.5" />Agent: {partner?.internal ? (s.agencyId ? officers?.partner ?? 'Agency List' : 'Direct') : partner?.name ?? '—'}</span>
              )}
            </div>
          </div>
          <div className="flex flex-wrap gap-2">
            {canLogActivity(session) && <Button variant="secondary" icon={ClipboardList} onClick={() => setLogOpen(true)}>Log Activity</Button>}
            {staffView && <Button variant="secondary" icon={History} onClick={() => setHistoryOpen(true)}>Activity History</Button>}
            {partnerCan(session, 'students.edit') && (
              <Button variant="secondary" icon={Pencil} onClick={() => setEdit(true)}>
                Edit
              </Button>
            )}
            {partnerCan(session, 'documents.upload') && (
              <Button variant="secondary" icon={FileUp} onClick={() => setUpload(true)}>
                Upload
              </Button>
            )}
            {partnerCan(session, 'applications.create') && (
              <Button icon={FilePlus2} onClick={() => setNewApp(true)}>
                New Application
              </Button>
            )}
          </div>
        </div>
      </Card>

      <Tabs
        className="mb-6"
        value={tab}
        onChange={setTab}
        tabs={[
          { value: 'overview', label: 'Overview' },
          { value: 'applications', label: 'Applications', count: recs.data ? records.length : apps.length },
          { value: 'documents', label: 'Documents', count: docs.length },
        ]}
      />

      {tab === 'overview' && (
        <div className="grid gap-6 lg:grid-cols-3">
          <Card className="lg:col-span-2">
            <CardHeader title="Personal details" />
            <dl className="grid gap-x-6 gap-y-4 p-5 sm:grid-cols-2">
              <Detail icon={CalendarDays} label="Date of birth" value={formatDate(s.dob)} />
              <Detail icon={User} label="Gender" value={s.gender} />
              <Detail icon={Globe2} label="Nationality" value={s.nationality} />
              <Detail icon={FileText} label="Passport no." value={s.passportNo || '—'} />
              <Detail icon={MapPin} label="Address" value={s.address || '—'} wide />
            </dl>
            <div className="border-t border-line" />
            <CardHeader title="Education" />
            <dl className="grid gap-x-6 gap-y-4 p-5 sm:grid-cols-2">
              <Detail icon={GraduationCap} label="Qualification" value={s.qualification || '—'} />
              <Detail icon={Building2} label="Institution" value={s.institution || '—'} />
              <Detail icon={BookOpen} label="GPA / Percentage" value={s.gpa || '—'} />
              <Detail icon={CalendarDays} label="Graduation year" value={s.graduationYear || '—'} />
              <Detail icon={Globe2} label="English proficiency" value={s.englishTest === 'Not taken' ? 'Not taken yet' : `${s.englishTest} · ${s.englishScore || 'score pending'}`} />
            </dl>
          </Card>
          <div className="space-y-6">
            <Card>
              <CardHeader title="Destination preferences" />
              <div className="space-y-4 p-5">
                <div className="flex flex-wrap gap-2">
                  {s.preferredCountries.length ? (
                    s.preferredCountries.map((c) => (
                      <span key={c} className="rounded-xl border border-line bg-canvas px-3 py-1.5 text-sm font-medium text-heading">
                        {countryFlag[c]} {c}
                      </span>
                    ))
                  ) : (
                    <span className="text-sm text-ink-mute">No preferences recorded</span>
                  )}
                </div>
                <dl className="grid grid-cols-2 gap-3">
                  <Detail icon={GraduationCap} label="Level" value={s.preferredLevel} />
                  <Detail icon={CalendarDays} label="Intake" value={s.preferredIntake} />
                  <Detail icon={Wallet} label="Budget" value={s.budget} />
                  <Detail icon={CalendarDays} label="Added" value={formatDate(s.createdAt)} />
                </dl>
              </div>
            </Card>
            <Card>
              <CardHeader title="Agency & officers" />
              <dl className="grid grid-cols-2 gap-3 p-5 pt-0">
                <Detail icon={Building2} label="Agency / partner" value={officers?.partner ?? partner?.name ?? '—'} wide />
                <Detail icon={User} label="Main officer" value={officers?.main_officer ?? '—'} />
                <Detail icon={User} label="Sub officer" value={officers?.sub_officer ?? '—'} />
              </dl>
            </Card>
            <Card>
              <CardHeader title="Applications" action={<button className="text-xs font-semibold text-rust hover:underline" onClick={() => setTab('applications')}>View all</button>} />
              <div className="space-y-3 p-5">
                {records.length === 0 && <p className="text-sm text-ink-mute">No applications yet.</p>}
                {records.slice(0, 3).map((r) => (
                  <button key={r.record_id} type="button" onClick={() => (r.application_id ? setOpenApp(r.application_id) : setSheet(r))}
                    className="w-full rounded-xl border border-line p-3 text-left transition hover:border-brand-200 hover:bg-brand-50/30">
                    <div className="flex items-center justify-between gap-2">
                      <span className="truncate text-sm font-semibold text-heading">{r.university ?? '—'}</span>
                      <TrackingBadge kind="stage" code={r.stage} />
                      {r.deferred && <Badge tone="violet">Deferred</Badge>}
                    </div>
                    <div className="mt-1.5 flex flex-wrap gap-1"><TrackingBadge kind="offer" code={r.offer} /><TrackingBadge kind="visa" code={r.visa} /></div>
                  </button>
                ))}
              </div>
            </Card>
            {canRaiseRecordTasks(session) && (
              <Button variant="secondary" icon={ListChecks} className="w-full" onClick={() => setTaskOpen(true)}>Assign task or escalate</Button>
            )}
            {canRaiseRecordTasks(session) && <RecordTaskHistory studentId={s.id} rev={taskRev} className="bg-surface" />}
            {canDelete && (
              <Button variant="ghost" icon={Trash2} className="w-full text-red-600 hover:bg-red-50 hover:text-red-700" onClick={remove}>
                Delete student
              </Button>
            )}
          </div>
          {session?.role !== 'client' && <UniversityPreferencesCard studentId={s.id} conflict={s.priorityConflict} />}
          {session?.role !== 'client' && <StudentActivityCard studentId={s.id} apps={activityApps} />}
          {staffView && (
            <Card className="lg:col-span-3">
              <CardHeader title="Application tracking history" subtitle="Priority, offer, current status, fee payment and visa changes, newest first" />
              <div className="px-5 pb-5">
                {log === null ? <p className="text-sm text-ink-mute" role="status">Loading…</p> : log.length === 0 ? <p className="text-sm text-ink-mute">No changes recorded yet.</p> : (
                  <ul className="divide-y divide-line text-sm">
                    {log.map((l) => {
                      const r = records.find((x) => x.record_id === l.record_id);
                      // Guided workflow (0082) also logs follow-up dates, refunds, intake / university changes and submission answers.
                      const name = (v: string | null) => (v == null ? 'Not recorded' : l.field === 'priority' ? priorityLabel(opts, v)
                        : l.field === 'follow_up' && /^\d{4}-\d{2}-\d{2}$/.test(v) ? formatDate(v)
                        : l.field === 'refund' ? ({ pending: 'Pending', completed: 'Completed' } as Record<string, string>)[v] ?? v
                        : trackingLabel(l.field as TrackingKind, v) ?? v);
                      const field = ({ priority: 'Priority', offer: 'Offer status', current: 'Current status', fee: 'Fee payment', visa: 'Visa status', stage: 'Application status',
                        follow_up: 'Follow-up date', refund: 'Refund', intake: 'Intake', university: 'University', submitted: 'Submitted' } as Record<string, string>)[l.field] ?? l.field;
                      return (
                        <li key={l.id} className="flex flex-col gap-0.5 py-2 sm:flex-row sm:items-center sm:gap-3">
                          <span className="w-40 shrink-0 text-xs text-ink-mute">{formatDate(l.changed_at)} · {timeAgo(l.changed_at)}</span>
                          <span className="min-w-0 flex-1 text-heading"><b>{field}</b>: {name(l.old_value)} → {name(l.new_value)}
                            <span className="text-ink-mute"> · {r?.university ?? 'application'}</span></span>
                          <span className="text-xs text-ink-soft">{db.staff.find((x) => x.id === l.changed_by)?.fullName ?? ''}</span>
                        </li>
                      );
                    })}
                  </ul>
                )}
              </div>
            </Card>
          )}
          <RecordTaskModal open={taskOpen} onClose={() => setTaskOpen(false)} studentId={s.id} recordLabel={`Student · ${fullName(s)}`} onSaved={() => setTaskRev((n) => n + 1)} />
        </div>
      )}

      {tab === 'applications' && (
        <Card>
          {records.length === 0 && apps.length === 0 ? (
            <EmptyState icon={FilePlus2} title="No applications yet" description="Create the first application for this student."
              action={partnerCan(session, 'applications.create') ? <Button icon={FilePlus2} onClick={() => setNewApp(true)}>New Application</Button> : undefined} />
          ) : (
            <div className="divide-y divide-line">
              {records.map((r) => (
                <div key={r.record_id} className="flex items-center gap-2 pr-4 transition hover:bg-brand-50/30">
                  <button type="button" onClick={() => (r.application_id ? setOpenApp(r.application_id) : setSheet(r))}
                    className="flex min-w-0 flex-1 flex-col gap-3 p-5 text-left lg:flex-row lg:items-center">
                    <span className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-canvas text-xl">{countryFlag[r.country ?? ''] ?? '🎓'}</span>
                    <span className="min-w-0 flex-1">
                      <span className="block font-semibold text-heading">{r.programme ?? 'Programme not recorded'}</span>
                      <span className="block text-sm text-ink-soft">
                        {r.university ?? '—'} · {r.intake ?? 'intake —'} · {r.application_ref ?? 'Imported application'}
                      </span>
                      <span className="mt-1.5 flex flex-wrap gap-1">
                        <PriorityBadge opts={opts} code={r.priority} />
                        <TrackingBadge kind="offer" code={r.offer} />
                        <TrackingBadge kind="current" code={r.current_status} />
                        <TrackingBadge kind="fee" code={r.fee} />
                        <TrackingBadge kind="visa" code={r.visa} />
                      </span>
                    </span>
                    <span className="flex shrink-0 flex-col items-start gap-1 lg:items-end">
                      <TrackingBadge kind="stage" code={r.stage} />
                      <span className="text-[11px] text-ink-mute">{r.status_label}</span>
                    </span>
                  </button>
                  <ChatButton applicationId={threadOf(r)} />
                  <button type="button" onClick={() => setActivity(r)} aria-label="Log Activity" title="Log Activity"
                    className="rounded-lg p-1.5 text-ink-mute hover:bg-canvas hover:text-heading"><History className="h-4 w-4" /></button>
                </div>
              ))}
            </div>
          )}
        </Card>
      )}

      {tab === 'documents' && (
        <Card>
          {docs.length === 0 ? (
            <EmptyState icon={FileText} title="No documents uploaded" description="Upload passports, transcripts and test results." action={<Button icon={FileUp} onClick={() => setUpload(true)}>Upload documents</Button>} />
          ) : (
            <div className="grid gap-3 p-5 sm:grid-cols-2 xl:grid-cols-3">
              {docs.map((d) => (
                <div key={d.id} className="flex items-start gap-3 rounded-2xl border border-line p-4">
                  <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-brand-50 text-rust">
                    <FileText className="h-5 w-5" />
                  </span>
                  <div className="min-w-0 flex-1">
                    <div className="truncate text-sm font-semibold text-heading">{d.type}</div>
                    <div className="truncate text-xs text-ink-mute">
                      {d.fileName} · {fileSize(d.size)}
                    </div>
                    <div className="mt-2 flex items-center justify-between">
                      <Badge tone={docTone[d.status]} dot>
                        {d.status}
                      </Badge>
                      <span className="text-[11px] text-ink-mute">{timeAgo(d.uploadedAt)}</span>
                    </div>
                  </div>
                </div>
              ))}
            </div>
          )}
        </Card>
      )}

      {tab === 'documents' && <StudentApplicationFiles studentId={s.id} studentName={fullName(s)} refs={new Map(records.filter((r) => r.application_id).map((r) => [r.application_id!, `${r.application_ref ?? ''} · ${r.university ?? ''}`]))} />}

      <StudentForm open={edit} onClose={() => setEdit(false)} student={s} />
      <ApplicationForm open={newApp} onClose={() => setNewApp(false)} studentId={s.id} onSaved={(aid) => { setTab('applications'); void recs.reload(); if (aid.startsWith('p:')) void fetchRecord(aid).then((r) => r && setSheet(r)); else setOpenApp(aid); }} />
      <DocumentUpload open={upload} onClose={() => { setUpload(false); }} studentId={s.id} />
      <ApplicationDetailsModal app={scoped.applications.find((a) => a.id === openApp)} onClose={() => setOpenApp(undefined)} />
      {logOpen && <LogActivityModal studentId={s.id} apps={activityApps} title="Log Activity" onClose={() => setLogOpen(false)} />}
      <StudentActivityHistoryModal open={historyOpen} studentId={s.id} label={`${records[0]?.student_no ? `${studentNo(records[0].student_no)} · ` : ""}${fullName(s)}`} onClose={() => setHistoryOpen(false)}
        onLog={canLogActivity(session) ? () => { setHistoryOpen(false); setLogOpen(true); } : undefined} />
      <ApplicationActivityModal threadId={activity ? threadOf(activity) : null} onClose={() => setActivity(null)}
        label={activity ? `${activity.application_ref ?? 'Imported application'} · ${activity.university ?? 'University'}${activity.programme ? ` · ${activity.programme}` : ''}` : ''} />
      <SheetApplicationModal record={sheet} opts={opts} base={scoped.base} onClose={() => setSheet(null)} onSaved={() => void recs.reload()} />
    </>
  );
}

function Detail({ icon: Icon, label, value, wide }: { icon: typeof User; label: string; value: ReactNode; wide?: boolean }) {
  return (
    <div className={wide ? 'sm:col-span-2' : undefined}>
      <dt className="flex items-center gap-1.5 text-[11.5px] font-medium uppercase tracking-wide text-ink-mute">
        <Icon className="h-3.5 w-3.5" />
        {label}
      </dt>
      <dd className="mt-0.5 text-sm font-medium text-heading">{value}</dd>
    </div>
  );
}

/** Documents shared on this student's applications (0071), grouped by application so they never mix. */
function StudentApplicationFiles({ studentId, studentName, refs }: { studentId: string; studentName: string; refs: Map<string, string> }) {
  const { rows } = useApplicationFiles({ studentId });
  if (!rows || rows.length === 0) return null;
  const groups = new Map<string, typeof rows>();
  // Documents of an assessment that has not moved to an application yet are grouped under "Profile assessment".
  rows.forEach((f) => { const k = f.application_id ?? 'assessment'; groups.set(k, [...(groups.get(k) ?? []), f]); });
  return (
    <Card className="mt-6">
      <CardHeader title="Application documents" subtitle="Shared in each application's messages or added with the application" />
      <div className="space-y-5 px-5 pb-5">
        {[...groups.entries()].map(([appId, files]) => (
          <div key={appId}>
            <h4 className="mb-2 text-xs font-semibold uppercase tracking-wide text-ink-mute">{appId === 'assessment' ? 'Profile assessment' : refs.get(appId) ?? 'Application'}</h4>
            <div className="grid gap-2 md:grid-cols-2">
              {files.map((f) => <AttachmentCard key={f.id} file={f} studentName={studentName} appRef={refs.get(appId)?.split(' · ')[0] || null} />)}
            </div>
          </div>
        ))}
      </div>
    </Card>
  );
}
