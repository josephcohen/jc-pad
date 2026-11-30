// The `pos` Edge Function: JC Pad's API (docs/backend-api.md). Every request carries
// `Authorization: Bearer <app key>`; the key's SHA-256 must be in app_keys. Replies are JSON;
// errors are {"error": "<short fixed phrase>"} and never repeat what the client sent.
//
//   GET  /api/reader?limit&cursor        Read Later list, newest first, unarchived
//   GET  /api/reader/<id>                one item with its Markdown
//   POST /api/reader                     save {url, title?, html?} (JSON or form)
//   POST /api/reader/<id>/archive
//   POST /api/capture, /api/capture/smart/auto   {text, url?, source?}
//   GET  /api/capture/call-sheet         key check, writes nothing
//   GET  /api/captures?limit             unfiled captures, oldest first
//   POST /api/captures/<id>/filed        {path}
//   GET  /api/feedback                   newest first, with tasks
//   POST /api/feedback                   {text, platform, appVersion, replyTo?, mediaPath?}
//   POST /api/feedback/<id>/status       {status: planned|wont_do|new, resolution?}
//   POST /api/feedback/media             a signed upload URL for a recording
//
// Status codes: 400 bad input, 401 unauthorized, 404 not found, 405 method not allowed,
// 409 not waiting for input (an answer to an item that asked nothing), 413 too large,
// 429 too much feedback today, 500 server error.

import { decodeCursor, encodeCursor } from './cursor.ts';
import { extractArticle } from './extract.ts';
import { type FetchDeps, fetchPage } from './fetch_page.ts';
import { route } from './routes.ts';
import { type FeedbackRow, type ReaderContent, type ReaderSummaryRow, type Store, StoreRefused } from './store.ts';
import * as v from './validate.ts';

export interface Deps {
  store: Store;
  fetchDeps: FetchDeps;
  /** A new recording's object name. Tests make it predictable. */
  newMediaName?: () => string;
}

/** A request body of at most this many bytes: a 5 MB page as JSON, plus room. */
export const MAX_BODY_BYTES = 12 * 1024 * 1024;

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, content-type, x-client-info, apikey',
  'Access-Control-Max-Age': '86400',
};

function reply(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...CORS },
  });
}

const err = (status: number, error: string) => reply(status, { error });

/** ISO 8601 with milliseconds, UTC, from a PostgREST timestamp. */
export function iso(ts: string): string;
export function iso(ts: string | null): string | null;
export function iso(ts: string | null): string | null {
  return ts === null ? null : new Date(ts).toISOString();
}

export async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

/** The bearer key, or null. */
export function bearer(req: Request): string | null {
  const m = (req.headers.get('authorization') ?? '').match(/^Bearer\s+(\S+)\s*$/i);
  if (!m || m[1].length > 512) return null;
  return m[1];
}

class BodyError extends Error {
  constructor(readonly status: number, readonly phrase: string) {
    super(phrase);
  }
}

async function readBytes(req: Request, max: number): Promise<Uint8Array> {
  const declared = Number(req.headers.get('content-length') ?? '0');
  if (declared > max) throw new BodyError(413, 'too large');
  if (!req.body) return new Uint8Array();
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      reader.cancel().catch(() => {});
      throw new BodyError(413, 'too large');
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) {
    out.set(c, at);
    at += c.byteLength;
  }
  return out;
}

/**
 * The body as an object: JSON, or a form (application/x-www-form-urlencoded or multipart, as
 * iOS Shortcuts sends). A body that starts with "{" is read as JSON whatever its type says.
 */
