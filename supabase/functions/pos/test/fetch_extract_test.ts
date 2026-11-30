// Server-side page fetch (with a fake resolver and fake fetch, so no network) and article
// extraction.
import { assert, assertEquals, assertRejects, assertStringIncludes } from '@std/assert';
import { charsetOf, type FetchDeps, fetchPage, FetchRefused } from '../fetch_page.ts';
import { extractArticle, MARKDOWN_CHARS, pageTitle } from '../extract.ts';

const PUBLIC = '93.184.215.14';

/** A fake internet: names to addresses, URLs to responses. Records what was fetched. */
function fakeNet(dns: Record<string, string[]>, pages: Record<string, () => Response>) {
  const fetched: string[] = [];
  const deps: FetchDeps = {
    resolve: (host) => Promise.resolve(dns[host] ?? []),
    fetch: (url, init) => {
      fetched.push(url);
      assertEquals(init.redirect, 'manual', 'redirects are followed by hand');
      const page = pages[url];
      return page ? Promise.resolve(page()) : Promise.reject(new TypeError('connection refused'));
    },
  };
  return { deps, fetched };
}

const html = (body: string, headers: Record<string, string> = {}) => () =>
  new Response(body, { status: 200, headers: { 'content-type': 'text/html; charset=utf-8', ...headers } });
const redirect = (to: string) => () => new Response(null, { status: 302, headers: { location: to } });

async function refusal(p: Promise<unknown>): Promise<string> {
  const e = await assertRejects(() => p, FetchRefused);
  return (e as FetchRefused).reason;
}

Deno.test('a public page is fetched', async () => {
  const net = fakeNet({ 'example.com': [PUBLIC] }, { 'https://example.com/a': html('<title>A</title>') });
  const page = await fetchPage('https://example.com/a', net.deps);
  assertEquals(page, { html: '<title>A</title>', finalUrl: 'https://example.com/a' });
});

Deno.test('loopback, private and link-local hosts are never requested', async () => {
  const net = fakeNet({
    'evil.example': ['127.0.0.1'],
    'mixed.example': [PUBLIC, '10.0.0.5'],
    'v6.example': ['::1'],
    'meta.example': ['169.254.169.254'],
  }, {});
  for (const url of [
    'http://127.0.0.1/', 'http://[::1]/', 'http://169.254.169.254/latest/meta-data/', 'http://10.1.2.3/', 'http://192.168.0.1/',
    'http://172.20.0.1/', 'http://100.64.1.1/', 'http://[fe80::1]/', 'http://[fd00::1]/', 'http://[::ffff:127.0.0.1]/',
    'http://2130706433/', 'http://0x7f.1/', 'http://localhost:54321/', 'http://kong:8000/',
    'https://evil.example/', 'https://mixed.example/', 'https://v6.example/', 'https://meta.example/',
  ]) {
    const reason = await refusal(fetchPage(url, net.deps));
    assert(['address', 'local name'].includes(reason), `${url}: ${reason}`);
  }
  assertEquals(net.fetched, [], 'nothing was requested');
});

Deno.test('other schemes, credentials and unknown names are refused', async () => {
  const net = fakeNet({}, {});
  assertEquals(await refusal(fetchPage('ftp://example.com/', net.deps)), 'scheme');
  assertEquals(await refusal(fetchPage('file:///etc/passwd', net.deps)), 'scheme');
  assertEquals(await refusal(fetchPage('https://u:p@example.com/', net.deps)), 'credentials');
  assertEquals(await refusal(fetchPage('https://nowhere.example/', net.deps)), 'dns');
  assertEquals(await refusal(fetchPage('not a url', net.deps)), 'url');
  const throwing: FetchDeps = { resolve: () => Promise.reject(new Error('NXDOMAIN')), fetch: () => Promise.reject(new Error('no')) };
  assertEquals(await refusal(fetchPage('https://example.com/', throwing)), 'dns');
});

Deno.test('every redirect is checked again', async () => {
  const net = fakeNet({ 'example.com': [PUBLIC], 'inside.example': ['192.168.1.10'] }, {
    'https://example.com/go': redirect('http://inside.example/admin'),
    'https://example.com/meta': redirect('http://169.254.169.254/'),
    'https://example.com/rel': redirect('/final#frag'),
    'https://example.com/final': html('<p>ok</p>'),
  });
  assertEquals(await refusal(fetchPage('https://example.com/go', net.deps)), 'address');
  assertEquals(await refusal(fetchPage('https://example.com/meta', net.deps)), 'address');
  assertEquals(net.fetched, ['https://example.com/go', 'https://example.com/meta']);
  assertEquals((await fetchPage('https://example.com/rel', net.deps)).finalUrl, 'https://example.com/final');
});

Deno.test('at most five redirects', async () => {
  const pages: Record<string, () => Response> = {};
  for (let i = 0; i < 10; i++) pages[`https://example.com/${i}`] = redirect(`/${i + 1}`);
  pages['https://example.com/5'] = html('<p>five</p>');
  const net = fakeNet({ 'example.com': [PUBLIC] }, pages);
  assertEquals((await fetchPage('https://example.com/0', net.deps)).finalUrl, 'https://example.com/5');
  pages['https://example.com/5'] = redirect('/6');
  assertEquals(await refusal(fetchPage('https://example.com/0', net.deps)), 'redirects');
});

