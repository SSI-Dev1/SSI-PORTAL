// Public Partner Registration Form (#/partner-registration/<token>). No login: the link opens only
// its own registration through the partner-registration Edge Function, which checks the link,
// rate-limits, saves drafts on the server (nothing is kept in the browser) and validates again on
// submit. Submitting never creates an account or gives portal access.
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useParams } from 'react-router-dom';
import { AlertTriangle, ArrowLeft, ArrowRight, Building2, Check, CheckCircle2, Download, ExternalLink, FileCheck2, FileSignature, FileText, Loader2, Lock, Mail, PenLine, RefreshCw, ShieldCheck, Trash2, Upload, UserRound, XCircle } from 'lucide-react';
import { Alert, Button, Checkbox, Field, Input, Select, Textarea } from '../components/ui';
import { Logo } from '../components/brand';
import { ThemeMenu } from '../components/ThemeSwitcher';
import { supabase } from '../auth/auth';
import { FORM_SECTIONS, fieldByKey, fieldProblem, type Answers, type FormField } from '../../supabase/functions/_shared/partnerRegistrationForm';
import { cn } from '../lib/utils';

type FileInfo = { id: string; name: string; size: number; mime: string };
interface OpenState {
  state: 'open'; reference: string; companyName: string; country: string | null; intendedEmail: string | null; status: string;
  answers: Answers; files: Record<string, FileInfo>; verifiedEmail: string | null; expiresAt: string;
  changeRequest: { reason: string; fields: string[]; instructions: string | null } | null; emailVerification: boolean;
}
type LoadState = { state: 'loading' } | { state: 'invalid' | 'revoked' | 'expired' | 'closed' | 'error' } | { state: 'submitted'; companyName: string | null; reference: string | null } | OpenState;

const ICONS = { company: Building2, contact: UserRound, business: FileText, documents: FileCheck2, login: Lock, declaration: PenLine, agreement: FileSignature };
// Order (final specification): Sections 1–5 → the complete MOU → Declaration (with the signature) → Review details → Submit.
type Slot = { kind: 'section'; s: number } | { kind: 'mou' } | { kind: 'review' };
const DECL = FORM_SECTIONS.findIndex((x) => x.id === 'declaration');
const SLOTS: Slot[] = [
  ...FORM_SECTIONS.map((_, s) => ({ kind: 'section' as const, s })).slice(0, DECL >= 0 ? DECL : FORM_SECTIONS.length),
  { kind: 'mou' },
  ...(DECL >= 0 ? FORM_SECTIONS.map((_, s) => ({ kind: 'section' as const, s })).slice(DECL) : []),
  { kind: 'review' },
];
const STEPS = SLOTS.map((sl) => (sl.kind === 'section' ? { id: FORM_SECTIONS[sl.s].id, title: FORM_SECTIONS[sl.s].title }
  : sl.kind === 'mou' ? { id: 'agreement', title: 'Memorandum of Understanding' } : { id: 'review', title: 'Review details' }));
const MOU_STEP = SLOTS.findIndex((x) => x.kind === 'mou');
const slotOfSection = (s: number) => SLOTS.findIndex((x) => x.kind === 'section' && x.s === s);

// Development only (#/partner-registration/demo): a fake server for layout checks. Never in production builds.
const isDemo = () => import.meta.env.DEV && window.location.hash.includes('/partner-registration/demo');
function demoCall(body: Record<string, unknown>): unknown {
  if (body.action === 'load') return { state: 'open', reference: 'PR-26-DEMO01', companyName: 'Sample Agency (demo)', country: 'India', intendedEmail: null, status: 'link_generated',
    answers: {}, files: {}, verifiedEmail: null, expiresAt: new Date(Date.now() + 14 * 86400000).toISOString(), changeRequest: null, emailVerification: true };
  if (body.action === 'verify_code') return { ok: true, verifiedEmail: String(body.email) };
  if (body.action === 'submit') return { ok: true, reference: 'PR-26-DEMO01' };
  if (body.action === 'agreement') return { required: true, status: 'ready', date: '2026-11-17', agreement: { name: 'SSI-GLOBAL-Partnership-Agreement-PR-26-DEMO01.pdf', pages: 13, version: 1, previewUrl: 'about:blank', downloadUrl: 'about:blank' }, signed: null, review: null };
  return { ok: true };
}

async function call<T>(body: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; status: number; error: string; problems?: Record<string, string> }> {
  if (isDemo()) return { ok: true, data: demoCall(body) as T };
  if (!supabase) return { ok: false, status: 0, error: 'The registration service is not available.' };
  const { data, error } = await supabase.functions.invoke('partner-registration', { body });
  if (!error) return { ok: true, data: data as T };
  const ctx = (error as { context?: unknown }).context;
  if (ctx instanceof Response) {
    const p = (await ctx.json().catch(() => null)) as { error?: string; problems?: Record<string, string> } | null;
    return { ok: false, status: ctx.status, error: p?.error ?? 'Please try again.', problems: p?.problems };
  }
  return { ok: false, status: 0, error: 'Could not reach SSI GLOBAL. Check your connection and try again.' };
}

