import { useEffect, useRef, useState } from 'react';
import { Button, Field, Input, Modal, Select } from '../ui';
import { useToast } from '../feedback';
import { useScoped, useStore } from '../../store/store';
import { COUNTRIES, INTAKES } from '../../data/seed';
import { intakeChoices } from '../../lib/intakes';
import type { DocType, Student, StudyLevel } from '../../data/types';
import { OptionalDocumentsPicker } from '../AppFilesUI';
import type { PendingFile } from '../../lib/appFiles';
import { cn, countryFlag } from '../../lib/utils';
import { supabase } from '../../auth/auth';

/** 0093: an Agency List agency for the Add Student form (onboarded or not). */
interface AgencyOption { id: string; reference: string; name: string; stage: string; partner_id: string | null; onboarded: boolean }

type Draft = Omit<Student, 'id' | 'createdAt'>;

const empty = (partnerId: string): Draft => ({
  partnerId,
  firstName: '',
  lastName: '',
  email: '',
  phone: '',
  dob: '',
  gender: 'Female',
  nationality: 'Indian',
  passportNo: '',
  address: '',
  qualification: '',
  institution: '',
  gpa: '',
  graduationYear: '',
  englishTest: 'IELTS',
  englishScore: '',
  preferredCountries: [],
  preferredLevel: 'Postgraduate',
  preferredIntake: INTAKES[3],
  budget: '$30k – $40k',
  status: 'Active',
});