Deno.test('more than the byte cap is refused, declared or not', async () => {
  const big = 'x'.repeat(2000);
  const net = fakeNet({ 'example.com': [PUBLIC] }, {
    'https://example.com/declared': html('small', { 'content-length': '999999999' }),
    'https://example.com/streamed': html(big),
    'https://example.com/fits': html(big.slice(0, 1000)),
  });
  const limits = { timeoutMs: 10_000, maxBytes: 1000, maxRedirects: 5 };
  assertEquals(await refusal(fetchPage('https://example.com/declared', net.deps, limits)), 'too large');
  assertEquals(await refusal(fetchPage('https://example.com/streamed', net.deps, limits)), 'too large');
  assertEquals((await fetchPage('https://example.com/fits', net.deps, limits)).html.length, 1000);
});

Deno.test('a slow server times out', async () => {
  const deps: FetchDeps = {
    resolve: () => Promise.resolve([PUBLIC]),
    fetch: (_url, init) =>
      new Promise((_, reject) => init.signal!.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))),
  };
  assertEquals(await refusal(fetchPage('https://example.com/', deps, { timeoutMs: 20, maxBytes: 1000, maxRedirects: 5 })), 'timeout');
  const slowDns: FetchDeps = { resolve: () => new Promise(() => {}), fetch: () => Promise.reject(new Error('no')) };
  assertEquals(await refusal(fetchPage('https://example.com/', slowDns, { timeoutMs: 20, maxBytes: 1000, maxRedirects: 5 })), 'timeout');
});

Deno.test('errors and non-HTML are refused', async () => {
  const net = fakeNet({ 'example.com': [PUBLIC] }, {
    'https://example.com/404': () => new Response('gone', { status: 404 }),
    'https://example.com/pdf': () => new Response('%PDF', { headers: { 'content-type': 'application/pdf' } }),
  });
  assertEquals(await refusal(fetchPage('https://example.com/404', net.deps)), 'status');
  assertEquals(await refusal(fetchPage('https://example.com/pdf', net.deps)), 'not html');
  assertEquals(await refusal(fetchPage('https://example.com/down', net.deps)), 'network');
});

Deno.test('the charset comes from the header, then a meta tag, then UTF-8', async () => {
  assertEquals(charsetOf('text/html; charset=ISO-8859-1', new Uint8Array()), 'iso-8859-1');
  assertEquals(charsetOf('text/html', new TextEncoder().encode('<meta charset="windows-1252">')), 'windows-1252');
  assertEquals(charsetOf(null, new Uint8Array()), 'utf-8');
  const latin1 = new Uint8Array([0x3c, 0x70, 0x3e, 0x63, 0x61, 0x66, 0xe9]); // <p>café
  const net = fakeNet({ 'example.com': [PUBLIC] }, {
    'https://example.com/': () => new Response(latin1, { headers: { 'content-type': 'text/html; charset=iso-8859-1' } }),
  });
  assertEquals((await fetchPage('https://example.com/', net.deps)).html, '<p>café');
});

const ARTICLE = `<!doctype html><html><head><title>The page title | Site</title>
<meta property="og:site_name" content="Example Site"><base href="https://example.com/blog/">
<script>alert(1)</script></head><body>
<nav><a href="/">Home</a> <a href="/about">About</a></nav>
<article><h1>How to write</h1><p class="byline">By Ada Writer</p>
${
  Array.from({ length: 6 }, (_, i) =>
    `<p>Paragraph ${i} with a <a href="post-${i}">relative link</a>, a <a href="javascript:alert(1)">script link</a> and
<em>emphasis</em>. Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et
dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris.</p>`).join('\n')
}
<img src="/img/a.png" alt="A picture"><img src="data:image/png;base64,AAAA" alt="inline">
<ul><li>One</li><li>Two</li></ul></article><footer>Copyright</footer></body></html>`;

Deno.test('an article becomes Markdown with absolute, safe links', () => {
  const a = extractArticle(ARTICLE, 'https://example.com/blog/how-to-write');
  assertEquals(a.byline, 'By Ada Writer');
  assertEquals(a.siteName, 'Example Site');
  assert(a.title !== null && a.title.length > 0);
  assertStringIncludes(a.markdown, '[relative link](https://example.com/blog/post-0)');
  assertStringIncludes(a.markdown, '![A picture](https://example.com/img/a.png)');
  assertStringIncludes(a.markdown, '*emphasis*');
  assertStringIncludes(a.markdown, '-   One');
  assert(!a.markdown.includes('javascript:'), 'no script links');
  assert(!a.markdown.includes('data:'), 'no data URLs');
  assert(!a.markdown.includes('alert(1)'), 'no scripts');
  assert(!a.markdown.includes('Copyright'), 'only the article');
});

Deno.test('a page with no article gives empty Markdown and its <title>', () => {
  const a = extractArticle('<html><head><title> Just a\n login page </title></head><body><form>x</form></body></html>', 'https://example.com/');
  assertEquals(a, { title: 'Just a login page', byline: null, siteName: null, markdown: '' });
  assertEquals(extractArticle('', 'https://example.com/'), { title: null, byline: null, siteName: null, markdown: '' });
  assertEquals(extractArticle('\u0000<<<>>>', 'not a url').markdown, '');
});

Deno.test('the page title decodes entities and is cut to 500 characters', () => {
  assertEquals(pageTitle('<title>Fish &amp; Chips</title>'), 'Fish & Chips');
  assertEquals(pageTitle(`<title>${'x'.repeat(900)}</title>`)?.length, 500);
  assertEquals(pageTitle('<p>no title</p>'), null);
});

Deno.test('very long articles are cut to the column limit', () => {
  const para = `<p>${'word '.repeat(2000)}</p>`;
  const big = `<html><body><article>${para.repeat(220)}</article></body></html>`;
  const a = extractArticle(big, 'https://example.com/');
  assert(a.markdown.length <= MARKDOWN_CHARS);
  assert(a.markdown.length > 1_000_000);
});
