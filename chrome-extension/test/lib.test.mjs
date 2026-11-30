import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  classify,
  titleFromTab,
  downloadName,
  isPDFDownload,
  isClaudeDownload,
} from '../extension/lib.js';

const SLIDES_ID = '1vKNKu86rPJZUeYng96FJEd6coLXqgwR_UHFY5MaguVc';

test('classify: the real Slides link shape', () => {
  const url = `https://docs.google.com/presentation/d/${SLIDES_ID}/edit?slide=id.g3f66820adf4_0_5#slide=id.g3f66820adf4_0_5`;
  assert.deepEqual(classify(url), {
    kind: 'google',
    exportURL: `https://docs.google.com/presentation/d/${SLIDES_ID}/export/pdf`,
  });
});

test('classify: keeps the /u/N account part', () => {
  assert.deepEqual(classify(`https://docs.google.com/presentation/u/1/d/${SLIDES_ID}/edit`), {
    kind: 'google',
    exportURL: `https://docs.google.com/presentation/u/1/d/${SLIDES_ID}/export/pdf`,
  });
});

test('classify: Docs and Sheets', () => {
  assert.deepEqual(classify(`https://docs.google.com/document/d/${SLIDES_ID}/edit#heading=h.1`), {
    kind: 'google',
    exportURL: `https://docs.google.com/document/d/${SLIDES_ID}/export?format=pdf`,
  });
  assert.deepEqual(classify(`https://docs.google.com/spreadsheets/u/0/d/${SLIDES_ID}/edit?gid=0`), {
    kind: 'google',
    exportURL: `https://docs.google.com/spreadsheets/u/0/d/${SLIDES_ID}/export?format=pdf`,
  });
});

test('classify: Google links that cannot be exported', () => {
  for (const url of [
    'https://docs.google.com/presentation/d/e/2PACX-1vQabcdefghijklmnopqrstuvwxyz/pub',
    'https://docs.google.com/presentation/d/short/edit',
    `https://docs.google.com/forms/d/${SLIDES_ID}/edit`,
    'https://docs.google.com/presentation/',
    `https://docs.google.com/presentation/u/x/d/${SLIDES_ID}/edit`,
  ]) {
    assert.deepEqual(classify(url), { kind: 'unsupported' }, url);
  }
});

test('classify: Claude artifact pages', () => {
  for (const url of [
    'https://claude.ai/artifact/8eYpJtAKsf76DSrFKvZHHR#slide-f6638d93ceeb',
    'https://claude.ai/code/artifact/0b8e2a6c-1111-2222-3333-444455556666',
    'https://claude.ai/public/artifacts/abc123',
  ]) {
    assert.deepEqual(classify(url), { kind: 'claude' }, url);
  }
  assert.deepEqual(classify('https://claude.ai/chat/abc'), { kind: 'unsupported' });
  assert.deepEqual(classify('https://evil.example/artifact/abc'), { kind: 'unsupported' });
});

test('classify: plain PDF links, any case', () => {
  assert.deepEqual(classify('https://example.com/files/Deck.PDF?x=1'), {
    kind: 'pdf',
    url: 'https://example.com/files/Deck.PDF?x=1',
  });
  assert.deepEqual(classify('http://example.com/a.pdf'), { kind: 'pdf', url: 'http://example.com/a.pdf' });
  assert.deepEqual(classify('https://example.com/a.pdf.html'), { kind: 'unsupported' });
});

test('classify: everything else is unsupported', () => {
  for (const url of ['chrome://newtab/', 'file:///Users/x/a.pdf', '', 'not a url', undefined, null, 42]) {
    assert.deepEqual(classify(url), { kind: 'unsupported' }, String(url));
  }
});

