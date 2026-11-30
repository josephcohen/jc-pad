import Foundation

/// The reader's own script, injected into each chapter in its own content world (the book's
/// scripts never run: `allowsContentJavaScript` is off). It lays the chapter out as pages with
/// CSS columns (one page per viewport width, moved by a transform, so nothing scrolls), counts
/// text as the document's text nodes in order (the offsets every anchor uses), maps points to
/// characters (`caretRangeFromPoint` + each character's rects) and draws highlights with the CSS
/// Custom Highlight API, which reflows with the text and never touches the DOM.
enum BookReaderScript {
    static let world = "ecpad-reader"

    /// Runs at document start: the viewport is the device's width at scale 1 (points = CSS px).
    static let viewport = """
    (() => {
      const head = document.head || document.documentElement;
      const meta = document.createElement('meta');
      meta.setAttribute('name', 'viewport');
      meta.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no');
      head.insertBefore(meta, head.firstChild);
    })();
    """

    static let source = #"""
    (() => {
      const E = window.ecpad = {};
      let config = null, page = 0, nodes = null, starts = null, total = 0, pages = 1;

      function textNodes() {
        if (nodes) return;
        nodes = []; starts = []; total = 0;
        const body = document.body;
        if (!body) return;
        const walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT, {
          acceptNode(node) {
            const parent = node.parentNode && node.parentNode.nodeName.toLowerCase();
            return (parent === 'script' || parent === 'style') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
          }
        });
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          nodes.push(node); starts.push(total); total += node.data.length;
        }
      }

      // The text node and index of a text offset (the end of the text for `total`).
      function locate(offset) {
        textNodes();
        if (!nodes.length) return null;
        offset = Math.max(0, Math.min(offset, total));
        let low = 0, high = nodes.length - 1;
        while (low < high) {
          const mid = (low + high + 1) >> 1;
          if (starts[mid] <= offset) low = mid; else high = mid - 1;
        }
        return { node: nodes[low], index: Math.min(offset - starts[low], nodes[low].data.length) };
      }

      function offsetOf(node, index) {
        textNodes();
        if (!node || node.nodeType !== Node.TEXT_NODE) return null;
        const at = nodes.indexOf(node);
        return at < 0 ? null : starts[at] + index;
      }

      function rangeOf(start, end) {
        const a = locate(start), b = locate(end);
        if (!a || !b) return null;
        const range = document.createRange();
        range.setStart(a.node, a.index); range.setEnd(b.node, b.index);
        return range;
      }

      function charRects(offset) {
        if (offset < 0 || offset >= total) return [];
        const range = rangeOf(offset, offset + 1);
        return range ? Array.from(range.getClientRects()).filter(r => r.width > 0 || r.height > 0) : [];
      }

      const W = () => config.width;
      // The body's translation now (mid-turn it is between pages): rects are in the viewport.
      function tx() {
        const body = document.body;
        if (!body) return 0;
        const t = getComputedStyle(body).transform;
        return (!t || t === 'none') ? 0 : new DOMMatrixReadOnly(t).m41;
      }
      // Page k's layout x starts at k * width; a rect's page by its middle.
      function pageOfRect(rect, shift) {
        const x = rect.left + rect.width / 2 - (shift === undefined ? tx() : shift);
        return Math.max(0, Math.floor(x / W()));
      }

      function css() {
        const c = config, column = c.width - 2 * c.padX, height = c.height - c.padTop - c.padBottom;
        return `
          html { margin:0 !important; padding:0 !important; height:${c.height}px !important; overflow:hidden !important;
                 background:${c.bg} !important; -webkit-text-size-adjust:none !important; }
          body { margin:0 !important; box-sizing:border-box !important; width:${c.width}px !important;
                 height:${c.height}px !important; max-width:none !important; min-height:0 !important;
                 padding:${c.padTop}px ${c.padX}px ${c.padBottom}px ${c.padX}px !important;
                 column-width:${column}px !important; column-gap:${2 * c.padX}px !important; column-fill:auto !important;
                 overflow:visible !important; font-family:${c.font} !important; font-size:${c.fontSize}px !important;
                 line-height:${c.lineHeight} !important; color:${c.fg} !important; background:transparent !important;
                 orphans:2; widows:2; -webkit-hyphens:auto; hyphens:auto; hanging-punctuation:first last allow-end;
                 text-wrap:pretty; font-kerning:normal; font-variant-ligatures:common-ligatures contextual;
                 -webkit-font-smoothing:antialiased; transition:none; }
          body * { font-family:inherit !important; color:inherit !important; background-color:transparent !important;
                   max-width:100% !important; }
          body p, body li, body blockquote { line-height:${c.lineHeight} !important; }
          table { font-variant-numeric:tabular-nums; }
          img, svg, video, image { max-width:100% !important; max-height:${height}px !important; height:auto;
                   object-fit:contain; break-inside:avoid; }
          a { text-decoration:underline !important; }
          pre, code { white-space:pre-wrap !important; font-family:ui-monospace, Menlo, monospace !important; }
          ::highlight(ecpad) { background-color:${c.highlight}; color:inherit; }
          ::selection { background-color:${c.selection}; }`;
      }

