// New application for SSI GLOBAL staff (0090): the same format as the existing applications (student-sheet
// records) — priority, university, course, program intake, country, Direct or the aggregator, received date —
// so it is listed, opened and progressed exactly like them (guided workflow, Log Activity, tasks, Messages).
// The server checks permission, duplicates and retries again (add_application_record).
import { useEffect, useMemo, useRef, useState } from 'react';
import { Button, DatePicker, Field, Input, Modal, Select } from '../ui';
import { useToast } from '../feedback';
import { supabase } from '../../auth/auth';
import { useScoped } from '../../store/store';
import { companyDate, fmtDay } from '../../data/hr';
import { fullName } from '../../lib/utils';
import { useFilterOptions } from '../../lib/appRecords';
import { OptionalDocumentsPicker } from '../AppFilesUI';
import { intakeChoices } from '../../lib/intakes';
import { uploadThreadFile, type PendingFile } from '../../lib/appFiles';

const OTHER = '__other__';

type Props = { open: boolean; onClose: () => void; studentId?: string; courseId?: string; onSaved?: (recordId: string) => void };

/** Mounted only while open, so pages that include the form do not load its options until it is used. */
export function SheetApplicationForm(props: Props) {
  return props.open ? <SheetApplicationFormBody {...props} /> : null;
}

