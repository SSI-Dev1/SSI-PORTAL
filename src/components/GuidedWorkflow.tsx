// Guided application workflow (0082): one stage at a time, each opening only when the one before is done.
// 1 Submitted / Not Submitted → 2 On Hold / Pending / Offer Waiting → 3 Offer decision → 4 Fee payment → 5 Visa status
// (→ Visa Rejected: Resubmission or Refund). Hold, Dropped, intake and university changes are available at any stage.
// Prompts (follow-up date, documents, reason) and the order are checked again on the server; Current Status is set by
// the system and shown read-only here.
import { useState, type ReactNode } from 'react';
import { CalendarClock, CheckCircle2, Lock, PauseCircle, RefreshCw, XCircle } from 'lucide-react';
import { Alert, Badge, Button, DatePicker, Field, Input, Modal, SelectMenu, Textarea } from './ui';
import { useToast } from './feedback';
import { supabase } from '../auth/auth';
import { serverMessage, companyDate } from '../data/hr';
import { cn } from '../lib/utils';
import { TRACKING_LABELS, setTracking, useAppRecord, type AppRecord, type FilterOptions } from '../lib/appRecords';
import { PriorityBadge } from './RecordsUI';

type Action = 'submitted' | 'status' | 'offer' | 'fee' | 'visa' | 'refund' | 'hold' | 'drop' | 'intake' | 'university' | 'follow_up';
interface Prompt { action: Action; value: string | null; title: string; docs?: boolean; followUp?: 'required' | 'optional'; reason?: 'required' | 'optional'; text?: string }

const VISA: [string, string][] = [['cas_waiting', 'CAS Waiting'], ['acceptance_waiting', 'Acceptance Waiting'], ['cas_processing', 'CAS Processing'],
  ['cas_received', 'CAS Received'], ['processing', 'Visa Processing'], ['submitted', 'Visa Submitted'], ['received', 'Visa Received'], ['rejected', 'Visa Rejected']];

async function workflow(record: string, p: { action: Action; value?: string | null; note?: string; followUp?: string; documents?: string }) {
  if (!supabase) return { ok: false as const, error: 'Not configured' };
  const { error } = await supabase.rpc('set_application_workflow', {
    p_record: record, p_action: p.action, p_value: p.value ?? null, p_note: p.note?.trim() || null, p_follow_up: p.followUp || null, p_documents: p.documents?.trim() || null,
  });
  return error ? { ok: false as const, error: serverMessage(error) } : { ok: true as const };
}

function Step({ n, title, done, locked, children }: { n: number; title: string; done?: string | null; locked?: string | false; children?: ReactNode }) {
  return (
    <li className={cn('rounded-xl border p-4', locked ? 'border-dashed border-line opacity-70' : done ? 'border-line' : 'border-brand-300 bg-brand-50/30 dark:border-brand-500/40 dark:bg-brand-500/5')}>
      <div className="flex flex-wrap items-center gap-2">
        <span className={cn('grid h-6 w-6 place-items-center rounded-full text-xs font-bold', done ? 'bg-emerald-500 text-white' : locked ? 'bg-canvas text-ink-mute' : 'bg-rust text-white')}>
          {done ? <CheckCircle2 className="h-3.5 w-3.5" /> : locked ? <Lock className="h-3 w-3" /> : n}
        </span>
        <span className="text-sm font-semibold text-heading">{title}</span>
        {done && <Badge tone="green">{done}</Badge>}
      </div>
      {locked ? <p className="mt-2 text-xs text-ink-mute">{locked}</p> : children && <div className="mt-3">{children}</div>}
    </li>
  );
}

function Choices({ items, current, onPick, disabled }: { items: [string, string][]; current?: string | null; onPick: (v: string) => void; disabled?: boolean }) {
  return (
    <div className="flex flex-wrap gap-2">
      {items.map(([v, label]) => (
        <Button key={v} size="sm" variant={current === v ? 'primary' : 'secondary'} disabled={disabled} onClick={() => onPick(v)}>{label}</Button>
      ))}
    </div>
  );
}

