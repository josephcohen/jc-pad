// Pure helpers for the background worker. No chrome.* here so node can test them.

const GOOGLE_PRODUCTS = new Set(['presentation', 'document', 'spreadsheets']);
const GOOGLE_ID = /^[A-Za-z0-9_-]{20,128}$/;
// Applied before trimming, so a title that is only the suffix still loses it.
const GOOGLE_SUFFIX = /\s+-\s+Google (Slides|Docs|Sheets)\s*$/;
const MAX_TITLE = 120;

function parseURL(value) {
  if (typeof value !== 'string' || value === '') return null;
  try {
    return new URL(value);
  } catch {
    return null;
  }
}

// Decides what a tab's URL can give us: a Google export, a Claude deck, a plain PDF, or nothing.
export function classify(url) {
  const parsed = parseURL(url);
  if (!parsed || (parsed.protocol !== 'https:' && parsed.protocol !== 'http:')) {
    return { kind: 'unsupported' };
  }
  const host = parsed.hostname.toLowerCase();
  const segments = parsed.pathname.split('/').filter(Boolean);

  if (host === 'docs.google.com') {
    // /<product>/d/<ID>/... or /<product>/u/<N>/d/<ID>/...
    const [product, ...rest] = segments;
    if (!GOOGLE_PRODUCTS.has(product)) return { kind: 'unsupported' };
    let account = '';
    let tail = rest;
    if (tail[0] === 'u' && /^\d+$/.test(tail[1] ?? '')) {
      account = `/u/${tail[1]}`;
      tail = tail.slice(2);
    }
    const id = tail[1];
    // The literal id "e" is a "publish to the web" link, which has no export URL.
    if (tail[0] !== 'd' || !id || !GOOGLE_ID.test(id)) return { kind: 'unsupported' };
    const base = `https://docs.google.com/${product}${account}/d/${id}`;
    const exportURL = product === 'presentation' ? `${base}/export/pdf` : `${base}/export?format=pdf`;
    return { kind: 'google', exportURL };
  }

  if (host === 'claude.ai') {
    if (segments.some((s) => s === 'artifact' || s === 'artifacts')) return { kind: 'claude' };
    return { kind: 'unsupported' };
  }

  if (parsed.pathname.toLowerCase().endsWith('.pdf')) return { kind: 'pdf', url: parsed.href };
  return { kind: 'unsupported' };
}

export function titleFromTab(title) {
  const cleaned = ` ${String(title ?? '')}`.replace(GOOGLE_SUFFIX, '').trim();
  return cleaned || 'Untitled';
}

// The Downloads-relative path for a file we start ourselves. Kept to characters
// Chrome accepts in a download filename, so download() does not reject it.
export function downloadName(title) {
  let safe = String(title ?? '')
    // eslint-disable-next-line no-control-regex
    .replace(/[\/\\:?*"<>|\u0000-\u001f\u007f]/g, ' ')
    .replace(/\s+/g, ' ')
    // Leading dots (even after spaces) would make a hidden file.
    .replace(/^[.\s]+/, '')
    .trim();
  // A PDF tab's title is often its file name; avoid "deck.pdf.pdf".
  safe = safe.replace(/\.pdf$/i, '').trim();
  if (safe.length > MAX_TITLE) safe = safe.slice(0, MAX_TITLE).trim();
  // Avoid "name..pdf".
  safe = safe.replace(/\.+$/, '').trim();
  return `EC Pad/${safe || 'Untitled'}.pdf`;
}

export function isPDFDownload(item) {
  if (!item) return false;
  if (item.mime === 'application/pdf') return true;
  return typeof item.filename === 'string' && item.filename.toLowerCase().endsWith('.pdf');
}

function isClaudeSource(value) {
  if (typeof value !== 'string' || value === '') return false;
  if (value.startsWith('blob:') || value.startsWith('data:')) return true;
  const parsed = parseURL(value);
  if (!parsed) return false;
  const host = parsed.hostname.toLowerCase();
  return host === 'claude.ai' || host.endsWith('.claude.ai') || host.endsWith('.claudeusercontent.com');
}

// True when a download looks like it came from a Claude page or its deck frame.
export function isClaudeDownload(item) {
  if (!item) return false;
  return [item.url, item.finalUrl, item.referrer].some(isClaudeSource);
}
