// Data layer backed by Supabase. Every read is filtered by row-level security on the
// server (a partner only ever receives its own organisation's rows), and every write is
// re-checked there (tenant, role and workflow rules live in supabase/migrations).
// The UI keeps a local copy for fast rendering and re-syncs after each change.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import type {
  Announcement,
  AppStatus,
  Application,
  Assessment,
  AssessmentStatus,
  Course,
  CourseIntake,
  DB,
  DocStatus,
  DocType,
  ID,
  Partner,
  Payment,
  Student,
  Task,
  University,
} from '../data/types';
import { useAuth } from '../auth/AuthProvider';
import { supabase } from '../auth/auth';
import { useToast } from '../components/feedback';
import { prepareUpload } from '../lib/files';
import { cacheClear, cacheGet, cacheSet } from '../lib/cache';
import { clearPageCache } from '../lib/pageCache';

type Without<T, K extends keyof T> = Omit<T, K>;
export type CreateApplicationResult =
  | { ok: true; id: string }
  | { ok: false; reason: 'duplicate'; existingId: string; existingRef: string }
  | { ok: false; reason: 'error'; message: string };
export interface ImportSummary {
  universities: { new: number; updated: number; unchanged: number };
  courses: { new: number; updated: number; unchanged: number };
  intakes: { new: number; updated: number; unchanged: number };
  blacklist: { new: number; unchanged: number };
  invalid: { kind: string; name: string; reason: string }[];
}
type Row = Record<string, unknown>;

const BUCKET = 'student-documents';
const emptyDB = (): DB => ({
  version: 1,
  partners: [],
  students: [],
  universities: [],
  courses: [],
  applications: [],
  documents: [],
  assessments: [],
  payments: [],
  tasks: [],
  announcements: [],
  activities: [],
  courseIntakes: [],
  blacklist: [],
  notifications: [],
  staff: [],
});

