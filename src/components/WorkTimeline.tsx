// Daily Work Report timeline: the day's recorded work in time order (my_work_timeline, 0052 / 0089). Each entry
// says WHO did it, WHEN, WHICH student / application (name, Student ID, application, university) and WHAT
// (activity, Log Activity option, status change, details, notes), with a link to the record. An employee sees
// their own work, a manager / HR / Admin the people they may view. Manual entries are labelled; voided ones struck through.
import { useCallback, useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { ArrowRight, ChevronDown, ChevronUp, ExternalLink, Loader2, PenLine, RefreshCw } from 'lucide-react';
import { Badge, Button, Card, CardHeader, EmptyState } from './ui';
import { supabase } from '../auth/auth';
import { useScoped } from '../store/store';
import { cn } from '../lib/utils';
import { studentRef, type ReportTimelineRow } from '../lib/dailyReport';

export type TimelineRow = ReportTimelineRow;

export const timeIST = (iso: string) => new Date(iso).toLocaleTimeString('en-IN', { timeZone: 'Asia/Kolkata', hour: '2-digit', minute: '2-digit', hour12: true });

/** Loads the timeline; `rev` changes (e.g. live activity updates) trigger a quiet reload. */
export function useWorkTimeline(date: string, employeeId?: string, rev?: unknown) {
  const [rows, setRows] = useState<TimelineRow[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    if (!supabase || !date) { setRows([]); return; }
    const { data, error: e } = await supabase.rpc('my_work_timeline', { p_date: date, p_emp: employeeId ?? null, p_limit: 300 });
    if (e) { setError(/my_work_timeline/.test(e.message) ? 'The activity timeline is not set up on the server yet (migration 0052).' : 'The activity timeline could not be loaded.'); setRows((r) => r ?? []); return; }
    setError(''); setRows((data ?? []) as TimelineRow[]);
  }, [date, employeeId]);
  useEffect(() => { setRows(null); }, [date, employeeId]);
  useEffect(() => { void load(); }, [load, rev]);
  return { rows, error, reload: load };
}

export function WorkTimeline({ rows, error, onRetry, title = 'Activity timeline' }: { rows: TimelineRow[] | null; error?: string; onRetry?: () => void; title?: string }) {
  const [open, setOpen] = useState(false);
  const navigate = useNavigate();
  const scoped = useScoped();
  const live = (rows ?? []).filter((r) => !r.voided);
  // Newest first: the latest work is at the top.
  const ordered = [...(rows ?? [])].sort((a, b) => b.occurred_at.localeCompare(a.occurred_at) || b.id - a.id);
  const shown = open ? ordered : ordered.slice(0, 8);
  return (
    <Card>
      <CardHeader title={title} subtitle={rows ? `${live.length} recorded ${live.length === 1 ? 'activity' : 'activities'} · newest first · times in IST` : undefined}
        action={onRetry ? <Button size="sm" variant="ghost" icon={RefreshCw} onClick={onRetry} aria-label="Refresh timeline">Refresh</Button> : undefined} />
      {error && <p className="px-5 pb-4 text-sm text-amber-700 dark:text-amber-300">{error}</p>}
      {!rows ? (
        <div className="flex items-center gap-2 px-5 pb-5 text-sm text-ink-soft" role="status"><Loader2 className="h-4 w-4 animate-spin" />Loading activities…</div>
      ) : rows.length === 0 ? (
        <EmptyState icon={PenLine} title="Nothing recorded yet" description="Work you complete in SSI GLOBAL appears here automatically as you do it." />
      ) : (
        <ol className="relative mx-5 mb-5 border-l border-line pl-5">
          {shown.map((r) => {
            const go = r.link && !r.voided ? () => navigate(`${scoped.base}/${r.link}`) : null;
            const rows2: [string, string | null | undefined][] = [
              ['Employee', r.employee_name],
              ['Student', r.student_name ? r.student_name : null],
              ['Student ID', studentRef(r.student_no)],
              ['Application', r.application_ref ?? (r.application_id && !r.student_name ? r.application_id : null)],
              ['University', r.university ? `${r.university}${r.course ? ` — ${r.course}` : ''}` : null],
              [r.record_kind && r.record_kind !== 'Student' && r.record_kind !== 'Application' ? r.record_kind : 'Record',
               r.entity_name && r.entity_name !== r.student_name ? r.entity_name : null],
              ['Activity', r.activity_option && r.activity_option !== r.label ? r.activity_option : null],
              ['Status', r.from_status || r.to_status ? `${r.from_status ?? '—'} → ${r.to_status ?? '—'}` : null],
              ['Details', r.details],
              ['Notes', r.note],
            ];
            return (
              <li key={r.id} className={cn('relative pb-4 last:pb-0', r.voided && 'opacity-50')}>
                <span className={cn('absolute -left-[27px] top-1 h-3 w-3 rounded-full border-2 border-surface', r.manual ? 'bg-amber-500' : 'bg-rust')} aria-hidden />
                <div className="flex flex-wrap items-baseline gap-x-2 gap-y-1">
                  <span className="w-[72px] shrink-0 text-xs font-semibold tabular-nums text-ink-mute">{timeIST(r.occurred_at)}</span>
                  <span className={cn('text-sm font-semibold text-heading', r.voided && 'line-through')}>{r.label}{r.quantity > 1 ? ` × ${r.quantity}` : ''}</span>
                  {r.manual && <Badge tone="amber">Manual</Badge>}
                  {r.voided && <Badge tone="slate">Removed</Badge>}
                  {go && (
                    <button type="button" onClick={go} className="ml-auto inline-flex items-center gap-1 rounded text-xs font-semibold text-rust hover:underline focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-300">
                      Open <ExternalLink className="h-3 w-3" aria-hidden />
                    </button>
                  )}
                </div>
                <dl className="ml-[80px] mt-1 grid grid-cols-[auto_1fr] gap-x-3 gap-y-0.5 text-xs">
                  {rows2.filter(([, v]) => v).map(([k, v]) => (
                    <div key={k} className="contents">
                      <dt className="text-ink-mute">{k}</dt>
                      <dd className={cn('min-w-0 break-words text-ink-soft', k === 'Student' && 'font-medium text-heading')}>
                        {k === 'Status' ? <span className="inline-flex items-center gap-1">{r.from_status ?? '—'} <ArrowRight className="h-3 w-3" /> {r.to_status ?? '—'}</span> : v}
                      </dd>
                    </div>
                  ))}
                </dl>
                {r.activity_type === 'manual_work' && <p className="ml-[80px] mt-1 text-[11px] text-ink-mute">Logged by the employee as work outside the CRM — never added to the report figures.</p>}
              </li>
            );
          })}
        </ol>
      )}
      {(rows?.length ?? 0) > 8 && (
        <div className="border-t border-line px-5 py-2.5">
          <Button size="sm" variant="ghost" icon={open ? ChevronUp : ChevronDown} onClick={() => setOpen(!open)}>{open ? 'Show less' : `Show all ${rows!.length}`}</Button>
        </div>
      )}
    </Card>
  );
}
