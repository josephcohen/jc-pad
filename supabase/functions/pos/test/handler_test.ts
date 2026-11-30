// The whole API against an in-memory store and a fake internet: no network, no database.
import { assert, assertEquals, assertMatch } from '@std/assert';
import { type Deps, makeHandler, sha256Hex } from '../handler.ts';
import type { FetchDeps } from '../fetch_page.ts';
import type { Cursor } from '../cursor.ts';
import {
  type CaptureRow,
  type FeedbackRow,
  type NewFeedback,
  type ReaderContent,
  type ReaderRow,
  type Store,
  StoreRefused,
  type TaskRow,
} from '../store.ts';

const KEY = 'ab'.repeat(32);
const BASE = 'http://localhost/pos';
const ISO_MS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/;

let clock = Date.parse('2026-11-30T10:00:00.000Z');
/** A PostgREST-style timestamp with microseconds, one millisecond apart per call. */
function stamp(): string {
  clock += 1;
  return new Date(clock).toISOString().replace('Z', '123+00:00');
}

class MemoryStore implements Store {
  keys = new Set<string>();
  reader: ReaderRow[] = [];
  captures: (CaptureRow & { filed_at: string | null; filed_path: string | null })[] = [];
  feedback: FeedbackRow[] = [];
  tasks = new Map<string, TaskRow[]>();
  feedbackToday = 0;
  fail = false;

  check() {
    if (this.fail) throw new Error('connection refused to db.internal with secret');
  }
  appKeyExists(hash: string) {
    this.check();
    return Promise.resolve(this.keys.has(hash));
  }
  readerPage(limit: number, after: Cursor | null) {
    const rows = this.reader.filter((r) => r.archived_at === null)
      .sort((a, b) => b.saved_at.localeCompare(a.saved_at) || b.id.localeCompare(a.id))
      .filter((r) => !after || r.saved_at < after.savedAt || (r.saved_at === after.savedAt && r.id < after.id));
    return Promise.resolve(rows.slice(0, limit));
  }
  readerItem(id: string) {
    return Promise.resolve(this.reader.find((r) => r.id === id) ?? null);
  }
  readerByUrl(url: string) {
    const r = this.reader.find((x) => x.url === url);
    return Promise.resolve(r ? { row: { id: r.id, url: r.url, title: r.title, saved_at: r.saved_at }, empty: r.markdown === '', archived: r.archived_at !== null } : null);
  }
  readerInsert(url: string, c: ReaderContent) {
    if (this.reader.some((r) => r.url === url)) return Promise.resolve(null);
    const row: ReaderRow = { id: crypto.randomUUID(), url, saved_at: stamp(), archived_at: null, ...c };
    this.reader.push(row);
    return Promise.resolve({ id: row.id, url, title: row.title, saved_at: row.saved_at });
  }
  readerUpdate(id: string, c: ReaderContent) {
    const r = this.reader.find((x) => x.id === id);
    if (!r) return Promise.resolve(null);
    Object.assign(r, c);
    return Promise.resolve({ id: r.id, url: r.url, title: r.title, saved_at: r.saved_at });
  }
  readerArchive(id: string) {
    const r = this.reader.find((x) => x.id === id);
    if (r && r.archived_at === null) r.archived_at = stamp();
    return Promise.resolve(!!r);
  }
  readerUnarchive(id: string) {
    const r = this.reader.find((x) => x.id === id);
    if (r) r.archived_at = null;
    return Promise.resolve();
  }
  captureInsert(text: string, url: string | null, source: string) {
    const id = crypto.randomUUID();
    this.captures.push({ id, text, url, source, created_at: stamp(), filed_at: null, filed_path: null });
    return Promise.resolve(id);
  }
  capturesUnfiled(limit: number) {
    return Promise.resolve(this.captures.filter((c) => c.filed_at === null).slice(0, limit)
      .map(({ id, text, url, source, created_at }) => ({ id, text, url, source, created_at })));
  }
  captureFiled(id: string, path: string) {
    const c = this.captures.find((x) => x.id === id);
    if (c && c.filed_at === null) {
      c.filed_at = stamp();
      c.filed_path = path;
    }
    return Promise.resolve(!!c);
  }
  feedbackList(limit: number) {
    return Promise.resolve([...this.feedback].reverse().slice(0, limit)
      .map((f) => ({ ...f, feedback_tasks: [...(this.tasks.get(f.id) ?? [])].reverse() })));
  }
  feedbackInsert(f: NewFeedback) {
    if (this.feedbackToday >= 50) return Promise.reject(new StoreRefused('rate_limited'));
    if (f.reply_to) {
      const q = this.feedback.find((x) => x.id === f.reply_to);
      if (!q || q.status !== 'needs_input') return Promise.reject(new StoreRefused('not_waiting'));
      q.status = 'planned';
    }
    this.feedbackToday++;
    const id = crypto.randomUUID();
    const now = stamp();
    this.feedback.push({ id, status: 'new', resolution: null, created_at: now, updated_at: now, feedback_tasks: [], ...f });
    return Promise.resolve(id);
  }
  feedbackSetStatus(id: string, status: string, resolution: string | null) {
    const f = this.feedback.find((x) => x.id === id);
    if (f) {
      f.status = status;
      if (resolution !== null) f.resolution = resolution;
    }
    return Promise.resolve(!!f);
  }
  mediaUploadUrl(path: string) {
    return Promise.resolve({ uploadUrl: `https://example.test/storage/v1/object/upload/sign/feedback-media/${path}?token=t`, token: 't' });
  }
}