      // Turns are instant: a sliding transition stalls in a throttled or hidden page, and every
      // place the reader keeps is measured against the page it says is showing.
      function show() {
        const body = document.body;
        if (!body) return;
        body.style.transition = 'none';
        body.style.transform = `translateX(${-page * W()}px)`;
      }

      function count() {
        textNodes();
        const shift = tx();
        let last = 0;
        for (const node of nodes) {
          const range = document.createRange();
          range.selectNodeContents(node);
          for (const rect of range.getClientRects()) {
            if (rect.width > 0 || rect.height > 0) last = Math.max(last, pageOfRect(rect, shift));
          }
        }
        for (const element of document.body ? document.body.querySelectorAll('img, svg, video, hr, table') : []) {
          const rect = element.getBoundingClientRect();
          if (rect.width > 0 || rect.height > 0) last = Math.max(last, pageOfRect(rect, shift));
        }
        pages = last + 1;
        return pages;
      }

      // Lays the chapter out for `c` (size, padding, type, colors); returns its pages and text length.
      E.layout = function(c) {
        config = c;
        let style = document.getElementById('ecpad-style');
        if (!style) {
          style = document.createElement('style');
          style.id = 'ecpad-style';
          (document.head || document.documentElement).appendChild(style);
        }
        style.textContent = css();
        document.body && document.body.offsetHeight;
        page = Math.min(page, Math.max(0, count() - 1));
        show();
        return { pages, length: total };
      };

      E.pages = () => pages;
      E.page = () => page;
      E.goToPage = function(n, animated) { page = Math.max(0, Math.min(n, pages - 1)); show(); return page; };

      // The page holding text offset `o` (the next character that is drawn).
      E.pageOfOffset = function(o) {
        textNodes();
        for (let at = Math.max(0, o); at < Math.min(total, o + 2000); at++) {
          const rects = charRects(at);
          if (rects.length) return pageOfRect(rects[0]);
        }
        return 0;
      };
      E.goToOffset = function(o) { return E.goToPage(E.pageOfOffset(o), false); };

      E.goToFragment = function(id) {
        const target = id && document.getElementById(id);
        if (!target) return E.goToPage(0, false);
        const rect = target.getBoundingClientRect();
        return E.goToPage(pageOfRect(rect), false);
      };

      // The first character drawn on the current page (the reading position), whether or not
      // a turn is still sliding there.
      E.firstVisibleOffset = function() {
        textNodes();
        const shift = tx(), left = page * W(), right = left + W();
        for (let i = 0; i < nodes.length; i++) {
          const range = document.createRange();
          range.selectNodeContents(nodes[i]);
          const rects = Array.from(range.getClientRects())
            .filter(r => r.width > 0 && r.right - shift > left && r.left - shift < right);
          if (!rects.length) continue;
          for (let j = 0; j < nodes[i].data.length; j++) {
            if (!/\S/.test(nodes[i].data[j])) continue;
            const r = charRects(starts[i] + j);
            if (r.length && r[0].left - shift >= left - 1 && r[0].left - shift < right) return starts[i] + j;
          }
        }
        return 0;
      };

      E.text = function() { textNodes(); return nodes.map(n => n.data).join(''); };
      E.length = function() { textNodes(); return total; };

      // Highlights: [{start, end}], drawn as one CSS highlight.
      E.setHighlights = function(list) {
        if (!(window.CSS && CSS.highlights && window.Highlight)) return false;
        const ranges = list.map(h => rangeOf(h.start, h.end)).filter(Boolean);
        CSS.highlights.set('ecpad', new Highlight(...ranges));
        return true;
      };