export async function readBody(req: Request, max = MAX_BODY_BYTES): Promise<Record<string, unknown>> {
  const bytes = await readBytes(req, max);
  const type = (req.headers.get('content-type') ?? '').toLowerCase();
  if (type.startsWith('multipart/form-data')) {
    let form: FormData;
    try {
      form = await new Response(bytes as unknown as BodyInit, { headers: { 'content-type': req.headers.get('content-type')! } }).formData();
    } catch {
      throw new BodyError(400, 'bad form');
    }
    const out: Record<string, unknown> = {};
    for (const [k, val] of form.entries()) if (typeof val === 'string') out[k] = val;
    return out;
  }
  let text: string;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    throw new BodyError(400, 'bad json');
  }
  if (text.trim() === '') return {};
  if (type.startsWith('application/x-www-form-urlencoded') && !text.trimStart().startsWith('{')) {
    return Object.fromEntries(new URLSearchParams(text));
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new BodyError(400, 'bad json');
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) throw new BodyError(400, 'bad json');
  return parsed as Record<string, unknown>;
}

function summary(r: ReaderSummaryRow) {
  return { id: r.id, url: r.url, title: r.title, savedAt: iso(r.saved_at) };
}

function feedbackItem(f: FeedbackRow) {
  const tasks = [...(f.feedback_tasks ?? [])].sort((a, b) => a.created_at.localeCompare(b.created_at) || a.id.localeCompare(b.id));
  return {
    id: f.id,
    text: f.text,
    platform: f.platform,
    appVersion: f.app_version,
    status: f.status,
    resolution: f.resolution,
    replyTo: f.reply_to,
    hasMedia: f.media_path !== null,
    createdAt: iso(f.created_at),
    updatedAt: iso(f.updated_at),
    tasks: tasks.map((t) => ({
      id: t.id,
      title: t.title,
      status: t.status,
      detail: t.detail,
      commitRef: t.commit_ref,
      updatedAt: iso(t.updated_at),
    })),
  };
}

/** The article for a save: from the HTML the client sent, else fetched. Never throws. */
async function articleFor(save: v.ReaderSave, deps: Deps): Promise<ReaderContent> {
  let html = save.html;
  let base = save.url;
  if (html === null) {
    try {
      const page = await fetchPage(save.url, deps.fetchDeps);
      html = page.html;
      base = page.finalUrl;
    } catch (e) {
      console.warn('reader: fetch refused or failed:', e instanceof Error ? e.message : 'unknown');
    }
  }
  const article = html === null ? null : extractArticle(html, base);
  return {
    title: save.title ?? article?.title ?? v.cut(save.url, v.LIMITS.titleChars),
    byline: article?.byline ?? null,
    site_name: article?.siteName ?? null,
    markdown: article?.markdown ?? '',
  };
}

async function saveReader(body: Record<string, unknown>, deps: Deps): Promise<Response> {
  const save = v.readerSave(body);
  if (!save.ok) return err(save.error === 'too large' ? 413 : 400, save.error);
  const { store } = deps;
  const existing = await store.readerByUrl(save.value.url);
  if (existing) {
    if (existing.archived) await store.readerUnarchive(existing.row.id);
    if (!existing.empty) return reply(200, { item: summary(existing.row) });
    const content = await articleFor(save.value, deps);
    if (content.markdown === '') return reply(200, { item: summary(existing.row) });
    const updated = await store.readerUpdate(existing.row.id, content);
    return reply(200, { item: summary(updated ?? existing.row) });
  }
  const content = await articleFor(save.value, deps);
  const inserted = await store.readerInsert(save.value.url, content);
  if (inserted) return reply(201, { item: summary(inserted) });
  // Saved by a concurrent request in the meantime.
  const now = await store.readerByUrl(save.value.url);
  if (!now) throw new Error('read_later: insert conflicted but no row');
  return reply(200, { item: summary(now.row) });
}

