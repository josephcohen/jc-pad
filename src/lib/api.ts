/** Typed client for the library API. Every call bypasses the HTTP cache. */
import type { SearchHit, Sheet, SheetMeta, Tree } from "./types";

export class ApiError extends Error {
  constructor(
    message: string,
    public status: number,
  ) {
    super(message);
  }
}

async function call<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, {
    cache: "no-store",
    ...init,
    headers: init?.body ? { "Content-Type": "application/json", ...init.headers } : init?.headers,
  });
  const data: unknown = await res.json().catch(() => null);
  if (!res.ok) {
    const msg = (data as { error?: string } | null)?.error ?? res.statusText;
    throw new ApiError(msg, res.status);
  }
  return data as T;
}

const q = (params: Record<string, string>) => new URLSearchParams(params).toString();
const json = (method: string, body: unknown): RequestInit => ({ method, body: JSON.stringify(body) });

export const api = {
  tree: () => call<Tree>("/api/tree"),
  listSheets: (group: string, query = "") => call<SheetMeta[]>(`/api/sheet?${q({ group, q: query })}`),
  readSheet: (path: string, init?: RequestInit) => call<Sheet>(`/api/sheet?${q({ path })}`, init),
  createSheet: (group: string, content = "") => call<Sheet>("/api/sheet", json("POST", { group, content })),
  duplicateSheet: (path: string) => call<Sheet>("/api/sheet", json("POST", { duplicate: path })),
  saveSheet: (path: string, content: string, keepalive = false) =>
    call<Sheet>("/api/sheet", { ...json("PUT", { path, content }), keepalive }),
  renameSheet: (path: string, title: string) => call<Sheet>("/api/sheet", json("PUT", { path, title })),
  trashSheet: (path: string) => call<{ trashed: string }>(`/api/sheet?${q({ path })}`, { method: "DELETE" }),
  createGroup: (parent: string, name: string) => call<{ path: string }>("/api/group", json("POST", { parent, name })),
  renameGroup: (path: string, name: string) => call<{ path: string }>("/api/group", json("PATCH", { path, name })),
  trashGroup: (path: string) => call<{ trashed: string }>(`/api/group?${q({ path })}`, { method: "DELETE" }),
  emptyTrash: () => call<{ ok: true }>("/api/trash", { method: "DELETE" }),
  search: (query: string) => call<SearchHit[]>(`/api/search?${q({ q: query })}`),
};