      // The character under a point (viewport), within `band` of its glyph box; else null.
      function characterAt(x, y, band) {
        const caret = document.caretRangeFromPoint(x, y);
        if (!caret || caret.startContainer.nodeType !== Node.TEXT_NODE) return null;
        const base = offsetOf(caret.startContainer, caret.startOffset);
        if (base === null) return null;
        for (const candidate of [base, base - 1]) {
          for (const r of charRects(candidate)) {
            if (x >= r.left - band && x <= r.right + band && y >= r.top - band && y <= r.bottom + band) return candidate;
          }
        }
        return null;
      }

      function isWord(ch) { return /[\p{L}\p{N}'’\-]/u.test(ch); }

      // The words a stroke passes over: [{x, y}] in the viewport → {start, end} or null.
      E.rangeUnderStroke = function(points, band) {
        textNodes();
        const text = E.text();
        let low = Infinity, high = -Infinity;
        for (const p of points) {
          const at = characterAt(p.x, p.y, band);
          if (at === null || !/\S/.test(text[at])) continue;
          low = Math.min(low, at); high = Math.max(high, at);
        }
        if (low === Infinity) return null;
        while (low > 0 && isWord(text[low - 1]) && isWord(text[low])) low--;
        while (high + 1 < text.length && isWord(text[high + 1]) && isWord(text[high])) high++;
        return { start: low, end: high + 1 };
      };

      // The character at a point, for a tap on a highlight.
      E.offsetAt = function(x, y) { return characterAt(x, y, 2); };

      // The selection as offsets, or null.
      E.selection = function() {
        const s = window.getSelection();
        if (!s || s.rangeCount === 0 || s.isCollapsed) return null;
        const r = s.getRangeAt(0);
        const start = offsetOf(r.startContainer, r.startOffset), end = offsetOf(r.endContainer, r.endOffset);
        if (start === null || end === null || end <= start) return null;
        return { start, end };
      };
      E.clearSelection = function() { const s = window.getSelection(); if (s) s.removeAllRanges(); };
      // Selects text offsets (tests; the Highlights page's passage could use it too).
      E.select = function(start, end) {
        const range = rangeOf(start, end), s = window.getSelection();
        if (!range || !s) return false;
        s.removeAllRanges(); s.addRange(range); return true;
      };

      // The line beside a point's height on this page: the first character of the text line at
      // `y` (searched across the column), with that line's top; or the nearest line above/below.
      E.lineAt = function(y) {
        const c = config, column = c.width - 2 * c.padX;
        for (const dy of [0, -6, 6, -12, 12, -24, 24, -40, 40]) {
          for (const fx of [0.02, 0.2, 0.5, 0.8]) {
            const at = characterAt(c.padX + column * fx, y + dy, 6);
            if (at === null) continue;
            const line = E.lineStart(at);
            return { offset: line.offset, top: line.top };
          }
        }
        return null;
      };

      // The first character of the drawn line holding `offset`, and that line's top (viewport).
      E.lineStart = function(offset) {
        let rects = charRects(offset);
        if (!rects.length) return { offset, top: 0 };
        const top = rects[0].top, page0 = pageOfRect(rects[0]);
        let at = offset;
        while (at > 0) {
          const r = charRects(at - 1);
          if (r.length && (Math.abs(r[0].top - top) > 2 || pageOfRect(r[0]) !== page0)) break;
          at--;
          if (offset - at > 4000) break;
        }
        return { offset: at, top };
      };

      // Where `offset` is drawn: its page and its line's top (viewport, this page), or null.
      E.place = function(offset) {
        for (let at = Math.max(0, offset); at < Math.min(total, offset + 400); at++) {
          const rects = charRects(at);
          if (rects.length) return { page: pageOfRect(rects[0]), top: rects[0].top, left: rects[0].left };
        }
        return null;
      };

      // The rects (viewport) a range is drawn in, for tests and the margin.
      E.rects = function(start, end) {
        const range = rangeOf(start, end);
        return range ? Array.from(range.getClientRects()).map(r => ({ x: r.left, y: r.top, width: r.width, height: r.height })) : [];
      };

      E.ready = true;
      return true;
    })();
    """#
}
