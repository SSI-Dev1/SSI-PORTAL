// The student-sheet filters (0081 / 0082), shared by Students and Applications so both filter the same way.
// Students shows each matching student once; Applications shows every matching application (a student with two
// matching applications appears twice). Values apply with "Apply Filters"; search applies as you type.
import type { ReactNode } from 'react';
import { Filter, RotateCcw } from 'lucide-react';
import { Button, Card, DateRangePicker, SelectMenu } from './ui';
import { MULTI, TRACKING_LABELS, splitMulti, type FilterOptions, type RecordFilters } from '../lib/appRecords';

/** Several values of one filter (sheet column); stored joined in the filter state. */
export function MultiFilter({ label, value, onChange, options }: { label: string; value?: string; onChange: (v: string) => void; options: (string | { value: string; label: string })[] }) {
  const opts = options.map((o) => (typeof o === 'string' ? { value: o, label: o } : o));
  const sel = splitMulti(value);
  return (
    <SelectMenu multiple size="sm" aria-label={label} value={sel} onChange={(v) => onChange(v.join(MULTI))} options={opts} placeholder={label} clearable
      className="min-w-[9.5rem]" triggerClassName={sel.length ? 'border-brand-300 bg-brand-50/50 font-medium text-rust dark:bg-brand-50/50' : 'font-medium'}
      renderValue={(s) => <span className={s.length ? 'truncate' : 'truncate text-ink-soft'}>{s.length === 0 ? label : s.length === 1 ? s[0].label : `${label}: ${s.length}`}</span>} />
  );
}

export function DateRange({ label, from, to, onChange }: { label: string; from?: string; to?: string; onChange: (from: string, to: string) => void }) {
  return (
    <div className="col-span-2 sm:col-span-1"><DateRangePicker className="w-full" aria-label={`${label} range`} placeholder={label} from={from ?? ''} to={to ?? ''}
      onChange={(r) => onChange(r.from, r.to)} /></div>
  );
}

export interface FilterState {
  draft: RecordFilters; set: (k: keyof RecordFilters, v: string) => void; apply: () => void; reset: () => void; dirty: boolean;
}

/** `extra`: page-specific filters placed before the buttons (Applications: status, priority, search). */
export function RecordFilterPanel({ fl, opts, agents, extra }: {
  fl: FilterState; opts: FilterOptions | null; agents: { value: string; label: string }[] | null; extra?: ReactNode;
}) {
  return (
    <Card className="mb-5 p-4">
      <div className="grid grid-cols-2 gap-2.5 sm:gap-3 lg:grid-cols-4">
        <MultiFilter label="All countries" value={fl.draft.country} onChange={(v) => fl.set('country', v)} options={opts?.countries ?? []} />
        <MultiFilter label="All intakes" value={fl.draft.student_intake} onChange={(v) => fl.set('student_intake', v)} options={opts?.student_intakes ?? []} />
        <DateRange label="Application receive date" from={fl.draft.recv_from} to={fl.draft.recv_to} onChange={(a, b) => { fl.set('recv_from', a); fl.set('recv_to', b); }} />
        <DateRange label="Application submitted date" from={fl.draft.sub_from} to={fl.draft.sub_to} onChange={(a, b) => { fl.set('sub_from', a); fl.set('sub_to', b); }} />
        {agents && <MultiFilter label="Agent name" value={fl.draft.partner} onChange={(v) => fl.set('partner', v)} options={agents} />}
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
        {extra}
        <div className="col-span-2 flex items-center gap-2 lg:justify-end">
          <Button icon={Filter} onClick={fl.apply} variant={fl.dirty ? 'primary' : 'secondary'}>Apply Filters</Button>
          <Button variant="ghost" icon={RotateCcw} onClick={fl.reset}>Reset</Button>
        </div>
      </div>
      <p className="mt-2 text-[11px] text-ink-mute">Receive dates are kept for applications added from now on; submission and offer dates come from the sheet and are recorded automatically when an application is marked Submitted or an offer is recorded.</p>
    </Card>
  );
}
