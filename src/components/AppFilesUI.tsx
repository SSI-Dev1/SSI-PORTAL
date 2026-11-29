// Application documents (0071): the optional-document picker used by Add Student, Add Application, the
// chat and escalations, the attachment card and the per-application document list.
import { useRef, useState } from 'react';
import { Download, Eye, FileText, FileUp, Lock, X } from 'lucide-react';
import { Badge, Input, Select } from './ui';
import { useToast } from './feedback';
import { DOC_TYPES } from '../data/types';
import { cn, fileSize } from '../lib/utils';
import { prepareUpload } from '../lib/files';
import { ROLE_LABEL } from '../auth/roles';
import type { UserRole } from '../data/types';
import { SOURCE_LABEL, openApplicationFile, useApplicationFiles, type AppFile, type PendingFile } from '../lib/appFiles';

export const DOCUMENT_TYPES = [...DOC_TYPES, 'Other'] as const;

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });

/** Optional documents: drop or browse files, then give each a type, a name and (optionally) a description. */
export function OptionalDocumentsPicker({ value, onChange, max = 10, hint, compact }: {
  value: PendingFile[]; onChange: (v: PendingFile[]) => void; max?: number; hint?: string; compact?: boolean;
}) {
  const input = useRef<HTMLInputElement>(null);
  const [error, setError] = useState('');
  const [drag, setDrag] = useState(false);
  const add = async (list: FileList | null) => {
    if (!list) return;
    const next: PendingFile[] = [];
    for (const f of Array.from(list)) {
      try { await prepareUpload(f); } catch (e) { setError((e as Error).message); return; }
      next.push({ key: crypto.randomUUID(), file: f, docType: 'Other', docName: f.name.replace(/\.[^.]+$/, ''), description: '' });
    }
    setError('');
    onChange([...value, ...next].slice(0, max));
  };
  const set = (key: string, patch: Partial<PendingFile>) => onChange(value.map((p) => (p.key === key ? { ...p, ...patch } : p)));
  return (
    <div>
      <button type="button" onClick={() => input.current?.click()}
        onDragOver={(e) => { e.preventDefault(); setDrag(true); }} onDragLeave={() => setDrag(false)}
        onDrop={(e) => { e.preventDefault(); setDrag(false); void add(e.dataTransfer.files); }}
        className={cn('flex w-full items-center justify-center gap-3 rounded-2xl border-2 border-dashed px-4 text-left transition', compact ? 'py-3' : 'py-5',
          drag ? 'border-rust bg-brand-50' : 'border-line bg-canvas/50 hover:border-brand-300 hover:bg-brand-50/40')}>
        <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-surface text-rust shadow-card"><FileUp className="h-4 w-4" /></span>
        <span>
          <span className="block text-sm font-semibold text-heading">Add documents (optional)</span>
          <span className="block text-xs text-ink-mute">{hint ?? 'PDF, Word, JPG or PNG · up to 10 MB each'}</span>
        </span>
      </button>
      <input ref={input} type="file" multiple hidden accept=".pdf,.doc,.docx,.jpg,.jpeg,.png" onChange={(e) => { void add(e.target.files); e.target.value = ''; }} />
      {error && <p className="mt-2 text-sm font-medium text-red-600" role="alert">{error}</p>}
      {value.length > 0 && (
        <ul className="mt-3 space-y-2">
          {value.map((p) => (
            <li key={p.key} className="rounded-xl border border-line p-3">
              <div className="mb-2 flex items-center gap-2">
                <FileText className="h-4 w-4 shrink-0 text-rust" />
                <span className="min-w-0 flex-1 truncate text-sm font-medium text-heading">{p.file.name}</span>
                <span className="text-xs text-ink-mute">{fileSize(p.file.size)}</span>
                <button type="button" aria-label={`Remove ${p.file.name}`} onClick={() => onChange(value.filter((x) => x.key !== p.key))}
                  className="rounded-md p-1 text-ink-mute hover:bg-canvas hover:text-red-600"><X className="h-4 w-4" /></button>
              </div>
              <div className="grid gap-2 sm:grid-cols-2">
                <Select aria-label="Document type" value={p.docType} onChange={(e) => {
                  const t = e.target.value;
                  set(p.key, { docType: t, docName: !p.docName || p.docName === p.docType || p.docName === p.file.name.replace(/\.[^.]+$/, '') ? t : p.docName });
                }}>
                  {DOCUMENT_TYPES.map((t) => <option key={t}>{t}</option>)}
                </Select>
                <Input aria-label="Document name" value={p.docName} maxLength={200} placeholder="Document name" onChange={(e) => set(p.key, { docName: e.target.value })} />
                <div className="sm:col-span-2">
                  <Input aria-label="Description (optional)" value={p.description} maxLength={1000} placeholder="Description or message (optional)"
                    onChange={(e) => set(p.key, { description: e.target.value })} />
                </div>
              </div>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

/** One document, with everything the spec asks to show: name, type, who uploaded it, when, student and application. */
export function AttachmentCard({ file, studentName, appRef, className }: { file: AppFile; studentName?: string | null; appRef?: string | null; className?: string }) {
  const toast = useToast();
  const open = (download: boolean) => openApplicationFile(file, download).catch((e) => toast.error('Not available', (e as Error).message));
  return (
    <div className={cn('rounded-xl border border-line bg-surface p-3 text-left text-heading', className)}>
      <div className="flex items-start gap-3">
        <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-brand-50 text-rust dark:bg-brand-500/10"><FileText className="h-4 w-4" /></span>
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-1.5">
            <span className="truncate text-sm font-semibold">{file.doc_name}</span>
            {file.internal && <Badge tone="violet"><Lock className="mr-0.5 inline h-3 w-3" />Staff only</Badge>}
          </div>
          <dl className="mt-1 grid gap-x-3 gap-y-0.5 text-[11.5px] text-ink-soft sm:grid-cols-2">
            <div><dt className="inline text-ink-mute">Type: </dt><dd className="inline">{file.doc_type}</dd></div>
            <div><dt className="inline text-ink-mute">Uploaded by: </dt><dd className="inline">{file.uploader_name} · {ROLE_LABEL[file.uploader_role as UserRole] ?? file.uploader_role}{file.uploader_org !== 'SSI GLOBAL' ? ` · ${file.uploader_org}` : ''}</dd></div>
            <div><dt className="inline text-ink-mute">Date and time: </dt><dd className="inline"><time dateTime={file.created_at}>{when(file.created_at)}</time></dd></div>
            {studentName && <div><dt className="inline text-ink-mute">Student: </dt><dd className="inline">{studentName}</dd></div>}
            {appRef && <div><dt className="inline text-ink-mute">Application: </dt><dd className="inline">{appRef}</dd></div>}
            <div><dt className="inline text-ink-mute">File: </dt><dd className="inline">{file.file_name} · {fileSize(file.size)}</dd></div>
          </dl>
          {file.description && <p className="mt-1.5 whitespace-pre-wrap break-words text-xs text-ink-soft [overflow-wrap:anywhere]">{file.description}</p>}
        </div>
      </div>
      <div className="mt-2 flex justify-end gap-1">
        <button type="button" onClick={() => void open(false)} className="inline-flex items-center gap-1 rounded-lg px-2 py-1 text-xs font-semibold text-rust hover:bg-brand-50 dark:hover:bg-brand-500/10"><Eye className="h-3.5 w-3.5" />Open</button>
        <button type="button" onClick={() => void open(true)} className="inline-flex items-center gap-1 rounded-lg px-2 py-1 text-xs font-semibold text-rust hover:bg-brand-50 dark:hover:bg-brand-500/10"><Download className="h-3.5 w-3.5" />Download</button>
      </div>
    </div>
  );
}

/** All documents of one application (never another application's), newest first. */
export function ApplicationDocuments({ applicationId, studentName, appRef, action }: { applicationId: string; studentName?: string | null; appRef?: string | null; action?: React.ReactNode }) {
  const { rows } = useApplicationFiles({ applicationId });
  return (
    <section className="rounded-2xl border border-line p-5">
      <div className="mb-3 flex items-center justify-between gap-2">
        <h4 className="font-display text-sm font-semibold text-heading">Application documents {rows && rows.length > 0 && <span className="text-ink-mute">({rows.length})</span>}</h4>
        {action}
      </div>
      {rows === null ? <p className="text-sm text-ink-mute" role="status">Loading…</p>
        : rows.length === 0 ? <p className="text-sm text-ink-mute">No documents for this application yet. Share one in Messages.</p>
        : <div className="grid gap-2 md:grid-cols-2">{rows.map((f) => (
            <div key={f.id}>
              <AttachmentCard file={f} studentName={studentName} appRef={appRef} />
              <p className="mt-0.5 px-1 text-[10.5px] text-ink-mute">{SOURCE_LABEL[f.source]}</p>
            </div>
          ))}</div>}
    </section>
  );
}