export default function PartnerRegistration() {
  const { token = '' } = useParams();
  const [load, setLoad] = useState<LoadState>({ state: 'loading' });
  const [answers, setAnswers] = useState<Answers>({});
  const [files, setFiles] = useState<Record<string, FileInfo>>({});
  // Development demo only: #/partner-registration/demo?step=agreement opens the last step for layout checks.
  const [step, setStep] = useState(() => (isDemo() && window.location.hash.includes('step=agreement') ? MOU_STEP : 0));
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [touched, setTouched] = useState<Record<string, boolean>>({});
  const [dirty, setDirty] = useState(false);
  const [saved, setSaved] = useState<'idle' | 'saving' | 'saved' | 'error'>('idle');
  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [done, setDone] = useState<string | null>(null);
  const [honeypot, setHoneypot] = useState('');
  const [verified, setVerified] = useState<string | null>(null);
  /** Final step: may the registration be submitted as far as the agreement is concerned? */
  const [agreementOk, setAgreementOk] = useState(false);
  const [agreementSigned, setAgreementSigned] = useState(false);
  const idem = useRef(crypto.randomUUID());
  const top = useRef<HTMLDivElement>(null);

  useEffect(() => {
    let alive = true;
    void call<LoadState>({ action: 'load', token }).then((r) => {
      if (!alive) return;
      if (!r.ok) return setLoad({ state: r.status === 429 ? 'error' : 'error' });
      const s = r.data;
      setLoad(s);
      if (s.state === 'open') {
        setAnswers({ ...s.answers, company_name: s.companyName, country: s.answers.country ?? s.country ?? null, registered_email: s.answers.registered_email ?? s.intendedEmail ?? null });
        setFiles(s.files ?? {});
        setVerified(s.verifiedEmail);
      }
    });
    return () => { alive = false; };
  }, [token]);

  // Unsaved answers: warn before leaving the page; save to the server when moving between steps.
  useEffect(() => {
    const warn = (e: BeforeUnloadEvent) => { if (dirty && !done) { e.preventDefault(); e.returnValue = ''; } };
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [dirty, done]);
  const save = useCallback(async () => {
    if (!dirty) return true;
    setSaved('saving');
    const r = await call({ action: 'save', token, answers });
    setSaved(r.ok ? 'saved' : 'error');
    if (r.ok) setDirty(false);
    return r.ok;
  }, [dirty, token, answers]);
  useEffect(() => {
    if (!dirty) return;
    const t = window.setTimeout(() => void save(), 15000);
    return () => window.clearTimeout(t);
  }, [dirty, save]);

  const open = load.state === 'open' ? load : null;
  const changeFields = useMemo(() => new Set(open?.changeRequest?.fields ?? []), [open]);
  const set = (key: string, v: string | boolean) => {
    setAnswers((a) => ({ ...a, [key]: v }));
    setDirty(true);
    setSaved('idle');
    if (touched[key]) setErrors((e) => ({ ...e, [key]: fieldProblem(fieldByKey.get(key)!, { ...answers, [key]: v }) }));
  };
  const stepFields = (i: number) => (FORM_SECTIONS[i]?.fields ?? []);
  const problemsFor = (i: number) => {
    const out: Record<string, string> = {};
    for (const f of stepFields(i)) {
      const p = fieldProblem(f, answers);
      if (p) out[f.key] = p;
      if (f.type === 'file' && f.required && !files[f.key]) out[f.key] = 'Upload this document';
    }
    if (FORM_SECTIONS[i]?.id === 'login' && open?.emailVerification && verified !== String(answers.registered_email ?? '').trim().toLowerCase()) {
      out.registered_email = out.registered_email || 'Confirm this email address with the code';
    }
    return out;
  };
  const go = async (to: number) => {
    const here = SLOTS[step];
    if (to > step && here?.kind === 'section') {
      const p = problemsFor(here.s);
      setTouched((t) => ({ ...t, ...Object.fromEntries(stepFields(here.s).map((f) => [f.key, true])) }));
      setErrors(p);
      if (Object.keys(p).length) return;
      // The Declaration is complete only with the signature on the MOU.
      if (here.s === DECL && !agreementOk) { setSubmitError('Upload your authorised signature and sign the MOU to continue.'); return; }
    }
    setSubmitError(null);
    void save();
    setStep(to);
    top.current?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  };
  const submit = async () => {
    if (!agreementOk) { setSubmitError('Upload the signed Partnership Agreement before submitting.'); return; }
    const all: Record<string, string> = {};
    FORM_SECTIONS.forEach((_, i) => Object.assign(all, problemsFor(i)));
    if (Object.keys(all).length) {
      setErrors(all);
      const first = FORM_SECTIONS.findIndex((s) => s.fields.some((f) => all[f.key]));
      setStep(first >= 0 ? slotOfSection(first) : 0);
      setSubmitError('Some answers need attention.');
      return;
    }
    setSubmitting(true);
    setSubmitError(null);
    const r = await call<{ reference: string }>({ action: 'submit', token, answers, idempotencyKey: idem.current, website_url: honeypot });
    setSubmitting(false);
    if (r.ok) { setDirty(false); setDone(r.data.reference); return; }
    if (r.problems?.signed_agreement) { setSubmitError(r.error); setAgreementOk(false); return; }
    if (r.problems) {
      setErrors(r.problems);
      const first = FORM_SECTIONS.findIndex((s) => s.fields.some((f) => r.problems![f.key]));
      if (first >= 0) setStep(slotOfSection(first));
    }
    setSubmitError(r.error);
  };

  // ---------------------------------------------------------------- screens
  const shell = (children: React.ReactNode, wide = false) => (
    <div className="min-h-screen bg-canvas">
      <header className="border-b border-line bg-surface">
        <div className={cn('mx-auto flex items-center justify-between gap-3 px-4 py-4 sm:px-6', wide ? 'max-w-6xl' : 'max-w-3xl')}><Logo stacked={false} /><ThemeMenu /></div>
      </header>
      <main className={cn('mx-auto px-4 py-6 sm:px-6 sm:py-10', wide ? 'max-w-6xl' : 'max-w-3xl')}>{children}</main>
      <footer className="pb-10 text-center text-xs text-ink-mute">© SSI GLOBAL · This form is private to the company it was sent to.</footer>
    </div>
  );
  if (load.state === 'loading') return shell(<div className="py-24 text-center text-sm text-ink-soft" role="status">Opening your registration form…</div>);
  if (done || load.state === 'submitted') {
    return shell(
      <div className="rounded-2xl border border-line bg-surface p-6 text-center shadow-card sm:p-10">
        <CheckCircle2 className="mx-auto h-14 w-14 text-emerald-500" aria-hidden />
        <h1 className="mt-4 font-display text-2xl font-semibold text-heading">Registration Submitted Successfully</h1>
        <p className="mx-auto mt-3 max-w-lg text-sm leading-relaxed text-ink-soft">{done && agreementSigned
          ? 'Your Partnership Registration and signed Agreement have been received. Our team will review your documents and contact you regarding the next steps.'
          : 'Thank you for your interest in partnering with SSI GLOBAL. Your registration has been received and is awaiting review by our team.'}</p>
        <p className="mx-auto mt-3 max-w-lg text-sm leading-relaxed text-ink-soft">Submitting this form does not automatically activate a Partner account. We will contact you regarding the next steps.</p>
        {(done || (load.state === 'submitted' && load.reference)) && <p className="mt-5 text-xs text-ink-mute">Registration reference: <b className="text-heading">{done ?? (load.state === 'submitted' ? load.reference : '')}</b></p>}
      </div>,
    );
  }
  if (!open) {
    const msg = {
      invalid: ['This link is not valid', 'Check that you opened the full link SSI GLOBAL sent you, or ask SSI GLOBAL for a new one.'],
      revoked: ['This link has been withdrawn', 'Ask your SSI GLOBAL contact for a new registration link.'],
      expired: ['This link has expired', 'Ask your SSI GLOBAL contact for a new registration link.'],
      closed: ['This registration is closed', 'Please contact SSI GLOBAL if you have any questions.'],
      error: ['We could not open the form', 'Please try again in a few minutes.'],
    }[load.state as 'invalid' | 'revoked' | 'expired' | 'closed' | 'error'];
    return shell(
      <div className="rounded-2xl border border-line bg-surface p-8 text-center shadow-card">
        <XCircle className="mx-auto h-12 w-12 text-red-500" aria-hidden />
        <h1 className="mt-4 font-display text-xl font-semibold text-heading">{msg[0]}</h1>
        <p className="mt-2 text-sm text-ink-soft">{msg[1]}</p>
      </div>,
    );
  }

  const slot = SLOTS[step] ?? SLOTS[0];
  const section = slot.kind === 'section' ? FORM_SECTIONS[slot.s] : FORM_SECTIONS[0];
  const isReview = slot.kind === 'review';
  const isAgreement = slot.kind === 'mou';
  const isDeclaration = slot.kind === 'section' && slot.s === DECL;
  const signer = { name: String(answers.acceptance_full_name ?? ''), designation: String(answers.acceptance_designation ?? '') };
  const reportAgreement = (ok: boolean, signed: boolean) => { setAgreementOk(ok); setAgreementSigned(signed); };
  const pct = Math.round(((step + 1) / STEPS.length) * 100);
  const savedText = saved === 'saving' ? 'Saving…' : saved === 'saved' ? 'Draft saved' : saved === 'error' ? 'Not saved — check your connection' : '';
  return shell(
    <>
      <div ref={top} className="mb-6 lg:mb-8">
        <h1 className="font-display text-[26px] font-semibold tracking-tight text-heading sm:text-3xl">Partner Registration Form</h1>
        <p className="mt-1 text-sm text-ink-soft">Register your organization to explore partnership opportunities with SSI GLOBAL.</p>
      </div>
      <div className="lg:grid lg:grid-cols-[280px_minmax(0,1fr)] lg:items-start lg:gap-8">
        {/* left panel (desktop): who this is for, progress and steps */}
        <aside className="mb-5 space-y-4 lg:sticky lg:top-6 lg:mb-0">
          <div className="rounded-2xl border border-brand-200 bg-brand-50/60 p-4 text-sm dark:border-brand-500/30 dark:bg-brand-500/10">
            <div className="text-[11px] font-semibold uppercase tracking-wider text-ink-mute">Registration for</div>
            <div className="mt-0.5 font-display text-lg font-semibold text-heading">{open.companyName}</div>
            <div className="mt-1 text-xs text-ink-mute">Ref. {open.reference} · link valid until {new Date(open.expiresAt).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' })}</div>
          </div>
          <div className="rounded-2xl border border-line bg-surface p-4">
            <div className="mb-2 flex items-center justify-between text-xs font-semibold text-ink-soft">
              <span>Step {step + 1} of {STEPS.length}</span><span>{pct}%</span>
            </div>
            <div className="h-2 overflow-hidden rounded-full bg-line" role="progressbar" aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100} aria-label="Form progress">
              <div className="h-full rounded-full bg-gradient-to-r from-brand to-rust transition-all duration-500" style={{ width: `${pct}%` }} />
            </div>
            <ol className="mt-3 flex flex-wrap gap-1.5 lg:mt-4 lg:flex-col lg:gap-1">
              {STEPS.map((st, i) => {
                const I = ICONS[st.id as keyof typeof ICONS] ?? CheckCircle2;
                return (
                  <li key={st.id}>
                    <button type="button" onClick={() => (i <= step ? void go(i) : undefined)} disabled={i > step} aria-current={i === step ? 'step' : undefined}
                      className={cn('flex w-full items-center gap-2 rounded-full border px-2.5 py-1 text-left text-[11px] font-semibold transition lg:rounded-xl lg:border-transparent lg:px-3 lg:py-2 lg:text-sm',
                        i === step ? 'border-rust bg-rust text-white lg:bg-rust' : i < step ? 'border-brand-300 text-heading hover:bg-brand-50 dark:hover:bg-brand-500/10' : 'border-line text-ink-mute')}>
                      <span className={cn('hidden h-6 w-6 shrink-0 items-center justify-center rounded-lg lg:flex', i === step ? 'bg-white/20' : i < step ? 'bg-emerald-500/15 text-emerald-600' : 'bg-canvas')}>
                        {i < step ? <Check className="h-3.5 w-3.5" /> : <I className="h-3.5 w-3.5" />}
                      </span>
                      {i < step && <Check className="h-3 w-3 lg:hidden" />}
                      <span className="truncate">{st.title}</span>
                    </button>
                  </li>
                );
              })}
            </ol>
            {savedText && <p className="mt-3 text-xs text-ink-mute" aria-live="polite">{savedText}</p>}
          </div>
          <p className="hidden items-start gap-1.5 text-xs text-ink-mute lg:flex"><Lock className="mt-0.5 h-3.5 w-3.5 shrink-0" />Your answers are saved securely with SSI GLOBAL as you go. Submitting this form does not create a partnership agreement or give portal access.</p>
        </aside>

        <div className="min-w-0">
          {open.changeRequest && (
            <Alert tone="warning" className="mb-5" title="SSI GLOBAL has asked for some changes">
              <p>{open.changeRequest.reason}</p>
              {open.changeRequest.fields.length > 0 && <p className="mt-1">Please check: {open.changeRequest.fields.map((k) => fieldByKey.get(k)?.label ?? k).join(', ')}</p>}
              {open.changeRequest.instructions && <p className="mt-1">{open.changeRequest.instructions}</p>}
            </Alert>
          )}
          <div className="rounded-2xl border border-line bg-surface p-5 shadow-card sm:p-7">
            {isAgreement ? (
              <AgreementStep mode="view" token={token} signer={signer} onState={reportAgreement} />
            ) : !isReview ? (
              <>
                <div className="mb-5 flex items-start gap-3">
                  {(() => { const I = ICONS[section.id as keyof typeof ICONS] ?? FileText; return <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-brand-50 text-rust dark:bg-brand-500/10"><I className="h-5 w-5" /></span>; })()}
                  <div>
                    <h2 className="font-display text-lg font-semibold text-heading">Section {(slot.kind === 'section' ? slot.s : 0) + 1} – {section.title}</h2>
                    {section.description && <p className="mt-0.5 text-sm text-ink-soft">{section.description}</p>}
                  </div>
                </div>
                <div className="grid gap-x-5 gap-y-4 sm:grid-cols-2 xl:grid-cols-3">
                  {section.fields.filter((f) => !f.showWhen || answers[f.showWhen.key] === f.showWhen.equals).map((f) => (
                    <FieldInput key={f.key} f={f.type === 'signature' && String(answers.acceptance_full_name ?? '').trim() ? { ...f, hint: `Type exactly: ${String(answers.acceptance_full_name).trim()}` } : f} value={answers[f.key]} error={errors[f.key]} flagged={changeFields.has(f.key)}
                      onChange={(v) => set(f.key, v)} onBlur={() => { setTouched((t) => ({ ...t, [f.key]: true })); setErrors((e) => ({ ...e, [f.key]: fieldProblem(f, answers) })); }}
                      file={files[f.key]} token={token} onFile={(info) => setFiles((x) => ({ ...x, [f.key]: info }))}
                      emailVerification={open.emailVerification} verified={verified} onVerified={(e) => { setVerified(e); setErrors((x) => ({ ...x, registered_email: '' })); }} />
                  ))}
                </div>
                {isDeclaration && (
                  <div className="mt-6">
                    <AgreementStep mode="sign" token={token} signer={signer} onState={reportAgreement} beforeSign={save} />
                  </div>
                )}
                {/* invisible to people; bots that fill every field are refused */}
                <input type="text" name="website_url" tabIndex={-1} autoComplete="off" value={honeypot} onChange={(e) => setHoneypot(e.target.value)} className="absolute -left-[9999px] h-0 w-0 opacity-0" aria-hidden />
              </>
            ) : (
              <Review answers={answers} files={files} verified={verified} onEdit={(i) => void go(slotOfSection(i))} />
            )}
            {submitError && <Alert tone="error" className="mt-5">{submitError}</Alert>}
            <div className="mt-6 flex flex-col-reverse gap-2 border-t border-line pt-5 sm:flex-row sm:items-center sm:justify-between">
              <Button variant="secondary" icon={ArrowLeft} disabled={step === 0} onClick={() => void go(step - 1)}>Previous</Button>
              {!isReview ? (
                <Button icon={ArrowRight} onClick={() => void (async () => { if (isDeclaration || isAgreement) await save(); void go(step + 1); })()}>
                  {isAgreement ? 'Continue to Declaration' : isDeclaration ? 'Review Details' : 'Next'}</Button>
              ) : (
                <Button icon={ShieldCheck} disabled={submitting || !agreementOk} onClick={() => void submit()}>{submitting ? 'Submitting…' : 'Submit Partnership Registration'}</Button>
              )}
            </div>
          </div>
          <p className="mt-4 flex items-start gap-1.5 text-xs text-ink-mute lg:hidden"><Lock className="mt-0.5 h-3.5 w-3.5 shrink-0" />Your answers are saved securely with SSI GLOBAL as you go. Submitting this form does not create a partnership agreement or give portal access.</p>
        </div>
      </div>
    </>,
    true,
  );
}

function FieldInput({ f, value, error, flagged, onChange, onBlur, file, token, onFile, emailVerification, verified, onVerified }: {
  f: FormField; value: Answers[string] | undefined; error?: string; flagged: boolean; onChange: (v: string | boolean) => void; onBlur: () => void;
  file?: FileInfo; token: string; onFile: (f: FileInfo) => void; emailVerification: boolean; verified: string | null; onVerified: (email: string) => void;
}) {
  const s = typeof value === 'string' ? value : '';
  // Long answers and checkboxes take a full row; short fields share rows (2 columns, 3 on wide screens).
  const wide = f.type === 'textarea' || f.type === 'checkbox' || f.key === 'registered_email';
  const label = <>{f.label}{flagged && <span className="ml-1.5 rounded bg-amber-100 px-1.5 py-0.5 text-[10px] font-bold text-amber-800 dark:bg-amber-500/20 dark:text-amber-200">Please check</span>}</>;
  if (f.type === 'checkbox') {
    return (
      <div className={cn('sm:col-span-full', error && 'rounded-lg ring-1 ring-red-400')}>
        <Checkbox checked={value === true} onCheckedChange={(v) => { onChange(v); }} label={f.label + (f.required ? ' *' : '')} />
        {error && <p className="mt-1 pl-7 text-xs text-red-600">{error}</p>}
      </div>
    );
  }
  if (f.type === 'file') return <div><FileField f={f} file={file} token={token} onFile={onFile} flagged={flagged} error={file ? undefined : error} /></div>;
  if (f.key === 'registered_email') {
    return <div className="sm:col-span-full"><EmailVerify f={f} value={s} error={error} onChange={onChange} onBlur={onBlur} token={token} enabled={emailVerification} verified={verified} onVerified={onVerified} /></div>;
  }
  return (
    <Field label={label as unknown as string} required={f.required} error={error || undefined} hint={f.locked ? 'Set by SSI GLOBAL for this link. Use the correction field below if it is wrong.' : f.hint} className={wide ? 'sm:col-span-full' : undefined}>
      {f.type === 'textarea' ? <Textarea rows={3} value={s} maxLength={f.max} onChange={(e) => onChange(e.target.value)} onBlur={onBlur} invalid={!!error} />
        : f.type === 'select' ? (
          <Select value={s} onChange={(e) => { onChange(e.target.value); }}>
            <option value="">Choose…</option>
            {f.options?.map((o) => <option key={o} value={o}>{o}</option>)}
          </Select>
        ) : (
          <Input value={s} readOnly={f.locked} disabled={f.locked} maxLength={f.max ?? (f.type === 'tel' ? 20 : 200)} onChange={(e) => onChange(e.target.value)} onBlur={onBlur} invalid={!!error}
            type={f.type === 'email' ? 'email' : f.type === 'tel' || f.type === 'phone' || f.type === 'dialcode' ? 'tel' : f.type === 'url' ? 'url' : 'text'}
            inputMode={f.type === 'year' || f.type === 'count' || f.type === 'phone' ? 'numeric' : f.type === 'tel' || f.type === 'dialcode' ? 'tel' : undefined}
            autoComplete={f.type === 'email' ? 'email' : f.type === 'tel' ? 'tel' : f.type === 'dialcode' ? 'tel-country-code' : f.type === 'phone' ? 'tel-national' : f.type === 'postcode' ? 'postal-code' : undefined}
            placeholder={f.type === 'year' ? 'e.g. 2015' : f.type === 'url' ? 'www.example.com' : undefined} />
        )}
    </Field>
  );
}

function FileField({ f, file, token, onFile, flagged, error }: { f: FormField; file?: FileInfo; token: string; onFile: (f: FileInfo) => void; flagged: boolean; error?: string }) {
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const accept = (f.accept ?? ['pdf', 'image']).flatMap((a) => (a === 'pdf' ? ['.pdf', 'application/pdf'] : ['.jpg', '.jpeg', '.png', 'image/jpeg', 'image/png'])).join(',');
  const upload = async (picked: File) => {
    setErr(null);
    if (picked.size > (f.accept?.length === 1 && f.accept[0] === 'image' ? 5 : 10) * 1024 * 1024) return setErr(`The file is too large (max ${f.accept?.length === 1 && f.accept[0] === 'image' ? 5 : 10} MB).`);
    if (!supabase) return;
    setBusy(true);
    const u = await call<{ path: string; uploadToken: string }>({ action: 'upload_url', token, field: f.key, size: picked.size });
    if (!u.ok) { setBusy(false); return setErr(u.error); }
    const up = await supabase.storage.from('partner-registration-files').uploadToSignedUrl(u.data.path, u.data.uploadToken, picked, { contentType: picked.type || 'application/octet-stream' });
    if (up.error) { setBusy(false); return setErr('The upload failed. Please try again.'); }
    const a = await call<{ file: FileInfo }>({ action: 'attach_file', token, field: f.key, path: u.data.path, name: picked.name });
    setBusy(false);
    if (!a.ok) return setErr(a.error);
    onFile(a.data.file);
  };
  return (
    <div>
      <div className="mb-1.5 text-sm font-medium text-heading">{f.label}{f.required && <span className="ml-0.5 text-red-600" aria-label="required"> *</span>}{flagged && <span className="ml-1.5 rounded bg-amber-100 px-1.5 py-0.5 text-[10px] font-bold text-amber-800">Please check</span>}</div>
      <label className={cn('flex cursor-pointer items-center gap-3 rounded-xl border border-dashed bg-canvas px-4 py-3 text-sm transition focus-within:ring-2 focus-within:ring-brand-300', file ? 'border-emerald-400' : error ? 'border-red-400' : 'border-line hover:border-brand-300')}>
        {file ? <FileCheck2 className="h-5 w-5 shrink-0 text-emerald-500" /> : <Upload className="h-5 w-5 shrink-0 text-rust" />}
        <span className="min-w-0 flex-1 truncate text-ink-soft">{busy ? 'Uploading…' : file ? `${file.name} · ${Math.max(1, Math.round(file.size / 1024))} KB — choose another to replace` : f.hint ?? (f.accept?.length === 1 && f.accept[0] === 'pdf' ? 'Choose a PDF…' : 'Choose a PDF, JPG or PNG…')}</span>
        <input type="file" accept={accept} className="sr-only" disabled={busy} onChange={(e) => { const p = e.target.files?.[0]; if (p) void upload(p); e.target.value = ''; }} />
      </label>
      {err && <p className="mt-1 text-xs text-red-600">{err}</p>}
      {!err && error && <p className="mt-1 text-xs text-red-600" role="alert">{error}</p>}
    </div>
  );
}

function EmailVerify({ f, value, error, onChange, onBlur, token, enabled, verified, onVerified }: {
  f: FormField; value: string; error?: string; onChange: (v: string) => void; onBlur: () => void; token: string; enabled: boolean; verified: string | null; onVerified: (e: string) => void;
}) {
  const [sent, setSent] = useState(false);
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ tone: 'error' | 'info'; text: string } | null>(null);
  const email = value.trim().toLowerCase();
  const isVerified = !!verified && verified === email;
  const send = async () => {
    setBusy(true); setMsg(null);
    const r = await call({ action: 'send_code', token, email });
    setBusy(false);
    if (!r.ok) return setMsg({ tone: 'error', text: r.error });
    setSent(true); setCode('');
    setMsg({ tone: 'info', text: `We sent a 6-digit code to ${email}. It expires in 10 minutes.` });
  };
  const verify = async () => {
    setBusy(true); setMsg(null);
    const r = await call<{ verifiedEmail: string }>({ action: 'verify_code', token, email, code });
    setBusy(false);
    if (!r.ok) return setMsg({ tone: 'error', text: r.error });
    onVerified(r.data.verifiedEmail);
    setSent(false);
  };
  return (
    <div className="space-y-3">
      <Field label={f.label} required error={error || undefined} hint={enabled ? f.hint : 'Your Partner Admin will sign in with this address after approval.'}>
        <div className="flex flex-col gap-2 sm:flex-row">
          <Input type="email" autoComplete="email" value={value} icon={Mail} maxLength={200} onChange={(e) => { onChange(e.target.value); setSent(false); }} onBlur={onBlur} invalid={!!error} className="flex-1" />
          {enabled && (isVerified
            ? <span className="inline-flex items-center gap-1.5 rounded-xl bg-emerald-50 px-3 py-2 text-sm font-semibold text-emerald-700 dark:bg-emerald-500/10 dark:text-emerald-300"><CheckCircle2 className="h-4 w-4" /> Verified</span>
            : <Button variant="secondary" disabled={busy || !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)} onClick={() => void send()}>{sent ? 'Send again' : 'Send code'}</Button>)}
        </div>
      </Field>
      {enabled && sent && !isVerified && (
        <div className="flex flex-col gap-2 sm:flex-row sm:items-end">
          <Field label="Email OTP Verification" required className="sm:w-56"><Input inputMode="numeric" autoComplete="one-time-code" maxLength={6} value={code} onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))} placeholder="6-digit code" /></Field>
          <Button disabled={busy || code.length !== 6} onClick={() => void verify()}>Verify</Button>
        </div>
      )}
      {msg && <p className={cn('text-xs', msg.tone === 'error' ? 'text-red-600' : 'text-ink-soft')}>{msg.text}</p>}
      {!enabled && <p className="flex items-start gap-1.5 text-xs text-ink-mute"><AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />Email confirmation is not available right now; SSI GLOBAL will confirm this address with you.</p>}
    </div>
  );
}

