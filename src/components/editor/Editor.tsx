"use client";

import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { markdown, markdownKeymap, markdownLanguage } from "@codemirror/lang-markdown";
import { openSearchPanel, search, searchKeymap } from "@codemirror/search";
import { Annotation, EditorState } from "@codemirror/state";
import { EditorView, keymap, placeholder } from "@codemirror/view";
import { useEffect, useImperativeHandle, useRef, type Ref } from "react";
import { markdownLook } from "./markdownStyle";

export interface EditorHandle {
  /** Replace the document (fresh undo history). Does not fire onChange. */
  load(text: string, options?: { focus?: boolean; readOnly?: boolean }): void;
  getText(): string;
  focus(): void;
  /** Open the in-document find panel. */
  find(): void;
}

interface EditorProps {
  ref?: Ref<EditorHandle>;
  onChange(text: string): void;
  onBlur(): void;
  onSave(): void;
}

/** Marks transactions that come from loading a sheet, not from typing. */
const external = Annotation.define<boolean>();

/** CodeMirror 6 writing surface. The look lives in ./markdownStyle.ts. */
export function Editor({ ref, onChange, onBlur, onSave }: EditorProps) {
  const host = useRef<HTMLDivElement>(null);
  const view = useRef<EditorView | null>(null);
  const callbacks = useRef({ onChange, onBlur, onSave });

  useEffect(() => {
    callbacks.current = { onChange, onBlur, onSave };
  }, [onChange, onBlur, onSave]);

  const makeState = (doc: string, readOnly = false) =>
    EditorState.create({
      doc,
      extensions: [
        history(),
        markdown({ base: markdownLanguage }),
        search({ top: true }),
        EditorView.lineWrapping,
        EditorState.readOnly.of(readOnly),
        EditorView.editable.of(!readOnly),
        placeholder(readOnly ? "" : "Start with a title…"),
        EditorView.contentAttributes.of({ spellcheck: "true", autocorrect: "on", autocapitalize: "sentences" }),
        keymap.of([
          {
            key: "Mod-s",
            preventDefault: true,
            run: () => {
              callbacks.current.onSave();
              return true;
            },
          },
          ...markdownKeymap,
          ...searchKeymap,
          ...historyKeymap,
          indentWithTab,
          ...defaultKeymap,
        ]),
        EditorView.updateListener.of((u) => {
          if (u.docChanged && !u.transactions.some((tr) => tr.annotation(external))) {
            callbacks.current.onChange(u.state.doc.toString());
          }
        }),
        EditorView.domEventHandlers({
          blur: () => {
            callbacks.current.onBlur();
          },
        }),
        markdownLook,
      ],
    });

  useEffect(() => {
    if (!host.current) return;
    const v = new EditorView({ parent: host.current, state: makeState("", true) });
    view.current = v;
    return () => {
      v.destroy();
      view.current = null;
    };
    // makeState only closes over refs; the view is created exactly once.
  }, []);

  useImperativeHandle(
    ref,
    () => ({
      load(text, options) {
        const v = view.current;
        if (!v) return;
        // setState replaces doc + history without emitting a change.
        v.setState(makeState(text, options?.readOnly));
        v.scrollDOM.scrollTop = 0;
        if (options?.focus) {
          v.dispatch({ selection: { anchor: v.state.doc.length }, annotations: external.of(true) });
          v.focus();
        }
      },
      getText: () => view.current?.state.doc.toString() ?? "",
      focus: () => view.current?.focus(),
      find: () => {
        if (view.current) openSearchPanel(view.current);
      },
    }),
    [],
  );

  return <div ref={host} className="h-full min-h-0 overflow-hidden" />;
}
