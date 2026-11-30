// MOU & Counter-Signature Settings (0080): SSI GLOBAL's legal name, authorised signatory, designation and official
// signature image, configured once by a Super Admin and used automatically by "Approve and Countersign".
// The image stays in private storage; it is shown here inline only. Every save is a new version (earlier executed MOUs
// keep the version they were signed with); Active / Inactive and every change are in the audit log.
import { useCallback, useEffect, useState } from 'react';
import { CheckCircle2, PenLine, ShieldCheck, Upload } from 'lucide-react';
import { Alert, Badge, Button, Card, CardHeader, Checkbox, Field, Input } from './ui';
import { useToast } from './feedback';
import { supabase } from '../auth/auth';
import { serverMessage } from '../data/hr';

export interface OrgSignaturePreview {
  configured: boolean; id?: string; version?: number; active?: boolean; legalName?: string; signatoryName?: string; signatoryDesignation?: string; date?: string; image?: string;
}
interface Version { id: string; version: number; legal_name: string; signatory_name: string; signatory_designation: string; active: boolean; created_at: string; created_by: string | null; used_by: number }

export async function agreementFn<T>(body: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; error: string }> {
  if (!supabase) return { ok: false, error: 'Not configured' };
  const { data, error } = await supabase.functions.invoke('partner-registration', { body });
  if (!error) return { ok: true, data: data as T };
  const ctx = (error as { context?: unknown }).context;
  const p = ctx instanceof Response ? ((await ctx.json().catch(() => null)) as { error?: string } | null) : null;
  return { ok: false, error: p?.error ?? 'Please try again.' };
}