const PAGE = `<html><head><title>Fetched page</title></head><body><article><h1>Fetched</h1>${
  '<p>Some real article text that goes on long enough for Readability to accept it as content worth keeping.</p>'.repeat(8)
}</article></body></html>`;

function setup(pages: Record<string, string> = {}) {
  const store = new MemoryStore();
  const fetched: string[] = [];
  const fetchDeps: FetchDeps = {
    resolve: (host) => Promise.resolve(host === 'inside.example' ? ['10.0.0.1'] : ['93.184.215.14']),
    fetch: (url) => {
      fetched.push(url);
      return Promise.resolve(pages[url] !== undefined
        ? new Response(pages[url], { headers: { 'content-type': 'text/html' } })
        : new Response('nope', { status: 404 }));
    },
  };
  const ready = sha256Hex(KEY).then((h) => store.keys.add(h));
  const deps: Deps = { store, fetchDeps, newMediaName: () => '0b5c3f0e-1111-4c6e-9d1a-aaaaaaaaaaaa.mp4' };
  const handler = makeHandler(deps);
  async function call(method: string, path: string, body?: unknown, headers: Record<string, string> = {}) {
    await ready;
    const init: RequestInit = { method, headers: { Authorization: `Bearer ${KEY}`, ...headers } };
    if (body !== undefined) {
      init.body = typeof body === 'string' ? body : JSON.stringify(body);
      if (typeof body !== 'string') (init.headers as Record<string, string>)['Content-Type'] = 'application/json';
    }
    const res = await handler(new Request(BASE + path, init));
    const text = await res.text();
    return { status: res.status, body: text ? JSON.parse(text) : null, headers: res.headers };
  }
  return { store, fetched, call, handler };
}

Deno.test('no key, a wrong key or a malformed header is 401, before anything else', async () => {
  const { handler, store } = setup();
  await sha256Hex(KEY).then((h) => store.keys.add(h));
  for (const auth of [undefined, 'Bearer ', `Bearer ${'cd'.repeat(32)}`, `Basic ${KEY}`, KEY, `Bearer ${'x'.repeat(600)}`]) {
    const headers: Record<string, string> = auth === undefined ? {} : { Authorization: auth };
    for (const path of ['/api/reader', '/api/nothing', '/api/capture/call-sheet']) {
      const res = await handler(new Request(BASE + path, { headers }));
      assertEquals(res.status, 401, `${auth} ${path}`);
      assertEquals(await res.json(), { error: 'unauthorized' });
    }
  }
});

Deno.test('the key check, unknown routes and methods', async () => {
  const { call } = setup();
  assertEquals(await call('GET', '/api/capture/call-sheet').then((r) => [r.status, r.body]), [200, { ok: true }]);
  assertEquals((await call('GET', '/api/nothing')).body, { error: 'not found' });
  assertEquals((await call('DELETE', '/api/reader')).status, 405);
  assertEquals((await call('GET', '/api/reader/not-a-uuid')).status, 404);
  assertEquals((await call('GET', `/api/reader/${crypto.randomUUID()}`)).body, { error: 'not found' });
});

Deno.test('CORS preflight needs no key', async () => {
  const { handler } = setup();
  const res = await handler(new Request(BASE + '/api/reader', { method: 'OPTIONS' }));
  assertEquals(res.status, 204);
  assertEquals(res.headers.get('access-control-allow-origin'), '*');
});

