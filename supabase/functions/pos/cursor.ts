// The Read Later list's page cursor. Opaque to the client: base64url of "<saved_at>|<id>" for
// the last item of the page. saved_at is kept exactly as the database returned it (with its
// microseconds), so the next page starts right after that item even when two were saved in the
// same millisecond.

export interface Cursor {
  savedAt: string;
  id: string;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
// What PostgREST returns for a timestamptz, and the plain ISO form with "Z".
const TIMESTAMP = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:\d{2})$/;

function toBase64Url(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let binary = '';
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function fromBase64Url(text: string): string | null {
  if (!/^[A-Za-z0-9_-]+$/.test(text)) return null;
  const padded = text.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (text.length % 4)) % 4);
  try {
    const binary = atob(padded);
    const bytes = Uint8Array.from(binary, (c) => c.charCodeAt(0));
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    return null;
  }
}

export function encodeCursor(c: Cursor): string {
  return toBase64Url(`${c.savedAt}|${c.id}`);
}

/** The cursor, or null when the text is not one this function made. */
export function decodeCursor(text: string): Cursor | null {
  if (text.length === 0 || text.length > 200) return null;
  const raw = fromBase64Url(text);
  if (raw === null) return null;
  const bar = raw.indexOf('|');
  if (bar < 0) return null;
  const savedAt = raw.slice(0, bar);
  const id = raw.slice(bar + 1);
  if (!TIMESTAMP.test(savedAt) || Number.isNaN(Date.parse(savedAt)) || !UUID.test(id)) return null;
  return { savedAt, id };
}
