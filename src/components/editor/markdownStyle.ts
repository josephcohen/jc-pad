/**
 * EDITOR LOOK: everything that styles the writing surface.
 *
 *  - `markdownHighlight`  token-level styling (bold, italic, links, dimmed markup)
 *  - `blockLines`         line classes for headings, quotes, code blocks, lists
 *  - `editorTheme`        the surface itself (measure, padding, caret, search panel)
 *
 * Values come from CSS variables in src/styles/theme.css. Markup characters
 * stay visible; they are only dimmed via --md-markup.
 */
import { HighlightStyle, syntaxHighlighting, syntaxTree } from "@codemirror/language";
import type { Extension, Range } from "@codemirror/state";
import { Decoration, type DecorationSet, EditorView, ViewPlugin, type ViewUpdate } from "@codemirror/view";
import { tags as t } from "@lezer/highlight";

export const markdownHighlight = HighlightStyle.define([
  { tag: [t.heading1, t.heading2, t.heading3, t.heading4, t.heading5, t.heading6], fontWeight: "var(--heading-weight)", color: "var(--md-heading)" },
  { tag: t.strong, fontWeight: "700", color: "var(--md-strong)" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: t.strikethrough, textDecoration: "line-through" },
  { tag: t.link, color: "var(--md-link)" },
  { tag: t.url, color: "var(--md-url)" },
  { tag: t.monospace, class: "cm-md-code" },
  { tag: t.quote, color: "var(--md-quote-fg)" },
  { tag: t.contentSeparator, color: "var(--md-hr)" },
  { tag: [t.labelName, t.string], color: "var(--md-url)" },
  // Markup characters (# * > ` - [ ] etc.) last so their dim color wins.
  { tag: t.processingInstruction, color: "var(--md-markup)", fontWeight: "normal", fontStyle: "normal" },
]);

/** Block node name -> line class. Headings get their size from the line so `#` scales too. */
const BLOCK_CLASSES: Record<string, string> = {
  ATXHeading1: "cm-h1",
  ATXHeading2: "cm-h2",
  ATXHeading3: "cm-h3",
  ATXHeading4: "cm-h4",
  ATXHeading5: "cm-h4",
  ATXHeading6: "cm-h4",
  SetextHeading1: "cm-h1",
  SetextHeading2: "cm-h2",
  Blockquote: "cm-quote",
  FencedCode: "cm-codeblock",
  CodeBlock: "cm-codeblock",
  HorizontalRule: "cm-hr",
};

function buildLineDecorations(view: EditorView): DecorationSet {
  const decos: Range<Decoration>[] = [];
  const { doc } = view.state;
  for (const { from, to } of view.visibleRanges) {
    syntaxTree(view.state).iterate({
      from,
      to,
      enter(node) {
        if (node.name === "ListItem") {
          const line = doc.lineAt(node.from);
          decos.push(Decoration.line({ class: "cm-li" }).range(line.from));
          return;
        }
        const cls = BLOCK_CLASSES[node.name];
        if (!cls) return;
        const first = doc.lineAt(node.from).number;
        const last = doc.lineAt(Math.max(node.from, node.to - 1)).number;
        for (let n = first; n <= last; n++) {
          const edge = (n === first ? " cm-first" : "") + (n === last ? " cm-last" : "");
          decos.push(Decoration.line({ class: cls + edge }).range(doc.line(n).from));
        }
      },
    });
  }
  return Decoration.set(decos, true);
}

export const blockLines = ViewPlugin.fromClass(
  class {
    decorations: DecorationSet;
    constructor(view: EditorView) {
      this.decorations = buildLineDecorations(view);
    }
    update(u: ViewUpdate) {
      if (u.docChanged || u.viewportChanged || syntaxTree(u.startState) !== syntaxTree(u.state)) {
        this.decorations = buildLineDecorations(u.view);
      }
    }
  },
  { decorations: (v) => v.decorations },
);

