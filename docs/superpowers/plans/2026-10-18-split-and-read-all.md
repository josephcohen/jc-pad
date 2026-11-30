# Split Notes and Read All by Date Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split a dated master note into verified project-member notes and present every project's textual notes as one virtual document ordered by semantic date.

**Architecture:** Pure `NoteSplitPlan` and `ProjectReadAllDocument` values isolate parsing/filtering/sorting from SwiftUI. `LibraryStore` owns a recorded, verified split transaction while `AppModel` integrates normal Trash/bookkeeping, undo and project refresh. Small SwiftUI views supply the sheet/card/read-only collection without deepening existing shell bodies.

**Tech Stack:** Swift 5, SwiftUI, Foundation file coordination, XCTest, XcodeGen, existing EC Pad Theme/editor/project models.

---

## File map

- Create `apple/ECPad/Model/NoteSplit.swift`: byte-range parser, preview values, transaction request/result/error.
- Create `apple/ECPad/Model/ProjectReadAll.swift`: pure note filtering, semantic dates, deterministic ordering, month groups, preference key.
- Create `apple/ECPad/Views/NoteSplitView.swift`: compact preview sheet and row.
- Create `apple/ECPad/Views/ProjectReadAllView.swift`: compact card and lazy read-only project detail.
- Create `apple/ECPad/Editor/ReadOnlyMarkdownView.swift`: non-scrolling, self-sizing TextKit presentation using the normal Markdown highlighter without editor/undo/autosave state.
- Create `apple/ECPadTests/NoteSplitTests.swift`, `ProjectReadAllTests.swift`: behavior, transaction, undo and performance.
- Modify `LibraryStore.swift`: verified exact-data creation/removal helpers and date-attribute checks.
- Modify `ProjectFile.swift`: replace one entry with many while preserving section/detail/tags.
- Modify `AppModel.swift`: preview/commit state, off-main transaction, bookkeeping-compatible Trash/undo, Read All selection/preference.
- Modify `ListColumn.swift`, `NoteSettings.swift`: Split menu entry points.
- Modify `ProjectMasterDocCards.swift`, `ProjectColumn.swift`, `DetailColumn.swift`: third card and virtual-detail routing.
- Modify snapshot tests, `DESIGN.md`, `tasks/todo.md`.

### Task 1: Exact split detection

- [ ] Add failing `NoteSplitTests` for H1/H2/H3 precedence, heading/date fallback, every `NoteOutline.dateKey` form, frozen yearless dates, code exclusions, preamble, stable ids, first-visible lines, CRLF/Unicode/trailing bytes, ordinary title caps and word counts.
- [ ] Run `cd apple && xcodegen generate`, then `xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build test -only-testing:ECPadTests/NoteSplitTests` and confirm missing-type failures.
- [ ] Implement `NoteSplitPlan.make(data:now:calendar:)`, returning immutable byte ranges and preview metadata; reuse `NoteOutline`/`MarkdownText` rather than adding date regexes.
- [ ] Regenerate with XcodeGen so the newly created production file enters the project.
- [ ] Re-run the focused test and make it green without file I/O.
- [ ] Run XcodeGen, both platform builds and the full macOS suite with zero Swift warnings.

### Task 2: Verified split storage and project replacement

- [ ] Add failing temporary-library tests for exact bytes, normal slug/dedupe, local-noon creation/modification dates, readback verification, stale-source checks, same-folder output, project entry replacement, injected failure rollback and source Trash timing.
- [ ] Add failing pure `ProjectFile` tests proving one source entry becomes N entries in place with its section/detail/tags and no old target.
- [ ] Regenerate with XcodeGen and run both focused suites to confirm the new assertions fail for missing behavior.
- [ ] Implement minimal `LibraryStore` exact-data create/verify/date/delete primitives and `ProjectFile.replacingEntry`.
- [ ] Implement one serialized `NoteSplitTransaction` prepare/finalize/rollback protocol: prepare snapshots source/project bytes and planned names; finalize checks source, writes/verifies notes+attributes, writes/verifies projects, records own/project writes, checks the source bytes a second time immediately before Trash, aborts on change, then trashes the source and returns one record; rollback restores source/project/bookkeeping before deleting unchanged generated files.
- [ ] Regenerate with XcodeGen so every new production file enters the project.
- [ ] Re-run `NoteSplitTests` and `ProjectFileTests` to green.
- [ ] Run XcodeGen, both platform builds and the full macOS suite with zero Swift warnings before moving to the next production task.

### Task 3: Model flow and one-step undo