export function GuidedWorkflow({ recordId, initial, opts, editable, onSaved }: { recordId: string; initial?: AppRecord; opts: FilterOptions | null; editable: boolean; onSaved?: () => void }) {
  const toast = useToast();
  const live = useAppRecord(recordId);
  const rec = live.rec ?? (supabase ? null : initial ?? null);
  const reload = live.reload;
  const [prompt, setPrompt] = useState<Prompt | null>(null);
  const [busy, setBusy] = useState(false);
  if (!rec) return <p className="text-sm text-ink-soft" role="status">Loading…</p>;

  const answered = rec.submitted || !!rec.submitted_answer;
  const submitted = !!rec.submitted;
  const hasOffer = rec.offer === 'conditional' || rec.offer === 'unconditional';
  const deposit = rec.fee === 'initial_paid' || rec.fee === 'full_paid';
  const closed = rec.stage === 'dropped';

  const run = async (p: { action: Action; value?: string | null; note?: string; followUp?: string; documents?: string }) => {
    setBusy(true);
    const r = await workflow(recordId, p);
    setBusy(false);
    if (!r.ok) { toast.error('Not saved', r.error); return false; }
    toast.success('Updated');
    setPrompt(null);
    void reload(); onSaved?.();
    return true;
  };
  const pick = (pr: Prompt) => (pr.docs || pr.followUp === 'required' || pr.reason === 'required' || pr.text ? setPrompt(pr) : void run({ action: pr.action, value: pr.value }));

  const stage2 = rec.stage === 'on_hold' ? 'on_hold' : rec.stage === 'pending' && answered ? 'pending' : rec.offer ? 'offer_waiting' : null;
  const s2label = stage2 === 'on_hold' ? 'On Hold' : stage2 === 'pending' ? 'Pending' : stage2 === 'offer_waiting' ? (rec.offer === 'waiting' ? 'Offer Waiting' : 'Offer stage') : null;

  return (
    <div className="space-y-4">
      {/* Status line: automatic Current Status, deferred badge, follow-up */}
      <div className="flex flex-wrap items-center gap-2 rounded-xl bg-canvas/60 px-3 py-2 text-sm">
        <span className="text-ink-soft">Current Status</span>
        <Badge tone="navy">{rec.current_status ? TRACKING_LABELS.current[rec.current_status] ?? rec.current_status : 'Not recorded'}</Badge>
        <span className="text-[11px] text-ink-mute">set automatically</span>
        {rec.deferred && <Badge tone="violet">Deferred</Badge>}
        {closed && <Badge tone="red">Dropped</Badge>}
        {rec.follow_up_on && <span className="ml-auto inline-flex items-center gap-1 text-xs text-ink-soft"><CalendarClock className="h-3.5 w-3.5" />Follow-up {new Date(`${rec.follow_up_on}T00:00:00`).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' })}</span>}
      </div>

      {editable && (
        <div className="flex flex-wrap items-center gap-2">
          <span className="text-xs font-semibold uppercase tracking-wider text-ink-mute">Case actions</span>
          <Button size="sm" variant="secondary" icon={PauseCircle} disabled={busy || closed} onClick={() => setPrompt({ action: 'hold', value: null, title: 'Hold Student', followUp: 'required', reason: 'optional' })}>Hold Student</Button>
          <Button size="sm" variant="danger" icon={XCircle} disabled={busy || closed} onClick={() => setPrompt({ action: 'drop', value: null, title: 'Dropped Case', reason: 'required' })}>Dropped Case</Button>
          <Button size="sm" variant="ghost" icon={RefreshCw} disabled={busy} onClick={() => setPrompt({ action: 'intake', value: null, title: 'Change intake (deferral)', text: rec.intake ?? '', reason: 'optional' })}>Change intake</Button>
          <Button size="sm" variant="ghost" disabled={busy} onClick={() => setPrompt({ action: 'university', value: null, title: 'Change university', text: rec.university ?? '', reason: 'optional' })}>Change university</Button>
          <Button size="sm" variant="ghost" icon={CalendarClock} disabled={busy} onClick={() => setPrompt({ action: 'follow_up', value: null, title: 'Follow-up date', followUp: 'required', reason: 'optional' })}>Follow-up</Button>
        </div>
      )}

      <ol className="space-y-3">
        <Step n={1} title="Application Received → Submitted?" done={answered ? (submitted ? 'Submitted' : 'Not Submitted') : null}>
          {editable && <Choices disabled={busy || closed} current={answered ? (submitted ? 'yes' : 'no') : null}
            items={[['yes', 'Submitted'], ['no', 'Not Submitted']]} onPick={(v) => void run({ action: 'submitted', value: v })} />}
        </Step>

        <Step n={2} title="Pre-offer processing" done={s2label} locked={!answered && 'Choose Submitted or Not Submitted first.'}>
          {editable && <Choices disabled={busy || closed} current={stage2}
            items={[['on_hold', 'On Hold'], ['pending', 'Pending'], ...(submitted ? [['offer_waiting', 'Offer Waiting'] as [string, string]] : [])]}
            onPick={(v) => pick(v === 'on_hold' ? { action: 'status', value: v, title: 'On Hold', followUp: 'required', reason: 'optional' }
              : v === 'pending' ? { action: 'status', value: v, title: 'Pending documents', docs: true, followUp: 'required' }
              : { action: 'status', value: v, title: 'Offer Waiting' })} />}
          {rec.pending_documents && stage2 === 'pending' && <p className="mt-2 text-xs text-ink-soft">Pending documents: {rec.pending_documents}</p>}
          {!submitted && answered && <p className="mt-2 text-xs text-ink-mute">Offer Waiting opens once the application is submitted.</p>}
        </Step>

        <Step n={3} title="Offer decision" done={rec.offer && rec.offer !== 'waiting' ? TRACKING_LABELS.offer[rec.offer] : null}
          locked={!rec.offer && 'Opens after Offer Waiting.'}>
          {editable && <Choices disabled={busy || closed} current={rec.offer}
            items={[['conditional', 'COL (Conditional Offer)'], ['unconditional', 'UCOL (Unconditional Offer)'], ['rejected', 'Offer Rejected / Ineligible']]}
            onPick={(v) => pick(v === 'conditional' ? { action: 'offer', value: v, title: 'COL — pending documents', docs: true, followUp: 'required' }
              : v === 'rejected' ? { action: 'offer', value: v, title: 'Offer Rejected / Ineligible', reason: 'required' }
              : { action: 'offer', value: v, title: 'UCOL' })} />}
          {rec.offer === 'conditional' && rec.pending_documents && <p className="mt-2 text-xs text-ink-soft">Conditions / pending documents: {rec.pending_documents}</p>}
        </Step>

        <Step n={4} title="Fee payment" done={rec.fee ? TRACKING_LABELS.fee[rec.fee] : null} locked={!hasOffer && 'Opens after a COL or UCOL.'}>
          {editable && <Choices disabled={busy || closed} current={rec.fee === 'full_paid' ? 'initial_paid' : rec.fee}
            items={[['not_paid', 'Not Paid'], ['initial_paid', 'Deposit Paid']]} onPick={(v) => void run({ action: 'fee', value: v })} />}
        </Step>

        <Step n={5} title="Visa status" done={rec.visa ? TRACKING_LABELS.visa[rec.visa] : null} locked={!deposit && 'Opens once the deposit is paid.'}>
          {editable && (
            <SelectMenu size="sm" aria-label="Visa status" value={rec.visa === 'resubmission' ? 'rejected' : rec.visa ?? ''} disabled={busy || closed}
              options={VISA.map(([value, label]) => ({ value, label }))} placeholder="Choose the visa status"
              onChange={(v) => v && v !== rec.visa && void run({ action: 'visa', value: v })} />
          )}
          {(rec.visa === 'rejected' || rec.visa === 'resubmission') && editable && (
            <div className="mt-3 space-y-2 rounded-lg border border-line p-3">
              <div className="text-xs font-semibold text-heading">Visa rejected — next step</div>
              <div className="flex flex-wrap gap-2">
                <Button size="sm" variant={rec.visa === 'resubmission' ? 'primary' : 'secondary'} disabled={busy} onClick={() => void run({ action: 'visa', value: 'resubmission' })}>Resubmission</Button>
                {rec.visa === 'rejected' && <>
                  <span className="self-center text-xs text-ink-soft">Refund completed?</span>
                  <Button size="sm" variant={rec.refund_status === 'completed' ? 'primary' : 'secondary'} disabled={busy} onClick={() => void run({ action: 'refund', value: 'yes' })}>Yes</Button>
                  <Button size="sm" variant={rec.refund_status === 'pending' ? 'primary' : 'secondary'} disabled={busy}
                    onClick={() => setPrompt({ action: 'refund', value: 'no', title: 'Refund not completed — follow-up', followUp: 'required', reason: 'optional' })}>No</Button>
                </>}
              </div>
              {rec.refund_status === 'completed' && <Badge tone="green">Refund Completed</Badge>}
            </div>
          )}
        </Step>
      </ol>

      {editable && (
        <div className="flex items-center gap-2 text-sm">
          <span className="text-ink-soft">Priority</span>
          <SelectMenu size="sm" aria-label="Priority" value={rec.priority ?? ''} clearable placeholder="Not set"
            options={(opts?.priorities ?? []).filter((p) => p.active || p.code === rec.priority).map((p) => ({ value: p.code, label: p.label }))}
            onChange={async (v) => { const r = await setTracking(recordId, 'priority', v || null); if (!r.ok) toast.error('Not saved', r.error); else { void reload(); onSaved?.(); } }} />
        </div>
      )}
      {!editable && <div className="text-sm"><span className="mr-2 text-ink-soft">Priority</span><PriorityBadge opts={opts} code={rec.priority} /></div>}

      {prompt && <StepPrompt prompt={prompt} busy={busy} onClose={() => setPrompt(null)}
        onSubmit={(x) => void run({ action: prompt.action, value: prompt.text !== undefined ? x.text : prompt.value, note: x.note, followUp: x.followUp, documents: x.docs })} />}
    </div>
  );
}

function StepPrompt({ prompt, busy, onClose, onSubmit }: { prompt: Prompt; busy: boolean; onClose: () => void; onSubmit: (x: { note: string; followUp: string; docs: string; text: string }) => void }) {
  const [note, setNote] = useState('');
  const [followUp, setFollowUp] = useState('');
  const [docs, setDocs] = useState('');
  const [text, setText] = useState(prompt.text ?? '');
  const valid = (!prompt.docs || docs.trim().length > 0) && (prompt.followUp !== 'required' || !!followUp)
    && (prompt.reason !== 'required' || note.trim().length >= 5) && (prompt.text === undefined || (text.trim().length > 0 && text.trim() !== (prompt.text ?? '').trim()));
  return (
    <Modal open onClose={onClose} size="sm" title={prompt.title}
      footer={<><Button variant="ghost" onClick={onClose}>Cancel</Button><Button loading={busy} disabled={!valid || busy} onClick={() => onSubmit({ note, followUp, docs, text })}>Save</Button></>}>
      <div className="space-y-3">
        {prompt.text !== undefined && <Field label={prompt.action === 'intake' ? 'New intake' : 'New university'} required
          hint={prompt.action === 'intake' ? 'Marks the application Deferred (kept for filtering). A rejected visa goes back to Visa Processing.' : 'A rejected visa goes back to Visa Processing.'}>
          <Input value={text} onChange={(e) => setText(e.target.value)} placeholder={prompt.action === 'intake' ? 'e.g. Sep 2027' : 'University name'} autoFocus /></Field>}
        {prompt.docs && <Field label="Pending documents" required><Textarea rows={2} maxLength={1000} value={docs} onChange={(e) => setDocs(e.target.value)} placeholder="e.g. Final transcript, IELTS" autoFocus /></Field>}
        {prompt.followUp && <Field label="Follow-up date" required={prompt.followUp === 'required'}><DatePicker value={followUp} onChange={(v) => setFollowUp(v ?? '')} min={companyDate(new Date())} /></Field>}
        {prompt.reason && <Field label={prompt.reason === 'required' ? 'Reason' : 'Note (optional)'} required={prompt.reason === 'required'}>
          <Textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} /></Field>}
      </div>
      {prompt.reason === 'required' && note.trim().length > 0 && note.trim().length < 5 && <Alert tone="warning" className="mt-2">Give a little more detail.</Alert>}
    </Modal>
  );
}