// ------------------------------------------------------------------ row mapping
const snake = (k: string) => k.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`);
const camel = (k: string) => k.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

function toRow(obj: object, omit: string[] = []): Row {
  const out: Row = {};
  for (const [k, v] of Object.entries(obj)) {
    if (omit.includes(k) || v === undefined) continue;
    out[snake(k)] = v === '' && (k === 'dob' || k === 'website') ? null : v;
  }
  if ('audience' in out) out.audience = out.audience === 'all' ? null : out.audience;
  return out;
}
export function fromRow<T>(row: Row): T {
  const out: Row = {};
  for (const [k, v] of Object.entries(row)) out[camel(k)] = v ?? (k === 'dob' || k === 'website' || k === 'notes' ? '' : v);
  if ('audience' in out && out.audience == null) out.audience = 'all';
  if (typeof out.id === 'number') out.id = String(out.id);
  return out as T;
}

/** Readable partners columns (commission_rate is not; see partner_commissions()). */
const PARTNER_COLUMNS: string = 'id, name, code, contact_name, email, phone, city, country, website, status, tier, branches, joined_at, portal_enabled, modules, archived_at, address, partnership_officer_id, commission_visible';

/**
 * Course columns the app lists and filters on. source_data (the raw spreadsheet row, most of the
 * catalogue's size) is not downloaded with the list; course details fetch it for one course.
 * Add new course columns here when the UI starts using them.
 */
export const COURSE_LIST_COLUMNS = 'id, university_id, name, level, field, duration, tuition, currency, intakes, ielts_min, active, faculty, scholarship, '
  + 'tuition_after_scholarship, early_bird, accommodation, academic_requirement, english_requirement, compliance_requirement, course_requirement, '
  + 'documents_required, source, updated_at, campus, website_url, scholarship_url, open_intakes, intake_year_text, application_deadline_text, '
  + 'application_fee, application_mode, tuition_text, scholarship_available, average_scholarship, backlog_range, remarks, english_waiver, ielts_band, '
  + 'toefl_score, toefl_band, pte_score, pte_band, det_score, source_serial, source_row, source_notes, program_level, discipline_area, study_mode, '
  + 'esl_available, sat_min, act_min, gre_min, gmat_min, english_required, gre_required, gmat_required, maths_required, stem, accepts_fifteen_years, '
  + 'application_fee_waiver, scholarship_amount';

/** Large, rarely-changing catalogue collections: loaded after the app is usable, kept live by realtime. */
const BACKGROUND_KEYS = ['courses', 'courseIntakes', 'blacklist'];
/** Give up on a load after this long, so the screen never spins forever. */
const LOAD_TIMEOUT_MS = 25_000;
const withTimeout = <T,>(p: PromiseLike<T>, ms: number) => new Promise<T>((resolve, reject) => {
  const t = setTimeout(() => reject(new Error('timeout')), ms);
  p.then((v) => { clearTimeout(t); resolve(v); }, (e) => { clearTimeout(t); reject(e); });
});

const TABLES = {
  partners: 'partners',
  students: 'students',
  universities: 'universities',
  courses: 'courses',
  applications: 'applications',
  documents: 'documents',
  assessments: 'assessments',
  payments: 'payments',
  tasks: 'tasks',
  announcements: 'announcements',
  courseIntakes: 'course_intakes',
  blacklist: 'blacklisted_institutions',
} as const;
type TableKey = keyof typeof TABLES;

function useStoreValue() {
  const { session, realSession, status } = useAuth();
  const toastRaw = useToast();
  const toastRef = useRef(toastRaw);
  toastRef.current = toastRaw;
  const toast = useMemo(() => ({ error: (t: string, m?: string) => toastRef.current.error(t, m) }), []);
  const [db, setDb] = useState<DB>(emptyDB);
  const [loading, setLoading] = useState(false);
  /** The first load failed (network, timeout, server): the shell shows a retry instead of a spinner. */
  const [loadError, setLoadError] = useState(false);
  /** Realtime connection state, shown as the "Live" indicator. */
  const [live, setLive] = useState<'connecting' | 'live' | 'offline'>('connecting');
  /** Bumps whenever any visible account changes, so account screens can re-query. */
  const [profilesRev, setProfilesRev] = useState(0);
  const userId = realSession?.userId;
  const internal = realSession?.role === 'admin' || realSession?.role === 'staff';

  // Every read goes through RLS, so each portal only ever receives rows it may see.
  const fetchers = useMemo(() => {
    if (!supabase) return null;
    const sb = supabase;
    const f: Record<string, () => PromiseLike<{ data: unknown; error: unknown }>> = {};
    (Object.keys(TABLES) as TableKey[]).forEach((k) => {
      f[k] = () => sb.from(TABLES[k]).select(k === 'partners' ? PARTNER_COLUMNS : k === 'courses' ? COURSE_LIST_COLUMNS : '*').limit(5000);
    });
    // Commission is not a readable column: it comes from partner_commissions(), which returns
    // only what this user may see (SSI staff with Partners/Finance, or their own Partner Admin).
    f.partners = async () => {
      const [res, com] = await Promise.all([sb.from('partners').select(PARTNER_COLUMNS).limit(5000), sb.rpc('partner_commissions')]);
      if (res.error) return res;
      const rates = new Map(((com.data ?? []) as { partner_id: string; commission_rate: number }[]).map((r) => [r.partner_id, Number(r.commission_rate)]));
      return { data: ((res.data ?? []) as unknown as Row[]).map((r) => ({ ...r, commission_rate: rates.get(r.id as string) ?? null })), error: null };
    };
    // Work assignments (tasks.kind = 'assignment', 0027) live in the HR store with their own
    // workflow; Tasks & Reminders lists plain tasks only.
    f.tasks = async () => {
      const res = await sb.from('tasks').select('*').limit(5000);
      if (res.error) return res;
      return { data: ((res.data ?? []) as Row[]).filter((r) => r.kind !== 'assignment'), error: null };
    };
    // The catalogue is larger than one server page (1000 rows): read it page by page, in a stable order.
    const paged = (table: string, cols: string) => async () => {
      const out: Row[] = [];
      for (let from = 0; ; from += 1000) {
        const res = await sb.from(table).select(cols).order('id').range(from, from + 999);
        if (res.error) return res;
        const page = (res.data ?? []) as unknown as Row[];
        out.push(...page);
        if (page.length < 1000) break;
      }
      return { data: out, error: null };
    };
    f.courses = paged('courses', COURSE_LIST_COLUMNS);
    f.courseIntakes = paged('course_intakes', '*');
    f.activities = () => sb.from('activities').select('*').order('at', { ascending: false }).limit(80);
    f.notifications = () => sb.from('notifications').select('id, created_at, kind, title, body, link, read_at').order('created_at', { ascending: false }).limit(50);
    f.staff = () => sb.rpc('staff_directory');
    return f;
  }, []);

  const keysFor = useCallback(
    (only?: string[]) => {
      const all = [...Object.keys(TABLES), 'activities', 'notifications', ...(internal ? ['staff'] : [])].filter((k) => k !== 'tasks' || internal);
      return only ? all.filter((k) => only.includes(k)) : all;
    },
    [internal],
  );

  /** Re-checks the catalogue: downloads it only when its version changed (0086). Set by the effect below. */
  const syncCatalogueRef = useRef<(force?: boolean) => Promise<boolean>>(async () => true);
  /** (Re)loads the given collections — or the working data plus a catalogue check — from the server.
   *  Collections whose rows did not change keep their old arrays, so screens do not re-render. */
  const load = useCallback(
    async (only?: string[], first = false): Promise<boolean> => {
      if (!fetchers || status !== 'signed-in' || !realSession) return false;
      if (!only) {
        const [a, b] = await Promise.all([load(keysFor().filter((k) => !BACKGROUND_KEYS.includes(k)), first), syncCatalogueRef.current()]);
        return a && b;
      }
      const keys = keysFor(only);
      if (!keys.length) return true;
      let results: { data: unknown; error: unknown }[] | null = null;
      try {
        results = await withTimeout(Promise.all(keys.map((k) => fetchers[k]())), LOAD_TIMEOUT_MS);
      } catch {
        results = null; // network failure or timeout
      }
      if (!results || results.some((r) => r.error)) {
        if (first) setLoadError(true);
        setLoading(false);
        return false;
      }
      if (first) setLoadError(false);
      const fresh = keys.map((_, i) => ((results[i].data ?? []) as Row[]).map((r) => fromRow(r)));
      setDb((d) => {
        let changed = false;
        const next = { ...d } as unknown as Record<string, unknown[]>;
        keys.forEach((k, i) => {
          const prev = next[k];
          if (prev && prev.length === fresh[i].length && JSON.stringify(prev) === JSON.stringify(fresh[i])) return;
          next[k] = fresh[i];
          changed = true;
        });
        return changed ? (next as unknown as DB) : d;
      });
      setLoading(false);
      return true;
    },
    [fetchers, status, realSession, keysFor, toast],
  );

  /** First load. With data saved from the last visit the screens open at once and are refreshed in the
   *  background; otherwise the working data loads first and the catalogue follows. */
  const firstLoad = useCallback(async () => {
    setLoadError(false);
    const core = keysFor().filter((k) => !BACKGROUND_KEYS.includes(k));
    const cached = userId ? await cacheGet<Partial<DB>>(`${userId}:core`) : null;
    if (cached && core.every((k) => Array.isArray((cached as Record<string, unknown>)[k]))) {
      setDb((d) => ({ ...d, ...cached }));
      setLoading(false);
      void load(core).then((ok) => { if (!ok) toast.error('Showing saved data', 'Could not refresh from the server. It will retry automatically.'); });
      void syncCatalogueRef.current();
      return;
    }
    setLoading(true);
    if (await load(core, true)) void syncCatalogueRef.current();
  }, [keysFor, load, userId, toast]);

  // Catalogue: kept in the browser with its version; downloaded again only when the version changes.
  const catVersion = useRef<string | null>(null);
  const catBusy = useRef<Promise<boolean> | null>(null);
  syncCatalogueRef.current = async (force = false) => {
    if (catBusy.current) return catBusy.current;
    const run = (async () => {
      if (!supabase || !userId) return false;
      const { data: v, error } = await supabase.rpc('catalogue_version');
      const version = error || v == null ? null : String(v);
      if (version && !force && version === catVersion.current) return true;
      if (version && !force && catVersion.current === null) {
        const saved = await cacheGet<{ version: string; data: Partial<DB> }>(`${userId}:catalogue`);
        if (saved?.version === version) {
          setDb((d) => ({ ...d, ...saved.data }));
          catVersion.current = version;
          return true;
        }
      }
      const ok = await load(BACKGROUND_KEYS);
      if (ok && version) catVersion.current = version;
      if (ok && !version) catVersion.current = null; // version check unavailable: plain reload next time
      return ok;
    })();
    catBusy.current = run;
    try {
      return await run;
    } finally {
      catBusy.current = null;
    }
  };

  // Save what is on screen for the next visit (per user; cleared on sign-out).
  const savedCatalogue = useRef<string | null>(null);
  useEffect(() => {
    if (status !== 'signed-in' || !userId || loading || loadError) return;
    const t = window.setTimeout(() => {
      const d = db as unknown as Record<string, unknown>;
      const core: Record<string, unknown> = {};
      keysFor().filter((k) => !BACKGROUND_KEYS.includes(k)).forEach((k) => (core[k] = d[k]));
      void cacheSet(`${userId}:core`, core);
      if (catVersion.current && savedCatalogue.current !== catVersion.current) {
        savedCatalogue.current = catVersion.current;
        const cat: Record<string, unknown> = {};
        BACKGROUND_KEYS.forEach((k) => (cat[k] = d[k]));
        void cacheSet(`${userId}:catalogue`, { version: catVersion.current, data: cat });
      }
    }, 1500);
    return () => window.clearTimeout(t);
  }, [db, status, userId, loading, loadError, keysFor]);

  // Initial load, and re-sync when the tab regains focus (picks up other users' changes).
  const loadedFor = useRef<string | null>(null);
  useEffect(() => {
    if (status !== 'signed-in' || !userId) {
      loadedFor.current = null;
      catVersion.current = null;
      savedCatalogue.current = null;
      setDb(emptyDB());
      if (status === 'signed-out') void cacheClear(); // nothing stays in the browser after sign-out
      if (status === 'signed-out') clearPageCache();
      return;
    }
    if (loadedFor.current !== userId) {
      loadedFor.current = userId;
      clearPageCache(); // another account: never show the previous user's pages
      catVersion.current = null;
      savedCatalogue.current = null;
      setDb(emptyDB());
      void firstLoad();
    }
    // Reconcile anything missed while hidden or offline (events are not the only source of truth).
    // A quick tab switch re-downloads nothing; after a longer absence the working data is refreshed
    // (the catalogue is kept current by realtime); coming back online refreshes everything.
    let hiddenAt = 0;
    const onVisibility = () => {
      if (document.visibilityState === 'hidden') { hiddenAt = Date.now(); return; }
      if (hiddenAt && Date.now() - hiddenAt >= 60_000) void load();
      hiddenAt = 0;
    };
    const onOnline = () => void load();
    document.addEventListener('visibilitychange', onVisibility);
    window.addEventListener('online', onOnline);
    return () => {
      document.removeEventListener('visibilitychange', onVisibility);
      window.removeEventListener('online', onOnline);
    };
  }, [status, userId, load, firstLoad, keysFor]);

  // ---------------------------------------------------------------- realtime
  // Supabase Realtime delivers a change only to subscribers whose RLS allows reading the row.
  // We treat events as "something changed in table X" and re-fetch X through RLS, so the UI
  // always shows the committed server state and no row data is trusted from the event.
  const loadRef = useRef(load);
  loadRef.current = load;
  const { refresh: refreshAccess } = useAuth();
  const refreshAccessRef = useRef(refreshAccess);
  refreshAccessRef.current = refreshAccess;
  useEffect(() => {
    if (!supabase || status !== 'signed-in' || !userId) return;
    const sb = supabase;
    const pending = new Set<string>();
    let timer = 0;
    const seen = new Set<string>();
    let accessTimer = 0;
    const flush = () => {
      const tables = [...pending];
      pending.clear();
      const work = tables.filter((t) => !BACKGROUND_KEYS.includes(t));
      if (work.length) void loadRef.current(work);
      if (tables.length > work.length) void syncCatalogueRef.current(); // downloads only if the version moved
    };
    const queue = (t: string) => {
      pending.add(t);
      window.clearTimeout(timer);
      timer = window.setTimeout(flush, 250); // batch bursts (e.g. a status change + its activity)
    };
    // My own account or organisation changed (permissions, suspension, portal access):
    // re-resolve access from the server; a suspended user is signed out.
    const recheck = () => {
      window.clearTimeout(accessTimer);
      accessTimer = window.setTimeout(() => void refreshAccessRef.current(), 400);
    };
    const debug = (() => {
      try {
        return localStorage.getItem('ssi-debug-realtime') === '1';
      } catch {
        return false;
      }
    })();

    // One channel per table: if Realtime rejects one subscription, the others keep working
    // (a rejected listener on a shared channel silently stops all of them).
    const handlers: Record<string, () => void> = {};
    (Object.keys(TABLES) as TableKey[]).forEach((k) => (handlers[TABLES[k]] = () => queue(k)));
    handlers.activities = () => queue('activities');
    // RLS already limits notifications to their owner, so no server-side filter is needed.
    handlers.notifications = () => queue('notifications');
    handlers.profiles = () => {
      recheck();
      queue('staff');
      setProfilesRev((n) => n + 1);
    };
    if (!internal) {
      const base = handlers.partners;
      handlers.partners = () => {
        base();
        recheck(); // a partner's own portal switch / modules / archive changed
      };
    }

    const suffix = Math.random().toString(36).slice(2, 8);
    const state: Record<string, 'ok' | 'down'> = {};
    const report = () => {
      const values = Object.values(state);
      setLive(values.length && values.every((v) => v === 'ok') ? 'live' : 'offline');
    };
    const channels = Object.entries(handlers).map(([table, onChange]) => {
      const ch = sb.channel(`crm-${table}-${suffix}`);
      ch.on('postgres_changes', { event: '*', schema: 'public', table }, () => {
        if (debug) console.info('[realtime] change in', table);
        onChange();
      });
      ch.on('system', {}, (m: { status?: string; message?: string }) => {
        if (m?.status === 'error') {
          console.warn('[realtime]', table, m.message);
          state[table] = 'down';
          report();
        }
      });
      ch.subscribe((s) => {
        if (s === 'SUBSCRIBED') {
          // Re-sync only a table whose channel reconnected (not every table on the first subscribe).
          if (state[table] === 'down' || seen.has(table)) {
            const key = table === 'profiles' ? 'staff' : (Object.keys(TABLES) as TableKey[]).find((k) => TABLES[k] === table) ?? table;
            if (key !== 'staff' || internal) queue(key);
          }
          state[table] = 'ok';
          seen.add(table);
        } else if (s === 'CHANNEL_ERROR' || s === 'TIMED_OUT' || s === 'CLOSED') {
          state[table] = 'down'; // supabase-js retries automatically
        }
        report();
      });
      return ch;
    });

    // Safety net: re-sync while the page is visible even if no events arrive, so every
    // portal converges on the database state (events are not trusted alone). Forms key their
    // state on record ids, so a re-sync never resets what the user is editing.
    const poll = window.setInterval(() => {
      if (document.visibilityState === 'visible') void loadRef.current();
    }, 60_000);

    return () => {
      window.clearTimeout(timer);
      window.clearTimeout(accessTimer);
      window.clearInterval(poll);
      channels.forEach((ch) => void sb.removeChannel(ch));
      setLive('connecting');
    };
  }, [status, userId, internal]);

  const refreshActivities = useCallback(async () => {
    await load(['activities']);
  }, [load]);

  /** Runs a server write; on failure shows a safe message and re-syncs from the server. */
  const commit = useCallback(
    async (op: PromiseLike<{ error: unknown }>, failMsg = 'Your change could not be saved.') => {
      const { error } = await op;
      if (error) {
        toast.error('Action not permitted', failMsg);
        await load();
        return false;
      }
      void refreshActivities();
      return true;
    },
    [toast, load, refreshActivities],
  );

  const sb = () => {
    if (!supabase) throw new Error('Not configured');
    return supabase;
  };
  const patchLocal = <K extends TableKey>(key: K, id: ID, patch: Partial<DB[K][number]>) =>
    setDb((d) => ({ ...d, [key]: (d[key] as { id: ID }[]).map((r) => (r.id === id ? { ...r, ...patch } : r)) }));
  const removeLocal = (key: TableKey, id: ID) => setDb((d) => ({ ...d, [key]: (d[key] as { id: ID }[]).filter((r) => r.id !== id) }));
  const upsertLocal = <K extends TableKey>(key: K, row: DB[K][number]) =>
    setDb((d) => {
      const rows = d[key] as { id: ID }[];
      const r = row as { id: ID };
      return { ...d, [key]: rows.some((x) => x.id === r.id) ? rows.map((x) => (x.id === r.id ? r : x)) : [r, ...rows] };
    });

  /** Insert, then replace the optimistic row with the server's version (server-managed fields). */
  const insert = async <K extends TableKey>(key: K, local: DB[K][number], row: Row, failMsg?: string) => {
    upsertLocal(key, local);
    const res = await sb().from(TABLES[key]).insert(row).select(key === 'partners' ? PARTNER_COLUMNS : '*').single();
    if (await commit(Promise.resolve(res), failMsg)) { upsertLocal(key, fromRow<DB[K][number]>(res.data as unknown as Row)); return true; }
    return false;
  };
  const update = async <K extends TableKey>(key: K, id: ID, patch: Partial<DB[K][number]>, failMsg?: string) => {
    // Optimistic concurrency: only apply if nobody changed the row since we loaded it.
    const version = ((db[key] as { id: ID; updatedAt?: string }[]).find((r) => r.id === id) ?? {}).updatedAt;
    patchLocal(key, id, patch);
    let q = sb().from(TABLES[key]).update(toRow(patch, ['updatedAt'])).eq('id', id);
    if (version) q = q.eq('updated_at', version);
    const res = await q.select(key === 'partners' ? PARTNER_COLUMNS : '*');
    if (!res.error && (res.data?.length ?? 0) === 0) {
      if (version) {
        const { data: still } = await sb().from(TABLES[key]).select('id').eq('id', id).maybeSingle();
        if (still) {
          toastRef.current.info('Updated by someone else', 'This record changed since you opened it. The latest version is shown — please re-apply your change.');
          await load([key]);
          return;
        }
      }
      return void (await commit(Promise.resolve({ error: 'denied' }), failMsg));
    }
    if (await commit(Promise.resolve(res), failMsg) && res.data?.[0]) upsertLocal(key, fromRow<DB[K][number]>(res.data[0] as unknown as Row));
  };
  // Permanent deletion is Super Admin only (RLS, 0058). A refused delete returns no rows rather than an
  // error, so the record is only dropped locally once the server confirms it is gone.
  const remove = async (key: TableKey, id: ID, failMsg = 'Only a Super Admin can permanently delete records.') => {
    const res = await sb().from(TABLES[key]).delete().eq('id', id).select('id');
    if (res.error || !res.data?.length) {
      toastRef.current.error('Not deleted', failMsg);
      await load([key]);
      return false;
    }
    removeLocal(key, id);
    void refreshActivities();
    return true;
  };

  const now = () => new Date().toISOString();
  const newId = () => crypto.randomUUID();

  const actions = {
    markNotificationsRead() {
      const at = now();
      setDb((d) => ({ ...d, notifications: d.notifications.map((n) => (n.readAt ? n : { ...n, readAt: at })) }));
      void sb().from('notifications').update({ read_at: at }).is('read_at', null).then(() => {});
    },
    markNotificationRead(id: ID) {
      const at = now();
      setDb((d) => ({ ...d, notifications: d.notifications.map((n) => (n.id === id && !n.readAt ? { ...n, readAt: at } : n)) }));
      void sb().from('notifications').update({ read_at: at }).eq('id', Number(id)).is('read_at', null).then(() => {});
    },
    /** Deletes this user's notifications on the server (other users are unaffected). */
    clearNotifications() {
      setDb((d) => ({ ...d, notifications: [] }));
      void sb().from('notifications').delete().gte('id', 0).then(({ error }) => error && void load(['notifications']));
    },
    reload: load,

    // ---------- partners
    addPartner(p: Without<Partner, 'id' | 'joinedAt'>) {
      const id = newId();
      void insert('partners', { ...p, id, joinedAt: now() }, toRow({ ...p, id })).then(() => load(['partners']));
      return id;
    },
    updatePartner(id: ID, patch: Partial<Partner>) {
      // Never send a commission the user could not see (or one the server must keep).
      const { commissionRate, ...rest } = patch;
      void update('partners', id, commissionRate == null ? rest : patch).then(() => load(['partners']));
    },
    removePartner(id: ID) {
      void remove('partners', id, 'Only a Super Admin can remove partners.').then(() => load());
    },

    // ---------- students
    addStudent(s: Without<Student, 'id' | 'createdAt'>) {
      const id = newId();
      void insert('students', { ...s, id, createdAt: now() }, toRow({ ...s, id }));
      return id;
    },
    /** As addStudent, but waits for the server, so documents can be uploaded for the new student straight away. */
    async createStudent(s: Without<Student, 'id' | 'createdAt'>): Promise<{ id: ID; ok: boolean; partnerId: ID }> {
      const id = newId();
      const ok = await insert('students', { ...s, id, createdAt: now() }, toRow({ ...s, id }));
      // The server may file the student under another record (e.g. "Direct"); documents must use the saved one.
      const saved = ok ? await sb().from('students').select('partner_id').eq('id', id).maybeSingle() : null;
      return { id, ok, partnerId: (saved?.data?.partner_id as ID | undefined) ?? s.partnerId };
    },
    updateStudent(id: ID, patch: Partial<Student>) {
      void update('students', id, patch);
    },
    /** Super Admin only (0058). Returns false when the server refused (e.g. the student still has applications). */
    async removeStudent(id: ID): Promise<boolean> {
      const s = db.students.find((x) => x.id === id);
      const res = await sb().from('students').delete().eq('id', id).select('id');
      if (res.error || !res.data?.length) {
        const msg = res.error && typeof res.error === 'object' && 'message' in res.error ? String((res.error as { message: string }).message) : '';
        toastRef.current.error('Not deleted', /applications first/i.test(msg) ? 'This student has applications. Delete the applications first.' : 'Only a Super Admin can permanently delete records.');
        await load(['students']);
        return false;
      }
      setDb((d) => ({
        ...d,
        students: d.students.filter((x) => x.id !== id),
        applications: d.applications.filter((a) => a.studentId !== id),
        documents: d.documents.filter((x) => x.studentId !== id),
        assessments: d.assessments.filter((x) => x.studentId !== id),
      }));
      // Then the student's files (their records went with the student), so no orphaned personal documents remain.
      if (s) {
        const folder = `${s.partnerId}/${id}`;
        const { data: files } = await sb().storage.from(BUCKET).list(folder);
        if (files?.length) await sb().storage.from(BUCKET).remove(files.map((f) => `${folder}/${f.name}`));
      }
      void refreshActivities();
      return true;
    },

    // ---------- applications (ref, tenant and timeline are set by the server)
    /**
     * Creates an application and waits for the server. `id` is generated by the form once per
     * attempt and reused on retry, so a repeated request can never create a second row. The
     * database rejects exact duplicates (same student, university, course and intake while the
     * earlier one is open) and reports which application already exists.
     */
    async createApplication(a: Without<Application, 'id' | 'ref' | 'appliedAt' | 'timeline'>, id: ID): Promise<CreateApplicationResult> {
      const res = await sb().from('applications').insert(toRow({ ...a, id }, ['partnerId'])).select('*').single();
      if (!res.error && res.data) {
        upsertLocal('applications', fromRow<Application>(res.data as Row));
        void refreshActivities();
        return { ok: true, id };
      }
      const msg = res.error?.message ?? '';
      const dup = msg.match(/DUPLICATE_APPLICATION:([^:]*):(.*)$/);
      if (dup) return { ok: false, reason: 'duplicate', existingId: dup[1], existingRef: dup[2] };
      if (res.error?.code === '23505') {
        // Primary-key clash: an earlier attempt with this id already succeeded.
        await load(['applications']);
        return { ok: true, id };
      }
      return { ok: false, reason: 'error', message: 'The application could not be created. Partners can create Draft or Pending Assessment applications only.' };
    },
    addApplication(a: Without<Application, 'id' | 'ref' | 'appliedAt' | 'timeline'>) {
      const id = newId();
      const local: Application = { ...a, id, ref: '…', appliedAt: now(), timeline: [{ status: a.status, at: now(), by: session?.name ?? '' }] };
      void insert('applications', local, toRow({ ...a, id }, ['partnerId']), 'Partners can create Draft or Pending Assessment applications only.');
      return id;
    },
    setApplicationStatus(id: ID, status: AppStatus, note?: string) {
      void (async () => {
        patchLocal('applications', id, { status });
        const res = await sb().from('applications').update({ status, status_note: note || null }).eq('id', id).select('*');
        if (await commit(Promise.resolve(res), 'Only SSI GLOBAL staff can change this status.') && res.data?.[0])
          upsertLocal('applications', fromRow<Application>(res.data[0] as Row));
      })();
    },
    toggleChecklist(id: ID, index: number) {
      const app = db.applications.find((a) => a.id === id);
      if (!app) return;
      void update('applications', id, { checklist: app.checklist.map((c, i) => (i === index ? { ...c, done: !c.done } : c)) });
    },
    updateApplication(id: ID, patch: Partial<Application>) {
      void update('applications', id, patch);
    },
    /** Super Admin only; resolves true once the server has deleted it. */
    removeApplication(id: ID) {
      return remove('applications', id);
    },
    /** Assigned staff through the server (0058): scope, eligibility and history are checked there.
     *  Resolves only after the database confirms; throws the server's reason otherwise. */
    async assignApplication(id: ID, assignee: ID | null, reason?: string) {
      const { data, error } = await sb().rpc('assign_application', { p_app: id, p_assignee: assignee, p_reason: reason?.trim() || null });
      if (error) throw new Error(error.message || 'The assignment could not be saved.');
      const r = data as { assigned_to: ID | null };
      setDb((d) => ({ ...d, applications: d.applications.map((a) => (a.id === id ? { ...a, assignedTo: r.assigned_to } : a)) }));
      return r;
    },

    // ---------- documents (private storage + metadata row)
    async addDocument(input: { studentId: ID; type: DocType; file: File; name?: string; owner?: Pick<Student, 'id' | 'partnerId' | 'firstName' | 'lastName'> }) {
      const student = input.owner ?? db.students.find((s) => s.id === input.studentId);
      if (!student) throw new Error('Unknown student');
      const prepared = await prepareUpload(input.file); // validates type by content, size and name
      const id = newId();
      const path = `${student.partnerId}/${student.id}/${id}.${prepared.ext}`;
      const up = await sb().storage.from(BUCKET).upload(path, input.file, { contentType: prepared.mime, upsert: false });
      if (up.error) throw new Error('Upload was rejected by the server.');
      const row = { id, student_id: student.id, name: input.name?.trim() || `${input.type} — ${student.firstName} ${student.lastName}`, type: input.type, file_name: prepared.safeName, size: input.file.size, storage_path: path };
      const res = await sb().from('documents').insert(row).select('*').single();
      if (res.error) {
        await sb().storage.from(BUCKET).remove([path]);
        throw new Error('The document could not be saved.');
      }
      upsertLocal('documents', fromRow(res.data as Row));
      void refreshActivities();
    },
    /** Server checks access (RLS), logs the download and returns a 60-second signed URL. */
    async documentUrl(id: ID): Promise<string> {
      const { data: path, error } = await sb().rpc('authorize_document_download', { doc_id: id });
      if (error || !path) throw new Error('You do not have access to this document.');
      const { data, error: e2 } = await sb().storage.from(BUCKET).createSignedUrl(path as string, 60);
      if (e2 || !data) throw new Error('The file is not available.');
      return data.signedUrl;
    },
    setDocumentStatus(id: ID, status: DocStatus) {
      void update('documents', id, { status }, 'Only SSI GLOBAL staff can verify documents.');
    },
    async removeDocument(id: ID) {
      const d = db.documents.find((x) => x.id === id);
      if (!(await remove('documents', id))) return false;
      if (d?.storagePath) await sb().storage.from(BUCKET).remove([d.storagePath]);
      return true;
    },

    // ---------- assessments
    addAssessment(a: Without<Assessment, 'id' | 'requestedAt' | 'status' | 'notes'>) {
      const id = newId();
      void insert('assessments', { ...a, id, requestedAt: now(), status: 'Pending', notes: '' }, toRow({ ...a, id }, ['partnerId']));
    },
    setAssessmentStatus(id: ID, status: AssessmentStatus, notes?: string) {
      void update('assessments', id, notes === undefined ? { status } : { status, notes }, 'Only SSI GLOBAL staff can review assessments.');
    },

    // ---------- finance (staff only on the server)
    addPayment(p: Without<Payment, 'id' | 'invoiceNo'>) {
      const id = newId();
      const invoiceNo = `INV-${Date.now().toString(36).toUpperCase()}`;
      void insert('payments', { ...p, id, invoiceNo }, toRow({ ...p, id, invoiceNo }));
    },
    recordPayment(id: ID, amount: number) {
      const p = db.payments.find((x) => x.id === id);
      if (!p) return;
      const paid = Math.min(p.amount, p.paid + amount);
      void update('payments', id, { paid, status: paid >= p.amount ? 'Paid' : 'Partially Paid' });
    },
    removePayment(id: ID) {
      return remove('payments', id);
    },

    // ---------- tasks (staff only)
    addTask(t: Without<Task, 'id' | 'done'>) {
      const id = newId();
      void insert('tasks', { ...t, id, done: false }, toRow({ ...t, id }));
    },
    toggleTask(id: ID) {
      const t = db.tasks.find((x) => x.id === id);
      if (t) void update('tasks', id, { done: !t.done });
    },
    removeTask(id: ID) {
      return remove('tasks', id);
    },

    // ---------- announcements (staff only on the server)
    saveAnnouncement(a: Without<Announcement, 'id' | 'createdAt'> & { id?: ID }) {
      if (a.id) return void update('announcements', a.id, a);
      const id = newId();
      void insert('announcements', { ...a, id, createdAt: now() }, toRow({ ...a, id }));
    },
    setAnnouncementPublished(id: ID, published: boolean) {
      const a = db.announcements.find((x) => x.id === id);
      if (!a) return;
      const publishAt = published && new Date(a.publishAt) > new Date() ? a.publishAt : published ? now() : a.publishAt;
      void update('announcements', id, { published, publishAt });
    },
    removeAnnouncement(id: ID) {
      void remove('announcements', id);
    },

    // ---------- catalogue (staff only on the server)
    /** Resolves to the new provider's id once the database saved it (null if refused). */
    async addUniversity(u: Without<University, 'id'>) {
      const id = newId();
      return (await insert('universities', { ...u, id }, toRow({ ...u, id }))) ? id : null;
    },
    removeUniversity(id: ID) {
      void remove('universities', id).then((ok) => ok && setDb((d) => ({ ...d, courses: d.courses.filter((c) => c.universityId !== id) })));
    },
    addCourse(c: Without<Course, 'id'>) {
      const id = newId();
      void insert('courses', { ...c, id }, toRow({ ...c, id }));
    },
    updateCourse(id: ID, patch: Partial<Course>) {
      void update('courses', id, patch);
    },
    removeCourse(id: ID) {
      return remove('courses', id);
    },
    updateUniversity(id: ID, patch: Partial<University>) {
      void update('universities', id, patch);
    },
    addIntake(i: Without<CourseIntake, 'id'>) {
      const id = newId();
      void insert('courseIntakes', { ...i, id }, toRow({ ...i, id }), 'This intake could not be added (it may already exist for this course).');
    },
    updateIntake(id: ID, patch: Partial<CourseIntake>) {
      void update('courseIntakes', id, patch, 'This intake could not be saved (another intake may use the same month and year).');
    },
    removeIntake(id: ID) {
      return remove('courseIntakes', id);
    },
    /** Server-side, validated, transactional import (public.import_catalogue). */
    async importCatalogue(payload: unknown, overwrite: boolean) {
      const { data, error } = await sb().rpc('import_catalogue', { p: payload, p_overwrite: overwrite });
      if (error) throw new Error(error.message.includes('catalogue') ? error.message : 'The import was rejected by the server.');
      await load(['universities', 'courses', 'courseIntakes', 'blacklist']);
      return data as ImportSummary;
    },
  };

  // Permanent deletion: Super Admin only, never while previewing another account (enforced again by RLS).
  const canDelete = session?.userRole === 'super_admin' && !session?.previewOf;
  return { db, session, actions, loading, loadError, retryLoad: firstLoad, live, profilesRev, canDelete };
}

type StoreValue = ReturnType<typeof useStoreValue>;
/** Exported for the development gallery only (it feeds forms sample data). */
export const StoreContext = createContext<StoreValue | null>(null);
export type { StoreValue };

export function StoreProvider({ children }: { children: ReactNode }) {
  const value = useStoreValue();
  return <StoreContext.Provider value={value}>{children}</StoreContext.Provider>;
}

export function useStore() {
  const ctx = useContext(StoreContext);
  if (!ctx) throw new Error('useStore must be used inside <StoreProvider>');
  return ctx;
}

/**
 * Role-scoped view for rendering. The server has already filtered rows by RLS; this
 * additionally narrows a staff member's partner preview to that partner.
 */
export function useScoped() {
  const { db, session } = useStore();
  const partnerId = session?.role === 'client' ? session.partnerId : undefined;
  return useMemo(() => {
    const own = <T extends { partnerId: ID }>(rows: T[]) => (partnerId ? rows.filter((r) => r.partnerId === partnerId) : rows);
    const announcements = db.announcements.filter((a) => !partnerId || a.audience === 'all' || a.audience.includes(partnerId));
    return {
      isAdmin: !partnerId,
      partnerId,
      userRole: session?.userRole,
      partner: partnerId ? db.partners.find((p) => p.id === partnerId) : undefined,
      students: own(db.students),
      applications: own(db.applications),
      documents: own(db.documents),
      assessments: own(db.assessments),
      payments: own(db.payments),
      activities: partnerId ? db.activities.filter((a) => a.partnerId === partnerId || a.kind === 'update') : db.activities,
      announcements,
      universities: db.universities,
      courses: db.courses,
      partners: db.partners,
      base: partnerId ? '/client' : session?.role === 'staff' ? '/staff' : '/admin',
    };
  }, [db, partnerId, session?.userRole, session?.role]);
}

/** Lookup helpers shared by many pages. */
export function useLookup() {
  const { db } = useStore();
  return useMemo(() => {
    const byId = <T extends { id: ID }>(rows: T[]) => new Map(rows.map((r) => [r.id, r]));
    return {
      student: byId(db.students),
      partner: byId(db.partners),
      university: byId(db.universities),
      course: byId(db.courses),
    };
  }, [db]);
}
