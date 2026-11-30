/** Shared types between route handlers and the client. Paths are POSIX, relative to LIBRARY_DIR. */

export interface GroupNode {
  name: string;
  /** "" is the library root (shown as "Inbox"). */
  path: string;
  /** Sheets directly inside this group. */
  sheetCount: number;
  groups: GroupNode[];
}

export interface Tree {
  root: GroupNode;
  allCount: number;
  trashCount: number;
}

export interface SheetMeta {
  path: string;
  title: string;
  excerpt: string;
  /** ms since epoch */
  mtime: number;
}

export interface Sheet {
  path: string;
  content: string;
  mtime: number;
}

export interface SearchHit extends SheetMeta {
  group: string;
  snippet: string;
}

/** Special group ids used by the UI (never real folders except TRASH). */
export const ALL_SHEETS = "*";
export const INBOX = "";
export const TRASH = ".trash";
