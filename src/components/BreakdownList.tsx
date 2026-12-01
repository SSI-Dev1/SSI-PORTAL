// The applications behind one status figure (Students page breakdown cards, 0083): same filters as the page plus the
// chosen status. Each row opens the student.
import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { Alert, Avatar, Button, EmptyState, Modal } from './ui';
import { FileStack } from 'lucide-react';
import { TrackingBadge } from './RecordsUI';
import { fetchRecordsPage, studentNo, type AppRecord, type RecordFilters } from '../lib/appRecords';

const PAGE = 25;

export function BreakdownList({ title, filters, base, onClose }: { title: string | null; filters: RecordFilters; base: string; onClose: () => void }) {
  const navigate = useNavigate();
  const [rows, setRows] = useState<AppRecord[] | null>(null);
  const [total, setTotal] = useState(0);
  const [students, setStudents] = useState(0);
  const [page, setPage] = useState(0);
  const [error, setError] = useState('');
  const key = JSON.stringify(filters);
  useEffect(() => { setPage(0); }, [key]);
  useEffect(() => {
    if (!title) return;
    let alive = true;
    setRows(null); setError('');
    void fetchRecordsPage(JSON.parse(key) as RecordFilters, page * PAGE, PAGE).then((r) => {
      if (!alive) return;
      if (!r.ok) { setRows([]); setError(r.error); return; }
      setRows(r.data.rows); setTotal(r.data.total); setStudents(r.data.students);
    });
    return () => { alive = false; };
  }, [title, key, page]);
  const pages = Math.max(1, Math.ceil(total / PAGE));
  return (
    <Modal open={!!title} onClose={onClose} size="lg" title={title ?? ''}
      subtitle={rows ? `${total.toLocaleString()} application${total === 1 ? '' : 's'} · ${students.toLocaleString()} student${students === 1 ? '' : 's'} · with the page filters` : undefined}
      footer={<>
        {pages > 1 && <span className="mr-auto flex items-center gap-2 text-xs text-ink-soft">
          <Button size="sm" variant="ghost" disabled={page === 0} onClick={() => setPage(page - 1)}>Previous</Button>{page + 1} / {pages}
          <Button size="sm" variant="ghost" disabled={page + 1 >= pages} onClick={() => setPage(page + 1)}>Next</Button></span>}
        <Button variant="secondary" onClick={onClose}>Close</Button>
      </>}>
      {error && <Alert tone="error" className="mb-3">{error}</Alert>}
      {rows === null ? <div className="space-y-2" aria-busy="true">{Array.from({ length: 5 }, (_, i) => <div key={i} className="h-12 animate-pulse rounded-xl bg-canvas" />)}</div>
        : rows.length === 0 ? <EmptyState icon={FileStack} title="No applications" description="Nothing matches this status with the current filters." />
        : (
          <ul className="divide-y divide-line rounded-xl border border-line">
            {rows.map((r) => (
              <li key={r.record_id}>
                <button type="button" onClick={() => { onClose(); navigate(`${base}/students/${r.student_id}#applications`); }}
                  className="flex w-full items-center gap-3 px-4 py-3 text-left transition hover:bg-brand-50/30">
                  <Avatar name={r.student_name} size={30} />
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-sm font-semibold text-heading">{r.student_name} <span className="font-normal text-ink-mute">· {studentNo(r.student_no)}</span></span>
                    <span className="block truncate text-xs text-ink-soft">{r.university ?? '—'}{r.programme ? ` · ${r.programme}` : ''}{r.intake ? ` · ${r.intake}` : ''}</span>
                  </span>
                  <span className="hidden shrink-0 flex-col items-end gap-1 sm:flex">
                    <TrackingBadge kind="stage" code={r.stage} />
                    {r.offer && <TrackingBadge kind="offer" code={r.offer} />}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        )}
    </Modal>
  );
}
