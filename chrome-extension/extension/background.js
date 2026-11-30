// Send to EC Pad: gets a PDF of the current page into Downloads, then hands its
// path to the native helper, which opens it with EC Pad.
//
// Chrome can stop this worker at any moment, so everything that must survive
// lives in chrome.storage.session and every listener is registered at top level.

import { classify, titleFromTab, downloadName, isPDFDownload, isClaudeDownload } from './lib.js';

const HOST = 'com.eddie.ecpad.send';
const DEFAULT_TITLE = 'Send to EC Pad';
// Long enough for the deck to draw a large PDF and for him to answer Claude's Save file question.
const ARM_MS = 180_000;
const SUCCESS_CLEAR_MS = 4_000;
const WORKING_COLOR = '#222222';
const ERROR_COLOR = '#B3261E';

const TEXT = {
  working: 'Getting the PDF…',
  waitingForDeck: 'Making the PDF. Click Save file when Claude asks.',
  chooseInDeck: 'Choose Download › PDF (.pdf) in the deck, then Download and Save file. It will go to EC Pad.',
  unsupported: 'Send to EC Pad works on Google Slides, Docs and Sheets, Claude decks and PDFs.',
  sent: 'Sent to EC Pad. Pick a project there.',
  notPDF: "That didn't come out as a PDF. Check you're signed in and can open the file.",
  interrupted: 'The download was interrupted.',
  noHelper: "The EC Pad helper isn't installed. Run chrome-extension/install.sh.",
  noAnswer: "The EC Pad helper didn't answer.",
  cantDownload: "Chrome couldn't start the download.",
};

// ---------- feedback (toolbar badge + title only) ----------

async function setFeedback(text, title, color = WORKING_COLOR) {
  await chrome.action.setBadgeBackgroundColor({ color });
  await chrome.action.setBadgeText({ text });
  await chrome.action.setTitle({ title });
}

const resetFeedback = () => setFeedback('', DEFAULT_TITLE);
const showWorking = (title = TEXT.working) => setFeedback('…', title);
const showError = (message) => setFeedback('!', message, ERROR_COLOR);

async function showSuccess() {
  await setFeedback('✓', TEXT.sent);
  // The worker may be gone by then; the next click clears a stale badge anyway.
  setTimeout(async () => {
    if ((await chrome.action.getBadgeText({})) === '✓') await resetFeedback();
  }, SUCCESS_CLEAR_MS);
}

// ---------- session state ----------

// Serialises read-modify-write of session storage within one worker lifetime.
// It holds no state of its own, so losing it on a restart is harmless.
let storageQueue = Promise.resolve();
function serial(fn) {
  const run = storageQueue.then(fn, fn);
  storageQueue = run.catch(() => {});
  return run;
}

async function getPending() {
  const { pending = [] } = await chrome.storage.session.get('pending');
  return pending;
}

const addPending = (id) =>
  serial(async () => {
    const pending = await getPending();
    if (!pending.includes(id)) await chrome.storage.session.set({ pending: [...pending, id] });
  });

// Removes the id and says whether it was there, so each download is finished once.
const takePending = (id) =>
  serial(async () => {
    const pending = await getPending();
    if (!pending.includes(id)) return false;
    await chrome.storage.session.set({ pending: pending.filter((p) => p !== id) });
    return true;
  });

// ---------- the click ----------

chrome.action.onClicked.addListener((tab) => {
  handleClick(tab).catch((error) => showError(String(error?.message || error)));
});

async function handleClick(tab) {
  await resetFeedback();
  const target = classify(tab.url);

  switch (target.kind) {
    case 'google':
    case 'pdf':
      return startDownload(target.kind === 'google' ? target.exportURL : target.url, tab.title);
    case 'claude':
      return armForDeck(tab.id);
    default:
      return setFeedback('?', TEXT.unsupported);
  }
}

async function startDownload(url, tabTitle) {
  const options = { url, conflictAction: 'uniquify', saveAs: false };
  let id;
  try {
    id = await chrome.downloads.download({ ...options, filename: downloadName(titleFromTab(tabTitle)) });
  } catch {
    // Chrome rejects some names (for example Windows reserved ones); a plain name always works.
    try {
      id = await chrome.downloads.download({ ...options, filename: downloadName('') });
    } catch (error) {
      return showError(`${TEXT.cantDownload} ${error?.message || ''}`.trim());
    }
  }
  await addPending(id);
  await showWorking();
  await finishIfAlreadyDone(id);
}

async function armForDeck(tabId) {
  await chrome.storage.session.set({ armed: { until: Date.now() + ARM_MS } });
  let clicked = false;
  try {
    const results = await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      func: clickDeckPDFExport,
    });
    clicked = results.some((r) => r.result === true);
  } catch {
    // Some frames refuse injection; the manual route below still works.
  }
  if (clicked) await showWorking(TEXT.waitingForDeck);
  else await showWorking(TEXT.chooseInDeck);
}