export const editorTheme = EditorView.theme({
  "&": {
    height: "100%",
    backgroundColor: "var(--editor-bg)",
    color: "var(--editor-fg)",
    fontSize: "var(--editor-size)",
  },
  "&.cm-focused": { outline: "none" },
  ".cm-scroller": {
    fontFamily: "var(--font-editor)",
    lineHeight: "var(--editor-line-height)",
  },
  ".cm-content": {
    boxSizing: "border-box",
    width: "100%",
    maxWidth: "calc(var(--editor-measure) + 2 * var(--editor-pad-x))",
    margin: "0 auto",
    padding: "var(--editor-pad-top) var(--editor-pad-x) var(--editor-pad-bottom)",
    caretColor: "var(--editor-caret)",
  },
  ".cm-line": { padding: "0" },
  ".cm-placeholder": { color: "var(--editor-placeholder)" },

  // Headings
  ".cm-h1, .cm-h2, .cm-h3, .cm-h4": { lineHeight: "var(--heading-line-height)", paddingTop: "0.4em" },
  ".cm-h1": { fontSize: "var(--h1-size)" },
  ".cm-h2": { fontSize: "var(--h2-size)" },
  ".cm-h3": { fontSize: "var(--h3-size)" },
  ".cm-h4": { fontSize: "var(--h4-size)" },

  // Blockquote: indented with a left rule
  ".cm-quote": {
    borderLeft: "3px solid var(--md-quote-rule)",
    paddingLeft: "var(--space-5) !important",
    color: "var(--md-quote-fg)",
  },

  // Lists: hanging indent so wrapped lines align after the bullet
  ".cm-li": { paddingLeft: "1.25em !important", textIndent: "-1.25em" },

  // Inline code
  ".cm-md-code": {
    fontFamily: "var(--font-code)",
    fontSize: "0.86em",
    color: "var(--md-code-fg)",
    backgroundColor: "var(--md-code-bg)",
    borderRadius: "var(--radius-sm)",
    padding: "0.1em 0.2em",
  },

  // Fenced / indented code block
  ".cm-codeblock": {
    fontFamily: "var(--font-code)",
    fontSize: "0.86em",
    lineHeight: "1.55",
    backgroundColor: "var(--md-codeblock-bg)",
    color: "var(--md-code-fg)",
    padding: "0 var(--space-4) !important",
  },
  ".cm-codeblock.cm-first": { borderTopLeftRadius: "var(--radius-md)", borderTopRightRadius: "var(--radius-md)", paddingTop: "var(--space-3) !important" },
  ".cm-codeblock.cm-last": { borderBottomLeftRadius: "var(--radius-md)", borderBottomRightRadius: "var(--radius-md)", paddingBottom: "var(--space-3) !important" },
  ".cm-codeblock .cm-md-code": { backgroundColor: "transparent", padding: "0", fontSize: "1em" },

  ".cm-hr": { color: "var(--md-hr)", letterSpacing: "0.2em" },

  // In-document search (Cmd+F)
  ".cm-searchMatch": { backgroundColor: "var(--md-search-match)", borderRadius: "2px" },
  ".cm-searchMatch-selected": { backgroundColor: "var(--accent)", color: "var(--accent-fg)" },
  ".cm-panels": {
    backgroundColor: "var(--statusbar-bg)",
    color: "var(--statusbar-fg)",
    fontFamily: "var(--font-ui)",
    fontSize: "var(--ui-size)",
  },
  ".cm-panels.cm-panels-top": { borderBottom: "1px solid var(--statusbar-border)" },
  ".cm-panel.cm-search": { padding: "var(--space-3) var(--space-4)" },
  ".cm-panel.cm-search input, .cm-panel.cm-search button": {
    fontFamily: "var(--font-ui)",
    fontSize: "var(--ui-size)",
    color: "var(--input-fg)",
    backgroundColor: "var(--input-bg)",
    border: "1px solid var(--input-border)",
    borderRadius: "var(--radius-sm)",
    backgroundImage: "none",
  },
  ".cm-panel.cm-search label": { fontSize: "var(--ui-size-sm)" },
  ".cm-panel.cm-search [name=close]": { color: "var(--statusbar-fg)", border: "none", backgroundColor: "transparent" },
});

/** All look-related extensions, in one bundle. */
export const markdownLook: Extension = [editorTheme, syntaxHighlighting(markdownHighlight), blockLines];
