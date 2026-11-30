// Routing, cursors, validation and address checks: pure functions, no network, no database.
import { assert, assertEquals, assertFalse } from '@std/assert';
import { route, type RouteName, stripPrefix } from '../routes.ts';
import { decodeCursor, encodeCursor } from '../cursor.ts';
import * as v from '../validate.ts';
import { isLocalName, isPublicAddress, parseIPv6 } from '../address.ts';

const ID = '5d9e6a64-3c1b-4c43-9e0f-111111111111';

Deno.test('the /pos prefix that Supabase passes is stripped', () => {
  assertEquals(stripPrefix('/pos/api/reader'), '/api/reader');
  assertEquals(stripPrefix('/functions/v1/pos/api/reader'), '/api/reader');
  assertEquals(stripPrefix('/api/reader'), '/api/reader');
  assertEquals(stripPrefix('/position/api'), '/position/api');
  assertEquals(stripPrefix('/pos'), '/');
});

Deno.test('every route in the contract is found', () => {
  const cases: Array<[string, string, RouteName, string?]> = [
    ['GET', '/pos/api/reader', 'reader.list'],
    ['POST', '/pos/api/reader', 'reader.save'],
    ['GET', `/pos/api/reader/${ID}`, 'reader.get', ID],
    ['POST', `/pos/api/reader/${ID}/archive`, 'reader.archive', ID],
    ['POST', '/pos/api/capture', 'capture.create'],
    ['POST', '/pos/api/capture/smart/auto', 'capture.create'],
    ['GET', '/pos/api/capture/call-sheet', 'capture.check'],
    ['GET', '/pos/api/captures', 'captures.list'],
    ['POST', `/pos/api/captures/${ID}/filed`, 'captures.filed', ID],
    ['GET', '/pos/api/feedback', 'feedback.list'],
    ['POST', '/pos/api/feedback', 'feedback.create'],
    ['POST', '/pos/api/feedback/media', 'feedback.media'],
    ['POST', `/pos/api/feedback/${ID}/status`, 'feedback.status', ID],
  ];
  for (const [method, path, name, id] of cases) {
    const m = route(method, path);
    assertEquals(m, id ? { kind: 'route', name, id } : { kind: 'route', name }, `${method} ${path}`);
  }
  assertEquals(route('GET', '/pos/api/reader/'), { kind: 'route', name: 'reader.list' }, 'a trailing slash is ignored');
});

Deno.test('unknown paths are 404 and known paths with another method are 405', () => {
  assertEquals(route('GET', '/pos/api/nothing'), { kind: 'not_found' });
  assertEquals(route('GET', '/pos/'), { kind: 'not_found' });
  assertEquals(route('GET', '/pos/api//reader'), { kind: 'not_found' });
  assertEquals(route('GET', '/pos/api/reader/%E0%A4%A'), { kind: 'not_found' });
  assertEquals(route('DELETE', '/pos/api/reader'), { kind: 'method' });
  assertEquals(route('GET', '/pos/api/capture'), { kind: 'method' });
  assertEquals(route('POST', '/pos/api/capture/call-sheet'), { kind: 'method' });
  assertEquals(route('GET', '/pos/api/feedback/media'), { kind: 'method' });
  assertEquals(route('GET', `/pos/api/feedback/${ID}`), { kind: 'not_found' }, 'there is no single-item feedback read');
});

Deno.test('a cursor round-trips, keeping microseconds', () => {
  const c = { savedAt: '2026-11-30T19:48:31.123456+00:00', id: ID };
  const text = encodeCursor(c);
  assert(/^[A-Za-z0-9_-]+$/.test(text), 'URL-safe');
  assertEquals(decodeCursor(text), c);
  assertEquals(decodeCursor(encodeCursor({ savedAt: '2026-11-03T14:05:00.000Z', id: ID }))?.savedAt, '2026-11-03T14:05:00.000Z');
});

Deno.test('a cursor the function did not make is refused', () => {
  for (const bad of ['', 'not base64!', btoa('nobar'), btoa(`yesterday|${ID}`), btoa('2026-11-30T19:48:31Z|nope'), 'eyJhIjoxfQ', 'A'.repeat(300)]) {
    assertEquals(decodeCursor(bad), null, bad);
  }
  assertEquals(decodeCursor(encodeCursor({ savedAt: '2026-11-30T19:48:31Z', id: ID.toUpperCase() })), null, 'ids are lowercase');
});