Deno.test('saving a link fetches and extracts the article, once', async () => {
  const { call, fetched, store } = setup({ 'https://example.com/post': PAGE });
  const first = await call('POST', '/api/reader', { url: 'https://example.com/post#top' });
  assertEquals(first.status, 201);
  assertEquals(first.body.item.url, 'https://example.com/post');
  assertEquals(first.body.item.title, 'Fetched page');
  assertMatch(first.body.item.savedAt, ISO_MS);
  assertEquals(Object.keys(first.body.item).sort(), ['id', 'savedAt', 'title', 'url']);
  assert(store.reader[0].markdown.includes('# Fetched') || store.reader[0].markdown.includes('Some real article'));
  const again = await call('POST', '/api/reader', { url: 'https://example.com/post' });
  assertEquals(again.status, 200);
  assertEquals(again.body.item.id, first.body.item.id);
  assertEquals(fetched, ['https://example.com/post'], 'not fetched again: its markdown is not empty');
});

Deno.test('a failed extraction still saves the link, and saving again retries', async () => {
  const pages: Record<string, string> = {};
  const { call, fetched, store } = setup(pages);
  const first = await call('POST', '/api/reader', { url: 'https://example.com/later' });
  assertEquals(first.status, 201);
  assertEquals(first.body.item.title, 'https://example.com/later', 'the URL is the title');
  assertEquals(store.reader[0].markdown, '');
  pages['https://example.com/later'] = PAGE;
  const again = await call('POST', '/api/reader', { url: 'https://example.com/later' });
  assertEquals(again.status, 200);
  assertEquals(again.body.item.title, 'Fetched page');
  assert(store.reader[0].markdown.length > 0);
  assertEquals(fetched.length, 2);
});

Deno.test('a private address is never fetched; the link is saved without an article', async () => {
  const { call, fetched, store } = setup();
  for (const url of ['http://127.0.0.1:54321/rest/v1/', 'http://inside.example/', 'http://169.254.169.254/latest/']) {
    const r = await call('POST', '/api/reader', { url });
    assertEquals(r.status, 201, url);
  }
  assertEquals(fetched, []);
  assert(store.reader.every((r) => r.markdown === ''));
});

Deno.test('HTML sent by the client is used instead of fetching, and its title wins', async () => {
  const { call, fetched, store } = setup();
  const r = await call('POST', '/api/reader', { url: 'https://members.example.com/a', title: 'My title', html: PAGE });
  assertEquals(r.status, 201);
  assertEquals(r.body.item.title, 'My title');
  assertEquals(fetched, []);
  assert(store.reader[0].markdown.length > 0);
});

Deno.test('iOS Shortcuts can save with a form', async () => {
  const { call } = setup({ 'https://example.com/form': PAGE });
  const r = await call('POST', '/api/reader', 'url=https%3A%2F%2Fexample.com%2Fform', {
    'Content-Type': 'application/x-www-form-urlencoded',
  });
  assertEquals(r.status, 201);
  const fd = new FormData();
  fd.set('url', 'https://example.com/multipart');
  const { handler, store } = setup();
  await sha256Hex(KEY).then((h) => store.keys.add(h));
  const res = await handler(new Request(BASE + '/api/reader', { method: 'POST', body: fd, headers: { Authorization: `Bearer ${KEY}` } }));
  assertEquals(res.status, 201);
});

Deno.test('bad saves are refused with fixed phrases that never echo the input', async () => {
  const { call } = setup();
  const secret = 'javascript:alert("SECRET")';
  const r = await call('POST', '/api/reader', { url: secret });
  assertEquals(r.body, { error: 'bad url' });
  assertEquals((await call('POST', '/api/reader', '{not json SECRET', { 'Content-Type': 'application/json' })).body, { error: 'bad json' });
  assertEquals((await call('POST', '/api/reader', '[1]', { 'Content-Type': 'application/json' })).body, { error: 'bad json' });
  const big = await call('POST', '/api/reader', { url: 'https://example.com/', html: 'x'.repeat(5_000_001) });
  assertEquals([big.status, big.body], [413, { error: 'too large' }]);
});