/** The signature block exactly as it will be placed in SSI GLOBAL's counter-signature area. */
export function CounterSignaturePreview({ p }: { p: OrgSignaturePreview }) {
  return (
    <div className="rounded-xl border border-line bg-canvas/50 p-4">
      <div className="text-[11px] font-semibold uppercase tracking-wider text-ink-mute">For {p.legalName}</div>
      {p.image && <img src={p.image} alt="SSI GLOBAL official signature" className="my-2 max-h-20 rounded-md bg-white p-1.5" />}
      <dl className="grid gap-x-4 gap-y-1 text-sm sm:grid-cols-[auto_1fr]">
        <dt className="text-ink-mute">Authorised Signatory</dt><dd className="font-medium text-heading">{p.signatoryName}</dd>
        <dt className="text-ink-mute">Designation</dt><dd className="font-medium text-heading">{p.signatoryDesignation}</dd>
        {p.date && <><dt className="text-ink-mute">Signature date</dt><dd className="font-medium text-heading">{new Date(`${p.date}T00:00:00`).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' })}</dd></>}
      </dl>
    </div>
  );
}

export function OrgCountersignSettings() {
  const toast = useToast();
  const [active, setActive] = useState<OrgSignaturePreview | null>(null);
  const [versions, setVersions] = useState<Version[]>([]);
  const [f, setF] = useState({ legal: 'SSI Education Private Limited', name: '', title: '', activate: true });
  const [file, setFile] = useState<File | null>(null);
  const [url, setUrl] = useState<string | null>(null);
  const [busy, setBusy] = useState('');
  const [err, setErr] = useState('');

  const load = useCallback(async () => {
    const p = await agreementFn<OrgSignaturePreview>({ action: 'org_signature_preview' });
    setActive(p.ok ? p.data : { configured: false });
    if (supabase) {
      const { data } = await supabase.rpc('org_countersign_settings');
      const rows = (data ?? []) as Version[];
      setVersions(rows);
      if (rows[0]) setF((x) => ({ ...x, legal: rows[0].legal_name, name: x.name || rows[0].signatory_name, title: x.title || rows[0].signatory_designation }));
    }
  }, []);
  useEffect(() => { void load(); }, [load]);
  useEffect(() => () => { if (url) URL.revokeObjectURL(url); }, [url]);

  const pick = (x: File | undefined) => {
    setErr('');
    if (!x) return;
    if (!/^image\/(png|jpeg)$/.test(x.type)) return setErr('Upload the signature as a PNG or JPG image.');
    if (x.size > 2 * 1024 * 1024) return setErr('The image is too large (max 2 MB).');
    if (url) URL.revokeObjectURL(url);
    setFile(x); setUrl(URL.createObjectURL(x));
  };
  const valid = !!file && f.legal.trim().length >= 2 && f.name.trim().length >= 2 && f.title.trim().length >= 2;
  const save = async () => {
    if (!valid || !file || !supabase) return;
    setBusy('save'); setErr('');
    const u = await agreementFn<{ path: string; uploadToken: string }>({ action: 'org_signature_upload_url', size: file.size });
    if (!u.ok) { setBusy(''); return setErr(u.error); }
    const up = await supabase.storage.from('partner-registration-files').uploadToSignedUrl(u.data.path, u.data.uploadToken, file, { contentType: file.type });
    if (up.error) { setBusy(''); return setErr('The upload failed. Please try again.'); }
    const r = await agreementFn<{ version: number }>({ action: 'org_signature_save', path: u.data.path, legalName: f.legal.trim(), signatoryName: f.name.trim(),
      signatoryDesignation: f.title.trim(), active: f.activate });
    setBusy('');
    if (!r.ok) return setErr(r.error);
    toast.success('Counter-signature saved', `Version ${r.data.version}${f.activate ? ' is now active and will be used for every countersigned MOU.' : ' saved as inactive.'}`);
    setFile(null); if (url) URL.revokeObjectURL(url); setUrl(null);
    void load();
  };
  const setStatus = async (v: Version, on: boolean) => {
    if (!supabase) return;
    setBusy(v.id);
    const { error } = await supabase.rpc('set_org_countersign_status', { p_id: v.id, p_active: on });
    setBusy('');
    if (error) return toast.error('Not changed', serverMessage(error));
    toast.success(on ? `Version ${v.version} active` : `Version ${v.version} inactive`, on ? undefined : 'Countersigning is blocked until a version is active.');
    void load();
  };

  return (
    <div id="countersign" className="scroll-mt-24"><Card>
      <CardHeader title="MOU & Counter-Signature Settings" subtitle="Organisation details · SSI GLOBAL's authorised counter-signature, used automatically on every countersigned MOU"
        action={<PenLine className="h-5 w-5 text-ink-mute" />} />
      <div className="space-y-5 p-5 pt-2">
        {active === null ? <p className="text-sm text-ink-soft" role="status">Loading…</p> : active.configured ? (
          <div>
            <div className="mb-2 flex items-center gap-2 text-sm font-semibold text-heading"><CheckCircle2 className="h-4 w-4 text-emerald-500" />Active · version {active.version}</div>
            <CounterSignaturePreview p={active} />
          </div>
        ) : <Alert tone="warning" title="Not configured">SSI GLOBAL Counter-Signature is not configured. MOUs cannot be countersigned until an active signature is saved below.</Alert>}

        <div className="rounded-xl border border-line p-4">
          <h4 className="mb-3 text-sm font-semibold text-heading">{versions.length ? 'Replace with a new version' : 'Configure the counter-signature'}</h4>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="SSI GLOBAL Legal Company Name" required className="sm:col-span-2"><Input value={f.legal} maxLength={200} onChange={(e) => setF({ ...f, legal: e.target.value })} /></Field>
            <Field label="Authorised Signatory Name" required><Input value={f.name} maxLength={120} onChange={(e) => setF({ ...f, name: e.target.value })} /></Field>
            <Field label="Authorised Signatory Designation" required><Input value={f.title} maxLength={120} onChange={(e) => setF({ ...f, title: e.target.value })} placeholder="e.g. Chief Business Officer" /></Field>
          </div>
          <Field label="SSI GLOBAL Official Signature" required className="mt-3" hint="The real authorised signature, scanned or photographed: PNG or JPG, up to 2 MB, ideally on a white or transparent background. Stored privately.">
            <input type="file" accept="image/png,image/jpeg" aria-label="SSI GLOBAL Official Signature" onChange={(e) => { pick(e.target.files?.[0]); e.target.value = ''; }}
              className="block w-full text-sm text-ink file:mr-3 file:rounded-lg file:border-0 file:bg-brand-50 file:px-3 file:py-2 file:text-sm file:font-semibold file:text-rust dark:file:bg-brand-500/10" />
          </Field>
          {url && <img src={url} alt="New signature" className="mt-3 max-h-20 rounded-md border border-line bg-white p-1.5" />}
          <div className="mt-3"><Checkbox checked={f.activate} onCheckedChange={(v) => setF({ ...f, activate: v })} label="Make this the Active signature (the current one becomes Inactive)" /></div>
          {err && <Alert tone="error" className="mt-3">{err}</Alert>}
          <div className="mt-4 flex justify-end"><Button icon={Upload} disabled={!valid || !!busy} loading={busy === 'save'} onClick={() => void save()}>Save signature</Button></div>
        </div>

        {versions.length > 0 && (
          <div>
            <h4 className="mb-2 text-sm font-semibold text-heading">Versions</h4>
            <ul className="divide-y divide-line rounded-xl border border-line">
              {versions.map((v) => (
                <li key={v.id} className="flex flex-wrap items-center gap-3 px-4 py-3 text-sm">
                  <span className="font-semibold text-heading">v{v.version}</span>
                  <span className="min-w-0 flex-1 text-ink-soft">{v.signatory_name} · {v.signatory_designation}
                    <span className="block text-xs text-ink-mute">{new Date(v.created_at).toLocaleString('en-GB', { dateStyle: 'medium', timeStyle: 'short' })}{v.created_by ? ` · ${v.created_by}` : ''} · used on {v.used_by} executed MOU{v.used_by === 1 ? '' : 's'}</span></span>
                  {v.active ? <Badge tone="green">Active</Badge> : <Badge tone="slate">Inactive</Badge>}
                  <Button size="sm" variant="ghost" icon={ShieldCheck} disabled={!!busy} loading={busy === v.id} onClick={() => void setStatus(v, !v.active)}>{v.active ? 'Make inactive' : 'Make active'}</Button>
                </li>
              ))}
            </ul>
            <p className="mt-2 text-xs text-ink-mute">Executed MOUs keep the signature version they were countersigned with; changing the active version never alters them.</p>
          </div>
        )}
      </div>
    </Card></div>
  );
}
