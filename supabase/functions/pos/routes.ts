// Maps a request's method and path to one of the API's routes (docs/backend-api.md).
//
// Supabase hands the function the path after /functions/v1, so a request to
// https://<ref>.supabase.co/functions/v1/pos/api/reader arrives as /pos/api/reader. The leading
// /pos (and a leading /functions/v1, should a proxy keep it) is stripped before matching.

export type RouteName =
  | 'reader.list'
  | 'reader.save'
  | 'reader.get'
  | 'reader.archive'
  | 'capture.create'
  | 'capture.check'
  | 'captures.list'
  | 'captures.filed'
  | 'feedback.list'
  | 'feedback.create'
  | 'feedback.media'
  | 'feedback.status';

export type RouteMatch =
  | { kind: 'route'; name: RouteName; id?: string }
  | { kind: 'not_found' }
  | { kind: 'method' };

interface Pattern {
  method: 'GET' | 'POST';
  /** Path segments after the prefix; ':id' matches any one segment. */
  segments: string[];
  name: RouteName;
}

const PATTERNS: Pattern[] = [
  { method: 'GET', segments: ['api', 'reader'], name: 'reader.list' },
  { method: 'POST', segments: ['api', 'reader'], name: 'reader.save' },
  { method: 'GET', segments: ['api', 'reader', ':id'], name: 'reader.get' },
  { method: 'POST', segments: ['api', 'reader', ':id', 'archive'], name: 'reader.archive' },
  { method: 'POST', segments: ['api', 'capture'], name: 'capture.create' },
  { method: 'POST', segments: ['api', 'capture', 'smart', 'auto'], name: 'capture.create' },
  { method: 'GET', segments: ['api', 'capture', 'call-sheet'], name: 'capture.check' },
  { method: 'GET', segments: ['api', 'captures'], name: 'captures.list' },
  { method: 'POST', segments: ['api', 'captures', ':id', 'filed'], name: 'captures.filed' },
  { method: 'GET', segments: ['api', 'feedback'], name: 'feedback.list' },
  { method: 'POST', segments: ['api', 'feedback'], name: 'feedback.create' },
  { method: 'POST', segments: ['api', 'feedback', 'media'], name: 'feedback.media' },
  { method: 'POST', segments: ['api', 'feedback', ':id', 'status'], name: 'feedback.status' },
];

/** The path with the function's own prefix removed: "/pos/api/reader" becomes "/api/reader". */
export function stripPrefix(pathname: string): string {
  let p = pathname.replace(/^\/functions\/v1(?=\/|$)/, '');
  p = p.replace(/^\/pos(?=\/|$)/, '');
  return p === '' ? '/' : p;
}

function matches(pattern: string[], segments: string[]): string | undefined | false {
  if (pattern.length !== segments.length) return false;
  let id: string | undefined;
  for (let i = 0; i < pattern.length; i++) {
    if (pattern[i] === ':id') id = segments[i];
    else if (pattern[i] !== segments[i]) return false;
  }
  return id;
}

/**
 * The route for a method and a raw pathname. A path that exists with another method is
 * {kind: 'method'}; anything else unknown is {kind: 'not_found'}. A trailing slash is ignored.
 * An :id segment is returned as sent (percent-decoded); the handler validates it.
 */
export function route(method: string, pathname: string): RouteMatch {
  const path = stripPrefix(pathname).replace(/\/+$/, '');
  let segments: string[];
  try {
    segments = path.split('/').slice(1).map((s) => decodeURIComponent(s));
  } catch {
    return { kind: 'not_found' };
  }
  if (segments.some((s) => s === '')) return { kind: 'not_found' };
  let otherMethod = false;
  for (const p of PATTERNS) {
    const m = matches(p.segments, segments);
    if (m === false) continue;
    // A literal segment wins over :id ("feedback/media" is not the item "media").
    if (p.method === method) return m === undefined ? { kind: 'route', name: p.name } : { kind: 'route', name: p.name, id: m };
    otherMethod = true;
  }
  return otherMethod ? { kind: 'method' } : { kind: 'not_found' };
}