function Review({ answers, files, verified, onEdit }: { answers: Answers; files: Record<string, FileInfo>; verified: string | null; onEdit: (step: number) => void }) {
  return (
    <div className="space-y-6">
      <div>
        <h2 className="font-display text-lg font-semibold text-heading">Review your details</h2>
        <p className="text-sm text-ink-soft">Check everything before you submit. You can go back to any section.</p>
      </div>
      {FORM_SECTIONS.map((s, i) => (
        <section key={s.id} className="rounded-xl border border-line p-4">
          <div className="mb-3 flex items-center justify-between gap-2">
            <h3 className="text-sm font-semibold text-heading">Section {i + 1} – {s.title}</h3>
            <button type="button" className="text-xs font-semibold text-rust hover:underline" onClick={() => onEdit(i)}>Edit</button>
          </div>
          <dl className="grid gap-x-6 gap-y-2.5 sm:grid-cols-2">
            {s.fields.filter((f) => !f.showWhen || answers[f.showWhen.key] === f.showWhen.equals).map((f) => {
              const v = f.type === 'file' ? files[f.key]?.name : f.type === 'checkbox' ? (answers[f.key] === true ? 'Agreed' : 'Not agreed') : answers[f.key];
              return (
                <div key={f.key} className={cn((f.type === 'textarea' || f.type === 'checkbox') && 'sm:col-span-2')}>
                  <dt className="text-[11px] font-semibold uppercase tracking-wider text-ink-mute">{f.type === 'checkbox' ? 'Declaration' : f.label}</dt>
                  <dd className="mt-0.5 whitespace-pre-wrap break-words text-sm text-heading">{f.type === 'checkbox' ? `${f.label} — ${v}` : (v as string) || '—'}{f.key === 'registered_email' && verified && verified === String(v ?? '').toLowerCase() && <span className="ml-1.5 text-xs font-semibold text-emerald-600">✓ verified</span>}</dd>
                </div>
              );
            })}
          </dl>
        </section>
      ))}
      <p className="text-xs text-ink-mute">Date of acceptance: {new Date().toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' })} (recorded when you submit).</p>
    </div>
  );
}

// ---------------------------------------------------------------- Review Document (Partnership Agreement)
interface AgreementInfo {
  required: boolean; status?: string; reason?: string; missing?: string[]; date?: string;
  agreement?: { name: string; pages: number; version: number; previewUrl: string; downloadUrl: string };
  signed?: { id: string; name: string; size: number; pages: number; uploadedAt: string; previewUrl: string } | null;
  review?: { reasons?: string[]; note?: string | null } | null;
}
const REASON_LABEL: Record<string, string> = {
  missing_signature: 'Missing signature', missing_seal: 'Missing company seal', incomplete_pages: 'Incomplete pages', company_info: 'Incorrect company information',
  representative: 'Incorrect authorised representative', wrong_version: 'Wrong document version', other: 'Other',
};

function AgreementStep({ token, signer, onState, mode, beforeSign }: {
  token: string; signer: { name: string; designation: string }; onState: (canSubmit: boolean, signed: boolean) => void;
  /** view: the complete MOU (before the Declaration); sign: the signature panel under the Declaration. */
  mode: 'view' | 'sign'; beforeSign?: () => Promise<unknown> | void;
}) {
  const [info, setInfo] = useState<AgreementInfo | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState<'upload' | 'remove' | null>(null);
  const [progress, setProgress] = useState(0);
  const [warn, setWarn] = useState<string | null>(null);
  const report = useRef(onState);
  report.current = onState;
  const load = useCallback(async () => {
    setErr(null);
    const r = await call<AgreementInfo>({ action: 'agreement', token });
    if (!r.ok) { setErr(r.error); report.current(false, false); return; }
    setInfo(r.data);
    // The signed agreement is part of the submission: no agreement yet means not ready to submit (0063).
    report.current(!r.data.required || !!r.data.signed, !!r.data.signed);
  }, [token]);
  useEffect(() => { void load(); }, [load]);

  // Online signing: the representative's signature image (PNG / JPG), previewed before signing.
  const [sig, setSig] = useState<File | null>(null);
  const [sigUrl, setSigUrl] = useState<string | null>(null);
  const [mine, setMine] = useState(false);
  useEffect(() => () => { if (sigUrl) URL.revokeObjectURL(sigUrl); }, [sigUrl]);
  const pickSignature = (f: File | undefined) => {
    setErr(null);
    if (!f) return;
    if (!/^image\/(png|jpeg)$/.test(f.type)) return setErr('Upload the signature as a PNG or JPG image.');
    if (f.size > 2 * 1024 * 1024) return setErr('The signature image is too large (max 2 MB).');
    if (sigUrl) URL.revokeObjectURL(sigUrl);
    setSig(f); setSigUrl(URL.createObjectURL(f)); setMine(false);
  };
  const signOnline = async () => {
    if (!sig || !mine || !supabase) return;
    setErr(null); setWarn(null); setBusy('upload'); setProgress(10);
    await beforeSign?.(); // the server must have the Declaration's name and designation before it signs
    const u = await call<{ path: string; uploadToken: string }>({ action: 'signature_upload_url', token, size: sig.size });
    if (!u.ok) { setBusy(null); return setErr(u.error); }
    setProgress(45);
    const up = await supabase.storage.from('partner-registration-files').uploadToSignedUrl(u.data.path, u.data.uploadToken, sig, { contentType: sig.type });
    if (up.error) { setBusy(null); return setErr('The upload failed. Please try again.'); }
    setProgress(75);
    const a = await call<{ ok: boolean }>({ action: 'sign_agreement', token, path: u.data.path, legalName: signer.name, designation: signer.designation });
    setProgress(100); setBusy(null);
    if (!a.ok) return setErr(a.error);
    setSig(null); setSigUrl(null); setMine(false);
    await load();
  };
  const remove = async () => {
    setBusy('remove');
    const r = await call({ action: 'remove_agreement', token });
    setBusy(null);
    if (!r.ok) return setErr(r.error);
    await load();
  };

  const header = (
    <div className="mb-5 flex items-start gap-3">
      <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-brand-50 text-rust dark:bg-brand-500/10"><FileSignature className="h-5 w-5" /></span>
      <div>
        <h2 className="font-display text-lg font-semibold text-heading">{mode === 'view' ? 'Memorandum of Understanding' : 'Authorised signature'}</h2>
        <p className="mt-0.5 text-sm text-ink-soft">{mode === 'view'
          ? 'Read the complete Memorandum of Understanding. It is filled in from the details you entered in Sections 1–5 and updates when you change them. The representative\'s name and designation are added from the Declaration, which comes next.'
          : 'Upload the authorised representative\'s signature to sign the MOU shown in the previous step. The Legal Name and Designation above are printed on it.'}</p>
      </div>
    </div>
  );
  if (!info && !err) return <>{header}<div className="flex items-center gap-2 py-10 text-sm text-ink-soft" role="status"><Loader2 className="h-4 w-4 animate-spin" />Preparing your agreement…</div></>;
  if (!info) return <>{header}<Alert tone="error">{err} <Button size="sm" variant="secondary" className="ml-1" icon={RefreshCw} onClick={() => void load()}>Try again</Button></Alert></>;
  if (!info.required) return <>{header}<Alert tone="info">No agreement is needed for this registration. You can submit it now.</Alert></>;
  if (info.missing?.length) {
    return <>{header}<Alert tone="warning" title="Some details are needed for the agreement">The agreement is prepared from your answers. Please complete: {info.missing.join(', ')}. Use “Previous” to go back.</Alert></>;
  }
  if (!info.agreement) {
    return <>{header}<Alert tone="warning" title="Your agreement is being prepared">
      SSI GLOBAL is finalising the agreement for your organisation{info.status === 'annexure_missing' ? ' (the commission annexure)' : ''} and has been notified. Your answers are saved.
      Open this same link again shortly — the agreement will be here to download, sign and upload, and you can then submit your registration.
      <Button size="sm" variant="secondary" className="mt-2" icon={RefreshCw} onClick={() => void load()}>Check again</Button>
    </Alert></>;
  }
  const a = info.agreement;
  return (
    <>
      {header}
      {info.review && (
        <Alert tone="warning" className="mb-4" title="SSI GLOBAL asked for a corrected signed agreement">
          {(info.review.reasons ?? []).map((r) => REASON_LABEL[r] ?? r).join(' · ')}{info.review.note ? ` — ${info.review.note}` : ''}
        </Alert>
      )}
      {mode === 'sign' && (
        <p className="mb-3 text-sm"><a href={a.previewUrl} target="_blank" rel="noreferrer noopener" className="inline-flex items-center gap-1 font-semibold text-rust hover:underline"><ExternalLink className="h-3.5 w-3.5" />Open the complete MOU</a></p>
      )}
      {mode === 'view' && <div className="rounded-xl border border-line">
        <div className="flex flex-wrap items-center gap-3 border-b border-line p-4">
          <div className="min-w-0 flex-1">
            <div className="font-semibold text-heading">Partnership Agreement</div>
            <div className="text-xs text-ink-mute">{a.pages} pages · version {a.version}{info.date ? ` · agreement date ${new Date(`${info.date}T00:00:00`).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' })}` : ''}</div>
          </div>
          <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2.5 py-1 text-xs font-semibold text-amber-800 dark:bg-amber-500/15 dark:text-amber-300"><PenLine className="h-3.5 w-3.5" />Signature Required</span>
        </div>
        <PdfFrame title="Partnership Agreement preview" url={a.previewUrl} className="hidden h-[70vh] w-full bg-white sm:block" />
        <div className="flex flex-wrap gap-2 p-4">
          <a href={a.downloadUrl} className="inline-flex items-center gap-2 rounded-xl bg-gradient-to-r from-brand to-rust px-4 py-2.5 text-sm font-semibold text-white shadow-sm hover:opacity-95"><Download className="h-4 w-4" />Download Agreement</a>
          <a href={a.previewUrl} target="_blank" rel="noreferrer noopener" className="inline-flex items-center gap-2 rounded-xl border border-line px-4 py-2.5 text-sm font-semibold text-heading hover:bg-canvas"><ExternalLink className="h-4 w-4" />Open full agreement</a>
        </div>
      </div>}
      {mode === 'view' && <p className="mt-4 text-sm text-ink-soft">Continue to the Declaration to enter the representative's details and sign this MOU.</p>}
      {mode === 'sign' && <div className="rounded-xl border border-line p-4">
        <div className="mb-1 text-sm font-semibold text-heading">Declaration and signature</div>
        <dl className="mb-3 grid gap-2 text-sm sm:grid-cols-2">
          <div><dt className="text-xs text-ink-mute">Legal Name</dt><dd className="font-medium text-heading">{signer.name || <span className="text-red-600">Enter it above</span>}</dd></div>
          <div><dt className="text-xs text-ink-mute">Designation</dt><dd className="font-medium text-heading">{signer.designation || <span className="text-red-600">Enter it above</span>}</dd></div>
        </dl>
        {info.signed ? (
          <div className="flex flex-wrap items-center gap-3 rounded-xl border border-emerald-400 bg-emerald-50/50 px-4 py-3 text-sm dark:bg-emerald-500/10">
            <FileCheck2 className="h-5 w-5 shrink-0 text-emerald-600" />
            <div className="min-w-0 flex-1"><div className="font-medium text-heading">MOU signed</div>
              <div className="text-xs text-ink-mute">Signed {new Date(info.signed.uploadedAt).toLocaleString('en-GB', { dateStyle: 'medium', timeStyle: 'short' })} — SSI GLOBAL countersigns after review.</div></div>
            <a href={info.signed.previewUrl} target="_blank" rel="noreferrer noopener" className="text-xs font-semibold text-rust hover:underline">View signed MOU</a>
            <button type="button" className="inline-flex items-center gap-1 text-xs font-semibold text-red-600 hover:underline" disabled={!!busy} onClick={() => void remove()}><Trash2 className="h-3.5 w-3.5" />Withdraw signature</button>
          </div>
        ) : (
          <>
            <div className="mb-1.5 text-sm font-medium text-heading">Upload Signature <span className="text-red-600">*</span></div>
            <p className="mb-2 text-xs text-ink-mute">An image of the authorised representative's signature (PNG or JPG, up to 2 MB). It is placed on the signature line of the MOU; the MOU text is not changed.</p>
            <label className="flex cursor-pointer items-center gap-3 rounded-xl border border-dashed border-line bg-canvas px-4 py-4 text-sm hover:border-brand-300 focus-within:ring-2 focus-within:ring-brand-300">
              {busy ? <Loader2 className="h-5 w-5 shrink-0 animate-spin text-rust" /> : <Upload className="h-5 w-5 shrink-0 text-rust" />}
              <span className="min-w-0 flex-1 text-ink-soft">{busy === 'upload' ? `Signing… ${progress}%` : sig ? `${sig.name} — choose another to replace` : 'Select the signature image…'}</span>
              <input type="file" accept="image/png,image/jpeg" className="sr-only" disabled={!!busy} onChange={(e) => { pickSignature(e.target.files?.[0]); e.target.value = ''; }} />
            </label>
            {sigUrl && <img src={sigUrl} alt="Signature preview" className="mt-3 max-h-24 rounded-lg border border-line bg-white p-2" />}
            {sig && <div className="mt-3"><Checkbox checked={mine} onCheckedChange={setMine} label={`I, ${signer.name || 'the representative named above'}, am authorised to sign for the company and this is my signature.`} /></div>}
            <Button className="mt-3" icon={PenLine} disabled={!sig || !mine || !signer.name || !signer.designation || !!busy} loading={busy === 'upload'} onClick={() => void signOnline()}>Sign MOU</Button>
            {busy === 'upload' && <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-line"><div className="h-full bg-gradient-to-r from-brand to-rust transition-all" style={{ width: `${progress}%` }} /></div>}
          </>
        )}
        {warn && <p className="mt-2 text-xs text-amber-700 dark:text-amber-300">{warn}</p>}
        {err && <p className="mt-2 text-xs text-red-600">{err}</p>}
        {!info.signed && <p className="mt-2 text-xs text-ink-mute">The Legal Name, Designation and signature are required before you can continue.</p>}
      </div>}
    </>
  );
}

/** #/agreement/<token>: the countersigned agreement, from the email SSI GLOBAL sends (expiring link). */
export function AgreementDelivery() {
  const { token = '' } = useParams();
  const [d, setD] = useState<{ companyName: string | null; reference: string | null; name: string; url: string; previewUrl: string } | null>(null);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => {
    void call<{ companyName: string | null; reference: string | null; name: string; url: string; previewUrl: string }>({ action: 'delivery', deliveryToken: token })
      .then((r) => (r.ok ? setD(r.data) : setErr(r.error)));
  }, [token]);
  return (
    <div className="min-h-screen bg-canvas">
      <header className="border-b border-line bg-surface"><div className="mx-auto flex max-w-3xl items-center justify-between gap-3 px-4 py-4 sm:px-6"><Logo stacked={false} /><ThemeMenu /></div></header>
      <main className="mx-auto max-w-3xl px-4 py-10 sm:px-6">
        <div className="rounded-2xl border border-line bg-surface p-6 text-center shadow-card sm:p-10">
          {!d && !err && <p className="py-10 text-sm text-ink-soft" role="status">Opening your agreement…</p>}
          {err && <><XCircle className="mx-auto h-12 w-12 text-red-500" aria-hidden /><h1 className="mt-4 font-display text-xl font-semibold text-heading">{err}</h1></>}
          {d && (
            <>
              <CheckCircle2 className="mx-auto h-14 w-14 text-emerald-500" aria-hidden />
              <h1 className="mt-4 font-display text-2xl font-semibold text-heading">Your Partnership Agreement</h1>
              <p className="mt-2 text-sm text-ink-soft">{d.companyName}{d.reference ? ` · ${d.reference}` : ''} · Status: <b className="text-heading">Completed</b> (signed by both parties)</p>
              <div className="mt-6 flex flex-wrap justify-center gap-2">
                <a href={d.url} className="inline-flex items-center gap-2 rounded-xl bg-gradient-to-r from-brand to-rust px-5 py-2.5 text-sm font-semibold text-white"><Download className="h-4 w-4" />Download Signed Copy</a>
                <a href={d.previewUrl} target="_blank" rel="noreferrer noopener" className="inline-flex items-center gap-2 rounded-xl border border-line px-5 py-2.5 text-sm font-semibold text-heading"><ExternalLink className="h-4 w-4" />View Agreement</a>
              </div>
              <p className="mt-6 text-xs text-ink-mute">This private link expires. Once your partner portal is active, the agreement is also under My Partnership Documents.</p>
            </>
          )}
        </div>
      </main>
    </div>
  );
}

/** A PDF from a short-lived Storage link, shown from a local blob: URL (the page's security policy only frames 'self' / blob:). */
function PdfFrame({ url, title, className }: { url: string; title: string; className?: string }) {
  const [src, setSrc] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    let alive = true;
    let made: string | null = null;
    setSrc(null); setFailed(false);
    fetch(url)
      .then((r) => (r.ok ? r.blob() : Promise.reject(new Error(String(r.status)))))
      .then((b) => {
        if (!alive) return;
        made = URL.createObjectURL(new Blob([b], { type: 'application/pdf' }));
        setSrc(made);
      })
      .catch(() => alive && setFailed(true));
    return () => { alive = false; if (made) URL.revokeObjectURL(made); };
  }, [url]);
  if (failed) return <div className={cn(className, 'grid place-items-center p-6 text-sm text-ink-mute')}>The preview could not be shown here. Use “Open full agreement”.</div>;
  if (!src) return <div className={cn(className, 'animate-pulse bg-canvas')} aria-busy="true" />;
  return <iframe title={title} src={src} className={className} />;
}