function SheetApplicationFormBody({ open, onClose, studentId, courseId, onSaved }: Props) {
  const scoped = useScoped();
  const toast = useToast();
  const { opts } = useFilterOptions();
  const today = companyDate(new Date());
  const [student, setStudent] = useState('');
  const [priority, setPriority] = useState('');
  const [country, setCountry] = useState('');
  const [uni, setUni] = useState('');          // catalogue id, or OTHER
  const [uniName, setUniName] = useState('');  // typed when not in the catalogue
  const [course, setCourse] = useState('');    // catalogue course id, or OTHER
  const [courseName, setCourseName] = useState('');
  const [intake, setIntake] = useState('');
  const [aggregator, setAggregator] = useState('');  // 'Direct', a known aggregator, or OTHER
  const [aggName, setAggName] = useState('');
  const [received, setReceived] = useState(today);
  const [docs, setDocs] = useState<PendingFile[]>([]);
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [saving, setSaving] = useState(false);
  const requestId = useRef('');
  const lists = useRef({ courses: scoped.courses, universities: scoped.universities });
  lists.current = { courses: scoped.courses, universities: scoped.universities };

  useEffect(() => {
    if (!open) return;
    const c = lists.current.courses.find((x) => x.id === courseId);
    const u = c && lists.current.universities.find((x) => x.id === c.universityId);
    setStudent(studentId ?? ''); setPriority(''); setCountry(u?.country ?? ''); setUni(u?.id ?? ''); setUniName('');
    setCourse(c?.id ?? ''); setCourseName(''); setIntake(c?.intakes[0] ?? ''); setAggregator(''); setAggName('');
    setReceived(companyDate(new Date())); setDocs([]); setErrors({}); setSaving(false); setTypingIntake(false); setTypingCountry(false);
    requestId.current = crypto.randomUUID();
  }, [open, studentId, courseId]);

  const universities = useMemo(() => scoped.universities.filter((u) => u.active !== false || u.id === uni), [scoped.universities, uni]);
  const countries = useMemo(() => [...new Set(universities.map((u) => u.country))].sort(), [universities]);
  const unis = universities.filter((u) => !country || u.country === country);
  const catUni = uni && uni !== OTHER ? scoped.universities.find((u) => u.id === uni) : undefined;
  const courses = catUni ? scoped.courses.filter((c) => c.universityId === catUni.id && (c.active !== false || c.id === course)) : [];
  const catCourse = course && course !== OTHER ? scoped.courses.find((c) => c.id === course) : undefined;
  // The course's open intakes first, then the upcoming intakes (this year and the next two); any other is typed (+ Add intake).
  const intakeOptions = intakeChoices(catCourse?.intakes ?? [], intake);
  const [typingIntake, setTypingIntake] = useState(false);
  const [typingCountry, setTypingCountry] = useState(false);   // a country not in the catalogue (+ Add country)
  const aggregators = useMemo(() => (opts?.aggregators ?? []).filter((a) => a && a.toLowerCase() !== 'direct').sort((a, b) => a.localeCompare(b)), [opts]);
  const priorities = (opts?.priorities ?? [{ code: 'priority_1', label: 'Priority 1', active: true }, { code: 'other', label: 'Other Option', active: true }]).filter((p) => p.active);
  const dirty = !!(priority || uni || uniName || course || courseName || aggregator || docs.length);

  const save = async () => {
    if (saving || !supabase) return;
    const e: Record<string, string> = {};
    const universityName = catUni?.name ?? uniName.trim();
    const courseText = catCourse?.name ?? courseName.trim();
    const agg = aggregator === OTHER ? aggName.trim() : aggregator;
    if (!student) e.student = 'Select a student.';
    if (!priority) e.priority = 'Choose Priority 1 or Other Option.';
    if (!universityName) e.uni = 'Choose or type the university.';
    if (!courseText) e.course = 'Choose or type the course.';
    if (!intake.trim()) e.intake = 'Choose or type the intake (e.g. Jan 2027).';
    if (!agg) e.aggregator = 'Choose Direct or the aggregator.';
    setErrors(e);
    if (Object.keys(e).length) return toast.error('Please complete the application details');
    setSaving(true);
    const { data, error } = await supabase.rpc('add_application_record', {
      p_student: student, p_university_id: catUni?.id ?? null, p_university_name: catUni ? null : universityName, p_course_name: courseText,
      p_intake: intake.trim(), p_country: country || catUni?.country || null, p_aggregator: agg, p_priority: priority, p_received: received || null,
      p_request: requestId.current,
    });
    if (error) { setSaving(false); return toast.error('Application not added', error.message); }
    const recordId = data as string;
    if (docs.length) {
      const failed: string[] = [];
      for (const d of docs) { try { await uploadThreadFile(recordId, d, false); } catch { failed.push(d.docName || d.file.name); } }
      if (failed.length) toast.error('Some documents were not uploaded', `${failed.join(', ')} — add them from the application's Messages.`);
    }
    setSaving(false);
    const s = scoped.students.find((x) => x.id === student);
    toast.success('Application added', `${fullName(s)} → ${universityName} · ${agg}`);
    onSaved?.(recordId);
    onClose();
  };

  return (
    <Modal dirty={dirty} open={open} onClose={onClose} size="lg" title="Create application"
      subtitle="Added in the same format as the existing applications: it follows the same workflow (Submitted → Offer → Fee → Visa)."
      footer={<><Button variant="secondary" onClick={onClose} disabled={saving}>Cancel</Button><Button onClick={() => void save()} loading={saving} disabled={saving}>Create application</Button></>}>
      <form className="grid gap-4 sm:grid-cols-2" onSubmit={(ev) => { ev.preventDefault(); void save(); }}>
        <Field label="Student" required error={errors.student} className="sm:col-span-2">
          <Select value={student} onChange={(ev) => setStudent(ev.target.value)} invalid={!!errors.student}>
            <option value="">Select student…</option>
            {scoped.students.slice().sort((a, b) => fullName(a).localeCompare(fullName(b))).map((s) => <option key={s.id} value={s.id}>{fullName(s)} — {s.email}</option>)}
          </Select>
        </Field>
        <Field label="Priority" required error={errors.priority}>
          <Select value={priority} onChange={(ev) => setPriority(ev.target.value)} invalid={!!errors.priority}>
            <option value="">Select priority…</option>
            {priorities.map((p) => <option key={p.code} value={p.code}>{p.label}</option>)}
          </Select>
        </Field>
        <Field label="Applied through" required error={errors.aggregator} hint="Direct to the university, or the aggregator / application portal used.">
          <Select value={aggregator} onChange={(ev) => setAggregator(ev.target.value)} invalid={!!errors.aggregator} aria-label="Applied through">
            <option value="">Select…</option>
            <option value="Direct">Direct</option>
            {aggregators.map((a) => <option key={a} value={a}>{a}</option>)}
            <option value={OTHER}>Another aggregator…</option>
          </Select>
        </Field>
        {aggregator === OTHER && (
          <Field label="Aggregator name" required className="sm:col-span-2">
            <Input maxLength={200} value={aggName} onChange={(ev) => setAggName(ev.target.value)} placeholder="Name of the aggregator / portal" />
          </Field>
        )}
        <Field label="Destination country">
          {typingCountry ? (
            <Input autoFocus maxLength={80} value={country} placeholder="e.g. Ireland" onChange={(ev) => {
              setCountry(ev.target.value);
              if (catUni && catUni.country !== ev.target.value) { setUni(''); setCourse(''); setIntake(''); }
            }} />
          ) : (
            <Select value={country} onChange={(ev) => { setCountry(ev.target.value); if (catUni && ev.target.value && catUni.country !== ev.target.value) { setUni(''); setCourse(''); setIntake(''); } }}>
              <option value="">All countries</option>
              {countries.map((c) => <option key={c} value={c}>{c}</option>)}
            </Select>
          )}
          <button type="button" className="mt-1.5 text-xs font-semibold text-rust hover:underline"
            onClick={() => { setTypingCountry((t) => !t); setCountry(''); }}>{typingCountry ? 'Choose from the list' : '+ Add country'}</button>
        </Field>
        <Field label="University" required error={errors.uni}>
          <Select value={uni} invalid={!!errors.uni} onChange={(ev) => { setUni(ev.target.value); setCourse(ev.target.value === OTHER ? OTHER : ''); setIntake(''); }}>
            <option value="">Select university…</option>
            {unis.map((u) => <option key={u.id} value={u.id}>{u.name}</option>)}
            <option value={OTHER}>Not in the list — type it</option>
          </Select>
          {uni !== OTHER && (
            <button type="button" className="mt-1.5 text-xs font-semibold text-rust hover:underline" onClick={() => { setUni(OTHER); setCourse(OTHER); setIntake(''); }}>+ Add university</button>
          )}
        </Field>
        {uni === OTHER && (
          <Field label="University name" required className="sm:col-span-2">
            <Input maxLength={300} value={uniName} onChange={(ev) => setUniName(ev.target.value)} />
          </Field>
        )}
        <Field label="Course" required error={errors.course}>
          {uni === OTHER ? (
            <Input maxLength={300} value={courseName} onChange={(ev) => setCourseName(ev.target.value)} placeholder="Course name" />
          ) : (
            <Select value={course} invalid={!!errors.course} disabled={!uni} onChange={(ev) => {
              setCourse(ev.target.value);
              const c = scoped.courses.find((x) => x.id === ev.target.value);
              setIntake(c?.intakes[0] ?? '');
            }}>
              <option value="">{uni ? 'Select course…' : 'Choose a university first'}</option>
              {courses.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              {uni && <option value={OTHER}>Not in the list — type it</option>}
            </Select>
          )}
          {uni !== OTHER && course !== OTHER && (
            <button type="button" className="mt-1.5 text-xs font-semibold text-rust hover:underline" onClick={() => { if (!uni) setUni(OTHER); setCourse(OTHER); }}>+ Add program</button>
          )}
        </Field>
        {uni !== OTHER && course === OTHER && (
          <Field label="Course name" required>
            <Input maxLength={300} value={courseName} onChange={(ev) => setCourseName(ev.target.value)} />
          </Field>
        )}
        <Field label="Program intake" required error={errors.intake}>
          {!typingIntake ? (
            <Select value={intake} onChange={(ev) => setIntake(ev.target.value)} invalid={!!errors.intake}>
              <option value="">Select intake…</option>
              {intakeOptions.map((i) => <option key={i}>{i}</option>)}
            </Select>
          ) : <Input autoFocus maxLength={60} value={intake} onChange={(ev) => setIntake(ev.target.value)} placeholder="e.g. Mar 2028" />}
          <button type="button" className="mt-1.5 text-xs font-semibold text-rust hover:underline" onClick={() => setTypingIntake((t) => !t)}>{typingIntake ? 'Choose from the list' : '+ Add intake'}</button>
        </Field>
        <Field label="Application received" hint={received ? fmtDay(received) : undefined}>
          <DatePicker value={received} max={today} clearable={false} onChange={setReceived} />
        </Field>
        <Field label="Documents" className="sm:col-span-2" hint="Optional — saved in this application's Messages.">
          <OptionalDocumentsPicker value={docs} onChange={setDocs} />
        </Field>
      </form>
    </Modal>
  );
}
