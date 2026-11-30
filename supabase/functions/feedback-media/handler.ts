// POST {token, id} -> {url, expires_in}: a ten-minute link to the screen recording attached to
// a feedback item, for the runner (selfdrive/queue.sh media). The runner token is the only
// credential; runner_media_path checks it in the database, which stores only its hash, and
// returns a path only for an actionable item. Nothing else is reachable through this function.
// Deployed with verify_jwt = false. Ported from Panther.

import { NotAllowed, type Store } from './store.ts';

export const LINK_SECONDS = 600;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function reply(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
}

export function makeHandler(store: Store): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method !== 'POST') return reply(405, { error: 'method', message: 'Use POST.' });
    let body: Record<string, unknown>;
    try {
      body = await req.json();
    } catch {
      return reply(400, { error: 'bad_request', message: 'Send JSON.' });
    }
    const { token, id } = body ?? {};
    if (typeof token !== 'string' || token.length < 32 || typeof id !== 'string' || !UUID.test(id)) {
      return reply(400, { error: 'bad_request', message: 'Send token and a feedback id.' });
    }
    try {
      const path = await store.mediaPath(token, id);
      if (!path) return reply(404, { error: 'no_media', message: 'That item has no recording, or is not actionable.' });
      const url = await store.signedUrl(path, LINK_SECONDS);
      if (!url) return reply(404, { error: 'no_media', message: 'The recording has not finished uploading.' });
      return reply(200, { url, expires_in: LINK_SECONDS });
    } catch (e) {
      if (e instanceof NotAllowed) return reply(403, { error: 'not_allowed', message: 'Not allowed.' });
      console.error('feedback-media failed', e instanceof Error ? e.message : e);
      return reply(500, { error: 'server', message: 'Something went wrong.' });
    }
  };
}