test('titleFromTab', () => {
  assert.equal(titleFromTab('Q3 plan - Google Slides'), 'Q3 plan');
  assert.equal(titleFromTab('  Notes - Google Docs  '), 'Notes');
  assert.equal(titleFromTab('Budget - Google Sheets'), 'Budget');
  assert.equal(titleFromTab('Slides - Google Slides - Google Slides'), 'Slides - Google Slides');
  assert.equal(titleFromTab('Google Slides talk'), 'Google Slides talk');
  assert.equal(titleFromTab(''), 'Untitled');
  assert.equal(titleFromTab('   '), 'Untitled');
  assert.equal(titleFromTab(' - Google Slides'), 'Untitled');
  assert.equal(titleFromTab(undefined), 'Untitled');
});

test('downloadName: unsafe characters become spaces', () => {
  assert.equal(downloadName('Q3/Q4: plan? "final" <v2> | a\\b*c'), 'EC Pad/Q3 Q4 plan final v2 a b c.pdf');
  assert.equal(downloadName('tab\there\nnew\u0000line'), 'EC Pad/tab here new line.pdf');
});

test('downloadName: empty and dot-only titles fall back', () => {
  assert.equal(downloadName(''), 'EC Pad/Untitled.pdf');
  assert.equal(downloadName('   '), 'EC Pad/Untitled.pdf');
  assert.equal(downloadName('///'), 'EC Pad/Untitled.pdf');
  assert.equal(downloadName('...'), 'EC Pad/Untitled.pdf');
  assert.equal(downloadName(undefined), 'EC Pad/Untitled.pdf');
});

test('downloadName: leading dots are dropped so the file is not hidden', () => {
  assert.equal(downloadName('.hidden deck'), 'EC Pad/hidden deck.pdf');
  assert.equal(downloadName('../../etc/passwd'), 'EC Pad/etc passwd.pdf');
});

test('downloadName: very long titles are capped at 120 characters', () => {
  const name = downloadName('a'.repeat(500));
  assert.equal(name, `EC Pad/${'a'.repeat(120)}.pdf`);
});

test('downloadName: a .pdf title does not double the extension', () => {
  assert.equal(downloadName('deck.pdf'), 'EC Pad/deck.pdf');
  assert.equal(downloadName('Deck.PDF'), 'EC Pad/Deck.pdf');
});

test('isPDFDownload', () => {
  assert.equal(isPDFDownload({ mime: 'application/pdf', filename: '/x/a.bin' }), true);
  assert.equal(isPDFDownload({ mime: 'text/html', filename: '/x/Deck.PDF' }), true);
  assert.equal(isPDFDownload({ mime: 'text/html', filename: '/x/a.html' }), false);
  assert.equal(isPDFDownload({ filename: '' }), false);
  assert.equal(isPDFDownload({}), false);
  assert.equal(isPDFDownload(undefined), false);
});

test('isClaudeDownload', () => {
  assert.equal(isClaudeDownload({ url: 'blob:https://abc.frame.claudeusercontent.com/123' }), true);
  assert.equal(isClaudeDownload({ url: 'data:application/pdf;base64,AAAA' }), true);
  assert.equal(isClaudeDownload({ url: 'https://claude.ai/api/x' }), true);
  assert.equal(isClaudeDownload({ url: 'https://api.claude.ai/x' }), true);
  assert.equal(isClaudeDownload({ finalUrl: 'https://x.frame.claudeusercontent.com/deck.pdf' }), true);
  assert.equal(isClaudeDownload({ url: 'https://example.com/a.pdf', referrer: 'https://claude.ai/artifact/x' }), true);
  assert.equal(isClaudeDownload({ url: 'https://notclaude.ai/a.pdf' }), false);
  assert.equal(isClaudeDownload({ url: 'https://claudeusercontent.com.evil.com/a' }), false);
  assert.equal(isClaudeDownload({ url: 'https://example.com/a.pdf', finalUrl: 'nonsense', referrer: '' }), false);
  assert.equal(isClaudeDownload({}), false);
  assert.equal(isClaudeDownload(undefined), false);
});