Deno.test('the list pages newest first, skips archived items, and the cursor continues it', async () => {
  const { call, store } = setup();
  const ids: string[] = [];
  for (let i = 0; i < 5; i++) {
    ids.push((await call('POST', '/api/reader', { url: `https://example.com/${i}`, html: '<p>x</p>' })).body.item.id);
  }
  // Two items saved in the same millisecond still page correctly.
  store.reader[3].saved_at = store.reader[2].saved_at;
  assertEquals((await call('POST', `/api/reader/${ids[1]}/archive`)).body, { ok: true });
  assertEquals((await call('POST', `/api/reader/${ids[1]}/archive`)).status, 200, 'archiving again is fine');
  assertEquals((await call('POST', `/api/reader/${crypto.randomUUID()}/archive`)).status, 404);
  const seen: string[] = [];
  let cursor: string | null = null;
  let pages = 0;
  do {
    const q: string = cursor ? `&cursor=${cursor}` : '';
    const r = await call('GET', `/api/reader?limit=2${q}`);
    assertEquals(r.status, 200);
    seen.push(...r.body.items.map((i: { id: string }) => i.id));
    cursor = r.body.nextCursor;
    pages++;
  } while (cursor && pages < 10);
  assertEquals(pages, 2);
  assertEquals(new Set(seen).size, 4);
  assert(!seen.includes(ids[1]), 'archived item left out');
  assertEquals(seen[0], ids[4], 'newest first');
  assertEquals((await call('GET', '/api/reader')).body.nextCursor, null);
  assertEquals((await call('GET', '/api/reader?limit=0')).body, { error: 'bad limit' });
  assertEquals((await call('GET', '/api/reader?limit=101')).body, { error: 'bad limit' });
  assertEquals((await call('GET', '/api/reader?cursor=eyJhIjoxfQ')).body, { error: 'bad cursor' });
});

Deno.test('one item has its Markdown; saving an archived link again brings it back', async () => {
  const { call } = setup();
  const id = (await call('POST', '/api/reader', { url: 'https://example.com/one', html: PAGE })).body.item.id;
  const r = await call('GET', `/api/reader/${id}`);
  assertEquals(Object.keys(r.body.item).sort(), ['archivedAt', 'byline', 'id', 'markdown', 'savedAt', 'siteName', 'title', 'url']);
  assertEquals(r.body.item.archivedAt, null);
  assert(r.body.item.markdown.length > 0);
  await call('POST', `/api/reader/${id}/archive`);
  assertMatch((await call('GET', `/api/reader/${id}`)).body.item.archivedAt, ISO_MS);
  assertEquals((await call('GET', '/api/reader')).body.items.length, 0);
  assertEquals((await call('POST', '/api/reader', { url: 'https://example.com/one' })).status, 200);
  assertEquals((await call('GET', '/api/reader')).body.items.length, 1);
});

Deno.test('captures: both paths, the inbox, and filing', async () => {
  const { call, store } = setup();
  const a = await call('POST', '/api/capture/smart/auto', { text: 'Call the bank', url: 'https://example.com/' });
  assertEquals(a.status, 201);
  assertEquals(a.body.ok, true);
  assertEquals(a.body.type, 'capture');
  assertMatch(a.body.id, /^[0-9a-f-]{36}$/);
  const b = await call('POST', '/api/capture', { text: 'Buy milk', source: 'shortcut' });
  assertEquals(b.status, 201);
  assertEquals(store.captures.map((c) => c.source), ['app', 'shortcut']);
  assertEquals((await call('POST', '/api/capture', { text: '' })).body, { error: 'bad text' });
  assertEquals((await call('POST', '/api/capture', 'text=From+a+form', { 'Content-Type': 'application/x-www-form-urlencoded' })).status, 201);

  const inbox = await call('GET', '/api/captures');
  assertEquals(inbox.body.items.map((c: { text: string }) => c.text), ['Call the bank', 'Buy milk', 'From a form']);
  assertEquals(Object.keys(inbox.body.items[0]).sort(), ['createdAt', 'id', 'source', 'text', 'url']);
  assertEquals(inbox.body.items[1].url, null);
  assertMatch(inbox.body.items[0].createdAt, ISO_MS);
  assertEquals((await call('GET', '/api/captures?limit=1')).body.items.length, 1);
  assertEquals((await call('GET', '/api/captures?limit=201')).body, { error: 'bad limit' });

  assertEquals((await call('POST', `/api/captures/${a.body.id}/filed`, { path: 'Inbox/Bank.md' })).body, { ok: true });
  assertEquals((await call('POST', `/api/captures/${a.body.id}/filed`, { path: 'Elsewhere.md' })).body, { ok: true }, 'idempotent');
  assertEquals(store.captures[0].filed_path, 'Inbox/Bank.md');
  assertEquals((await call('POST', `/api/captures/${a.body.id}/filed`, {})).body, { error: 'bad path' });
  assertEquals((await call('POST', `/api/captures/${crypto.randomUUID()}/filed`, { path: 'x.md' })).status, 404);
  assertEquals((await call('GET', '/api/captures')).body.items.length, 2);
});

