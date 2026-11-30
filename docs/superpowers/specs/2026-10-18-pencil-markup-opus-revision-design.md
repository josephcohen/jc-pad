# Pencil markup to Opus revision

## Outcome

On iPhone and iPad, **Mark Up with Pencil** opens the numbered PDF at once. The writer marks the pages and chooses the single primary action, **Revise with Claude**. The same screen saves the ink, starts a cancellable Opus 5.5 vision stream, and transitions directly into review. **Save for Later** retains the existing inbox workflow. Mac keeps the paper Print/Scan route.

## Boundaries

`MarkupController` owns the transient flow state, cancellation, streamed results, and persisted markup package. `MarkupReader` keeps its strict edit-extraction entry point for paper scans and adds a revision entry point whose request is always injected as Opus 5.5. `MarkupRevisionStreamParser` is a pure incremental parser so malformed or split chunks cannot erase already completed cards. `MarkupApply` remains the grounding/conflict boundary.

The revision response contains a summary and changes with `paragraph`, `understood_mark`, `original`, `revised`, `kind`, and `rationale`. Kinds are edit, elaborate, cut, move, comment, and suggestion. Comments answer questions in review but never enter the note. Suggestions are unchecked by default. Images are rendered at a 1,600-pixel minimum long side and sent in batches of at most eight.

## Review and application

Review starts with Claude's summary. Each card identifies the mark, labels elaborations as Expanded, and uses a pure word-level diff to strike deletions and wash additions inline. Accept/Edit/Reject decides ordinary changes. Suggestions must first be checked. Accept All computes every eligible grounded replacement together and replaces the document once, giving the editor one undo step. Conflicts remain visible. When all cards are decided, the package becomes applied and leaves the waiting inbox while a compact result line offers Undo.

## Errors and privacy

The route resolves only `claude-opus-5-5`; it never falls back to Reading, Thinking, or Gemini. A missing Anthropic key leaves the saved markup intact and presents the exact Claude-settings message and action. Cancellation stops the stream without blocking the editor. Prompts and logs never contain note text or keys; app metadata remains in the sidecar only.

## Verification

Unit tests cover routing, request construction, incremental/malformed parsing, kinds, word diff, batching, one-step application, and suggestion opt-in. Offscreen snapshots cover page guidance, progress, and responsive review surfaces in both appearances. The final gate is XcodeGen, macOS and generic iOS Simulator builds, and focused plus existing markup tests without warnings or real network calls.
