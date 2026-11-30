// HTML to a Read Later article: Mozilla Readability finds the article in the page (parsed with
// linkedom), Turndown turns it into Markdown. Pure: no network, no database.

import { parseHTML } from 'linkedom';
import { Readability } from '@mozilla/readability';
// @ts-types="npm:@types/turndown@5.0.6"
import TurndownService from 'turndown';
import { cut, LIMITS, oneLine } from './validate.ts';

export const MARKDOWN_CHARS = 2_000_000;
const NAME_CHARS = 500;

export interface Article {
  /** Readability's title, else the page's <title>, else null. */
  title: string | null;
  byline: string | null;
  siteName: string | null;
  /** The article as Markdown; empty when no article was found. */
  markdown: string;
}

// deno-lint-ignore no-explicit-any
type Doc = any;

/** linkedom's document for `html` (its types describe a browser window, so it is loosely typed here). */
function parse(html: string): Doc {
  return (parseHTML(html) as unknown as { document: Doc }).document;
}

function clean(text: unknown, max: number): string | null {
  if (typeof text !== 'string') return null;
  const t = oneLine(text);
  return t === '' ? null : cut(t, max);
}

/** The text of the page's <title>, without parsing the whole document. */
export function pageTitle(html: string): string | null {
  const m = html.slice(0, 200_000).match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  if (!m) return null;
  const document = parse(`<!doctype html><html><head><title>${m[1]}</title></head><body></body></html>`);
  return clean(document.title, LIMITS.titleChars);
}

function absolute(value: string, base: URL, schemes: string[]): string | null {
  try {
    const u = new URL(value.trim(), base);
    return schemes.includes(u.protocol) ? u.href : null;
  } catch {
    return null;
  }
}

/**
 * Makes links and images absolute against the page's URL (or its <base href>), keeps only
 * http(s) and mailto links and http(s) images, and drops srcset. The Markdown then works
 * outside the page, and never carries javascript: or data: URLs.
 */
function absolutize(document: Doc, pageUrl: string): void {
  let base: URL;
  try {
    base = new URL(pageUrl);
    const baseHref = document.querySelector('base[href]')?.getAttribute('href');
    if (baseHref) base = new URL(baseHref, base);
  } catch {
    return;
  }
  for (const el of document.querySelectorAll('[href]')) {
    const href = absolute(el.getAttribute('href') ?? '', base, ['http:', 'https:', 'mailto:']);
    if (href) el.setAttribute('href', href);
    else el.removeAttribute('href');
  }
  for (const el of document.querySelectorAll('[src]')) {
    const src = absolute(el.getAttribute('src') ?? '', base, ['http:', 'https:']);
    if (src) el.setAttribute('src', src);
    else el.removeAttribute('src');
  }
  for (const el of document.querySelectorAll('[srcset]')) el.removeAttribute('srcset');
}

function turndown(): TurndownService {
  const td = new TurndownService({
    headingStyle: 'atx',
    codeBlockStyle: 'fenced',
    bulletListMarker: '-',
    emDelimiter: '*',
    hr: '---',
  });
  td.remove(['script', 'style', 'noscript', 'iframe', 'form', 'button']);
  // An image without a usable src would be "![alt]()".
  td.addRule('imageWithoutSource', {
    filter: (node) =>
      node.nodeName === 'IMG' && !(node as unknown as { getAttribute(name: string): string | null }).getAttribute('src'),
    replacement: () => '',
  });
  return td;
}

/** The article in `html`, served from `url`. Never throws: a page with no article gives ''. */
export function extractArticle(html: string, url: string): Article {
  const fallbackTitle = pageTitle(html);
  try {
    const document = parse(html);
    absolutize(document, url);
    const parsed = new Readability(document as Doc).parse();
    if (!parsed || !parsed.content) return { title: fallbackTitle, byline: null, siteName: null, markdown: '' };
    const markdown = turndown().turndown(parsed.content).trim();
    return {
      title: clean(parsed.title, LIMITS.titleChars) ?? fallbackTitle,
      byline: clean(parsed.byline, NAME_CHARS),
      siteName: clean(parsed.siteName, NAME_CHARS),
      markdown: cut(markdown, MARKDOWN_CHARS),
    };
  } catch {
    return { title: fallbackTitle, byline: null, siteName: null, markdown: '' };
  }
}