Deno.test('feedback: send, list with tasks, answer a question, change status', async () => {
  const { call, store } = setup();
  const sent = await call('POST', '/api/feedback', { text: 'Bigger font', platform: 'ios', appVersion: '1.0 (3)' });
  assertEquals(sent.status, 201);
  const id = sent.body.id;
  store.tasks.set(id, [
    { id: crypto.randomUUID(), title: 'First', status: 'done', detail: null, commit_ref: 'abc1234', created_at: stamp(), updated_at: stamp() },
    { id: crypto.randomUUID(), title: 'Second', status: 'doing', detail: 'half', commit_ref: null, created_at: stamp(), updated_at: stamp() },
  ]);
  const list = await call('GET', '/api/feedback');
  const item = list.body.items[0];
  assertEquals(Object.keys(item).sort(),
    ['appVersion', 'createdAt', 'hasMedia', 'id', 'platform', 'replyTo', 'resolution', 'status', 'tasks', 'text', 'updatedAt']);
  assertEquals([item.status, item.hasMedia, item.replyTo, item.resolution], ['new', false, null, null]);
  assertEquals(item.tasks.map((t: { title: string }) => t.title), ['First', 'Second'], 'tasks oldest first');
  assertEquals(Object.keys(item.tasks[0]).sort(), ['commitRef', 'detail', 'id', 'status', 'title', 'updatedAt']);
  assertEquals(item.tasks[0].commitRef, 'abc1234');

  // The runner asks; the owner answers; the question goes back to Planned.
  store.feedback[0].status = 'needs_input';
  const answer = await call('POST', '/api/feedback', { text: 'Yes, 18 pt', platform: 'macos', appVersion: '1.0', replyTo: id });
  assertEquals(answer.status, 201);
  assertEquals(store.feedback[0].status, 'planned');
  const again = await call('POST', '/api/feedback', { text: 'Again', platform: 'macos', appVersion: '1.0', replyTo: id });
  assertEquals([again.status, again.body], [409, { error: 'not waiting for input' }]);
  const listed = (await call('GET', '/api/feedback')).body.items;
  assertEquals(listed[0].replyTo, id, 'newest first');

  assertEquals((await call('POST', `/api/feedback/${id}/status`, { status: 'wont_do', resolution: 'Not now' })).body, { ok: true });
  assertEquals([store.feedback[0].status, store.feedback[0].resolution], ['wont_do', 'Not now']);
  assertEquals((await call('POST', `/api/feedback/${id}/status`, { status: 'done' })).body, { error: 'bad status' });
  assertEquals((await call('POST', `/api/feedback/${crypto.randomUUID()}/status`, { status: 'new' })).status, 404);
  assertEquals((await call('POST', '/api/feedback', { text: 'x', platform: 'web' })).body, { error: 'bad platform' });
});

Deno.test('feedback with a recording, and the daily limit', async () => {
  const { call, store } = setup();
  const media = await call('POST', '/api/feedback/media');
  assertEquals(media.body.path, '0b5c3f0e-1111-4c6e-9d1a-aaaaaaaaaaaa.mp4');
  assert(media.body.uploadUrl.includes(media.body.path));
  assertEquals(media.body.token, 't');
  const sent = await call('POST', '/api/feedback', { text: 'See video', platform: 'ios', appVersion: '1', mediaPath: media.body.path });
  assertEquals(sent.status, 201);
  assertEquals((await call('GET', '/api/feedback')).body.items[0].hasMedia, true);
  store.feedbackToday = 50;
  const limited = await call('POST', '/api/feedback', { text: 'One more', platform: 'ios', appVersion: '1' });
  assertEquals([limited.status, limited.body], [429, { error: 'too much feedback today' }]);
});

Deno.test('a database failure is a plain 500 without details', async () => {
  const { call, store } = setup();
  store.fail = true;
  const r = await call('GET', '/api/reader');
  assertEquals([r.status, r.body], [500, { error: 'server error' }]);
});
