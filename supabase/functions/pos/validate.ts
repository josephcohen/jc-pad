// Request validation for the API (docs/backend-api.md). Every check returns either the clean
// value or a short fixed error phrase; no phrase ever includes what the client sent.

export type Checked<T> = { ok: true; value: T } | { ok: false; error: string };

const ok = <T>(value: T): Checked<T> => ({ ok: true, value });
const fail = <T>(error: string): Checked<T> => ({ ok: false, error });

export const LIMITS = {
  urlChars: 2048,
  titleChars: 500,
  htmlChars: 5_000_000,
  captureChars: 12_000,
  sourceChars: 40,
  pathChars: 1024,
  feedbackChars: 5000,
  appVersionChars: 40,
  resolutionChars: 2000,
} as const;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const MEDIA_PATH = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.mp4$/;

/** A lowercase UUID with dashes, as the database returns them. */
export function isUuid(value: unknown): value is string {
  return typeof value === 'string' && UUID.test(value);
}

/** A ?limit= value: absent means the default, otherwise a whole number from 1 to max. */
export function parseLimit(raw: string | null, max: number, fallback: number): Checked<number> {
  if (raw === null) return ok(fallback);
  if (!/^[0-9]{1,6}$/.test(raw)) return fail('bad limit');
  const n = Number(raw);
  return n >= 1 && n <= max ? ok(n) : fail('bad limit');
}

/**
 * An http or https URL of at most 2048 characters, without a user name or password, in the
 * WHATWG parser's normal form and without its #fragment (so the same page saves once).
 */
export function parseWebUrl(value: unknown): Checked<string> {
  if (typeof value !== 'string') return fail('bad url');
  const text = value.trim();
  if (text.length === 0 || text.length > LIMITS.urlChars) return fail('bad url');
  let url: URL;
  try {
    url = new URL(text);
  } catch {
    return fail('bad url');
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return fail('bad url');
  if (url.username !== '' || url.password !== '' || url.hostname === '') return fail('bad url');
  url.hash = '';
  const href = url.href;
  return href.length <= LIMITS.urlChars ? ok(href) : fail('bad url');
}

/** Cuts text to at most `max` UTF-16 units without splitting a surrogate pair. */
export function cut(text: string, max: number): string {
  if (text.length <= max) return text;
  let end = max;
  const code = text.charCodeAt(end - 1);
  if (code >= 0xd800 && code <= 0xdbff) end -= 1;
  return text.slice(0, end);
}

/** Collapses whitespace (titles and names arrive with newlines and tabs from HTML). */
export function oneLine(text: string): string {
  return text.replace(/\s+/g, ' ').trim();
}

type Body = Record<string, unknown>;

export interface ReaderSave {
  url: string;
  title: string | null;
  html: string | null;
}

export function readerSave(body: Body): Checked<ReaderSave> {
  const url = parseWebUrl(body.url);
  if (!url.ok) return fail(url.error);
  let title: string | null = null;
  if (body.title !== undefined && body.title !== null) {
    if (typeof body.title !== 'string') return fail('bad title');
    const t = oneLine(body.title);
    title = t === '' ? null : cut(t, LIMITS.titleChars);
  }
  let html: string | null = null;
  if (body.html !== undefined && body.html !== null) {
    if (typeof body.html !== 'string') return fail('bad html');
    if (body.html.length > LIMITS.htmlChars) return fail('too large');
    html = body.html.trim() === '' ? null : body.html;
  }
  return ok({ url: url.value, title, html });
}

export interface CaptureCreate {
  text: string;
  url: string | null;
  source: string;
}

export function captureCreate(body: Body): Checked<CaptureCreate> {
  const text = body.text;
  if (typeof text !== 'string' || text.trim().length === 0 || text.length > LIMITS.captureChars) {
    return fail('bad text');
  }
  let url: string | null = null;
  if (body.url !== undefined && body.url !== null && body.url !== '') {
    const u = parseWebUrl(body.url);
    if (!u.ok) return fail(u.error);
    url = u.value;
  }
  let source = 'app';
  if (body.source !== undefined && body.source !== null && body.source !== '') {
    if (typeof body.source !== 'string') return fail('bad source');
    const s = body.source.trim();
    if (s.length === 0 || s.length > LIMITS.sourceChars) return fail('bad source');
    source = s;
  }
  return ok({ text, url, source });
}

export function filedPath(body: Body): Checked<string> {
  const path = body.path;
  if (typeof path !== 'string') return fail('bad path');
  const p = path.trim();
  if (p.length === 0 || p.length > LIMITS.pathChars) return fail('bad path');
  return ok(p);
}

export type Platform = 'ios' | 'macos';

export interface FeedbackCreate {
  text: string;
  platform: Platform;
  appVersion: string | null;
  replyTo: string | null;
  mediaPath: string | null;
}

export function feedbackCreate(body: Body): Checked<FeedbackCreate> {
  const text = body.text;
  if (typeof text !== 'string' || text.trim().length === 0 || text.trim().length > LIMITS.feedbackChars) {
    return fail('bad text');
  }
  if (body.platform !== 'ios' && body.platform !== 'macos') return fail('bad platform');
  let appVersion: string | null = null;
  if (body.appVersion !== undefined && body.appVersion !== null) {
    if (typeof body.appVersion !== 'string' || body.appVersion.length > LIMITS.appVersionChars) {
      return fail('bad app version');
    }
    appVersion = body.appVersion;
  }
  let replyTo: string | null = null;
  if (body.replyTo !== undefined && body.replyTo !== null) {
    if (!isUuid(body.replyTo)) return fail('bad reply to');
    replyTo = body.replyTo;
  }
  let mediaPath: string | null = null;
  if (body.mediaPath !== undefined && body.mediaPath !== null) {
    if (typeof body.mediaPath !== 'string' || !MEDIA_PATH.test(body.mediaPath)) return fail('bad media path');
    mediaPath = body.mediaPath;
  }
  return ok({ text, platform: body.platform, appVersion, replyTo, mediaPath });
}

/** The statuses the app may set (the runner sets the others through its own functions). */
export type AppStatus = 'planned' | 'wont_do' | 'new';

export interface FeedbackStatus {
  status: AppStatus;
  resolution: string | null;
}

export function feedbackStatus(body: Body): Checked<FeedbackStatus> {
  const status = body.status;
  if (status !== 'planned' && status !== 'wont_do' && status !== 'new') return fail('bad status');
  let resolution: string | null = null;
  if (body.resolution !== undefined && body.resolution !== null) {
    if (typeof body.resolution !== 'string' || body.resolution.length > LIMITS.resolutionChars) {
      return fail('bad resolution');
    }
    resolution = body.resolution;
  }
  return ok({ status, resolution });
}
