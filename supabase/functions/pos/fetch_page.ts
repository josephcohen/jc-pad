// Fetches a web page for Read Later, server side, without letting a saved link reach anything
// that is not on the public internet. http and https only; every host (the first one and each
// redirect's) is resolved first and refused unless all its addresses are public (address.ts);
// redirects are followed by hand, at most five; ten seconds in all; at most 5 MB of body.
//
// What remains: fetch() resolves the name again after the check, so a host whose DNS answer
// changes between the two lookups (DNS rebinding) could still be reached. The Edge Runtime
// offers no way to connect to a checked address while keeping TLS name checks.

import { isAddressLiteral, isLocalName, isPublicAddress } from './address.ts';

export interface FetchDeps {
  /** Every A and AAAA address of a host name. Throws or returns [] when there is none. */
  resolve(hostname: string): Promise<string[]>;
  fetch(url: string, init: RequestInit): Promise<Response>;
}

export interface FetchLimits {
  timeoutMs: number;
  maxBytes: number;
  maxRedirects: number;
}

export const FETCH_LIMITS: FetchLimits = { timeoutMs: 10_000, maxBytes: 5 * 1024 * 1024, maxRedirects: 5 };

/** Why a page was not fetched. The reason is for logs and tests, never for the client. */
export class FetchRefused extends Error {
  constructor(readonly reason: string) {
    super(reason);
  }
}

export interface FetchedPage {
  html: string;
  finalUrl: string;
}

export async function liveResolve(hostname: string): Promise<string[]> {
  const out: string[] = [];
  for (const type of ['A', 'AAAA'] as const) {
    try {
      out.push(...(await Deno.resolveDns(hostname, type)));
    } catch {
      // No record of this type.
    }
  }
  return out;
}

export const liveFetchDeps: FetchDeps = { resolve: liveResolve, fetch: (url, init) => fetch(url, init) };

/** Refuses a URL the server must not request: not http(s), credentials, or a non-public host. */
export async function checkTarget(url: URL, deps: Pick<FetchDeps, 'resolve'>): Promise<void> {
  if (url.protocol !== 'http:' && url.protocol !== 'https:') throw new FetchRefused('scheme');
  if (url.username !== '' || url.password !== '') throw new FetchRefused('credentials');
  const host = url.hostname;
  if (isAddressLiteral(host)) {
    if (!isPublicAddress(host)) throw new FetchRefused('address');
    return;
  }
  if (isLocalName(host)) throw new FetchRefused('local name');
  let addresses: string[];
  try {
    addresses = await deps.resolve(host);
  } catch {
    throw new FetchRefused('dns');
  }
  if (addresses.length === 0) throw new FetchRefused('dns');
  if (!addresses.every(isPublicAddress)) throw new FetchRefused('address');
}

/** The charset named by a Content-Type header or, failing that, a <meta> near the top. */
export function charsetOf(contentType: string | null, head: Uint8Array): string {
  const fromHeader = contentType?.match(/charset\s*=\s*"?([A-Za-z0-9_.:-]+)/i)?.[1];
  if (fromHeader) return fromHeader.toLowerCase();
  const ascii = new TextDecoder('latin1').decode(head.subarray(0, 4096));
  const fromMeta = ascii.match(/<meta[^>]+charset\s*=\s*["']?([A-Za-z0-9_.:-]+)/i)?.[1];
  return fromMeta ? fromMeta.toLowerCase() : 'utf-8';
}

export function decodeHtml(bytes: Uint8Array, contentType: string | null): string {
  let decoder: TextDecoder;
  try {
    decoder = new TextDecoder(charsetOf(contentType, bytes));
  } catch {
    decoder = new TextDecoder('utf-8');
  }
  return decoder.decode(bytes);
}

function isHtml(contentType: string | null): boolean {
  if (contentType === null || contentType.trim() === '') return true;
  const type = contentType.split(';')[0].trim().toLowerCase();
  return type === 'text/html' || type === 'application/xhtml+xml';
}

async function readCapped(body: ReadableStream<Uint8Array> | null, maxBytes: number): Promise<Uint8Array> {
  if (body === null) return new Uint8Array();
  const reader = body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) throw new FetchRefused('too large');
      chunks.push(value);
    }
  } finally {
    reader.cancel().catch(() => {});
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) {
    out.set(c, at);
    at += c.byteLength;
  }
  return out;
}

/** The page's HTML and the URL it was finally served from. Throws FetchRefused otherwise. */
export async function fetchPage(start: string, deps: FetchDeps, limits: FetchLimits = FETCH_LIMITS): Promise<FetchedPage> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), limits.timeoutMs);
  // DNS lookups cannot be cancelled with the fetch's signal, so they race the same deadline.
  const deadline = new Promise<never>((_, reject) => {
    controller.signal.addEventListener('abort', () => reject(new FetchRefused('timeout')), { once: true });
  });
  deadline.catch(() => {});
  try {
    let url: URL;
    try {
      url = new URL(start);
    } catch {
      throw new FetchRefused('url');
    }
    for (let hop = 0; ; hop++) {
      await Promise.race([checkTarget(url, deps), deadline]);
      let res: Response;
      try {
        res = await deps.fetch(url.href, {
          method: 'GET',
          redirect: 'manual',
          signal: controller.signal,
          headers: {
            'Accept': 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.5',
            'User-Agent': 'Mozilla/5.0 (compatible; JCPadReader/1.0)',
          },
        });
      } catch {
        throw new FetchRefused(controller.signal.aborted ? 'timeout' : 'network');
      }
      if (res.status >= 300 && res.status < 400 && res.headers.has('location')) {
        res.body?.cancel().catch(() => {});
        if (hop >= limits.maxRedirects) throw new FetchRefused('redirects');
        try {
          url = new URL(res.headers.get('location')!, url);
        } catch {
          throw new FetchRefused('redirect url');
        }
        url.hash = '';
        continue;
      }
      if (res.status < 200 || res.status >= 300) {
        res.body?.cancel().catch(() => {});
        throw new FetchRefused('status');
      }
      const contentType = res.headers.get('content-type');
      if (!isHtml(contentType)) {
        res.body?.cancel().catch(() => {});
        throw new FetchRefused('not html');
      }
      const declared = Number(res.headers.get('content-length') ?? '0');
      if (declared > limits.maxBytes) {
        res.body?.cancel().catch(() => {});
        throw new FetchRefused('too large');
      }
      let bytes: Uint8Array;
      try {
        bytes = await readCapped(res.body, limits.maxBytes);
      } catch (e) {
        if (e instanceof FetchRefused) throw e;
        throw new FetchRefused(controller.signal.aborted ? 'timeout' : 'network');
      }
      return { html: decodeHtml(bytes, contentType), finalUrl: url.href };
    }
  } finally {
    clearTimeout(timer);
  }
}
