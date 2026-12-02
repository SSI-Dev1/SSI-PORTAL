// Browser cache for portal data (IndexedDB), so a page refresh shows the last data at once and only
// downloads what changed. Entries are per signed-in user and are cleared on sign-out. Every call fails
// soft: private windows, blocked storage or a full disk simply mean no cache.

const DB_NAME = 'ssi-cache';
const STORE = 'kv';
/** Bump when the shape of cached data changes, so old entries are ignored. */
export const CACHE_SCHEMA = 1;

let dbp: Promise<IDBDatabase | null> | null = null;
function open(): Promise<IDBDatabase | null> {
  if (dbp) return dbp;
  dbp = new Promise((resolve) => {
    try {
      if (typeof indexedDB === 'undefined') return resolve(null);
      const req = indexedDB.open(DB_NAME, 1);
      req.onupgradeneeded = () => req.result.createObjectStore(STORE);
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => resolve(null);
      req.onblocked = () => resolve(null);
    } catch {
      resolve(null);
    }
  });
  return dbp;
}

const withTimeout = <T,>(p: Promise<T>, ms: number, fallback: T) =>
  Promise.race([p, new Promise<T>((r) => setTimeout(() => r(fallback), ms))]);

export async function cacheGet<T>(key: string): Promise<T | null> {
  const db = await withTimeout(open(), 1500, null);
  if (!db) return null;
  return withTimeout(new Promise<T | null>((resolve) => {
    try {
      const req = db.transaction(STORE, 'readonly').objectStore(STORE).get(key);
      req.onsuccess = () => {
        const v = req.result as { schema?: number; value?: T } | undefined;
        resolve(v && v.schema === CACHE_SCHEMA ? (v.value ?? null) : null);
      };
      req.onerror = () => resolve(null);
    } catch {
      resolve(null);
    }
  }), 2000, null);
}

export async function cacheSet(key: string, value: unknown): Promise<void> {
  const db = await open();
  if (!db) return;
  try {
    db.transaction(STORE, 'readwrite').objectStore(STORE).put({ schema: CACHE_SCHEMA, value }, key);
  } catch {
    /* quota or unserialisable value: skip */
  }
}

/** Removes every cached entry (sign-out). */
export async function cacheClear(): Promise<void> {
  const db = await open();
  if (!db) return;
  try {
    db.transaction(STORE, 'readwrite').objectStore(STORE).clear();
  } catch {
    /* ignore */
  }
}