export function StudentForm({ open, onClose, student, onSaved }: { open: boolean; onClose: () => void; student?: Student; onSaved?: (id: string) => void }) {
  const { actions } = useStore();
  const scoped = useScoped();
  const toast = useToast();
  const [d, setD] = useState<Draft>(empty(scoped.partnerId ?? ''));
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [step, setStep] = useState(0);
  const [typingIntake, setTypingIntake] = useState(false);
  // Agent: an onboarded agency (partner record) or any agency in the Agency List (0093).
  const [agencyMode, setAgencyMode] = useState<'onboarded' | 'list'>('onboarded');
  const [agencies, setAgencies] = useState<AgencyOption[] | null>(null);
  // Optional documents for a new student (saved in the student's Documents once the student exists).
  const [docs, setDocs] = useState<PendingFile[]>([]);
  const [saving, setSaving] = useState(false);
  const initial = useRef('');

  useEffect(() => {
    if (!open) return;
    const init = student ? { ...student } : empty(scoped.partnerId ?? '');
    initial.current = JSON.stringify(init);
    setDocs([]);
    setD(init);
    setErrors({});
    setStep(0);
    setTypingIntake(false);
    setAgencyMode(student?.agencyId ? 'list' : 'onboarded');
    // Keyed on the record id, not the object: background re-syncs create new objects and
    // must not wipe what the user is typing.
  }, [open, student?.id, scoped.partnerId]);

  const set = <K extends keyof Draft>(k: K, v: Draft[K]) => setD((x) => ({ ...x, [k]: v }));

  useEffect(() => {
    if (!open || agencyMode !== 'list' || agencies || !supabase || !scoped.isAdmin) return;
    let alive = true;
    void supabase.rpc('student_agency_options').then(({ data }) => { if (alive) setAgencies((data ?? []) as AgencyOption[]); });
    return () => { alive = false; };
  }, [open, agencyMode, agencies, scoped.isAdmin]);
  const chooseMode = (m: 'onboarded' | 'list') => {
    setAgencyMode(m);
    setD((x) => ({ ...x, agencyId: null, partnerId: m === 'list' ? '' : x.agencyId ? '' : x.partnerId }));
  };
  const chooseAgency = (id: string) => {
    const a = agencies?.find((x) => x.id === id);
    // The server files the student under the agency's partner record, or under the internal Agency List record until it is onboarded.
    setD((x) => ({ ...x, agencyId: id || null, partnerId: a ? (a.onboarded && a.partner_id ? a.partner_id : 'agency-list') : '' }));
  };

  const validate = () => {
    const e: Record<string, string> = {};
    if (agencyMode === 'list' && scoped.isAdmin ? !d.agencyId : !d.partnerId) e.partnerId = agencyMode === 'list' ? 'Select an agency.' : 'Select a partner.';
    if (!d.firstName.trim()) e.firstName = 'First name is required.';
    if (!d.lastName.trim()) e.lastName = 'Last name is required.';
    if (!/^\S+@\S+\.\S+$/.test(d.email)) e.email = 'Valid email required.';
    if (d.phone.replace(/\D/g, '').length < 8) e.phone = 'Valid phone required.';
    if (!d.dob) e.dob = 'Date of birth required.';
    setErrors(e);
    if (Object.keys(e).length) setStep(0);
    return !Object.keys(e).length;
  };

  const save = async () => {
    if (!validate()) return toast.error('Please fix the highlighted fields');
    if (saving) return;
    if (student) {
      actions.updateStudent(student.id, d);
      toast.success('Student updated', `${d.firstName} ${d.lastName}'s profile was saved.`);
      onSaved?.(student.id);
    } else if (!docs.length) {
      const id = actions.addStudent(d);
      toast.success('Student added', `${d.firstName} ${d.lastName} is now in your directory.`);
      onSaved?.(id);
    } else {
      setSaving(true);
      const r = await actions.createStudent(d);
      if (!r.ok) { setSaving(false); return; } // the store already showed why; the form keeps everything typed
      const owner = { id: r.id, partnerId: r.partnerId, firstName: d.firstName, lastName: d.lastName };
      const failed: string[] = [];
      for (const doc of docs) {
        try {
          await actions.addDocument({ studentId: r.id, type: doc.docType as DocType, file: doc.file, name: doc.docName, owner });
        } catch { failed.push(doc.docName || doc.file.name); }
      }
      setSaving(false);
      toast.success('Student added', `${d.firstName} ${d.lastName} is now in your directory${docs.length - failed.length ? ` with ${docs.length - failed.length} document${docs.length - failed.length === 1 ? '' : 's'}` : ''}.`);
      if (failed.length) toast.error('Some documents were not uploaded', `${failed.join(', ')} — upload them from the student's Documents tab.`);
      onSaved?.(r.id);
    }
    onClose();
  };

  const steps = ['Personal', 'Education', 'Preferences'];

  return (
    <Modal
      dirty={docs.length > 0 || JSON.stringify(d) !== initial.current}
      open={open}
      onClose={onClose}
      size="lg"
      title={student ? 'Edit student' : 'Add new student'}
      subtitle="Capture the student’s profile. Fields marked * are required."
      footer={
        <>
          <Button variant="secondary" onClick={step === 0 ? onClose : () => setStep(step - 1)}>
            {step === 0 ? 'Cancel' : 'Back'}
          </Button>
          {step < 2 ? (
            <Button variant="navy" onClick={() => setStep(step + 1)}>
              Continue
            </Button>
          ) : (
            <Button onClick={() => void save()} loading={saving}>{student ? 'Save changes' : 'Add student'}</Button>
          )}
        </>
      }
    >
      <div className="mb-6 flex items-center gap-2">
        {steps.map((s, i) => (
          <button key={s} type="button" onClick={() => setStep(i)} className="flex flex-1 items-center gap-2 text-left">
            <span className={cn('flex h-7 w-7 shrink-0 items-center justify-center rounded-full text-xs font-bold transition', i <= step ? 'bg-rust text-white' : 'bg-canvas text-ink-mute ring-1 ring-line')}>{i + 1}</span>
            <span className={cn('text-sm font-semibold', i <= step ? 'text-heading' : 'text-ink-mute')}>{s}</span>
            {i < 2 && <span className={cn('h-px flex-1', i < step ? 'bg-rust' : 'bg-line')} />}
          </button>
        ))}
      </div>

      {step === 0 && (
        <div className="grid gap-4 sm:grid-cols-2">
          {scoped.isAdmin && (
            <Field label="Partner workspace" required error={errors.partnerId} className="sm:col-span-2"
              hint={agencyMode === 'list' ? 'Every agency in the Agency List. One not onboarded yet keeps the student on hold and moves it to the agency when it is onboarded.' : undefined}>
              <div className="mb-2 inline-flex rounded-xl border border-line bg-canvas p-0.5" role="group" aria-label="Agency list to choose from">
                {([['onboarded', 'Onboarded agencies'], ['list', 'Agency List (all)']] as const).map(([m, label]) => (
                  <button key={m} type="button" aria-pressed={agencyMode === m} onClick={() => chooseMode(m)}
                    className={cn('rounded-lg px-3 py-1.5 text-xs font-semibold transition', agencyMode === m ? 'bg-rust text-white' : 'text-ink-soft hover:text-heading')}>
                    {label}
                  </button>
                ))}
              </div>
              {agencyMode === 'list' ? (
                <Select value={d.agencyId ?? ''} onChange={(e) => chooseAgency(e.target.value)} invalid={!!errors.partnerId} searchable disabled={!agencies}>
                  <option value="">{agencies ? 'Select agency…' : 'Loading the Agency List…'}</option>
                  {(agencies ?? []).map((a) => (
                    <option key={a.id} value={a.id}>
                      {a.name} · {a.reference}{a.onboarded ? '' : ' (not onboarded)'}
                    </option>
                  ))}
                </Select>
              ) : (
                <Select value={d.partnerId} onChange={(e) => set('partnerId', e.target.value)} invalid={!!errors.partnerId}>
                  <option value="">Select partner…</option>
                  {scoped.partners.map((p) => (
                    <option key={p.id} value={p.id}>
                      {p.name}
                    </option>
                  ))}
                </Select>
              )}
            </Field>
          )}
          <Field label="First name" required error={errors.firstName}>
            <Input value={d.firstName} onChange={(e) => set('firstName', e.target.value)} invalid={!!errors.firstName} placeholder="e.g. Priya" autoFocus />
          </Field>
          <Field label="Last name" required error={errors.lastName}>
            <Input value={d.lastName} onChange={(e) => set('lastName', e.target.value)} invalid={!!errors.lastName} placeholder="e.g. Nair" />
          </Field>
          <Field label="Email" required error={errors.email}>
            <Input type="email" value={d.email} onChange={(e) => set('email', e.target.value)} invalid={!!errors.email} placeholder="student@mail.com" />
          </Field>
          <Field label="Phone" required error={errors.phone}>
            <Input value={d.phone} onChange={(e) => set('phone', e.target.value)} invalid={!!errors.phone} placeholder="+91 98xxx xxxxx" />
          </Field>
          <Field label="Date of birth" required error={errors.dob}>
            <Input type="date" value={d.dob} max={new Date().toISOString().slice(0, 10)} onChange={(e) => set('dob', e.target.value)} invalid={!!errors.dob} />
          </Field>
          <Field label="Gender">
            <Select value={d.gender} onChange={(e) => set('gender', e.target.value as Draft['gender'])}>
              <option>Female</option>
              <option>Male</option>
              <option>Other</option>
            </Select>
          </Field>
          <Field label="Nationality">
            <Input value={d.nationality} onChange={(e) => set('nationality', e.target.value)} />
          </Field>
          <Field label="Passport number">
            <Input value={d.passportNo} onChange={(e) => set('passportNo', e.target.value.toUpperCase())} placeholder="A1234567" />
          </Field>
          <Field label="Address" className="sm:col-span-2">
            <Input value={d.address} onChange={(e) => set('address', e.target.value)} placeholder="Street, City" />
          </Field>
        </div>
      )}

      {step === 1 && (
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="Highest qualification">
            <Input value={d.qualification} onChange={(e) => set('qualification', e.target.value)} placeholder="e.g. B.Tech Computer Science" />
          </Field>
          <Field label="Institution">
            <Input value={d.institution} onChange={(e) => set('institution', e.target.value)} placeholder="e.g. Anna University" />
          </Field>
          <Field label="GPA / Percentage">
            <Input value={d.gpa} onChange={(e) => set('gpa', e.target.value)} placeholder="e.g. 8.2 CGPA" />
          </Field>
          <Field label="Graduation year">
            <Input value={d.graduationYear} onChange={(e) => set('graduationYear', e.target.value.replace(/\D/g, '').slice(0, 4))} placeholder="2024" />
          </Field>
          <Field label="English test">
            <Select value={d.englishTest} onChange={(e) => set('englishTest', e.target.value as Draft['englishTest'])}>
              {['IELTS', 'PTE', 'TOEFL', 'Duolingo', 'Not taken'].map((t) => (
                <option key={t}>{t}</option>
              ))}
            </Select>
          </Field>
          <Field label="Overall score">
            <Input value={d.englishScore} disabled={d.englishTest === 'Not taken'} onChange={(e) => set('englishScore', e.target.value)} placeholder="e.g. 7.0" />
          </Field>
        </div>
      )}

      {step === 2 && (
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="Preferred destinations" className="sm:col-span-2" hint="Select one or more countries.">
            <div className="flex flex-wrap gap-2">
              {COUNTRIES.map((c) => {
                const on = d.preferredCountries.includes(c);
                return (
                  <button
                    key={c}
                    type="button"
                    onClick={() => set('preferredCountries', on ? d.preferredCountries.filter((x) => x !== c) : [...d.preferredCountries, c])}
                    className={cn('rounded-full border px-3 py-1.5 text-sm font-medium transition', on ? 'border-rust bg-brand-50 text-rust' : 'border-line text-ink-soft hover:border-navy-200')}
                  >
                    {countryFlag[c]} {c}
                  </button>
                );
              })}
            </div>
          </Field>
          <Field label="Study level">
            <Select value={d.preferredLevel} onChange={(e) => set('preferredLevel', e.target.value as StudyLevel)}>
              {['Foundation', 'Diploma', 'Undergraduate', 'Postgraduate', 'PhD'].map((l) => (
                <option key={l}>{l}</option>
              ))}
            </Select>
          </Field>
          <Field label="Preferred intake">
            {typingIntake ? (
              <Input autoFocus maxLength={60} value={d.preferredIntake} onChange={(e) => set('preferredIntake', e.target.value)} placeholder="e.g. Mar 2028" />
            ) : (
              <Select value={d.preferredIntake} onChange={(e) => set('preferredIntake', e.target.value)}>
                {intakeChoices([], d.preferredIntake).map((i) => (
                  <option key={i}>{i}</option>
                ))}
              </Select>
            )}
            <button type="button" className="mt-1.5 text-xs font-semibold text-rust hover:underline" onClick={() => setTypingIntake((t) => !t)}>
              {typingIntake ? 'Choose from the list' : '+ Add intake'}
            </button>
          </Field>
          <Field label="Annual budget">
            <Select value={d.budget} onChange={(e) => set('budget', e.target.value)}>
              {['$15k – $20k', '$20k – $30k', '$30k – $40k', '$40k+'].map((b) => (
                <option key={b}>{b}</option>
              ))}
            </Select>
          </Field>
          <Field label="Student status">
            <Select value={d.status} onChange={(e) => set('status', e.target.value as Draft['status'])}>
              {['Lead', 'Active', 'Enrolled', 'On Hold'].map((s) => (
                <option key={s}>{s}</option>
              ))}
            </Select>
          </Field>
        </div>
      )}
      {step === 2 && !student && (
        <div className="mt-5">
          <Field label="Student documents" hint="Optional — add them now or later from the student's Documents tab.">
            <OptionalDocumentsPicker value={docs} onChange={setDocs} />
          </Field>
        </div>
      )}
    </Modal>
  );
}
