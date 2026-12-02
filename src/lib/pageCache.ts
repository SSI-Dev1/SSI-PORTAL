// Page data kept in memory for this browser tab, so going back to a page shows what it already loaded at once.
// Each page still re-checks the server quietly in the background (and on realtime changes); while it does, the
// top bar shows "Updating…". Cleared on sign-out. Nothing here is written to disk.
import { useCallback, useState, useSyncExternalStore } from 'react';

const MAX = 120;
const mem = new Map<string, unknown>();

function remember(key: string, value: unknown) {
  mem.delete(key);
  mem.set(key, value);
  if (mem.size > MAX) mem.delete(mem.keys().next().value as string);
}

export const hasCached = (key: string | null | undefined) => !!key && mem.has(key);

/** Removes everything (sign-out, account switch). */
export function clearPageCache() {
  mem.clear();
}

type Updater<T> = T | ((prev: T) => T);

/**
 * useState that survives leaving and re-opening a page. `key` names the data (include the arguments, e.g. filters);
 * `null` disables caching. When the key changes to one never loaded, `keepPrevious` keeps the last value on screen
 * (otherwise the initial value is used).
 */
export function useCached<T>(key: string | null, initial: T, keepPrevious = false): [T, (v: Updater<T>) => void] {
  const [state, setState] = useState<{ k: string | null; v: T }>(() => ({ k: key, v: key && mem.has(key) ? (mem.get(key) as T) : initial }));
  let current = state;
  if (state.k !== key) {
    current = { k: key, v: key && mem.has(key) ? (mem.get(key) as T) : keepPrevious ? state.v : initial };
    setState(current); // adjusting state while rendering for a new key (React's documented pattern)
  }
  const set = useCallback(
    (v: Updater<T>) => {
      setState((s) => {
        const base = s.k === key ? s.v : key && mem.has(key) ? (mem.get(key) as T) : s.v;
        const next = typeof v === 'function' ? (v as (p: T) => T)(base) : v;
        if (key) remember(key, next);
        return { k: key, v: next };
      });
    },
    [key],
  );
  return [current.v, set];
}

// ---------------------------------------------------------------- "Updating…" indicator
let busy = 0;
const listeners = new Set<() => void>();
const emit = () => listeners.forEach((l) => l());

/** Marks a background refresh of data already on screen; the top bar shows "Updating…" until it settles. */
export function trackRefresh<T>(p: PromiseLike<T>): Promise<T> {
  busy += 1;
  emit();
  return Promise.resolve(p).finally(() => {
    busy = Math.max(0, busy - 1);
    emit();
  });
}

export function useUpdating() {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => busy > 0,
    () => false,
  );
}
