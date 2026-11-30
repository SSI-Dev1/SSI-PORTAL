// Agencies (Partnership Officer workspace): agency prospects being approached for a partnership.
// A prospect is not a partner: it has no login and no portal. It becomes linked to a partner in
// Clients & Branches only after SSI GLOBAL approves its registration and creates the account.
import { useEffect, useMemo, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { Building2, FileSignature, FileUp, Globe2, History, Plus, Settings2, Trash2, UserCheck, UserCog, UserPlus, X } from 'lucide-react';
import { PermanentDeleteDialog, useCanPermanentlyDelete } from '../../components/PermanentDelete';
import { ReviewHistoricalOnboarding } from './HistoricalOnboarding';
import { useAuth } from '../../auth/AuthProvider';
import { canManageRegistrations } from '../../auth/roles';
import { Alert, Badge, Button, Card, Checkbox, EmptyState, Field, FilterSelect, Input, Modal, PageHeader, Pagination, SearchInput, Segmented, Switch, Table, Textarea, usePaged } from '../../components/ui';
import { useToast } from '../../components/feedback';
import { useStore } from '../../store/store';
import { matches } from '../../lib/utils';
import {
  CONTACT, FILTERS, PROPOSAL, STAGE, TYPE_FILTERS, agencyAccess, stageLabel, agencyManager, agencyName, fmtDate, latestProposal, matchesFilter, matchesType, rpc, useAgencyData,
  type AgencyFilter, type AgencyType, type AgencyTypeFilter, type ContactStatus, type Terms,
} from '../../lib/agencies';
import { supabase } from '../../auth/auth';
import { ImportAgencies } from './AgencyImport';
import { AgencyTypeBadge, AgencyTypeModal, AssignOfficerModal, AssignSubOfficerModal, ContactStatusModal, useApplicationCounts, useOfficerCandidates, useOfficerNames } from './AgencyBulk';

export default function Agencies({ addNew = false }: { addNew?: boolean }) {
  const { session, db } = useStore();
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const allowed = agencyAccess(session);
  const manager = agencyManager(session);
  const { data, error, reload } = useAgencyData(allowed);
  const [q, setQ] = useState('');
  const [officer, setOfficer] = useState('');
  const [adding, setAdding] = useState(addNew || params.get('add') === '1');
  useEffect(() => { if (addNew) setAdding(true); }, [addNew]);
  const [settings, setSettings] = useState(false);
  const [importing, setImporting] = useState(false);
  // Administrators: selection for bulk officer assignment / contact-status correction.
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [bulk, setBulk] = useState<'officer' | 'contact' | 'type' | 'sub' | 'delete' | 'historical' | null>(null);
  const { realSession } = useAuth();
  /** Historical onboarding approval: Super Admin and "Partner registrations" administrators. */
  const [addingHistorical, setAddingHistorical] = useState(false);
  const canHistorical = canManageRegistrations(realSession);
  /** Permanent deletion of test records: Super Admin only (the server checks again). */
  const canDelete = useCanPermanentlyDelete();
  const names = useOfficerNames(allowed);
  const counts = useApplicationCounts(allowed);
  const [subF, setSubF] = useState('');
  const candidates = useOfficerCandidates(allowed);
  const filter = (params.get('f') as AgencyFilter) || 'all';
  const setFilter = (f: string) => setParams((p) => { const n = new URLSearchParams(p); if (f && f !== 'all') n.set('f', f); else n.delete('f'); n.delete('add'); return n; }, { replace: true });
  // Agency Type (0043): ?t=domestic | international | unclassified — combines with every other filter.
  const type = (['domestic', 'international', 'unclassified'].includes(params.get('t') ?? '') ? params.get('t') : '') as AgencyTypeFilter;
  const setType = (t: string) => setParams((p) => { const n = new URLSearchParams(p); if (t) n.set('t', t); else n.delete('t'); n.delete('add'); return n; }, { replace: true });
  const [country, setCountry] = useState('');
  // Full names from the server (eligible officers), then the staff directory.
  const staffName = (id: string | null) => (id ? candidates.find((c) => c.id === id)?.full_name ?? names.get(id) ?? db.staff.find((s) => s.id === id)?.fullName ?? (id === session?.userId ? session?.name : 'Former officer') : '—');
  // Bulk Sub Officer: administrators, or a Main Officer for their own agencies (the server enforces it).
  const ownsSome = !!data?.agencies.some((a) => a.assigned_officer === session?.userId);
  const canSelect = manager || ownsSome || canDelete || canHistorical;
  const regOf = (id: string | null) => (id ? data?.registrations.find((r) => r.id === id) : undefined);

  const rows = useMemo(() => {
    if (!data) return [];
    return data.agencies.filter((a) => matchesFilter(a, filter, data) && matchesType(a.agency_type, type) && (!officer || a.assigned_officer === officer)
      && (!country || (a.country ?? '').trim().toLowerCase() === country)
      && (!subF || (subF === 'none' ? !a.sub_officer : a.sub_officer === subF))
      && matches(q, a.company_name ?? '', a.contact_name ?? '', a.phone ?? '', a.email ?? '', a.country ?? '', a.reference));
  }, [data, filter, type, officer, country, subF, q]);
  const paged = usePaged(rows, 15, `${filter}|${type}|${q}|${officer}|${country}|${subF}`);
  const subs = useMemo(() => [...new Set((data?.agencies ?? []).map((a) => a.sub_officer).filter(Boolean) as string[])], [data]);
  const countries = useMemo(() => {
    const m = new Map<string, string>();
    for (const a of data?.agencies ?? []) { const c = (a.country ?? '').trim(); if (c && !m.has(c.toLowerCase())) m.set(c.toLowerCase(), c); }
    return [...m.entries()].sort((x, y) => x[1].localeCompare(y[1]));
  }, [data]);
  const officers = useMemo(() => [...new Set((data?.agencies ?? []).map((a) => a.assigned_officer).filter(Boolean) as string[])], [data]);

  if (!allowed) return <Card><EmptyState icon={Building2} title="Agencies are not available" description="Ask an administrator for the Agencies & proposals permission." /></Card>;
  return (
    <>
      <PageHeader title="Agency List" subtitle="Every agency in the partnership pipeline — from first contact to onboarding. Active partners are in Clients & Branches."
        actions={<>
          {manager && <Button variant="secondary" icon={FileUp} onClick={() => setImporting(true)}>Import from Excel</Button>}
          {manager && <Button variant="secondary" icon={Settings2} onClick={() => setSettings(true)}>Proposal terms & settings</Button>}
          {canHistorical && <Button variant="secondary" icon={History} onClick={() => setAddingHistorical(true)}>Historical Onboarding</Button>}
          <Button icon={Plus} onClick={() => setAdding(true)}>Add Agency</Button>
        </>} />
      {addingHistorical && <AddHistoricalAgent onClose={() => setAddingHistorical(false)} onCreated={(id) => { setAddingHistorical(false); navigate(`${id}?historical=1`); }} />}
      {error && <Alert tone="warning" className="mb-4">{error} <Button size="sm" variant="secondary" className="ml-1" onClick={() => void reload()}>Try again</Button></Alert>}
      <Card>
        <div className="flex flex-wrap items-center gap-2 border-b border-line p-4">
          <SearchInput value={q} onChange={setQ} placeholder="Search name, contact, phone, email…" className="w-full sm:w-72" />
          <FilterSelect label="Status" value={filter} onChange={setFilter} options={FILTERS} />
          <FilterSelect label="Agency type" value={type} onChange={setType} options={TYPE_FILTERS} />
          {officers.length > 0 && <FilterSelect label="Officer" value={officer} onChange={setOfficer} options={[{ value: '', label: 'All officers' }, ...officers.map((o) => ({ value: o, label: staffName(o) }))]} />}
          <FilterSelect label="Sub officer" value={subF} onChange={setSubF} options={[{ value: '', label: 'Any sub officer' }, { value: 'none', label: 'Unassigned' }, ...subs.map((o) => ({ value: o, label: staffName(o) }))]} />
          {countries.length > 1 && <FilterSelect label="Country" value={country} onChange={setCountry} options={[{ value: '', label: 'All countries' }, ...countries.map(([k, v]) => ({ value: k, label: v }))]} />}
          <span className="ml-auto text-xs text-ink-mute">{data ? `${rows.length} of ${data.agencies.length}` : ''}</span>
        </div>
        {canSelect && data && rows.length > 0 && (
          <div className="flex flex-wrap items-center gap-2 border-b border-line bg-canvas/50 px-4 py-2.5 text-sm">
            {selected.size === 0 ? (
              <Button size="sm" variant="secondary" onClick={() => setSelected(new Set(rows.map((a) => a.id)))}>Select all {rows.length} filtered</Button>
            ) : (
              <>
                <b className="text-heading">{selected.size} selected</b>
                {selected.size < rows.length && <Button size="sm" variant="ghost" onClick={() => setSelected(new Set(rows.map((a) => a.id)))}>Select all {rows.length} filtered</Button>}
                <Button size="sm" variant="ghost" icon={X} onClick={() => setSelected(new Set())}>Clear</Button>
                <span className="ml-auto flex flex-wrap gap-2">
                  <Button size="sm" variant="secondary" icon={UserPlus} onClick={() => setBulk('sub')}>Assign sub officer</Button>
                  {manager && <Button size="sm" variant="secondary" icon={UserCog} onClick={() => setBulk('officer')}>Assign officer</Button>}
                  {manager && <Button size="sm" variant="secondary" icon={UserCheck} onClick={() => setBulk('contact')}>Set contact status</Button>}
                  {manager && <Button size="sm" variant="secondary" icon={Globe2} onClick={() => setBulk('type')}>Set agency type</Button>}
                  {canHistorical && <Button size="sm" variant="secondary" icon={History} disabled={selected.size > 200} onClick={() => setBulk('historical')}>Historical onboarding…</Button>}
                  {canDelete && <Button size="sm" variant="danger" icon={Trash2} disabled={selected.size > 100} title={selected.size > 100 ? 'Select at most 100 records' : undefined} onClick={() => setBulk('delete')}>Delete permanently</Button>}
                </span>
              </>
            )}
          </div>
        )}
        {!data ? <div className="p-6 text-sm text-ink-soft" role="status">Loading agencies…</div> : rows.length === 0 ? (
          <EmptyState icon={Building2} title={data.agencies.length ? 'No agencies match' : 'No agencies yet'}
            description={data.agencies.length ? undefined : 'Add an agency as soon as you have a name or a phone number — the rest can come later.'}
            action={!data.agencies.length ? <Button icon={Plus} onClick={() => setAdding(true)}>Add Agency</Button> : undefined} />
        ) : (
          <>
            <Table className="hr-table" head={[...(canSelect ? [<span key="sel" className="sr-only">Select</span>] : []), 'Agency', 'Contact', 'Status', 'Stage', 'Officer', 'Sub officer', 'Apps', 'Last contact', 'Next follow-up', 'Proposal', 'Registration', '']}>
              {paged.rows.map((a) => {
                const p = latestProposal(data.proposals, a.id);
                const reg = regOf(a.registration_id);
                const overdue = a.next_follow_up && a.next_follow_up < new Date().toISOString().slice(0, 10);
                return (
                  <tr key={a.id} className="cursor-pointer" onClick={() => navigate(a.id)}>
                    {canSelect && (
                      <td onClick={(e) => e.stopPropagation()} className="w-10">
                        <Checkbox checked={selected.has(a.id)} label={<span className="sr-only">Select {agencyName(a)}</span>}
                          onCheckedChange={(v) => setSelected((cur) => { const n = new Set(cur); if (v) n.add(a.id); else n.delete(a.id); return n; })} />
                      </td>
                    )}
                    <td className="min-w-[180px]"><div className="flex flex-wrap items-center gap-1.5 font-medium text-heading">{agencyName(a)}<AgencyTypeBadge type={a.agency_type} /></div><div className="text-xs text-ink-mute">{a.reference}{a.country ? ` · ${a.country}` : ''}{a.source === 'linkedin' ? ' · Source: LinkedIn Outreach' : a.source === 'import' ? ' · Imported' : ''}</div></td>
                    <td className="min-w-[160px] text-sm">{a.contact_name ?? '—'}<div className="text-xs text-ink-mute">{[a.phone, a.email].filter(Boolean).join(' · ') || '—'}</div></td>
                    <td><Badge tone={CONTACT[a.contact_status].tone} dot>{CONTACT[a.contact_status].label}</Badge></td>
                    <td><Badge tone={STAGE[a.stage].tone}>{stageLabel(a)}</Badge>{a.onboarding_type === 'historical' && a.stage === 'onboarded' && <div className="mt-1 text-[11px] text-ink-mute">Historical onboarding</div>}
                      {(a.historical_status === 'requested' || a.historical_status === 'flagged') && <div className="mt-1 text-[11px] font-medium text-amber-700 dark:text-amber-300">{a.historical_status === 'requested' ? 'Historical review requested' : 'Historical — needs verification'}</div>}
                      {a.needs_reconciliation && <div className="mt-1 text-[11px] font-medium text-amber-700 dark:text-amber-300">Needs reconciliation</div>}</td>
                    <td className="text-sm">{a.assigned_officer ? staffName(a.assigned_officer) : <span className="text-ink-mute">Unassigned</span>}</td>
                    <td className="text-sm">{a.sub_officer ? staffName(a.sub_officer) : <span className="text-ink-mute">Unassigned</span>}</td>
                    <td className="text-sm tabular-nums">{counts?.byAgency.get(a.id) ?? (a.partner_id ? '…' : '—')}</td>
                    <td className="whitespace-nowrap text-sm">{fmtDate(a.last_contact_at)}</td>
                    <td className={`whitespace-nowrap text-sm ${overdue ? 'font-semibold text-red-600 dark:text-red-400' : ''}`}>{fmtDate(a.next_follow_up)}</td>
                    <td>{p ? <Badge tone={PROPOSAL[p.status].tone}>{PROPOSAL[p.status].label}</Badge> : <span className="text-xs text-ink-mute">{a.source === 'import' && ['proposal_sent', 'mou_sent'].includes(a.stage) ? 'Before the CRM' : '—'}</span>}</td>
                    <td className="text-sm">{reg ? reg.reference : a.registration_id ? 'Issued' : '—'}</td>
                    <td className="whitespace-nowrap">
                      <Button size="sm" variant="ghost" onClick={(e) => { e.stopPropagation(); navigate(a.id); }}>Open</Button>
                      {canHistorical && !a.partner_id && (a.source === 'import' || a.historical_onboarded) && (
                        <Button size="sm" variant="ghost" icon={History} title="Complete Historical Onboarding" aria-label={`Complete historical onboarding for ${a.company_name ?? a.reference}`}
                          onClick={(e) => { e.stopPropagation(); navigate(`${a.id}?historical=1`); }}>Historical</Button>
                      )}
                    </td>
                  </tr>
                );
              })}
            </Table>
            <Pagination page={paged.page} pages={paged.pages} onPage={paged.setPage} total={rows.length} label="agencies" />
          </>
        )}
      </Card>
      <AddAgencyModal open={adding} onClose={() => { setAdding(false); if (params.get('add')) setFilter(filter); if (addNew) navigate('..', { relative: 'path' }); }} onCreated={(id) => navigate(addNew ? `../${id}` : id, { relative: 'path' })} />
      {manager && <SettingsModal open={settings} onClose={() => setSettings(false)} />}
      {manager && importing && <ImportAgencies onClose={() => setImporting(false)} onDone={() => setFilter('all')} />}
      {manager && bulk === 'officer' && <AssignOfficerModal ids={[...selected]} candidates={candidates} onClose={() => setBulk(null)} onDone={() => setSelected(new Set())} />}
      {manager && bulk === 'contact' && <ContactStatusModal ids={[...selected]} onClose={() => setBulk(null)} onDone={() => setSelected(new Set())} />}
      {canSelect && bulk === 'sub' && (() => {
        const chosen = data?.agencies.filter((a) => selected.has(a.id)) ?? [];
        const mains = [...new Set(chosen.map((a) => a.assigned_officer))];
        const main = mains.length === 1 ? mains[0] : manager ? null : session?.userId ?? null;
        return <AssignSubOfficerModal ids={[...selected]} title={`${selected.size} selected agencies`} main={main ?? (manager ? session?.userId ?? null : null)}
          mainName={mains.length === 1 ? (mains[0] ? staffName(mains[0]) : 'Unassigned') : `${mains.length} different Main Officers`} onClose={() => setBulk(null)} onDone={() => setSelected(new Set())} />;
      })()}
      {canHistorical && bulk === 'historical' && <ReviewHistoricalOnboarding ids={[...selected]} onClose={() => setBulk(null)}
        onDone={async () => { setSelected(new Set()); await reload(); }} />}
      {canDelete && bulk === 'delete' && <PermanentDeleteDialog kind="agency" ids={[...selected]} onClose={() => setBulk(null)}
        onDeleted={async () => { setSelected(new Set()); await reload(); }} />}
      {manager && bulk === 'type' && <AgencyTypeModal ids={[...selected]} onClose={() => setBulk(null)} onDone={() => setSelected(new Set())} />}
    </>
  );
}

// ------------------------------------------------------------------ Add Agency
export function AddAgencyModal({ open, onClose, onCreated }: { open: boolean; onClose: () => void; onCreated?: (id: string) => void }) {
  const toast = useToast();
  const empty = { company_name: '', contact_name: '', phone: '', email: '', country: '', notes: '' };
  const [f, setF] = useState(empty);
  const [status, setStatus] = useState<ContactStatus>('unknown');
  const [agencyType, setAgencyType] = useState<AgencyType | ''>('');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const [req, setReq] = useState(() => crypto.randomUUID());
  const set = (k: keyof typeof empty) => (e: { target: { value: string } }) => setF((x) => ({ ...x, [k]: e.target.value }));
  const identifiable = !!(f.company_name.trim() || f.contact_name.trim() || f.phone.trim());
  const emailBad = !!f.email.trim() && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(f.email.trim());
  const dirty = Object.values(f).some((v) => v.trim());
  const close = () => { setF(empty); setStatus('unknown'); setAgencyType(''); setErr(''); setReq(crypto.randomUUID()); onClose(); };
  const save = async () => {
    if (!identifiable) return setErr('Enter at least the agency name, the contact person or a phone number.');
    if (emailBad) return setErr('Enter a valid email address, or leave it empty.');
    setBusy(true); setErr('');
    const r = await rpc<{ id: string; reference: string }>('create_agency_prospect', { p: { ...f, contact_status: status, agency_type: agencyType || null }, p_request: req });
    setBusy(false);
    if (!r.ok) return setErr(r.error);
    toast.success(`Agency added · ${r.data.reference}`);
    close();
    onCreated?.(r.data.id);
  };
  return (
    <Modal open={open} onClose={close} dirty={dirty} title="Add Agency" subtitle="Save what you know now — a name, a contact or just a phone number. No login is created."
      footer={<><Button variant="ghost" onClick={close}>Cancel</Button><Button onClick={() => void save()} disabled={busy}>{busy ? 'Saving…' : 'Add Agency'}</Button></>}>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="Agency / company name"><Input value={f.company_name} onChange={set('company_name')} maxLength={160} autoFocus /></Field>
        <Field label="Contact person"><Input value={f.contact_name} onChange={set('contact_name')} maxLength={120} /></Field>
        <Field label="Phone number"><Input value={f.phone} onChange={set('phone')} maxLength={40} inputMode="tel" /></Field>
        <Field label="Email address" error={emailBad ? 'Enter a valid email, or leave it empty' : undefined}><Input type="email" value={f.email} onChange={set('email')} maxLength={200} invalid={emailBad} /></Field>
        <Field label="Country"><Input value={f.country} onChange={set('country')} maxLength={80} /></Field>
        <Field label="Agency type" hint="Leave empty if you are not sure — it stays Not Classified.">
          <Segmented options={[{ value: '', label: 'Not classified' }, { value: 'domestic', label: 'Domestic' }, { value: 'international', label: 'International' }]} value={agencyType} onChange={(v) => setAgencyType(v as AgencyType | '')} />
        </Field>
        <Field label="Initial contact status">
          <Segmented options={[{ value: 'unknown', label: 'Not contacted yet' }, { value: 'not_connected', label: 'Not connected' }, { value: 'connected', label: 'Connected' }]} value={status} onChange={(v) => setStatus(v as ContactStatus)} />
        </Field>
        <Field label="Internal notes" className="sm:col-span-2" hint="Only SSI GLOBAL sees these."><Textarea rows={3} value={f.notes} onChange={set('notes')} maxLength={4000} /></Field>
      </div>
      {!identifiable && <p className="mt-3 text-xs text-ink-mute">At least one of agency name, contact person or phone number is needed so the agency can be found later.</p>}
      {err && <Alert tone="error" className="mt-3">{err}</Alert>}
    </Modal>
  );
}

// ------------------------------------------------------------------ terms & settings (administrators)
function SettingsModal({ open, onClose }: { open: boolean; onClose: () => void }) {
  const toast = useToast();
  const [terms, setTerms] = useState<Terms | null | undefined>(undefined);
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [auto, setAuto] = useState(true);
  const [days, setDays] = useState('30');
  const [mou, setMou] = useState<{ title: string; body: string } | null>(null);
  const [mouTitle, setMouTitle] = useState('');
  const [mouBody, setMouBody] = useState('');
  const [busy, setBusy] = useState(false);
  const load = async () => {
    if (!supabase) return;
    const [{ data: t }, { data: s }] = await Promise.all([
      supabase.from('proposal_terms').select('*').eq('active', true).maybeSingle(),
      supabase.from('partnership_settings').select('auto_registration_link, proposal_valid_days').maybeSingle(),
    ]);
    setTerms((t as Terms | null) ?? null); setTitle((t as Terms | null)?.title ?? ''); setBody((t as Terms | null)?.body ?? '');
    if (s) { setAuto(!!s.auto_registration_link); setDays(String(s.proposal_valid_days)); }
    const { data: m } = await supabase.from('mou_documents').select('title, body').eq('active', true).maybeSingle();
    setMou((m as { title: string; body: string } | null) ?? null); setMouTitle((m?.title as string) ?? ''); setMouBody((m?.body as string) ?? '');
  };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { if (open && terms === undefined) void load(); }, [open, terms]);
  const save = async () => {
    setBusy(true);
    if (title.trim() !== (terms?.title ?? '') || body.trim() !== (terms?.body ?? '')) {
      const r = await rpc('publish_proposal_terms', { p_title: title, p_body: body });
      if (!r.ok) { setBusy(false); return toast.error(r.error); }
    }
    if ((mouTitle.trim() || mouBody.trim()) && (mouTitle.trim() !== (mou?.title ?? '') || mouBody.trim() !== (mou?.body ?? ''))) {
      if (mouTitle.trim().length < 2 || mouBody.trim().length < 20) { setBusy(false); return toast.error('MOU needs a title and at least 20 characters of text'); }
      const m = await rpc('publish_mou_document', { p_title: mouTitle, p_body: mouBody });
      if (!m.ok) { setBusy(false); return toast.error(m.error); }
    }
    const s = await rpc('update_partnership_settings', { p_auto: auto, p_days: Number(days) || 30 });
    setBusy(false);
    if (!s.ok) return toast.error(s.error);
    toast.success('Saved');
    setTerms(undefined); onClose();
  };
  return (
    <Modal open={open} onClose={() => { setTerms(undefined); onClose(); }} size="lg" title="Proposal terms & settings" subtitle="Only administrators can change these. Proposals copy the terms at the moment they are sent."
      footer={<><Button variant="ghost" onClick={() => { setTerms(undefined); onClose(); }}>Cancel</Button><Button icon={FileSignature} disabled={busy || title.trim().length < 2 || body.trim().length < 20} onClick={() => void save()}>Save</Button></>}>
      {terms === null && <Alert tone="warning" className="mb-3">No proposal terms are published yet. Officers cannot send proposals until you publish them.</Alert>}
      <Field label="Terms title" required><Input value={title} onChange={(e) => setTitle(e.target.value)} maxLength={160} placeholder="e.g. SSI GLOBAL Partner Terms" /></Field>
      <Field label="Approved partnership terms" required hint="Shown in every proposal email and on the confirmation page. Publishing replaces the current version; sent proposals keep theirs." className="mt-3">
        <Textarea rows={10} value={body} onChange={(e) => setBody(e.target.value)} maxLength={20000} />
      </Field>
      <div className="mt-5 border-t border-line pt-4">
        <h4 className="text-sm font-semibold text-heading">Optional MOU email text</h4>
        <p className="text-xs text-ink-mute">
          The MOU itself is the master agreement (Partner Registrations → Agreement templates): each partner's MOU is generated from it with their
          registration details and signed online, so nothing here is required. Text published here is only emailed as an extra copy when an agency confirms.
          {mou ? '' : ' None published — no extra email is sent.'}</p>
        <Field label="MOU title" className="mt-2"><Input value={mouTitle} onChange={(e) => setMouTitle(e.target.value)} maxLength={160} placeholder="e.g. SSI GLOBAL Memorandum of Understanding" /></Field>
        <Field label="Approved MOU text" className="mt-2"><Textarea rows={8} value={mouBody} onChange={(e) => setMouBody(e.target.value)} maxLength={30000} /></Field>
      </div>
      <div className="mt-4 grid gap-3 sm:grid-cols-2">
        <Field label="After an agency confirms"><span className="flex items-center gap-2 text-sm"><Switch checked={auto} onCheckedChange={setAuto} label="Email the registration form automatically" />{auto ? 'Email the MOU and registration form automatically' : 'An administrator issues the registration link'}</span></Field>
        <Field label="Proposal valid for (days)"><Input type="number" min={1} max={180} value={days} onChange={(e) => setDays(e.target.value)} /></Field>
      </div>
    </Modal>
  );
}

