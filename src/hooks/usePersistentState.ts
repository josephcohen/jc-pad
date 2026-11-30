"use client";

import { useCallback, useMemo, useSyncExternalStore } from "react";

const PREFIX = "ecpad.";
const listeners = new Set<() => void>();
/** Values written this session; keeps the UI working when storage is blocked. */
const memory = new Map<string, string>();

function read(key: string): string | null {
  const m = memory.get(key);
  if (m !== undefined) return m;
  try {
    return window.localStorage.getItem(PREFIX + key);
  } catch {
    return null;
  }
}

function subscribe(cb: () => void) {
  listeners.add(cb);
  const onStorage = (e: StorageEvent) => {
    if (e.key?.startsWith(PREFIX)) memory.delete(e.key.slice(PREFIX.length));
    cb();
  };
  window.addEventListener("storage", onStorage);
  return () => {
    listeners.delete(cb);
    window.removeEventListener("storage", onStorage);
  };
}

/** Read a persisted value outside React (e.g. once on mount, before hydration settles). */
export function readPersisted<T>(key: string, fallback: T): T {
  const raw = read(key);
  if (raw === null) return fallback;
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

/**
 * JSON state persisted in localStorage (per-browser UI conveniences only:
 * pane widths, collapsed panes, theme, last selection). SSR renders the default.
 */
export function usePersistentState<T>(key: string, initial: T): [T, (next: T | ((prev: T) => T)) => void] {
  const raw = useSyncExternalStore(
    subscribe,
    () => read(key),
    () => null,
  );
  const value = useMemo<T>(() => {
    if (raw === null) return initial;
    try {
      return JSON.parse(raw) as T;
    } catch {
      return initial;
    }
    // `initial` is a default; changes to it should not re-derive stored state.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [raw]);

  const set = useCallback(
    (next: T | ((prev: T) => T)) => {
      const current = (() => {
        const r = read(key);
        if (r === null) return initial;
        try {
          return JSON.parse(r) as T;
        } catch {
          return initial;
        }
      })();
      const resolved = typeof next === "function" ? (next as (prev: T) => T)(current) : next;
      const json = JSON.stringify(resolved);
      memory.set(key, json);
      try {
        window.localStorage.setItem(PREFIX + key, json);
      } catch {
        /* storage unavailable: state just won't persist */
      }
      listeners.forEach((l) => l());
    },
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [key],
  );

  return [value, set];
}