- [ ] Add failing `NoteModelTests` for preview purity, save-before-preview, success refresh, all-project membership, normal connection/ledger Trash behavior, own/project-write watcher suppression, one undo restoring the master, unchanged outputs removed, and surfaced partial-undo errors.
- [ ] Add explicit failures for source/project conflicts during finalize/rollback, generated attribute-only edits, restored-name collisions, edited generated bytes, and unavailable original bookkeeping/project restoration; each must preserve copies and report partial undo.
- [ ] Regenerate with XcodeGen and run focused tests to observe those failures.
- [ ] Add `AppModel.splitPreview`, `prepareSplit`, `confirmSplit`, and transaction undo registration; dispatch blocking store work off-main and return model changes on main.
- [ ] Have `AppModel` enter the serialized transaction once, route source Trash through the same remap/suspend/history/image paths used by `trash(_:)` without an intermediate refresh, record inverse bookkeeping, record `ownWrites`/`projectWrites`, then perform exactly one success refresh.
- [ ] Run focused model tests to green, then run all `NoteSplitTests`.
- [ ] Run XcodeGen, both platform builds and the full macOS suite with zero Swift warnings.

### Task 4: Split preview UI

- [ ] Add failing view/snapshot assertions for required rows, checkboxes, preamble, count-changing `Split into N Notes`, Cancel, and no action for Trash/unavailable/unsplittable notes.
- [ ] Regenerate with XcodeGen and run the focused view tests to confirm failure.
- [ ] Implement `NoteSplitView` as small concrete view/row structs using only Theme tokens.
- [ ] Add “Split into Notes…” to `NoteRowMenu` and `NoteMoreMenu`; present the shared sheet from existing shell/content state on Mac and iOS.
- [ ] Regenerate with XcodeGen so the new view enters the project before the green run/snapshots.
- [ ] Render Mac light/dark offscreen snapshots and iPhone light/dark Simulator snapshots into `apple/build/snapshots/`; inspect each PNG.
- [ ] Run XcodeGen, both platform builds and the full macOS suite with zero Swift warnings.

### Task 5: Pure Read All document and preferences

- [ ] Add failing `ProjectReadAllTests` for note/meeting/voice inclusion, link/file/missing/trash/passage/generated exclusion, de-duplication, `WrittenDate.noteDay` precedence (including a meeting whose `ProjectItem.date` disagrees), deterministic ties, newest/oldest order, month groups, isolation across libraries and projects, cached-text live rebuild, and no disk writes.
- [ ] Add the 100 notes × 2,000 words benchmark and confirm the initial failing/missing implementation state.
- [ ] Regenerate with XcodeGen and run focused tests to confirm failure.
- [ ] Implement `ProjectReadAllDocument` and a small preference wrapper keyed by library identity + project folder.
- [ ] Regenerate with XcodeGen so the new model enters the project before the green run.
- [ ] Run focused tests and keep construction/open-model work below 500 ms.
- [ ] Run XcodeGen, both platform builds and the full macOS suite with zero Swift warnings.

### Task 6: Read All project UI and interactions

- [ ] Add failing project-page tests for master-card order/count and detail routing plus interaction tests for month jump, ordinary heading open, Mac Command-open-beside, and iOS long-press menu; add a responsive assertion/snapshot proving month chips wrap onto lines instead of clipping or horizontally scrolling.
- [ ] Add failing `ReadOnlyMarkdownView` tests for normal highlighter output, non-editability, no nested scrolling, intrinsic height updates, lazy creation/reuse, and only initially visible sections laid out.
- [ ] Regenerate with XcodeGen and run focused tests to confirm failure.
- [ ] Implement the third `All Notes · N, by date` card below the existing two and route it through `DetailColumn` without creating a `SheetMeta` or file.
- [ ] Implement `ReadOnlyMarkdownView` as a non-scrolling, self-sizing `NSTextView`/`UITextView` backed by `MarkdownTextStorage` and the normal highlighter/layout manager, with no editor controller, selection, undo, autosave or nested scroll view.
- [ ] Implement a stack-safe `ProjectReadAllView` with sort toggle, month jump targets in a horizontally wrapping `FlowLayout`, `LazyVStack`, dividers, headings and lazily instantiated `ReadOnlyMarkdownView` sections using cached text.
- [ ] Regenerate with XcodeGen so both new production views enter the project before green tests/snapshots.
- [ ] Verify an edited cached sheet rebuilds the visible document and neither search nor Claude corpora gain a synthetic note.
- [ ] Render and inspect Mac/iPhone light/dark Read All snapshots with realistic therapy entries.
- [ ] Extend the 100 × 2,000-word benchmark through initial `ProjectReadAllView` hosting/layout and confirm open remains below 500 ms with only visible lazy sections instantiated.
- [ ] Run XcodeGen, both platform builds and the full macOS suite with zero Swift warnings.

### Task 7: Documentation and gates

- [ ] Update the Apple section of `DESIGN.md` while keeping it at or below 180 lines; finish checklist/review in `tasks/todo.md` with snapshot paths and measured timing.
- [ ] Run a final `cd apple && xcodegen generate`.
- [ ] Re-run the macOS build, named iPhone 17 Pro Max Simulator build, all focused tests, and full macOS `xcodebuild test`; inspect output for zero Swift compiler warnings.
- [ ] Review `git diff --check`, `git status --short`, and the complete diff; ensure no generated build output or private note data is staged.
- [ ] Commit the single improvement as `feat(apple): split notes and read projects by date` with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; do not push.