Deno.test('limits', () => {
  assertEquals(v.parseLimit(null, 100, 100), { ok: true, value: 100 });
  assertEquals(v.parseLimit('1', 100, 100), { ok: true, value: 1 });
  assertEquals(v.parseLimit('100', 100, 100), { ok: true, value: 100 });
  for (const bad of ['0', '101', '-1', '1.5', 'ten', '', ' 5', '1e2']) assertFalse(v.parseLimit(bad, 100, 100).ok, bad);
  assertEquals(v.parseLimit('200', 200, 100), { ok: true, value: 200 });
});

Deno.test('web URLs: http(s) only, no credentials, no fragment, at most 2048 characters', () => {
  assertEquals(v.parseWebUrl(' https://Example.com/a?b=1#c '), { ok: true, value: 'https://example.com/a?b=1' });
  assertEquals(v.parseWebUrl('http://example.com'), { ok: true, value: 'http://example.com/' });
  for (const bad of ['ftp://example.com/', 'javascript:alert(1)', 'file:///etc/passwd', 'https://u:p@example.com/', 'example.com', '', 42, null,
    'https://example.com/' + 'a'.repeat(2048)]) {
    assertEquals(v.parseWebUrl(bad), { ok: false, error: 'bad url' }, String(bad));
  }
});

Deno.test('a Read Later save', () => {
  assertEquals(v.readerSave({ url: 'https://example.com/x', title: '  A\n title ', html: '<p>x</p>' }),
    { ok: true, value: { url: 'https://example.com/x', title: 'A title', html: '<p>x</p>' } });
  assertEquals(v.readerSave({ url: 'https://example.com/x', title: '', html: '  ' }),
    { ok: true, value: { url: 'https://example.com/x', title: null, html: null } });
  assertEquals(v.readerSave({ url: 'https://example.com/x', title: 'x'.repeat(600) }).ok && 'ok', 'ok');
  assertEquals((v.readerSave({ url: 'https://example.com/x', title: 'x'.repeat(600) }) as { value: v.ReaderSave }).value.title?.length, 500);
  assertEquals(v.readerSave({ url: 'https://example.com/x', title: 3 }), { ok: false, error: 'bad title' });
  assertEquals(v.readerSave({ url: 'https://example.com/x', html: 'x'.repeat(5_000_001) }), { ok: false, error: 'too large' });
  assertEquals(v.readerSave({}), { ok: false, error: 'bad url' });
});

Deno.test('a capture', () => {
  assertEquals(v.captureCreate({ text: 'hi' }), { ok: true, value: { text: 'hi', url: null, source: 'app' } });
  assertEquals(v.captureCreate({ text: 'hi', url: 'https://example.com/', source: ' shortcut ' }),
    { ok: true, value: { text: 'hi', url: 'https://example.com/', source: 'shortcut' } });
  assertEquals(v.captureCreate({ text: 'hi', url: '' }).ok, true, 'an empty url is no url');
  assertEquals(v.captureCreate({ text: '   ' }), { ok: false, error: 'bad text' });
  assertEquals(v.captureCreate({ text: 'x'.repeat(12_001) }), { ok: false, error: 'bad text' });
  assertEquals(v.captureCreate({ text: 'x'.repeat(12_000) }).ok, true);
  assertEquals(v.captureCreate({ text: 'hi', url: 'ftp://x' }), { ok: false, error: 'bad url' });
  assertEquals(v.captureCreate({ text: 'hi', source: 'x'.repeat(41) }), { ok: false, error: 'bad source' });
  assertEquals(v.filedPath({ path: 'Inbox/Note.md' }), { ok: true, value: 'Inbox/Note.md' });
  assertEquals(v.filedPath({ path: '' }), { ok: false, error: 'bad path' });
  assertEquals(v.filedPath({}), { ok: false, error: 'bad path' });
});

