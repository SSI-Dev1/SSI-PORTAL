// Application documents (0071): files that belong to one application, in the private "application-files"
// bucket. Upload = record (server checks access and makes the path) → file → confirm. Opening a file uses a
// short signed link the server only gives to people allowed to see it (internal files: staff only).
import { useCallback, useEffect, useState } from 'react';
import { supabase } from '../auth/auth';
import { prepareUpload } from './files';

export const APP_FILES_BUCKET = 'application-files';

export interface AppFile {
  id: string;
  application_id: string | null;
  assessment_id?: string | null;
  /** 0076: an imported (spreadsheet) application. */
  preference_id?: string | null;
  student_id: string | null;
  doc_name: string;
  doc_type: string;
  description: string | null;
  file_name: string;
  size: number;
  mime: string;
  storage_path: string;
  internal: boolean;
  source: 'message' | 'application_form' | 'escalation' | 'assessment';
  uploader_name: string;
  uploader_role: string;
  uploader_org: string;
  created_at: string;
}
export const FILE_COLUMNS = 'id, application_id, assessment_id, preference_id, student_id, doc_name, doc_type, description, file_name, size, mime, storage_path, internal, source, uploader_name, uploader_role, uploader_org, created_at';

/** A file chosen in a form, with the name / type the user gives it. */
export interface PendingFile {
  key: string;
  file: File;
  docType: string;
  docName: string;
  description: string;
}

const message = (e: { message?: string } | null | undefined) => {
  const m = e?.message ?? '';
  if (m.includes('FILE_DENIED')) return 'You do not have access to this application.';
  if (m.includes('FILE_RATE_LIMIT')) return 'Too many uploads at once. Wait a moment and retry.';
  if (/schema cache|does not exist|Could not find the function/.test(m)) return 'Run migration 0071 to share documents.';
  return m || 'The document could not be uploaded.';
};

/** Uploads one document for an application. Safe to retry with the same requestId (no duplicate record). */
export async function uploadApplicationFile(applicationId: string, p: PendingFile, opts: { internal?: boolean; source: AppFile['source']; requestId?: string; taskId?: string }) {
  if (!supabase) throw new Error('Not configured');
  const prepared = await prepareUpload(p.file);
  const { data, error } = await supabase.rpc('create_application_file', {
    p_application: applicationId, p_doc_name: p.docName.trim() || p.docType, p_doc_type: p.docType, p_description: p.description.trim() || null,
    p_file_name: prepared.safeName, p_size: p.file.size, p_mime: prepared.mime, p_internal: !!opts.internal, p_source: opts.source,
    p_request: opts.requestId ?? p.key, p_task: opts.taskId ?? null,
  });
  if (error) throw new Error(message(error));
  const rec = data as { id: string; path: string; uploaded: boolean };
  if (!rec.uploaded) {
    const up = await supabase.storage.from(APP_FILES_BUCKET).upload(rec.path, p.file, { contentType: prepared.mime, upsert: false });
    // A retry after a lost response: the file may already be there.
    if (up.error && !/exists|Duplicate/i.test(up.error.message)) throw new Error('The file was rejected by the server.');
    const fin = await supabase.rpc('finish_application_file', { p_id: rec.id });
    if (fin.error) throw new Error(message(fin.error));
  }
  return rec.id;
}

/** A document sent in an imported application's conversation (thread id 'p:<id>', 0076). Same upload steps. */
export async function uploadThreadFile(threadId: string, p: PendingFile, internal: boolean) {
  if (!supabase) throw new Error('Not configured');
  const prepared = await prepareUpload(p.file);
  const { data, error } = await supabase.rpc('create_thread_file', {
    p_thread: threadId, p_doc_name: p.docName.trim() || p.docType, p_doc_type: p.docType, p_description: p.description.trim() || null,
    p_file_name: prepared.safeName, p_size: p.file.size, p_mime: prepared.mime, p_internal: internal, p_request: p.key,
  });
  if (error) throw new Error(message(error));
  const rec = data as { id: string; path: string; uploaded: boolean };
  if (!rec.uploaded) {
    const up = await supabase.storage.from(APP_FILES_BUCKET).upload(rec.path, p.file, { contentType: prepared.mime, upsert: false });
    if (up.error && !/exists|Duplicate/i.test(up.error.message)) throw new Error('The file was rejected by the server.');
    const fin = await supabase.rpc('finish_application_file', { p_id: rec.id });
    if (fin.error) throw new Error(message(fin.error));
  }
  return rec.id;
}

export async function openApplicationFile(f: Pick<AppFile, 'storage_path' | 'file_name'>, download = false) {
  if (!supabase) return;
  const { data, error } = await supabase.storage.from(APP_FILES_BUCKET).createSignedUrl(f.storage_path, 60, download ? { download: f.file_name } : undefined);
  if (error || !data) throw new Error('You do not have access to this document.');
  window.open(data.signedUrl, '_blank', 'noopener');
}

/** Documents of one application or of all applications of a student (whatever this user may see). */
export function useApplicationFiles(ref: { applicationId?: string; studentId?: string; assessmentId?: string }) {
  const [rows, setRows] = useState<AppFile[] | null>(null);
  const key = ref.applicationId ?? ref.assessmentId ?? ref.studentId ?? '';
  const col = ref.applicationId ? 'application_id' : ref.assessmentId ? 'assessment_id' : 'student_id';
  const load = useCallback(async () => {
    if (!supabase || !key) { setRows([]); return; }
    const { data, error } = await supabase.from('application_files').select(FILE_COLUMNS).eq(col, key).eq('uploaded', true).order('created_at', { ascending: false }).limit(200);
    setRows(error ? [] : ((data ?? []) as AppFile[]));
  }, [key, col]);
  useEffect(() => { void load(); }, [load]);
  useEffect(() => {
    if (!supabase || !key) return;
    const sb = supabase;
    const ch = sb.channel(`app-files-${key}-${Math.random().toString(36).slice(2, 7)}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'application_files', filter: `${col}=eq.${key}` }, () => void load()).subscribe();
    return () => { void sb.removeChannel(ch); };
  }, [key, col, load]);
  return { rows, reload: load };
}

export const SOURCE_LABEL: Record<AppFile['source'], string> = {
  message: 'Shared in messages', application_form: 'Added with the application', escalation: 'Escalation document', assessment: 'From the profile assessment',
};

/** Uploads one document for a Profile Assessment (0074); it becomes the application's document after the move. */
export async function uploadAssessmentFile(assessmentId: string, p: PendingFile) {
  if (!supabase) throw new Error('Not configured');
  const prepared = await prepareUpload(p.file);
  const { data, error } = await supabase.rpc('create_assessment_file', {
    p_assessment: assessmentId, p_doc_name: p.docName.trim() || p.docType, p_doc_type: p.docType, p_description: p.description.trim() || null,
    p_file_name: prepared.safeName, p_size: p.file.size, p_mime: prepared.mime, p_request: p.key,
  });
  if (error) throw new Error(message(error));
  const rec = data as { id: string; path: string; uploaded: boolean };
  if (!rec.uploaded) {
    const up = await supabase.storage.from(APP_FILES_BUCKET).upload(rec.path, p.file, { contentType: prepared.mime, upsert: false });
    if (up.error && !/exists|Duplicate/i.test(up.error.message)) throw new Error('The file was rejected by the server.');
    const fin = await supabase.rpc('finish_application_file', { p_id: rec.id });
    if (fin.error) throw new Error(message(fin.error));
  }
  return rec.id;
}
