import { assertEquals } from '@std/assert';
import { LINK_SECONDS, makeHandler } from '../handler.ts';
import { NotAllowed, type Store } from '../store.ts';

const TOKEN = 'ab'.repeat(32);
const ID = '5d9e6a64-3c1b-4c43-9e0f-111111111111';
const NONE = '5d9e6a64-3c1b-4c43-9e0f-222222222222';
const PATH = '0b5c3f0e-1111-4c6e-9d1a-aaaaaaaaaaaa.mp4';

class MemoryStore implements Store {
  uploaded = true;
  asked: { seconds?: number } = {};
  mediaPath(token: string, id: string) {
    if (token !== TOKEN) return Promise.reject(new NotAllowed());
    return Promise.resolve(id === ID ? PATH : null);
  }
  signedUrl(path: string, seconds: number) {
    this.asked.seconds = seconds;
    return Promise.resolve(this.uploaded ? `https://example.test/sign/${path}?t=x` : null);
  }
}

async function call(store: Store, body: unknown, method = 'POST') {
  const res = await makeHandler(store)(new Request('http://localhost/feedback-media', {
    method, headers: { 'Content-Type': 'application/json' }, body: method === 'POST' ? JSON.stringify(body) : undefined,
  }));
  return { status: res.status, body: await res.json() };
}

Deno.test('a good token gets a short-lived link to the recording', async () => {
  const store = new MemoryStore();
  const r = await call(store, { token: TOKEN, id: ID });
  assertEquals(r.status, 200);
  assertEquals(r.body.url, `https://example.test/sign/${PATH}?t=x`);
  assertEquals(r.body.expires_in, LINK_SECONDS);
  assertEquals(store.asked.seconds, LINK_SECONDS);
});

Deno.test('a wrong token gets nothing', async () => {
  const r = await call(new MemoryStore(), { token: 'cd'.repeat(32), id: ID });
  assertEquals(r.status, 403);
  assertEquals(r.body.error, 'not_allowed');
});

Deno.test('an item without a recording is a 404', async () => {
  const r = await call(new MemoryStore(), { token: TOKEN, id: NONE });
  assertEquals(r.status, 404);
});

Deno.test('a recording still uploading is a 404', async () => {
  const store = new MemoryStore();
  store.uploaded = false;
  assertEquals((await call(store, { token: TOKEN, id: ID })).status, 404);
});

Deno.test('bad requests are refused before the database is asked', async () => {
  const store = new MemoryStore();
  store.mediaPath = () => { throw new Error('should not be called'); };
  for (const body of [{}, { token: TOKEN }, { token: 'short', id: ID }, { token: TOKEN, id: 'not-a-uuid' }, null]) {
    assertEquals((await call(store, body)).status, 400);
  }
  assertEquals((await call(store, null, 'GET')).status, 405);
});

Deno.test('a database failure is a plain 500 without details', async () => {
  const store = new MemoryStore();
  store.mediaPath = () => Promise.reject(new Error('connection refused to db.internal'));
  const r = await call(store, { token: TOKEN, id: ID });
  assertEquals(r.status, 500);
  assertEquals(r.body.message, 'Something went wrong.');
});