export function makeHandler(deps: Deps): (req: Request) => Promise<Response> {
  const { store } = deps;
  const newMediaName = deps.newMediaName ?? (() => `${crypto.randomUUID()}.mp4`);

  return async (req) => {
    if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
    try {
      const key = bearer(req);
      if (key === null || !(await store.appKeyExists(await sha256Hex(key)))) return err(401, 'unauthorized');

      const url = new URL(req.url);
      const match = route(req.method, url.pathname);
      if (match.kind === 'not_found') return err(404, 'not found');
      if (match.kind === 'method') return err(405, 'method not allowed');
      const id = match.id;
      if (id !== undefined && !v.isUuid(id)) return err(404, 'not found');

      switch (match.name) {
        case 'reader.list': {
          const limit = v.parseLimit(url.searchParams.get('limit'), 100, 100);
          if (!limit.ok) return err(400, limit.error);
          const rawCursor = url.searchParams.get('cursor');
          const cursor = rawCursor === null || rawCursor === '' ? null : decodeCursor(rawCursor);
          if (rawCursor !== null && rawCursor !== '' && cursor === null) return err(400, 'bad cursor');
          // One more than asked, to know whether there is a next page.
          const rows = await store.readerPage(limit.value + 1, cursor);
          const page = rows.slice(0, limit.value);
          const last = page[page.length - 1];
          const nextCursor = rows.length > limit.value && last ? encodeCursor({ savedAt: last.saved_at, id: last.id }) : null;
          return reply(200, { items: page.map(summary), nextCursor });
        }
        case 'reader.get': {
          const r = await store.readerItem(id!);
          if (!r) return err(404, 'not found');
          return reply(200, {
            item: {
              id: r.id,
              url: r.url,
              title: r.title,
              byline: r.byline,
              siteName: r.site_name,
              savedAt: iso(r.saved_at),
              archivedAt: iso(r.archived_at),
              markdown: r.markdown,
            },
          });
        }
        case 'reader.save':
          return await saveReader(await readBody(req), deps);
        case 'reader.archive':
          return (await store.readerArchive(id!)) ? reply(200, { ok: true }) : err(404, 'not found');

        case 'capture.create': {
          const c = v.captureCreate(await readBody(req));
          if (!c.ok) return err(400, c.error);
          const newId = await store.captureInsert(c.value.text, c.value.url, c.value.source);
          return reply(201, { ok: true, type: 'capture', id: newId });
        }
        case 'capture.check':
          return reply(200, { ok: true });
        case 'captures.list': {
          const limit = v.parseLimit(url.searchParams.get('limit'), 200, 100);
          if (!limit.ok) return err(400, limit.error);
          const rows = await store.capturesUnfiled(limit.value);
          return reply(200, {
            items: rows.map((c) => ({ id: c.id, text: c.text, url: c.url, source: c.source, createdAt: iso(c.created_at) })),
          });
        }
        case 'captures.filed': {
          const p = v.filedPath(await readBody(req));
          if (!p.ok) return err(400, p.error);
          return (await store.captureFiled(id!, p.value)) ? reply(200, { ok: true }) : err(404, 'not found');
        }

        case 'feedback.list': {
          const rows = await store.feedbackList(200);
          return reply(200, { items: rows.map(feedbackItem) });
        }
        case 'feedback.create': {
          const f = v.feedbackCreate(await readBody(req));
          if (!f.ok) return err(400, f.error);
          try {
            const newId = await store.feedbackInsert({
              text: f.value.text,
              platform: f.value.platform,
              app_version: f.value.appVersion,
              reply_to: f.value.replyTo,
              media_path: f.value.mediaPath,
            });
            return reply(201, { id: newId });
          } catch (e) {
            if (!(e instanceof StoreRefused)) throw e;
            if (e.code === 'rate_limited') return err(429, 'too much feedback today');
            if (e.code === 'not_waiting') return err(409, 'not waiting for input');
            return err(400, 'bad feedback');
          }
        }
        case 'feedback.status': {
          const s = v.feedbackStatus(await readBody(req));
          if (!s.ok) return err(400, s.error);
          return (await store.feedbackSetStatus(id!, s.value.status, s.value.resolution))
            ? reply(200, { ok: true })
            : err(404, 'not found');
        }
        case 'feedback.media': {
          const path = newMediaName();
          const { uploadUrl, token } = await store.mediaUploadUrl(path);
          return reply(200, { path, uploadUrl, token });
        }
      }
    } catch (e) {
      if (e instanceof BodyError) return err(e.status, e.phrase);
      console.error('pos failed:', e instanceof Error ? e.message : 'unknown');
      return err(500, 'server error');
    }
  };
}
