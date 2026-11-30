// Log Activity (0076): one application's history, read-only. Built on the server from what the CRM already
// keeps (status changes with their reason, assignments, escalations, documents, messages, import facts);
// agents only receive what concerns them. Nothing here can change or remove a history item.
import { useCallback, useEffect, useState } from 'react';
import {
  ArrowRight, ArrowUpRight, ClipboardList, FilePlus2, FileText, History, Lock, MessageSquare, PencilLine, Plus, RefreshCw, Sheet, Sparkles, UserPlus,
  type LucideIcon,
} from 'lucide-react';
import { Alert, Badge, Button, EmptyState, Modal } from './ui';
import { supabase } from '../auth/auth';
import { cn, formatDateTime } from '../lib/utils';

export interface ActivityItem {
  at: string;
  kind: 'created' | 'sheet' | 'status' | 'assignment' | 'escalation' | 'edit' | 'document' | 'message' | 'logged';
  title: string;
  from_value: string | null;
  to_value: string | null;
  actor: string | null;
  /** 0077: designation / role of whoever did it. */
  actor_role?: string | null;
  note: string | null;
  internal: boolean;
}

const icons: Record<ActivityItem['kind'], LucideIcon> = {
  logged: ClipboardList, created: FilePlus2, sheet: Sheet, status: RefreshCw, assignment: UserPlus, escalation: ArrowUpRight, edit: PencilLine, document: FileText, message: MessageSquare,
};
const tint: Record<ActivityItem['kind'], string> = {
  logged: 'bg-brand-50 text-rust dark:bg-brand-500/15',
  created: 'bg-brand-50 text-rust dark:bg-brand-500/15',
  sheet: 'bg-canvas text-ink-soft',
  status: 'bg-sky-50 text-sky-600 dark:bg-sky-500/15 dark:text-sky-300',
  assignment: 'bg-violet-50 text-violet-600 dark:bg-violet-500/15 dark:text-violet-300',
  escalation: 'bg-amber-50 text-amber-600 dark:bg-amber-500/15 dark:text-amber-300',
  edit: 'bg-canvas text-ink-soft',
  document: 'bg-emerald-50 text-emerald-600 dark:bg-emerald-500/15 dark:text-emerald-300',
  message: 'bg-canvas text-ink-soft',
};

/** Newest first; the same instant keeps the server order. */
export const sortActivity = (rows: ActivityItem[]) =>
  rows.map((r, i) => ({ r, i })).sort((a, b) => Date.parse(b.r.at) - Date.parse(a.r.at) || b.i - a.i).map((x) => x.r);

export function ApplicationActivityModal({ threadId, label, onClose, onLog }: { threadId: string | null; label: string; onClose: () => void; onLog?: () => void }) {
  const [rows, setRows] = useState<ActivityItem[] | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    if (!threadId) return;
    if (!supabase) { setRows([]); setError('The activity log needs the live database.'); return; }
    setError('');
    const { data, error: e } = await supabase.rpc('application_activity', { p_thread: threadId });
    if (e) { setRows([]); setError(/schema cache|Could not find the function/.test(e.message) ? 'Run migration 0076 to see the activity log.' : e.message || 'The activity could not be loaded.'); return; }
    setRows(sortActivity((data ?? []) as ActivityItem[]));
  }, [threadId]);

  useEffect(() => {
    setRows(null);
    void load();
  }, [load]);

  return (
    <Modal open={!!threadId} onClose={onClose} size="lg" title="Activity History" subtitle={label}
      headerActions={<>
        {onLog && <Button variant="secondary" size="sm" icon={Plus} onClick={onLog}>Log Activity</Button>}
        <Button variant="ghost" size="sm" icon={RefreshCw} onClick={() => { setRows(null); void load(); }} aria-label="Refresh activity">Refresh</Button>
      </>}>
      {error && <Alert tone="error" className="mb-4">{error}</Alert>}
      {rows === null && (
        <div className="space-y-3" aria-busy="true">
          {Array.from({ length: 5 }, (_, i) => <div key={i} className="h-14 animate-pulse rounded-xl bg-canvas" />)}
        </div>
      )}
      {rows && rows.length === 0 && !error && <EmptyState icon={History} title="No activity yet" description="Changes to this application will appear here." />}
      {rows && rows.length > 0 && (
        <>
          <p className="mb-4 flex items-center gap-1.5 text-xs text-ink-mute"><Lock className="h-3.5 w-3.5" /> Recorded automatically · read-only · newest first</p>
          <ol className="relative space-y-3 border-l-2 border-line pl-6" aria-label="Application activity">
            {rows.map((a, i) => {
              const Icon = icons[a.kind] ?? Sparkles;
              const latest = i === 0;
              return (
                <li key={`${a.at}-${i}`} className="relative">
                  <span className={cn('absolute -left-[37px] top-2 grid h-7 w-7 place-items-center rounded-full ring-4 ring-surface', tint[a.kind])}>
                    <Icon className="h-3.5 w-3.5" />
                  </span>
                  <div className={cn('rounded-xl border px-4 py-3', latest ? 'border-brand-300 bg-brand-50/50 dark:border-brand-500/40 dark:bg-brand-500/10' : 'border-line')}>
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="text-sm font-semibold text-heading">{a.title}</span>
                      {latest && <Badge tone="orange">Latest</Badge>}
                      {a.internal && <Badge tone="slate">Internal</Badge>}
                      <span className="ml-auto text-xs text-ink-mute">{a.kind === 'sheet' ? formatDateTime(a.at).replace(/,?\s*\d{1,2}:\d{2}.*$/, '') : formatDateTime(a.at)}</span>
                    </div>
                    {(a.from_value || a.to_value) && (
                      <div className="mt-1 flex flex-wrap items-center gap-1.5 text-[13px]">
                        {a.from_value && <span className="text-ink-soft line-through decoration-ink-mute/40">{a.from_value}</span>}
                        {a.from_value && a.to_value && <ArrowRight className="h-3.5 w-3.5 text-ink-mute" aria-label="to" />}
                        {a.to_value && <span className="font-medium text-heading">{a.to_value}</span>}
                      </div>
                    )}
                    {a.actor && <div className="mt-0.5 text-xs text-ink-soft">by {a.actor}{a.actor_role ? ` · ${a.actor_role}` : ''}</div>}
                    {a.note && <div className="mt-1.5 whitespace-pre-wrap break-words rounded-lg bg-canvas px-3 py-2 text-xs text-ink-soft">{a.note}</div>}
                  </div>
                </li>
              );
            })}
          </ol>
        </>
      )}
    </Modal>
  );
}