Deno.test('feedback and its status', () => {
  assertEquals(v.feedbackCreate({ text: 'Bigger font', platform: 'ios', appVersion: '1.0 (3)' }),
    { ok: true, value: { text: 'Bigger font', platform: 'ios', appVersion: '1.0 (3)', replyTo: null, mediaPath: null } });
  assertEquals(v.feedbackCreate({ text: 'x', platform: 'android' }), { ok: false, error: 'bad platform' });
  assertEquals(v.feedbackCreate({ text: '', platform: 'ios' }), { ok: false, error: 'bad text' });
  assertEquals(v.feedbackCreate({ text: 'x', platform: 'ios', appVersion: 'x'.repeat(41) }), { ok: false, error: 'bad app version' });
  assertEquals(v.feedbackCreate({ text: 'x', platform: 'ios', replyTo: 'nope' }), { ok: false, error: 'bad reply to' });
  assertEquals(v.feedbackCreate({ text: 'x', platform: 'ios', mediaPath: `${ID}.mp4` }).ok, true);
  for (const bad of [`../${ID}.mp4`, `${ID}/${ID}.mp4`, `${ID}.mov`, `${ID.toUpperCase()}.mp4`]) {
    assertEquals(v.feedbackCreate({ text: 'x', platform: 'ios', mediaPath: bad }), { ok: false, error: 'bad media path' }, bad);
  }
  assertEquals(v.feedbackStatus({ status: 'planned' }), { ok: true, value: { status: 'planned', resolution: null } });
  assertEquals(v.feedbackStatus({ status: 'wont_do', resolution: 'No' }), { ok: true, value: { status: 'wont_do', resolution: 'No' } });
  for (const bad of ['done', 'in_progress', 'needs_input', '', undefined]) {
    assertEquals(v.feedbackStatus({ status: bad }), { ok: false, error: 'bad status' }, String(bad));
  }
  assertEquals(v.feedbackStatus({ status: 'new', resolution: 'x'.repeat(2001) }), { ok: false, error: 'bad resolution' });
});

Deno.test('cut never splits a surrogate pair', () => {
  assertEquals(v.cut('ab😀', 3), 'ab');
  assertEquals(v.cut('ab😀', 4), 'ab😀');
});

Deno.test('IPv6 parsing', () => {
  assertEquals(parseIPv6('::1'), [0, 0, 0, 0, 0, 0, 0, 1]);
  assertEquals(parseIPv6('::ffff:127.0.0.1'), [0, 0, 0, 0, 0, 0xffff, 0x7f00, 1]);
  assertEquals(parseIPv6('2001:db8::'), [0x2001, 0xdb8, 0, 0, 0, 0, 0, 0]);
  assertEquals(parseIPv6('1:2:3:4:5:6:7:8'), [1, 2, 3, 4, 5, 6, 7, 8]);
  for (const bad of ['', ':::', '1::2::3', '1:2:3:4:5:6:7:8:9', '12345::', 'g::1', '::1.2.3', '1:2:3:4:5:6:7::8:9']) {
    assertEquals(parseIPv6(bad), null, bad);
  }
});

Deno.test('private, loopback and link-local addresses are not public', () => {
  const blocked = [
    '127.0.0.1', '127.255.255.254', '10.0.0.1', '10.255.255.255', '172.16.0.1', '172.31.255.255', '192.168.1.1',
    '100.64.0.1', '100.127.255.255', '169.254.169.254', '0.0.0.0', '224.0.0.1', '255.255.255.255', '192.0.2.1', '198.18.0.1',
    '::1', '::', 'fc00::1', 'fdff::1', 'fe80::1', 'febf::1', 'ff02::1', '::ffff:127.0.0.1', '::ffff:8.8.8.8',
    '64:ff9b::7f00:1', '2001:db8::1', '2001::1', '2002:7f00:1::', '2002:c0a8:101::', '[::1]', 'fe80::1%eth0',
    'not an address', '', '1.2.3', '01.2.3.4',
  ];
  for (const a of blocked) assertFalse(isPublicAddress(a), a);
});

Deno.test('public addresses are public', () => {
  for (const a of ['8.8.8.8', '1.1.1.1', '172.15.255.255', '172.32.0.1', '100.63.255.255', '100.128.0.1', '169.253.0.1',
    '2606:4700:4700::1111', '2a00:1450:4001:80e::200e', '[2606:4700::1]', '2002:808:808::']) {
    assert(isPublicAddress(a), a);
  }
});

Deno.test('names that never leave the machine are local', () => {
  for (const n of ['localhost', 'LOCALHOST.', 'api.localhost', 'printer.local', 'metadata.google.internal', 'kong', 'db']) {
    assert(isLocalName(n), n);
  }
  for (const n of ['example.com', 'supabase.co']) assertFalse(isLocalName(n), n);
});