/** Historical Onboarding for an agent onboarded before the CRM that is not in the Agency List yet:
 *  its core details first (the same agency record is then completed with its executed MOU). */
function AddHistoricalAgent({ onClose, onCreated }: { onClose: () => void; onCreated: (id: string) => void }) {
  const [f, setF] = useState({ company_name: '', contact_name: '', email: '', phone: '', country: '', agency_type: '' });
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const ok = f.company_name.trim().length >= 2 && f.contact_name.trim().length >= 2 && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(f.email.trim());
  const save = async () => {
    if (!ok || busy) return;
    setBusy(true); setErr('');
    const r = await rpc<string>('create_historical_agency', { p: { ...f, agency_type: f.agency_type || null } });
    setBusy(false);
    if (!r.ok) return setErr(r.error);
    onCreated(r.data);
  };
  const set = (k: keyof typeof f) => (e: { target: { value: string } }) => setF({ ...f, [k]: e.target.value });
  return (
    <Modal open onClose={onClose} title="Historical Onboarding" subtitle="An agent onboarded before the CRM. Next you attach its executed MOU and complete — no proposal or registration."
      dirty={!!f.company_name.trim()}
      footer={<><Button variant="ghost" onClick={onClose}>Cancel</Button><Button disabled={!ok || busy} loading={busy} onClick={() => void save()}>Continue</Button></>}>
      <Alert tone="info" className="mb-4">If the agent is already in the Agency List, open it there and use Complete Historical Onboarding instead — no duplicate is created.</Alert>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Company name" required className="sm:col-span-2"><Input value={f.company_name} maxLength={160} onChange={set('company_name')} /></Field>
        <Field label="Contact person" required><Input value={f.contact_name} maxLength={120} onChange={set('contact_name')} /></Field>
        <Field label="Email" required><Input type="email" value={f.email} maxLength={200} onChange={set('email')} /></Field>
        <Field label="Phone"><Input value={f.phone} maxLength={40} onChange={set('phone')} /></Field>
        <Field label="Country"><Input value={f.country} maxLength={80} onChange={set('country')} /></Field>
        <Field label="Agency type" className="sm:col-span-2">
          <Segmented value={f.agency_type} onChange={(v) => setF({ ...f, agency_type: v })} options={[{ value: '', label: 'Not set' }, { value: 'domestic', label: 'Domestic' }, { value: 'international', label: 'International' }]} />
        </Field>
      </div>
      {err && <Alert tone="error" className="mt-4">{err}</Alert>}
    </Modal>
  );
}