// Runs inside each frame of a Claude artifact tab. It is serialised by
// executeScript, so it must not use anything from this module.
// Resolves true only after it clicked the deck's "PDF (.pdf)" menu item. It then presses
// Download in the deck's "Download as PDF" dialog (quality left as the deck set it).
// Claude's own "Let this artifact download a file?" question is left for the person.
function clickDeckPDFExport() {
  // The deck toolbar lives in the claudeusercontent.com frame. claude.ai's own
  // header may have a Download button that would not give a PDF, so leave it alone.
  const host = location.hostname;
  if (host === 'claude.ai' || host.endsWith('.claude.ai')) return Promise.resolve(false);

  // Toolbars often fade in on hover, so opacity is ignored; size and visibility are not.
  const visible = (el) => {
    const rect = el.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) return false;
    const style = getComputedStyle(el);
    return style.visibility !== 'hidden' && style.display !== 'none';
  };
  const ownText = (el) => (el.textContent || '').replace(/\s+/g, ' ').trim();

  // Radix-style menus open on pointerdown and select on click, so send the whole sequence.
  const press = (el) => {
    const base = { bubbles: true, cancelable: true, composed: true, button: 0, view: window };
    const pointer = { ...base, pointerId: 1, pointerType: 'mouse', isPrimary: true };
    el.dispatchEvent(new PointerEvent('pointerdown', { ...pointer, buttons: 1 }));
    el.dispatchEvent(new MouseEvent('mousedown', { ...base, buttons: 1 }));
    el.dispatchEvent(new PointerEvent('pointerup', { ...pointer, buttons: 0 }));
    el.dispatchEvent(new MouseEvent('mouseup', { ...base, buttons: 0 }));
    el.dispatchEvent(new MouseEvent('click', { ...base, buttons: 0 }));
  };

  const trigger = [...document.querySelectorAll('button, [role="button"]')].find((el) => {
    if (!visible(el)) return false;
    const names = [el.getAttribute('aria-label'), el.getAttribute('title'), ownText(el)];
    return names.some((name) => /^(download|export)\b/i.test((name || '').trim()));
  });
  if (!trigger) return Promise.resolve(false);
  press(trigger);

  const findPDFItem = () => {
    const candidates = [
      ...document.querySelectorAll('[role="menuitem"], [role="option"], button, a, li, div'),
    ].filter(visible);
    const exact = candidates.filter((el) => ownText(el) === 'PDF (.pdf)');
    // Short text only, so a whole menu whose text happens to start with "PDF" is skipped.
    const loose = candidates.filter((el) => {
      const text = ownText(el);
      return text.length <= 40 && /^PDF\b/.test(text);
    });
    const deepest = (list) => list.filter((el) => !list.some((other) => other !== el && el.contains(other)));
    const isMenuItem = (el) => el.getAttribute('role') === 'menuitem';
    return (
      exact.find(isMenuItem) ||
      loose.find(isMenuItem) ||
      deepest(exact)[0] ||
      deepest(loose)[0] ||
      null
    );
  };

  // The deck then asks for image quality; its Download button starts the PDF.
  const confirmDialog = () =>
    new Promise((done) => {
      const started = Date.now();
      const poll = () => {
        const button = [...document.querySelectorAll('[role="dialog"] button, dialog button')].find(
          (el) => visible(el) && ownText(el) === 'Download',
        );
        if (button) {
          press(button);
          done();
        } else if (Date.now() - started >= 3000) {
          done();
        } else {
          setTimeout(poll, 100);
        }
      };
      poll();
    });

  return new Promise((resolve) => {
    const started = Date.now();
    const poll = () => {
      const item = findPDFItem();
      if (item) {
        press(item);
        confirmDialog().then(() => resolve(true));
      } else if (Date.now() - started >= 2000) {
        resolve(false);
      } else {
        setTimeout(poll, 100);
      }
    };
    poll();
  });
}

// ---------- downloads ----------

chrome.downloads.onCreated.addListener((item) => {
  adoptIfArmed(item).catch((error) => showError(String(error?.message || error)));
});

async function adoptIfArmed(item) {
  const { armed } = await chrome.storage.session.get('armed');
  if (!armed) return;
  if (Date.now() > armed.until) {
    await chrome.storage.session.remove('armed');
    return;
  }
  if (!isClaudeDownload(item)) return;
  await chrome.storage.session.remove('armed');
  await addPending(item.id);
  await showWorking();
  await finishIfAlreadyDone(item.id);
}

chrome.downloads.onChanged.addListener((delta) => {
  const state = delta.state?.current;
  if (state !== 'complete' && state !== 'interrupted') return;
  finish(delta.id, state).catch((error) => showError(String(error?.message || error)));
});

// A small or blob download can finish before we record it as pending, in which
// case onChanged already went by; catch that here.
async function finishIfAlreadyDone(id) {
  const [item] = await chrome.downloads.search({ id });
  if (item && (item.state === 'complete' || item.state === 'interrupted')) await finish(id, item.state);
}

async function finish(id, state) {
  if (!(await takePending(id))) return;
  if (state === 'interrupted') return showError(TEXT.interrupted);

  const [item] = await chrome.downloads.search({ id });
  if (!item || !isPDFDownload(item)) return showError(TEXT.notPDF);
  return sendToEcPad(item.filename);
}

async function sendToEcPad(path) {
  let reply;
  try {
    reply = await chrome.runtime.sendNativeMessage(HOST, { path });
  } catch (error) {
    const message = String(error?.message || error);
    return showError(/native messaging host not found/i.test(message) ? TEXT.noHelper : message);
  }
  if (reply?.ok === true) return showSuccess();
  return showError(reply?.error || TEXT.noAnswer);
}
