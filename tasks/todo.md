## 2026-11-30: Mac UI/UX clarity and hierarchy pass

- [x] Fix `SecondaryAction` tint leak (`ThemeGlass.swift`) so secondary capsules (`Analyze`, `Synthesize`, `Debate`) stay calm translucent monochrome instead of inheriting white accent tint; calm `Write It Up` and clarify `ClaudeReadingView` placeholder/Send states.
- [x] Right-size the Mac Claude inspector pane (`MacShell.swift`, `Theme.swift`, `AppModel.swift`): compact resizable width (`320 pt` default, `280...480 pt`) for `.reading` and `.margins` so the editor keeps reading width, while keeping 50/50 split for full two-document modes (`.draft`, `.debate`, `.beside`, `.analysis`, `.live`, `.history`, `.markup`).
- [x] Unify `ProjectColumn` (`ProjectMasterDocCards.swift`, `ProjectColumn.swift`, `ProjectArtifacts.swift`, `ProjectChipViews.swift`): match `Docs` container to translucent glass, add bottom scroll fade + spacing above `ProjectBoxView`, soften small card tag pills, and wrap artifact card tags with `FlowLayout`.
- [x] Fix polish bugs: align sidebar `projectItemCount` with `projectListedItems`, align `ClaudeCodeNoteHeader` with the Mac title bar controls when sidebar is shown, and add a subtle bottom fade above `StatusBar` in `NotePane`.
- [x] Add unit & offscreen snapshot tests (light & dark, glass & solid), visually inspect snapshots, verify `xcodegen generate`, macOS build, iOS Simulator build, and isolated macOS tests (leaving running EC Pad untouched) with zero warnings; update `DESIGN.md` (≤ 180 lines) and commit.

Review: tightened the Mac 4-pane UI/UX while keeping translucent Liquid Glass sidebars, true-black OLED editor, and monochrome Helvetica Neue intact. (1) **Button hierarchy (`ThemeGlass.swift`, `ClaudeReadingView.swift`):** `SecondaryCapsule` renders `.secondaryAction()` via untinted `ecGlass(.control)` (and a subtle `fieldBg` hairline capsule under Reduce Transparency) so secondary buttons (`Analyze`, `Synthesize`, `Debate`) no longer inherit `ContentView`'s white `.tint(theme.accent)` in dark mode; `Write It Up` in the idle Mac reading pane steps down to `.secondaryAction()`, the note composer reads `"Ask about this note…"` to distinguish it from `"Ask about <Project>…"`, and `Send` lights up in `textPrimary` when non-empty (matching `ProjectBox.swift`). (2) **Editor breathing room (`MacShell.swift`, `Theme.swift`, `AppModel.swift`):** `.reading` and `.margins` now use a compact, persisted, drag-resizable inspector width (`claudeInspectorWidth`: `320 pt` default, `280...480 pt`, `ClaudeInspectorResizer`), while two-document workflows (`.draft`, `.debate`, `.analysis`, `.live`, `.beside`, `.history`, `.markup`) keep the 50/50 split. (3) **Project column unity (`ProjectMasterDocCards.swift`, `ProjectColumn.swift`, `ProjectArtifacts.swift`, `ProjectChipViews.swift`):** `Docs` sits on clear glass inside `ProjectColumn` with clipped corners and `cardBorder` instead of punching a solid `#000` box into the glass sidebar; `ProjectColumn` masks its scroll edge above `ProjectBoxView` with `sidebarFooterFade` and top padding; `MutedChip(small: true)` uses `2 pt` vertical padding and a quieter `textPrimary.opacity(0.06)` wash; and `ProjectItemTagChips` wraps tags with `FlowLayout` so narrow columns never clip trailing chips. (4) **Polish bugs (`AppModel.swift`, `ClaudeCodeNoteHeader.swift`, `NotePane.swift`):** `projectItemCount` now counts `projectListedItems` so sidebar badges match the project header; `ClaudeCodeNoteHeader` aligns inline inside the Mac title-bar band level with `✦ Claude` and `…` when the sidebar is visible (with `NotePane` disabling `.ignoresSafeArea(.top)` on `MarkdownEditor` while a top header occupies that band); and `NotePane` overlays a non-interactive 16 pt bottom gradient above `StatusBar` so scrolled lines melt cleanly into the footer. Verified on top of `c3981078` (Build 194 + `0bc5de11` Print Project hang fix): `xcodegen generate`, macOS arm64 build (0 warnings), iPhone 17 Pro Max Simulator (`9E7FB995-F8C6-423F-BD38-987A2BB74357`) build (0 warnings), 12 isolated macOS suites (`MacUIClarityTests` 4/4, `GlassTests` 4/4, `ClaudePaneGlassTests` 1/1, `ClaudeCardTests` 9/9, `ClaudeVocabularyTests` 7/7, `ClaudeReadingTests` 14/14, `NoteDrawersTests` 4/4, `ProjectPageTests` 24/24, `ProjectItemsMemoTests` 3/3, `ProjectHighlightsTests` 7/7, `SidebarHIGSnapshotTests` 2/2, plus `ProjectPrintTests` 6/6), `DESIGN.md` at 179 lines, and visual inspection of `ui-clarity-window-{light,dark}.png`, `ui-clarity-buttons-glass-{light,dark}.png`, and `ui-clarity-docs-glass-dark.png`. Build 195 (`f2656571`, shipping Print Project hang fix `0bc5de11`, Send Feedback `c3981078`, and Mac UI/UX clarity `0d17af65`) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` (0 warnings on macOS & iOS, `codesign --verify --deep --strict` OK on both). Installed in place on Mac (`~/Applications/EC Pad.app`, backed up 193 to `~/Applications/EC Pad Backups.noindex/EC Pad 193.app`, verified `1.0 (195)`, 0 dataless iCloud files, 55 GiB free; old running build 193 PID `79778` declined AppleScript quit `-128` so it was not force-killed — quit & reopen launches 195) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (195)`). Nothing pushed; no owner notes touched.

## 2026-11-30: Document markup two-finger pinch-to-zoom and hold-jump fixes

- [x] Fix `PalmScrollGuard` & `PalmGuardRecognizer` (bound nudge rollback by time/distance, prune stale touches, never block or jump during two-finger pinch or sustained holds).
- [x] Replace `PaperAnnotatorView`'s non-zooming SwiftUI `ScrollView` with a native zooming `PaperDocumentView` (`UIScrollView` 1×–5× pinch-to-zoom, Pencil excluded from pan/pinch, `scrollRectToVisible` suppressed, exact `PaperDocumentLayout`, lazy `PaperPageHost` mounting with proper VC containment, PDF Search match overlay & scroll-to-match, multi-touch-safe `MarkupCaptureView`, and `PaperMarkupViewController` finger-hold/scrollsToTop cleanup).
- [x] Add pure unit tests (`PalmScrollGuard`, `PaperDocumentLayout`), iOS Simulator hosted tests (zoomed drawing/shapes, hold-without-jump, fold preservation, long documents), and real-touch Simulator XCUITests (two-finger pinch + press-and-hold).
- [x] Rebase onto `main` (build 192 + Print Project), verify `xcodegen generate`, macOS build, iOS Simulator build, macOS unit tests, and iOS Simulator tests with zero compiler warnings; update `DESIGN.md` (≤ 180 lines), merge to `main`, bump to `193`, and install signed Release on Mac & iPhone.

Review: fixed two-finger pinch-to-zoom and hold-jump bugs when marking up PDFs and pictures with Apple Pencil on iOS 27 (`PaperAnnotatorView`, `PalmScrollGuard`, `PalmGuardRecognizer`). Root causes: (1) `PaperAnnotatorView` wrapped pages in SwiftUI's non-zooming vertical `ScrollView { LazyVStack }`, whose pan recognizer also accepted Apple Pencil touches and whose lazy height re-estimation and UIKit `scrollRectToVisible` auto-scrolling could jump when holding or switching state; (2) `PaperPageCoordinator` never turned off `PaperMarkupViewController.directTouchAutomaticallyDraws` once Apple Pencil was seen and left each page's internal `scrollsToTop = true`; (3) `MarkupCaptureView` was single-touch and disabled scroll pan on the first finger without cancelling on a second finger; (4) `PalmGuardRecognizer.undoPalmScroll()` had no time/distance cap and never pruned ended touches, so holding a finger after scrolling or pressing flatter (`majorRadius >= 40`) could snap `contentOffset` all the way back to a stale `offsetAtFingerDown`, while hover/grace/palm checks could also block two-finger zooming. Fix: added pure `PaperDocumentLayout` and `PaperDocumentView` (`PaperDocumentViewController` + `PaperDocumentScrollView`: native 1×–5× `UIScrollView` pinch-to-zoom, `.pencil` excluded from pan and pinch, no-op `scrollRectToVisible`, lazy `PaperPageHost` mounting with child VC containment, integrated `PaperSearchHighlightView` and `scrollToPage` for PDF Search, cached `appliedZoom`, synchronous `MarkupPaperSession.onDisplayChange`, detaching `MarkupCaptureView` when non-capture tools are active, `directTouchAutomaticallyDraws = (policy == .anyInput)`, and multi-touch-cancelling `MarkupCaptureView`), and bounded `PalmGuardRecognizer` rollback (`≤ 0.25 s`, `≤ 48 pt`, never during zoom/2-finger pinch, with ended-touch pruning and pinch disabled only while Pencil is physically down). Verified: `xcodegen generate`, macOS arm64 + iPhone 17 Pro Max Simulator builds (0 warnings), isolated macOS suites (`MarkupEditorPageTests`, `MarkupPaperTests`, `PDFSearchAndHighlightTests`, `ProjectPrintTests`, plus all 8 markup/handwriting suites), iOS 27.2 Simulator hosted suites (`PhonePaperAnnotatorTests` 6/6, `PhoneMarkupAfterFirstMarkTests` 2/2, `PhoneMarkupLongDocumentTests` 2/2, `PhoneAllFilesTests` 2/2, `PhoneHandwritingTests` 6/6), real-touch XCUITest (`PhoneSmokeTests/testDocumentMarkUpPinchZoomsAndHoldDoesNotJump`), `DESIGN.md` at 179 lines, and visual inspection of zoomed 3× and unzoomed snapshots. Build 193 (`1d9e9054`, shipping Print Project `c576a199` and document markup pinch-zoom + hold-jump fixes `50a732ce`) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` (0 warnings on macOS & iOS, `codesign --verify --deep --strict` OK on both). Installed on Mac (`~/Applications/EC Pad.app`, backed up 192 to `~/Applications/EC Pad Backups.noindex/EC Pad 192.app`, verified `1.0 (193)`, alive after 10 s, 0 dataless iCloud files, 64 GiB free) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (193)`). Nothing pushed; no owner notes touched.

## 2026-11-30: Print all files in a project

- [x] Build `ProjectPrint` (`Model/ProjectPrint.swift`): collects a project's Docs (My Doc, AI Doc, Highlights) and live printable items in order (notes, Claude Code notes, meetings, voice transcripts, journal passages, PDFs with saved Pencil annotations via `MarkedPDF`, pictures via `MarkedPDF`/`PicturePDF`, and plain-text files), reports skipped/downloading items cleanly, and merges selected items off the main actor into one print-ready combined PDF with determinate progress and cancellation.
- [x] Build `ProjectPrintAppModel.swift` + `Views/ProjectPrintSheet.swift`: monochrome Helvetica Neue checklist sheet with every printable file pre-selected, Select All / Deselect All, skipped-item summary, determinate progress bar, **Print…** (via `NotePrintController`'s `NotePrinting` seam on macOS & iOS), and **Save PDF… / Share PDF…**; plus `printCurrentView()` so `⌘P` prints the open note, open PDF (with marks), or opens Print Project… on a project.
- [x] Wire **Print Project…** in `ProjectMoreMenu` (`ProjectChipViews.swift`), `SidebarProjectRow` (`SidebarView.swift`), `ContentView.swift`, and `AppCommands` (`ECPadApp.swift`).
- [x] Add unit & offscreen snapshot tests (`ProjectPrintTests`), visually inspect light & dark snapshots, verify `xcodegen generate`, macOS & iOS Simulator builds (0 warnings), and macOS tests; update `DESIGN.md` (≤ 180 lines), record Review, and commit.

Review: added **Print Project…** to print or export all printable files in a project as a single combined PDF. `ProjectPrint` (`apple/ECPad/Model/ProjectPrint.swift`) gathers the project's Docs (`My Doc`, `AI Doc`, `Highlights` — deduplicated against listed notes) plus live items in project order (notes, Claude Code notes, meetings, voice transcripts, journal passages, PDFs with saved Pencil annotations via `MarkedPDF`, pictures fitted onto paper via `MarkedPDF`/`PicturePDF`, and plain-text `.txt/.md/.csv/.json/.yaml/.xml/.log` files), requests download for dataless iCloud files (marking them `Downloading…`), skips unprintable items (web links, unsupported binaries like `.m4a`, empty/missing items) with a quiet summary, and combines selected items off the main actor with per-item cancellation and progress reporting (skipping corrupt/locked individual PDFs without aborting the rest). `ProjectPrintAppModel` (`apple/ECPad/Model/ProjectPrintAppModel.swift`) + `ProjectPrintSheet` (`apple/ECPad/Views/ProjectPrintSheet.swift`) present a monochrome Helvetica Neue checklist with all ready files pre-selected, Select All / Deselect All, determinate progress (`Preparing N of M…`), **Print…** (handed to `NotePrintController`'s `NotePrinting` seam with `autoRotate: true` on macOS for mixed portrait/landscape packets), and **Save PDF…** (Mac) / **Share PDF…** (iOS). Entry points: `ProjectMoreMenu` (`…`), `SidebarProjectRow` context menu, and `File › Print… (⌘P)` via `printCurrentView()` (prints an open PDF with saved marks, opens Print Project… when viewing a project overview, or prints the open note). Verified: `xcodegen generate`, macOS arm64 + iPhone 17 Pro Max Simulator (`9E7FB995-F8C6-423F-BD38-987A2BB74357`) builds (0 warnings), 5 macOS test suites (`ProjectPrintTests` 4/4, `NotePrintAppTests`, `NotePrintTests`, `NotePDFShareTests`, `ProjectShareTests`) all passing, `DESIGN.md` at 179 lines, and visual inspection of `project-print-sheet-light.png`, `project-print-sheet-dark.png`, and `project-print-sheet-preparing-light.png`. Nothing pushed; no owner notes touched.

## 2026-11-29: Search within PDFs and Apple Pencil PDF highlight extraction

- [x] Build `PDFSearchController` + `PDFSearchBar` (case/diacritic-insensitive match search, Previous/Next wrap-around, match count, `PDFView` match & active-match highlighting surviving `MarkedPDF` document swaps, keyboard shortcuts `⌘F` / `⌘G` / `⇧⌘G` / `Esc`, and `MarkupPagePictures` page-level search for annotators).
- [x] Wire PDF search across every PDF surface: `PDFPreview` (`DetailColumn` & `BesidePane` on macOS and iOS/iPadOS/Duo), `MacShell` / `TopCornerToolbar` Find buttons, `PaperAnnotatorView` (iOS 27), and `MacMarkupView` (macOS 27).
- [x] Fix & upgrade PDF highlight extraction: route `package.sourceFile` PDFs into `ProjectHighlights` (project `Highlights.md`, count, rail, AI Doc), improve `HighlightExtractor` stroke band tolerance + Vision OCR fallback for image/scanned PDFs, extract highlights on autosave pause & reconcile unread document highlights, and support opening PDF highlights on macOS & from Highlights links.
- [x] Add direct Apple Pencil highlighting on iOS `PDFPreview` (`PDFPencilHighlightGestureRecognizer` using `allowedTouchTypes = [.pencil]`, never `hitTest`), saving the marker stroke to the PDF's markup package (keeping `MarkedPDF` and Mark Up in sync) and immediately extracting to Highlights.
- [x] Add unit & offscreen snapshot tests (`PDFSearchAndHighlightTests`); visually inspect light & dark snapshots; run `xcodegen generate`, macOS build, iOS Simulator build, and macOS tests with zero warnings; update `DESIGN.md` (≤ 180 lines) and record Review.

Review: added in-PDF text search across every PDF surface and fixed + upgraded Apple Pencil PDF highlight extraction. Search (`Model/PDFSearch.swift`, `Views/PDFSearchBar.swift`): case- and diacritic-insensitive search with Previous/Next wrap-around, tabular match counter (`1 of N` / `No matches`), monochrome `PDFView` match highlighting that survives `MarkedPDF` document swaps, `⌘F`/`⌘G`/`⇧⌘G`/`Esc` shortcuts (via `SearchablePDFView` `performFindPanelAction:` on macOS and `UIKeyCommand` on iOS/iPadOS), and visible Find buttons across `PDFPreview` (`DetailColumn`, `BesidePane`), `MacShell`, `TopCornerToolbar`, `PaperAnnotatorView`, and `MacMarkupView` (off-main `MarkupPagePictures.search` + page jump + match highlight overlays). Apple Pencil PDF highlight extraction (`Model/PDFPencilHighlight.swift`, `Highlights.swift`, `ProjectHighlightsAppModel.swift`, `MarkupPaperSession.swift`): (1) added direct Apple Pencil highlighting right on iOS/iPadOS `PDFPreview` via `PDFPencilHighlightGestureRecognizer` (`allowedTouchTypes = [.pencil]`, never `hitTest`), persisting the `.marker` stroke into the PDF's markup package (preserving `.paper` shapes when schema 2) so `MarkedPDF` and Mark Up stay in sync and extracting immediately to Highlights; (2) fixed `ProjectHighlightsAppModel` to route `package.sourceFile` project PDFs (not just `savedPDF`) into the project's `Highlights.md`, count, rail, and AI Doc, and updated `MarkupController.importPDF`/`savePages` to update `packages` synchronously before async reload; (3) widened `HighlightExtractor.span` vertical band up to 65% of the highlighter half-width with single-line disambiguation so slightly off-center Pencil strokes reliably catch text without line bleed, and added on-device Vision OCR fallback for rasterized/scanned PDFs; (4) extracted highlighter strokes on autosave pause in `MarkupPaperSession`; (5) enabled opening PDF highlights on macOS and jumping straight to the page/quote from Highlights and `Highlights.md` links. Verified: `xcodegen generate`, macOS arm64 + iPhone 17 Pro Max Simulator (`9E7FB995-F8C6-423F-BD38-987A2BB74357`) builds (0 warnings), 10 macOS unit/snapshot suites (`PDFSearchAndHighlightTests`, `HighlightsTests`, `ProjectHighlightsTests`, `HighlightDestinationsTests`, `MarkupPaperTests`, `DocumentMarkupTests`, `PDFPreviewReloadTests`, `MarkedPDFPreviewTests`, `MacMarkupViewTests`, `AppShortcutTests`) all passing, `DESIGN.md` at 179 lines, and visual inspection of `pdf-search-bar-matched-light.png`, `pdf-search-bar-matched-dark.png`, `pdf-search-bar-empty-light.png`, and `pdf-search-bar-empty-dark.png`. Build 192 (`cac5ab5b`, shipping PDF search + Apple Pencil PDF highlight extraction `c173664e`) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` (0 warnings on macOS & iOS, `codesign --verify --deep --strict` OK on both). Installed on Mac (`~/Applications/EC Pad.app`, backed up 191 to `~/Applications/EC Pad Backups.noindex/EC Pad 191.app`, verified `1.0 (192)`, alive after 10 s, 0 dataless iCloud files, 71 GiB free) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (192)`). Nothing pushed; no owner notes touched.

## 2026-11-29: Project Debate Doc (dedicated Docs row beside My Doc, AI Doc, Highlights)

- [x] Add `ProjectMasterDocs.debatePath`, `ProjectItem.ItemType.debate`, `DebateEngine.projectMaterial` (AI Doc + My Doc + project highlights + items), and cross-platform `EditorController.onSelectionChange` (fixes iOS selection highlight bar updates).
- [x] Wire dedicated **Debate** row in `ProjectMasterDocCards`, `Debate` button in `SynthesisPreview` (AI Doc header), `ProjectRail` (`Row.debate`), `DetailColumn`, and `Views/ProjectDebateView.swift` (full-width centered `MarkdownEditor`, highlighting, Conclusion Doc, live iCloud sync).
- [x] Run `xcodegen generate`, macOS unit/snapshot tests (`DebateTests`, `ProjectRailTests`, `ProjectHighlightsTests`, `SessionAnalysisTests`), iOS Simulator build (0 warnings), visually inspect `project-debate-doc-dark.png` and `project-docs-highlights-filled-dark.png`, merge to `main`, bump to `191`, and install signed Release on Mac & iPhone.

Review: added a dedicated **Debate** doc to every project under **Docs** (`My Doc`, `AI Doc`, `Debate`, `Highlights`), in `ProjectRail`, and via a `Debate` link in `AI Doc`'s header (`SynthesisPreview`). Opening it (`ProjectDebateView`) gives Fable 5.2 vs. Google Neon the full centered 680 pt `MarkdownEditor` reading column (without getting overwritten when `AI Doc` regenerates). `DebateEngine.projectMaterial` assembles the project's `AI Doc`, `My Doc`, project highlights, and items; `DebateAppModel` routes project debates to `ProjectMasterDocs.debatePath(folder)` so transcripts, highlights, follow-up steering, and Conclusion Docs sync live across Mac and iPhone via `.ecpad/debates/`, with `Save as Project Note` saving `"Debate · <Project>"` or `"Conclusion · <Project>"` directly inside the project. Also fixed `EditorController.onSelectionChange` to be cross-platform (including iOS `textViewDidChangeSelection`) so the selection Highlight bar updates live on iPhone/iPad. Verified: `xcodegen generate`, macOS arm64 + iPhone 17 Pro Max Simulator builds (0 warnings), `DebateTests` (15/15), `ProjectHighlightsTests`, `ProjectRailTests`, and `SessionAnalysisTests` all passing, `DESIGN.md` at 179 lines, and visual inspection of `project-debate-doc-dark.png` and `project-docs-highlights-filled-dark.png`. Build 191 (`fe06df69`, shipping live iCloud sync `ad1a999d`, Debate typography/highlighting/Conclusion Doc `0bd91c62`, and Project Debate Doc `8e792666`) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` (0 warnings on macOS & iOS, `codesign --verify --deep --strict` OK on both). Installed on Mac (`~/Applications/EC Pad.app`, backed up 188 to `~/Applications/EC Pad Backups.noindex/EC Pad 188.app`, verified `1.0 (191)`, alive after 10 s, 0 dataless iCloud files, 78 GiB free) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (191)`). Nothing pushed; no owner notes touched.

## 2026-11-29: Debate readability, point highlighting, and Conclusion Doc

- [x] Add `DebateHighlight` (selection-to-highlight extraction, context-anchored range resolution, speaker/round attribution, synced via `DebateFile.highlights`), `DebateEngine.displayMarkdown` (rich H2/H3/rule Markdown for `MarkdownEditor`), and `DebateEngine.conclusionSystem` / `conclusionQuestion` (weighing `<highlighted-points>`).
- [x] Upgrade `DebateController` with `addHighlight`, `removeHighlight`, `generateConclusion`, and synced `highlights` / `conclusion` / `isGeneratingConclusion` across Mac & iPhone via `DebateStore`.
- [x] Upgrade `DebatePane` to render both Debate and Conclusion Doc in `MarkdownEditor` (using the writer's full editor typography, OLED dark calibration, optimal reading measure, and native `mdHighlightBg` highlight drawing), with right-click / edit-menu + visible **Highlight** / **Remove Highlight** controls, segmented `Debate | Conclusion` view once generated, and **Conclusion Doc** / **Keep as Note** / **Add to Note** actions.
- [x] Add unit & offscreen snapshot tests (light & dark typography, highlighted passage rendering, conclusion doc generation weighing highlights); merge to `main`, bump build, verify zero warnings on Mac & iOS Release builds, and install on Mac & iPhone.

Review: upgraded Debate's reading surface to EC Pad's native `MarkdownEditor` (`debateEditor` and `debateConclusionEditor`) so both the debate transcript and Conclusion Doc inherit full editor typography (font, size, 1.6 line height, OLED dark inks, dark optical tracking, heading ladder, and clean round dividers). Added `DebateHighlight` (selection right-click/edit menu, `⇧⌘H`, and a visible `Highlight` / `Remove Highlight` bar; read-only `EditorController` context menus now omit note-only Enhance/Ask/Comment items), painted in native `mdHighlightBg` and synced across devices via `.ecpad/debates/` (`DebateFile.highlights`). Added **Conclusion Doc** generation (`DebateEngine.conclusionSystem` / `conclusionQuestion`, weighing `<highlighted-points>`), streamed live and synced via `DebateFile.conclusion`, shown under a `Debate | Conclusion` segmented toggle with `Regenerate`, `Add to Note` (`## Conclusion (Debate)`, stripped by `SessionAnalysisEngine.removing`), and `Keep as Note` (`Conclusion · <title>`). Verified: `xcodegen generate`, 0 warnings, `DebateTests` (14/14) and `SessionAnalysisTests` (18/18) passing, `DESIGN.md` at 179 lines, and visual inspection of `debate-pane-highlighted-light.png`, `debate-pane-highlighted-dark.png`, `debate-pane-conclusion-light.png`, and `debate-pane-conclusion-dark.png`.

## 2026-11-29: Live iCloud sync for Debate (follow along across Mac & iPhone)

- [x] Add `DebateStore` (`<library>/.ecpad/debates/<sha256-32-hex>.json`, schema 1, coordinated atomic writes via `SharedLibraryFile`, dataless-safe reads, stamp-based change detection, move/remove across renames & Trash).
- [x] Upgrade `DebateController` with serialized off-main iCloud sync writes (at start, ~1.5 s streaming checkpoints, turn completions, finish/cancel/error/forget), remote-running state (`isRemoteWorking`, staleness guard at 90 s, `isDownloading`), and `loadSynced` / `reloadIfChangedElsewhere`.
- [x] Wire `CloudLibraryDownloads.isNoise` (skip full rescans for `.ecpad/debates/`), `AppModel.cloudMetadataDidUpdate` + `refresh` + `open` + `remapDebate`, and `DebatePane` live-follow status/polling while open.
- [x] Add sync, live-follow, staleness, rename, and deletion tests in `DebateTests` + offscreen snapshot of remote-running view; verify `xcodegen generate`, macOS & iOS builds (0 warnings), unit tests, merge to `main`, bump to `189`, and install signed Release on Mac and iPhone.

Review: added live cross-device iCloud sync for Debate via `<library>/.ecpad/debates/<sha256-32-hex>.json` (`Model/DebateStore.swift`, schema 1, coordinated writes via `SharedLibraryFile`, dataless-safe reads that request download without blocking, stamp-based remote change detection). `DebateController` writes checkpoints off the main actor serially (at start, every ~1.5 s while streaming, on every turn completion, and on finish/cancel/error/forget), follows renames/folder moves/Empty Trash, and exposes `isRemoteWorking` (with a 90 s staleness guard) and `isDownloading`. `CloudLibraryDownloads.isNoise` excludes `.ecpad/debates/` from triggering full library rescans while `AppModel.cloudMetadataDidUpdate` reloads the open note's debate immediately on remote updates and `DebatePane` polls the lightweight file stamp every 2 s while visibly open and idle. Verified: `xcodegen generate`, 0 warnings, `DebateTests` (13/13) and `CloudMetadataRescanTests` (3/3) passing, `DESIGN.md` at 179 lines, and visual inspection of `debate-pane-remote-light.png`.

## 2026-11-29: Debate — Fable 5.2 vs. Google Neon anchored on an open note

- [x] Add `claude-fable-5-2` (Fable 5.2) and `gemini-4-neon` (Gemini 4 Neon) to `AIKnownModel.all`, filter Gemini `thought: true` parts in `GeminiClient`, and expose dual-provider debate streaming through `AIRouter` / `LibraryAIController`.
- [x] Build `DebateEngine` (pure, tested 3-round structured protocol: parallel blind opening takes → sequential rebuttal → sequential crux + optional writer-steered follow-up rounds, prompt hygiene, Markdown rendering, and `## Debate (Fable 5.2 & Google Neon)` section insertion/exclusion) and `DebateController` (live `StreamPacer` streaming, parallel Round 1, cancellation, per-note `ConversationScope.noteDebate` device-local persistence & checkpointing, note move/rename tracking).
- [x] Build `DebatePane` (macOS Claude pane mode under “‹ Claude” and iOS/iPadOS `PhoneDebateView` full-screen cover) with clean editorial dialogue layout, speaker labels, optional scope & angle field, follow-up interjection bar, Add to Note (one undo step), and Keep as Note.
- [x] Add unit tests (`DebateTests`, `GeminiClientTests`, `AIModelRoutingTests`, `ConversationStoreTests`) and offscreen visual snapshots (light & dark), then verify `xcodegen generate`, macOS build, iOS Simulator build, and macOS tests with zero compiler warnings; update `DESIGN.md` (≤ 180 lines) and record Review.

Review: added **Debate** (`Fable 5.2` vs. `Google Neon`) anchored on any open note. Model & transport: added `claude-fable-5-2` (`$8/$40`) and `gemini-4-neon` to `AIKnownModel.all`, updated `GeminiClient.interpretObject` to drop `thought: true` reasoning parts so Gemini 4 Neon's internal thoughts never leak into visible text, and wired dual-provider `AIRouter.cachedStream` in `LibraryAIController.debateClient(for:)`. Engine & orchestration (`Model/DebateEngine.swift`, `Model/DebateController.swift`, `Model/DebateAppModel.swift`): structured 3-round debate protocol—Round 1 blind parallel opening takes, Round 2 sequential rebuttal (Fable 5.2 → Google Neon), Round 3 naming the crux—plus optional writer-steered follow-up rounds (`Another Round`, capped at 8 rounds), anti-sycophancy prompt rules, untrusted-data framing, live `StreamPacer` streaming, mid-debate error resilience (preserving completed turns), per-note device-local `ConversationStore` persistence (`ConversationScope.noteDebate`, follows moves/renames), and `SessionAnalysisEngine.Kind.debate` so `## Debate (Fable 5.2 & Google Neon)` inserts/replaces in one undo step and is stripped from future AI readings. UI (`Views/DebatePane.swift`, `ClaudePane.swift`, `ClaudeReadingView.swift`): `Debate` sits beside `Analyze` and `Synthesize` in the Claude pane home (Mac: under `‹ Claude`; iOS/iPadOS: full-screen `PhoneDebateView`), presenting an editorial transcript with distinct speaker rules and shapes (`circle.fill` + `marginNoteFg` for Fable 5.2, `diamond.fill` + `mdQuoteRule` for Google Neon), explicit missing-key messages naming Anthropic and/or Google with Settings links, `Steer the next round` + `Another Round`, `Keep as Note`, and `Add to Note`. Verified: `xcodegen generate`, macOS arm64 build (0 warnings), iPhone 17 Pro Max Simulator build (`id=9E7FB995-F8C6-423F-BD38-987A2BB74357`, 0 warnings), isolated macOS unit/snapshot suites (`DebateTests` 10/10, `GeminiClientTests` 4/4, `AIModelRoutingTests` 8/8, `SessionAnalysisTests` 18/18, `ClaudeVocabularyTests` 7/7, `ClaudePaneGlassTests` 1/1, `AIPromptsTests` 6/6, `AIClientStreamTests` 12/12, `ConversationStoreTests` 7/7, `ConversationScopeTests` 2/2, plus `NoteAnalysisTests`, `SynthesisTests`, `ClaudeReadingTests`, `ClaudeWorkSurvivesTests` — all 0 failures), `DESIGN.md` at 179 lines, and visual inspection of `debate-pane-empty-light.png`, `debate-pane-finished-light.png`, `debate-pane-finished-dark.png`, and `claude-home-light.png`. Build 188 (`15c98405`, merged from `feat/ai-debate` `b8f98f51`) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` (0 warnings on macOS & iOS) and installed on Mac (`~/Applications/EC Pad.app`, backed up 187 to `~/Applications/EC Pad Backups.noindex/EC Pad 187.app`, verified `1.0 (188)`, `codesign --verify --deep --strict`, alive after 10 s, 0 dataless iCloud files, 79 GiB free) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (188)`). Live Anthropic + Google API execution awaits opening a note and running Debate with both Keychain keys. Nothing pushed; no owner notes touched.

## 2026-11-28: Typography craft pass

- [x] Phase 1 — Editor micro-typography & dark mode calibration: heading scale (`1.62 / 1.30 / 1.12 / 1.0`), per-font display `.tracking`, `.pushOut` line-break strategy, soft link `.underlineColor`, rounded x-height–matched inline code pills with `.ligature: 0`, trimmed rounded blockquote bars, and OLED halation-calibrated dark inks.
- [x] Phase 2 — UI hierarchy & readability: replace Helvetica Neue `.semibold` collapse with `.medium` on card titles/section headers/Insights cards, add display tracking on large SwiftUI titles, and improve iPhone card preview legibility and Insights prose leading.
- [x] Phase 3 — Tables, lists, Print/PDF & EPUB reader: tabular figures (`tnum`) in tables and ordered lists, refined table scale/leading/horizontal-only rules, differentiated nested list bullets and wide-number gutters, widow/orphan-aware print pagination, and WebKit `hanging-punctuation` / `text-wrap: pretty` in the book reader.
- [x] Phase 4 — Writing typography system: font-width–compensated measure, Markdown-safe Smart Punctuation (toggleable in Settings › Writing › Text), and curated built-in editorial fonts (Seravek, Athelas, Baskerville).
- [x] Phase 5 — Bundled SIL OFL editorial fonts (**iA Writer Quattro** + **Newsreader** in `Resources/Fonts`, `ATSApplicationFontsPath`/`UIAppFonts` + process registration, OFL 1.1 notices in `Acknowledgements.txt`) and wide-pane outdented **optical margins** (toggleable in Settings › Writing › Text; hanging bullets, checkboxes, fold chevrons, and plain blockquote rules with level-0 ordered numbers flush on the spine when clear left margin ≥ `opticalMarginThreshold`, safely indented on compact/narrow panes, ExcerptBoxes, result panes, Print, and Markup).
- [x] Verify with `xcodegen generate`, macOS build, iOS Simulator build, full macOS test suite (zero warnings), offscreen visual snapshot inspection (light & dark), and `DESIGN.md` update (≤ 180 lines).

Review: upgraded typography across the editor, UI chrome, tables, lists, Print/PDF, and EPUB reader while keeping plain `.md` files, zero caret-line reflow, monochrome tokens, and Helvetica Neue default intact. Editor (`Theme.swift`, `MarkdownHighlighter.swift`, `MarkdownLayoutManager.swift`): refined heading ladder (`1.62 / 1.30 / 1.12 / 1.0`) with negative display `.tracking` on named families (leaving SF Pro / New York native optical tracking untouched), `.pushOut` line-break strategy on headings and prose, `.ligature: 1` prose / `0` code, x-height–matched rounded inline code pills (`.mdInlineCode`), softened link `.underlineColor`, trimmed rounded `2.5 pt` blockquote rules measured against body ascender–descender span, differentiated nested bullet shapes (`•` / `◦` / `▪`), tabular digits (`tnum`) with auto-widening gutters on ordered lists, and OLED-calibrated dark inks (`#E4E4E4` body / `#F2F2F2` emphasis on `#000000`). UI chrome (`NoteCard.swift`, `InsightsPage.swift`, `HighlightsPage.swift`): replaced Helvetica Neue `.semibold`→`Bold` collapse with `.medium` on cards/section headers, added `-0.45` tracking on 26 pt page titles, stepped iPhone card titles/previews to `16 pt Medium` / `13 pt` with `+2 pt` line spacing, and added `3 pt` leading to Insights body prose. Tables, Print & Books (`EditorTables.swift`, `ProjectSynthesisView.swift`, `NotePrint.swift`, `BookReaderScript.swift`): `0.90 em` / `1.38` leading cells with OpenType tabular digits and horizontal-only rules (`1 pt` header, `0.5 pt` body), widow/orphan-aware PDF pagination, and WebKit `hanging-punctuation: first last allow-end` + `text-wrap: pretty` + `tabular-nums` in EPUB books. Writing system (`TypographyPreferences.swift`, `SmartPunctuation.swift`, `EditorController.swift`, `TextSettings.swift`): font-width–compensated measure (preserving column budgets for Project Rail and margin notes at 27 pt), curated built-in Seravek / Athelas / Baskerville fonts, bundled SIL OFL **iA Writer Quattro** and **Newsreader** (`Resources/Fonts`, `ATSApplicationFontsPath`/`UIAppFonts` + process registration, OFL 1.1 notices in `Acknowledgements.txt`), toggleable wide-pane **optical margins** (hanging level-0 bullets, checkboxes, fold chevrons, and plain blockquote rules left of the prose spine with level-0 ordered numbers flush on the spine when clear left margin ≥ `opticalMarginThreshold`, staying indented on compact/narrow panes, ExcerptBoxes, result panes, Print, and Markup), and Markdown-safe Smart Punctuation with single-Backspace revert and a Settings › Writing › Text toggle. Verified: `xcodegen generate`, macOS arm64 build (0 warnings), iPhone 17 Pro Max Simulator build (`9E7FB995-F8C6-423F-BD38-987A2BB74357`, 0 warnings), full macOS suite (2,342 executed, 7 skipped, 0 failures), `DESIGN.md` at 179 lines, and visual inspection of `editor-light.png`, `editor-dark.png`, `editor-quattro-light.png`, `editor-newsreader-dark.png`, `highlight-look-stored-light.png`, `highlight-look-stored-dark.png`, `analysis-pane-project-light.png`, `editor-table-light.png`, `editor-text-preferences-light.png`, `window-table-rail-light.png`, `share-pdf-research-p1.png`, `phone-home-light.png`, and `insights-page-light.png`. Build 186 (`b4bf2c7e`) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` and installed on Mac (`~/Applications/EC Pad.app`, backed up 184 to `~/Applications/EC Pad Backups.noindex/`, verified `1.0 (186)`, `codesign --verify --deep --strict`, alive after 10 s, 0 dataless iCloud files, 81 GiB free) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (186)`). Nothing pushed; no owner notes touched.

## 2026-11-28: Share PDF for research notes and other notes

- [x] Add `NotePDFShare` (off-main PDF export reusing `NotePrint.pdf`, clean `"EC Pad"` creator, unique temp file writer with stale cleanup, macOS `NSSharingServicePicker` with `Save PDF…`, iOS `ShareSheet`, and `AppModel` targets for ordinary notes, Claude Code research notes, Project Highlights pages, and AI Docs — open or closed, with saved ink).
- [x] Wire **Share PDF…** across every note & research surface: Note `…` › Share (Mac & iOS), list/Home row menus, File › Share PDF… (`⇧⌘P`), Project artifact cards (notes & Claude Code notes), Project Docs rows (My Doc, AI Doc, Highlights), and the open AI Doc header/toolbar (Mac & iOS).
- [x] Add focused unit and offscreen PDF snapshot tests (`NotePDFShareTests`), update menu policy expectations (`NotePrintAppTests`, `NoteSplitTests`), and visually inspect rendered research-note PDF snapshots.
- [x] Run `xcodegen generate`, macOS build, iOS Simulator build, and macOS test suite with zero compiler warnings; update `DESIGN.md` (≤ 180 lines) and record Review.

Review: added **Share PDF…** across every note and research-note surface in EC Pad (`Model/NotePDFShare.swift`). Ordinary notes, Claude Code research notes (with tables and relative chart images), project Highlights pages, and project AI Docs (with legacy guillemets normalized) all render off the main actor via `NotePrint.pdf` onto clean white regional Letter/A4 paper with `Creator: "EC Pad"` (never tagged as an annotated markup copy), saved handwriting and markup ink included, and written to a unique temporary folder with stale-folder pruning so AirDrop/Mail/Messages never race. Non-open notes and research cards share directly without switching the active editor. On macOS, `SystemNotePDFSharer` opens `NSSharingServicePicker` anchored cleanly to the cursor/bar and appends a `Save PDF…` service (`NSSavePanel`); on iOS it hands the file to `ShareSheet` (`UIActivityViewController`). Entry points: Note `…` › Share › Share PDF… (first in Share, Mac & iOS, plus every list/Home row menu), File › Share PDF… (`⇧⌘P`, Mac + iPad/iPhone keyboards), Project artifact card menus & VoiceOver actions (notes and Claude Code research notes), Project Docs rows (My Doc, AI Doc, Highlights), and the open AI Doc header (Mac) / top-right `SharePDFBarButton` (iOS). While testing research notes with tables, caught and fixed a real `HiddenGlyphs` bug: notes with pipe tables previously skipped `HiddenGlyphs`, leaving invisible `# ` and `**` characters in the PDF text layer; `HiddenGlyphs` now handles table source glyphs while preserving `.controlCharacter` newlines so copy/paste from PDFs with tables is clean and table pagination matches the editor. Verified: `xcodegen generate`, macOS arm64 build, iPhone 17 Pro Max iOS Simulator build (`id=9E7FB995-F8C6-423F-BD38-987A2BB74357`), and the full macOS suite (2,321 executed, 7 skipped, 0 failures) with zero compiler warnings. Snapshots visually inspected: `apple/build/snapshots/share-pdf-research-p1.png`, `apple/build/snapshots/share-pdf-research-p2.png`, `apple/build/snapshots/print-typical.png`, `apple/build/snapshots/shortcuts-light.png`. Build 184 (`c3a51568`, including 183's Open in Claude Code pasteboard fix) built as signed Release from `/Users/eddie/Code/.worktrees/ec-pad-release` and installed on Mac (`~/Applications/EC Pad.app`, verified `1.0 (184)`, `codesign --verify --deep --strict`, alive after 10 s, 0 dataless iCloud files, 85 GiB free) and iPhone (`EC PRO`, `00008160-001544692270000A`, verified `1.0 (184)`). Nothing pushed; no owner notes touched.

## 2026-11-01: Keep new-note typing after the hidden title marker

- [x] Reproduce the visible trailing hashtag in an offscreen editor and identify the caret transition.
- [x] Add a failing regression and fix the underlying selection path without caret-line reveal.
- [x] Verify offscreen title rendering, XcodeGen, Mac/iPhone Simulator builds and the full Mac suite with zero compiler warnings.
- [x] Package signed build 118 without restarting the owner's session.
- [x] Commit and push the verified fix.

Review: when a note loaded before SwiftUI created its native editor, `load` had no view on which to place the caret. Later attachment left the caret at 0; typing `ad` produced `ad# ` exactly as reported. `EditorController.resetSelectionToStart` now applies the same hidden-markup-aware start during both load and attachment, on Mac and iOS, and treats it as loading so iOS does not step over the first visible letter. It changes selection/typing state only; no caret-line reveal or note migration. The regression failed with five assertions before the fix and now passes in both creation orders. Extra coverage pins typing before an existing title and offscreen light/dark renders (`apple/build/snapshots/new-note-title-light.png`, `new-note-title-dark.png`), both inspected. XcodeGen, macOS and the prescribed iPhone 17 Pro Max Simulator build passed with zero compiler warnings; 51 focused Mac checks, all 1,361 Mac tests and all seven native iPhone typing tests passed. Evidence is under `/tmp/ec-pad-new-note-heading-20261101/`. A newly created isolated Simulator stalled in first-boot/display startup; its attempts were interrupted and that task-owned device removed. An overlapping retry hit Xcode's build lock; verification was then serialized, and the existing standard test Simulator passed all seven tests. No product approach was reverted and no owner notes were read or changed. Signed development build 118 is packaged at `apple/build/releases/EC Pad-118-mac.zip`, signature and ZIP integrity verified; it includes the prior Granola-folder feature. Build 116 remains running; no owner-app restart was performed. Committed as `8603d9a` and verified on GitHub `main`. Next three: finish async autosave, complete phone-shell polish, then improve caret/scroll comfort above the keyboard.

## 2026-11-01: Link a Granola folder to any project

- [x] Inspect the existing importer and define a reviewed design for a persistent folder connection.
- [x] Add shared index settings and regression tests for history, backfill, arrivals, deduplication, removals and cancellation.
- [x] Add the native folder picker, connection status and sync/change/unlink actions.
- [x] Verify offscreen views, XcodeGen, Mac/iPhone Simulator builds and full Mac tests with zero compiler warnings.
- [x] Package signed build 117 and prepare the reviewed source for merge/push; preserve the owner's running 116 session until restart is authorized.
- [x] Merge and push the verified source, then record the remote commit.

Review: project + now offers Link Granola Folder… with a searchable native picker; source status and Sync Now/Change/Unlink are shared by Mac, iPhone and iPad. Complete folder pagination includes old notes and children, then normal 15-minute sync opportunities add arrivals. Existing imported notes retain their bytes, labels, sections and tags. Handled IDs and fallback removed paths preserve explicit removals across devices and moves; disabling overrides legacy Therapy catch-up. Backfills share the ordinary sync write lease; shared identities win stale paths, pending first imports remain retryable, and unlink/change/library-switch/project-Trash races reject stale writes. Connection-history/status writes now reuse the card catalog while real item facts and scope membership still invalidate it, preserving the original performance budgets. Review approved. Red tests reproduced move/removal/pending-import and transparent-picker defects before their fixes; the initial full run also exposed a real card-cache rebuild and a timing-dependent kind fixture, both corrected (the fixture now holds its fake response until its pending assertion). The ranking benchmark passed its unchanged limit on recheck. Final checks: XcodeGen, macOS build, iPhone 17 Pro Max Simulator build, 52 focused checks and all 1,358 macOS tests passed, zero compiler warnings. Light/dark offscreen picker and status images were inspected under `apple/build/snapshots/project-granola-folder-*`; logs and results are under `/tmp/ec-pad-project-granola-20261101/`. A resource-heavy verification attempt was interrupted; the successful rerun used bounded build concurrency without changing project settings. Signed development build 117 is packaged at `apple/build/releases/EC Pad-117-mac.zip`, with signature and ZIP integrity verified. All library writes were to temporary fixtures and Granola replies were mocked; no owner notes or live API key were read. No abandoned product approach remains. Build 116 was installed and reopened under the owner's explicit approval (receipt `/tmp/ec-pad-install-116-20261101-160457.json`); its new session stays open until a 117 restart is approved. Commits: `714e643` reviewed plan, `65dd704` deterministic kind-test reply, and `2d20c86` folder connection feature. Fast-forwarded the identical tested tree to `main` and verified `2d20c8695b9afa4b00cfa2c84163fb80a76b5764` on GitHub. Next three: finish async autosave, complete phone-shell polish, then improve caret/scroll comfort above the keyboard.

## 2026-11-01: Remove copied project files from the Mac cards

- [x] Trace why Remove from Project cannot remove files stored beside `project.md`: the scan includes them again.
- [x] Cover copied-file Delete, missing-file unlink and ordinary note unlink with regression tests; preserve Undo.
- [x] Share the correct removal button between the card's context menu and accessibility actions.
- [x] Run XcodeGen, macOS/iOS Simulator builds and the macOS tests with zero compiler warnings; prepare the corrected Mac build.

Review: copied-file cards now offer Delete through the existing Trash/Undo operation, matching the iPhone swipe; notes, links and missing files keep Remove from Project. The context menu and VoiceOver action share one button. Regression checks reproduced files reappearing under the old unlink policy, then passed with the fix; they cover listed and scan-discovered files, byte-exact Undo and preserving a linked note. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds passed with zero compiler warnings; all 1,324 macOS tests passed. Signed development build 116 is packaged at `apple/build/releases/EC Pad-116-mac.zip`; evidence is under `/tmp/ec-pad-project-removal-20261101/`, with the suite's offscreen snapshots under `apple/build/snapshots/`. The old policy was temporarily restored only to prove the regression, then the fix restored; no other approach was reverted. Only temporary libraries were modified; the owner's running build 115 remains open, so activation needs an authorized restart. Next three: finish async autosave, complete phone-shell polish, then improve caret and scroll comfort above the keyboard.

## 2026-11-01: Automatically link Granola therapy imports into Therapy

- [x] Reproduce the missing October 26 project entry in a temporary library.
- [x] Link live, ledger-backed `Granola/Therapy` imports into the existing Therapy project after scans; catch up old imports and skip duplicate links.
- [x] Verify additions preserve note bytes, hand-written project text, existing entries and chosen sections; ignore deleted and unrelated imports.
- [x] Add the October 26 link to the owner's iCloud project index only, using a coordinated write; never read or change the therapy note.
- [x] Run XcodeGen, macOS/iOS Simulator builds and the macOS suite with zero compiler warnings; review the focused fix.

Review: added one coordinated `Meetings` link for October 26 (Block) to the owner’s iCloud Therapy project index. The note was never opened or written; its size and modification time stayed unchanged. A repeat of the repair confirmed exactly one link and made no write. Project-index backup: `/tmp/ec-pad-therapy-linking-20261101/therapy-project-before-link-6071828A-AE2D-4732-86F7-5B1CB763D7B9.md`. The source now catches up and links future ledger-backed live therapy imports after refresh, preserves existing sections/labels/details, and uses Mac background-work policy while locked; missing, deleted, unrelated and ambiguous-project cases stay untouched. Regression tests failed before the fix and passed afterward. Review approved; XcodeGen, macOS and iOS Simulator builds passed with zero compiler warnings; focused checks 17/17, full macOS suite 1,322/1,322. Committed as `18fdaad` and verified on GitHub `main`. Signed development Mac build 115 is staged at `apple/build/releases/EC Pad-115-mac.zip`; the running installed Mac app was left on 113, so ongoing automatic behavior requires installing 115. Code/test evidence: `/tmp/ec-pad-therapy-linking-20261101/`. No visual UI changed; the full suite’s offscreen snapshots remain under `apple/build/snapshots/`. Next three: activate 115 on the Mac when the owner is ready, make generic meeting titles easier to recognize, and expose precise Granola HTTP failures instead of only their error kind.

## 2026-11-01: Merge Claude Code's latest phone fixes and ship build 114

- [x] Identify the latest committed Claude work (`fix/phone-typing`, through `b507a8d`); preserve unfinished worktrees and diagnostics.
- [x] Merge the eight phone-typing commits with the existing headings, swipe-to-indent and task-checkbox changes.
- [x] Regenerate Xcode project; macOS build, iPhone Simulator build and macOS tests, with zero compiler warnings.
- [x] Run the iPhone editor and UI suites on the Simulator; record any failures and their causes.
- [x] Correct stale full-suite assertions exposed by integration (Insights routing must include existing daily picks); rerun the gates.
- [x] Fix the reproduced Journal-from-project scope regression; the existing Drawer test fails before the fix.
- [x] Build signed Release 114 and install on EC PRO without touching its notes.
- [x] Push the verified history to a private GitHub repository and verify the remote commit.

Review: merged Claude’s eight committed phone-typing changes through `b507a8d` (`3662888`); corrected stale Insights expectations and offscreen/async test fixtures (`28172de`); fixed the existing Journal-from-project scope regression (`a0ab427`). The initial test-only wait for the journal did not help and was removed in favor of fixing the missing scope update. Final gates: XcodeGen, macOS and iOS Simulator builds, signed Release device build, 1,318 macOS tests passed, and 16 iPhone tests passed with four fixture-dependent skips; zero compiler warnings. Verified the signed app’s provisioning includes EC PRO, installed it, and confirmed `com.eddie.ecpad` 1.0 (114) through `devicectl`. Offscreen snapshots: `apple/build/snapshots/task-check-after.png`, `margins-light.png`, and `window-three-columns-light.png`; test results and build logs: `/tmp/ec-pad-integration-20261101/`. Unfinished autosave, phone-shell and typing-probe worktrees remain untouched. Next three improvements: finish async autosave, complete phone-shell/orientation polish, then improve caret and scroll comfort above the keyboard. Delivered to private `https://github.com/eddieinfinitemachine/ec-pad` on `main`; the initial full uploads timed out, so the original history was uploaded in nineteen fast-forward batches without rewriting commits. The remote release commit was verified as `86a615c`.

## 2026-10-19: Granola — stale connection after the iCloud move, project meetings on every device, API picker

- [x] Root-cause "Note sync stopped: LibraryError, code 0" (log + code; counts/booleans only)
- [x] Red test: iCloud-kind temp library whose connected note was trashed by another device (reproduces the exact log line)
- [x] Reconcile connections whose note left its path (follow a unique move, pause a trashed/missing one) before syncing
- [x] Log the operation and the error case by name, never note text
- [x] Project meeting links: match by web URL, log each failure kind, stop auto-retrying after three tries; Try Again + Copy Link in the card menu
- [x] One pending-meeting import for Mac and iPhone/iPad (synced Granola key); a pass after each library scan
- [x] Pending card: "Granola meeting" + date, key-aware subtitle
- [x] Scope addition: the Granola picker lists the account's meetings from the API (search, Load More, session cache, import by id)
- [x] macOS unit suite + full ECPadPhoneUITests; DESIGN.md, lessons
- [x] Coordinator follow-up: duplicate `Meetings/… 2.md` — same-id race in the serial meeting queue (stale entry captured before the wait); re-read after the wait + shared `.ecpad/meetings.json` id index across devices; the owner's duplicate is left for a manual merge

Review: the owner's Summary-style therapy connection pointed at a note moved to the iCloud library's `.trash` at 22:36:19 on 2026-10-18 by a path that never updated this Mac's device-side record (every Mac trash/split path remaps and suspends; most likely the iPhone, which shares this library only since the move). With 16 sessions already imported, `TherapyNotesSync.run` first reads the destination (`hasEmptyDestination` → `LibraryStore.read`), which threw `LibraryError.notFound("Sheet")` — NSError code 0 because Swift numbers payload cases first. Connections are now reconciled before each sync once disk and last scan agree; the log names `LibraryError.notFound`. Separately, project meeting links never resolved (share id ≠ API id, address-only titles, swallowed errors); the resolver now matches the web address and counts misses, and the same import runs on every device. The picker only showed the ledger's two synced meetings; it now pages the API. Open: whether Granola's `web_url` carries the `/t/` share id is unverified against the live API (no key access); if not, the owner's three links will read "Couldn't find this meeting in Granola" after three tries and the logs will say "N meetings compared"; picking the meeting from the new picker works regardless. The duplicate (`2026-10-18 Business pivot thoughts.md` / `… 2.md`, born 1.25 s apart on 2026-10-18 at 15:34, before the move) is one ledger entry whose legacy paths hold the plain file: the second of two queued requests ran on the stale pending entry. Its two `/t/` links resolved directly at `/notes/{id}`, so the API does accept share ids; the owner's three pending links fail that lookup for a reason the old code never logged (the new log says which). Not done: offering a split note's connection a new destination ("Send new sessions to <folder>" as dated notes) — the connection is paused with a status instead.

## 2026-10-18: Simplify Pencil markup revision and AI transport

- [x] 1–4. Unify request-based SSE streaming, use request/transport enums, and build markup schemas with the shared DSL
- [x] 5–7. Decode streamed JSON incrementally, append coalesced proposal deltas, cache redlines, and preserve stable arrival order
- [x] 8–10. Render/load final-size markup pages off-main, send one canonical paragraph prompt, and process at most three batches concurrently
- [x] 11. Centralize the markup feature model/effort policy in `AIRouter` for both read and revise
- [x] 12–13. Remove dead typed-comment write state and the cancel-policy enum while retaining old-package reads
- [x] Run XcodeGen, unsigned macOS build, generic iOS Simulator build, focused Markup/AI streaming/routing tests, and warning checks
- [x] Commit one numbered group at a time where the worktree index permits; never push

Review: request-based SSE now supplies retry/logging/cancellation/stop handling to text and vision streams; markup uses explicit transport and request-mode enums plus the shared strict schema DSL. Streaming revisions incrementally consume each object once, append deduplicated deltas, preserve stable ordinary/suggestion arrival order, and cache redlines. Final-size pages render off-main; revision files load and downscale one batch at a time with three batches maximum, one cached paragraph prompt, and batch-index result merging. `AIRouter` owns the Opus/extended-effort markup policy for read and revise. Dead typed-comment writes and cancel policy are gone while old `typedComments` still decode and surface. XcodeGen, unsigned macOS and generic iOS Simulator builds, and the macOS test-bundle build pass with no compiler warnings; 54 focused Markup/AI client/stream/routing tests pass directly, including the offscreen markup snapshots. The normal `xcodebuild test` runner remains blocked by the managed sandbox's `testmanagerd` and distributed-notification denial. Git could not create the worktree index lock outside the writable sandbox, so the changes remain uncommitted; nothing was pushed.

## 2026-10-18: Follow-up — keep removal visibility separate from snapshot reconciliation

- [x] Reproduce both ProjectPage regressions and pin the half-updated snapshot boundary
- [x] Restore same-folder-only snapshot upserts and keep rescans authoritative for moves
- [x] Hide pending app removals from every note-list/search/project-item builder
- [x] Clear pending removals after rescan, failure, and Undo without hiding failed rows
- [x] Extend NoteRemoval coverage without weakening the ProjectPage or phone removal assertions
- [x] Run XcodeGen, unsigned macOS and generic iOS Simulator builds, focused executable tests, and warning checks
- [ ] Commit one focused fix with the required trailer; never push (sandbox cannot create the worktree `index.lock`)

Review: `cca7d3f` published a Trash destination in `LibrarySnapshot` before connection/project remaps and the confirming rescan completed. That let callers observe a half-updated model and advance into restore/empty/rename operations against stale paths. `LibrarySnapshot` is again rescan-backed for moves; `AppModel.pendingRemovals` supplies immediate UI removal and is part of every relevant memo key. XcodeGen, unsigned macOS build/test compilation, generic iOS Simulator build, the pure snapshot/failure removal tests, and all `PhoneHomeTests` pass with no compiler warnings. Direct `xctest` cannot execute the coordinated file moves in the remaining removal/ProjectPage cases under this sandbox, so their signed run remains an orchestrator check.

## 2026-10-18: iOS note removal updates every list immediately

- [x] Reproduce the stale memoized-card row and identify the synchronous/asynchronous state boundary
- [x] Add red model regressions for note-card deletion, project removal/deletion, iCloud, and failure reporting
- [x] Update the successful file-operation path so the in-memory snapshot changes atomically with the move
- [x] Add a fixture-backed phone UI regression that deletes a card and proves it stays gone
- [x] Update DESIGN.md and document the root cause and review
- [x] Run XcodeGen, unsigned macOS and generic iOS Simulator builds, focused model/UI tests, and check warnings
- [x] Commit one focused fix with the required trailer; never push

### Review

- Root cause: `LibraryStore.trashSheet` completed synchronously, but `AppModel.perform` changed the
  observed snapshot only in a later full rescan. SwiftUI's destructive swipe therefore rendered
  the still-live memoized row again. Project Remove already updates `snapshot.projects` in place.
- A successful Trash/Restore now relocates the note metadata across `snapshot.sheets` / `trash`
  before returning to SwiftUI; that one observed mutation invalidates Home, search, folder, All,
  pinned/date, project and sidebar derivations. The confirming rescan, error alerts and Undo remain.
- The model regressions cover warmed caches, project Remove/Delete state, an iCloud-kind library,
  failure reporting and Undo. The phone UI test creates a fixture note, swipes Delete and checks it
  remains absent after two seconds.
- XcodeGen, unsigned macOS, generic iOS Simulator and both test-bundle builds pass with no Swift
  compiler warnings (the UI gate disables irrelevant App Intents metadata extraction). Fourteen
  focused pure/failure/list tests pass directly. This sandbox denies `NSFileCoordinator` and
  `testmanagerd`, so the coordinated model cases and Simulator UI test are compiled for the
  orchestrator but cannot execute here.

## 2026-10-18: Mac note drops and direct sidebar notes

- [x] Reproduce the build 87 note-provider/project-target mismatch with provider-to-handler tests
- [x] Give every note source one path-based provider and every project target one acceptance handler
- [x] Keep folder moves, Finder imports, multi-provider drops and hover treatment intact
- [x] Open Pinned/Last 7 Days sidebar notes directly with the list hidden on Mac and iPad
- [x] Restore the saved-width list for every ordinary sidebar destination without changing iPhone
- [x] Update DESIGN.md; run XcodeGen, macOS and generic iOS Simulator builds, test-bundle build and focused tests
- [x] Commit one focused fix with the required trailer; never push

### Review

- Every note list now vends the same explicit `NoteDragItem` provider, and one handler decodes it
  for sidebar project rows, the project Items surface/overview and the dashed drop zone. Folder
  targets use the same decoder; Finder URLs keep their import path; arrays preserve multi-note drops.
- Pinned and Last 7 Days rows now select the note itself and suppress only the list on Mac/iPad;
  the previous scope and 240–440 pt saved width remain, ordinary destinations restore them, and
  the iPhone retains its existing list/detail push.
- XcodeGen, unsigned macOS and generic iOS Simulator builds, the macOS test-bundle build,
  `diff --check` and the 179-line handbook cap pass with zero Swift compiler warnings. The shared
  provider round trip and three direct-sidebar navigation tests pass (four focused tests total).
  The provider-to-project mutation tests compile, but cannot execute here: Xcode's test runner
  cannot reach `testmanagerd`, while direct `xctest` cannot use `NSFileCoordinator` in this sandbox.

## 2026-10-18: iPad/iPhone Edit button replaces note ink

- [x] Add a shared Edit/Done toolbar control to iPad and iPhone note layouts
- [x] Drive its state from the editor's real first-responder callbacks and preserve the last caret
- [x] Remove the live-note Pencil overlay, squeeze/tools UI, Claude ink action and `.ecpad/ink` reads/writes without deleting existing files
- [x] Keep the separate PDF markup package, PencilKit annotator, scanner and review flow unchanged
- [x] Replace ink tests with Edit/Done, focus/resign, keyboard-dismissal and no-overlay coverage
- [x] Update DESIGN.md; run XcodeGen, macOS/iOS builds and focused editor + markup tests with zero Swift compiler warnings
- [x] Commit one focused improvement; never push

### Review

- iPad and iPhone now share an Edit button (`square.and.pencil`) that becomes Done while the
  editor is first responder. It restores the note's last editing caret, otherwise starts at the
  visible text's end; Done and a downward keyboard-dismissal swipe resign the editor.
- The live-note PencilKit overlay, Pencil tools/squeeze path, Claude ink adjustment and ink
  persistence code are removed. Existing `.ecpad/ink/` files are neither downloaded nor changed.
  The separate PDF print/scan/iPad annotation and review flow remains intact.
- XcodeGen, unsigned macOS and generic iOS Simulator builds, and both test-bundle builds passed
  with zero Swift compiler warnings. Sixteen focused Edit, PDF markup and cloud-download tests
  passed. The phone UI regression compiles, but CoreSimulatorService is unavailable in this
  sandbox, so it could not execute here.
- The regenerated iPad toolbar snapshot was visually inspected offscreen and shows Edit with no
  ink UI. Nothing was pushed.

## 2026-10-18: Polish and project overview visual follow-ups

- [x] Give each Polish question one fixed leading slot where the answered checkmark replaces its number
- [x] Align Claude's read callout to the questions' 680 pt measure and leading edge; regenerate and inspect light/dark snapshots
- [x] Show the AI Doc's first rendered blocks below the project master-doc cards, with More opening AI Doc and no section when empty
- [x] Add a failing overview regression for the AI Doc's first block, then make it pass and regenerate the project-page snapshot
- [x] Update DESIGN.md; run XcodeGen, unsigned macOS and generic iOS Simulator builds, and focused tests with zero compiler warnings
- [x] Attempt to commit each focused improvement; leave the changes uncommitted when the sandbox blocks the worktree index; never push

### Review

- Polish now uses one stable leading circle for either the question number or answered checkmark,
  and the read callout shares the questions' 680 pt measure. Both Mac appearance snapshots were
  regenerated and visually inspected offscreen.
- Project overviews now render the AI Doc's first four post-title Markdown blocks below the cards on
  Mac and iPhone, omit empty AI Docs, and provide More as the full-document route. The Mac and phone
  project-page snapshots were regenerated and inspected.
- XcodeGen, unsigned macOS and generic iOS Simulator builds, and the three focused tests passed with
  zero Swift compiler warnings. The requested simulator UUID is unavailable to Xcode in this sandbox,
  so its exact destination build could not run.
- `git add` could not create the worktree's index lock outside the writable sandbox, so all changes
  remain uncommitted. Nothing was pushed.

## 2026-10-18: Build 84 integration regressions

- [x] Derive the app-version expectation from the product Info.plist
- [x] Restore a resizable 560 × 420 Settings minimum and its snapshots
- [x] Host the Open Beside editor in its independent-save regression
- [x] Keep Claude-written project notes in Drafts while excluding them from synthesis
- [x] Keep Project Box additions immediately visible with the intended meeting-note shape
- [x] Update the cold-launch sidebar snapshot expectation to Home
- [x] Run the text-preference performance test alone, focused tests, XcodeGen, and unsigned Mac/iOS builds with zero Swift warnings

### Review

- Product fixes: Claude-ledger notes are partitioned back into Drafts and excluded from synthesis,
  while a writer-pasted `AI recap` stays in the synthesis with explicit AI framing. Adding a synced
  Granola meeting writes its Meetings row synchronously, then the existing materializer rewrites it
  to the cleaned meeting-note path under Conversations.
- Test fixes: version expectations come from the product Info.plist; Settings snapshots exercise the
  560 pt minimum rather than treating it as a fixed ideal; Open Beside hosts its text view; cold
  launch expects Home. The standalone typography performance test passed and remains unchanged.
- XcodeGen, unsigned macOS and generic iOS Simulator builds, and macOS build-for-testing passed with
  no Swift compiler warnings. Direct tests that do not coordinate library files passed; the normal
  focused runner is blocked before execution by this sandbox's `testmanagerd` restriction.


## 2026-10-18: Two master docs

- [x] Add My Doc as a real project note: create it on first project open, keep it out of folder/project item lists and counts, and retain search/index/editor behavior
- [x] Rename Synthesis to AI Doc across storage, history, reserved names, hand-offs and UI, with an idempotent counted migration
- [x] Put My Doc first in synthesis/export material and require the cited “For My Doc” comparison; parse its badge count
- [x] Add responsive My Doc and AI Doc cards above every project’s items on Mac and iPhone
- [x] Add paired document opening, heading-aware scroll sync and the unclashed ⌥⌘D toggle
- [x] Cover creation, visibility, migration, prompts, cards, counts, hand-offs, exports and shortcuts with focused tests
- [x] Update DESIGN.md; run XcodeGen, unsigned macOS, generic iOS and test-bundle builds; run focused direct tests; leave the resolved merge staged without committing

### Review

- `My Doc.md` is created once on project open and joins the ordinary note/search/AI corpus while the Projects tree, cards and counts exclude it; `AI Doc.md` and dated history migrate idempotently with counted logging.
- AI Doc now reads the writer's document first, compares later evidence against its edit date and closes with the cited `For My Doc` contract; export and generated `CLAUDE.md` name both owners and preserve My Doc → AI Doc → items order.
- The responsive cards, badge, paired Mac editors, heading-aware viewport mapping and ⌥⌘D toggle are covered by focused pure tests and inspected offscreen snapshots. The managed direct runner cannot execute `NSFileCoordinator` writes (Cocoa 512), so creation/migration/export integration cases remain compiled but require the normal Xcode test service outside this sandbox.
- Verified XcodeGen, unsigned macOS, generic iOS Simulator and macOS test-bundle builds. Nineteen merge-focused pure tests pass directly; integration cases compile but the direct runner cannot provide their file-coordination and SwiftData test services. Snapshots: `apple/build/snapshots/project-master-docs-dark.png`, `apple/build/snapshots/phone-project-master-docs-light.png`.
- The resolved merge is intentionally left uncommitted.
## 2026-10-18: Settings scrolling and Granola folder controls

- [x] Keep every Settings pane inside a resizable, screen-bounded window with a 560 × 420 minimum
- [x] Bound the Granola folder list and add search plus Select All / Select None for large collections
- [x] Disambiguate duplicate Granola folder names with quiet, stable metadata
- [x] Add focused helper regressions and verify them red then green
- [x] Run XcodeGen, unsigned macOS and generic iOS Simulator builds, and the macOS tests with zero compiler warnings
- [ ] Commit `fix(apple): Settings scroll, resize and a searchable Granola folder list` with the required trailers

### Review

- Settings panes now resize and scroll inside a screen-bounded window; Granola's large folder chooser has search, filtered bulk actions, a 320 pt scroller, and stable duplicate-name labels.
- The focused helper and offscreen snapshot suite passes (5 tests, 0 failures), and the unsigned macOS and generic iOS Simulator builds succeed with no compiler warnings. The full `xcodebuild test` test phase remains unavailable in the managed sandbox because Xcode cannot contact `testmanagerd` or post `IDETestProgressNotification`.
- The requested commit remains unmade because the sandbox cannot create the worktree's Git index lock.

## Claude Code sessions in projects (2026-10-18)

- [x] Parse generated Claude Code JSONL fixtures without exposing tool, thinking, system or command content
- [x] Remember one sandbox-safe sessions-folder bookmark and list/search recent sessions newest first
- [x] Link and auto-suggest sessions, write/refresh their readable project copies, and keep source identity in an Application Support ledger
- [x] Show Claude Code conversation cards and read-only detail, with Resume, Refresh and Unlink actions
- [x] Frame linked sessions correctly for project synthesis and add Settings access controls
- [x] Keep DESIGN.md at 180 lines or fewer; run XcodeGen, unsigned Mac and generic iOS builds, and focused tests
- [ ] Commit one focused improvement with the required trailers (managed sandbox cannot write the parent repository's worktree index)

### Review

- The Mac asks once for Claude Code's projects folder and stores a security-scoped bookmark. Session parsing is line-tolerant and keeps only user/assistant text; linked copies travel inside the project while source paths and ids stay in the library-keyed Application Support ledger.
- Project cards use the terminal glyph and Conversations kind, open the copied Markdown read-only on both platforms, and expose Resume, Refresh and confirmed Unlink actions on Mac. Cwd matches produce Suggested links, and changed sources refresh on library open and every five minutes while the project remains open.
- Synthesis explicitly treats `You` turns as the writer's thinking and Claude turns as AI material. Eight focused generated-fixture/round-trip/handoff/synthesis tests pass directly; the normal focused runner built but could not start tests because the managed sandbox blocks Xcode's test-manager notification service.
- Verified `xcodegen generate`, unsigned macOS build, generic iOS Simulator build and unsigned macOS build-for-testing. There are no compiler warnings; Xcode still reports its environment-level CoreSimulator, provisioning-profile and data-type warnings. No real Claude folder, writing library, Mac app, Simulator, desktop automation or session text logs were used.
- The required one-commit `git add`/commit attempt stopped before staging because the sandbox cannot create the parent repository's worktree `index.lock`; all changes remain in this worktree.

## Document history (2026-10-18)

- [x] Add a coordinated, atomic per-note history store with stable IDs, cadence, dedupe and retention
- [x] Snapshot ordinary saves, forced Claude edits/restores and external changes; remap and delete with notes
- [x] Add word-level change computation, restore as one undo step and Open as New Note
- [x] Add the Mac history side pane, iPhone history navigation, menus, shortcut and clickable Edited footer
- [x] Add focused tests for storage, cadence, retention, remaps, restore, copy/open and shortcut clashes
- [x] Update DESIGN.md and verify XcodeGen plus focused storage, retention, diff, shortcut and platform-view checks
- [ ] Complete unsigned macOS and generic iOS Simulator builds and the Xcode test run outside the managed macro-plugin sandbox

### Review

- Document history now lives in the library at `.ecpad/history`, keyed by a stable note ID. Ordinary saves coalesce into ten-minute edit sessions; Claude edits, restores and external changes force labeled snapshots. Identical content is deduplicated, while pinned or named versions survive tiered retention.
- Moving a note remaps its history path, Trash keeps history restorable with the note, and Empty Trash clears both. Restore replaces the document as one undoable edit; Open as New Note creates an Unfiled copy without Markdown metadata.
- macOS exposes the timeline in the existing writing-side slot; iPhone and iPad use native navigation. The File and note menus, clickable Edited footer and conflict-free ⌥⌘Y shortcut all reach the same history surface.
- Focused pure-model, filesystem-store, shortcut and Mac/iOS view typechecks pass with zero warnings, as do Swift parsing, `git diff --check`, XcodeGen and the 180-line DESIGN.md limit. The normal unsigned Apple build/test commands were attempted, but this managed sandbox prevents Swift's macro-plugin service from starting (`sandbox_apply: Operation not permitted`), before application compilation or tests. No app or Simulator was launched, and no snapshots were generated because the offscreen snapshot harness could not build under that restriction.
- Staging for the requested commit was attempted, but Git cannot create the parent repository's worktree `index.lock` from this sandbox; no files were staged and the complete change remains uncommitted in `notes/history`.

## 2026-10-18: Signed-gate library-root regressions

- [x] Keep an empty shared-journal migration from creating a visible Application Support stand-in inside a library
- [x] Make `openLibrary(_:persist: false)` retain the exact requested URL and clear any nested-library subpath for the session
- [x] Add focused regressions and verify them red then green
- [x] Run XcodeGen, both unsigned builds and focused direct tests with zero compiler warnings; hand the sandbox-blocked signed suite back to the orchestrator
- [ ] Commit `fix(apple): keep explicit library switches exact` (managed sandbox cannot write the worktree index in the parent repository)

### Review

- The extra `support` group came from the first empty shared-journal refresh: it wrote `.ecpad/settings.json` and also materialized the injected legacy Application Support mirror under the library. Empty/no-legacy migration now writes only hidden shared state, and a reopen accepts that valid empty state without rewriting it. Existing local preferences and real shared journal designations still get the compatibility mirror.
- The ten phone waits completed their away-library scans, but `standardizedFileURL` had added a trailing slash to the existing directory URL, so `model.libraryURL == away` never became true. `libraryURL` now preserves the caller's exact session identity while the store and security-scope roots remain standardized; the public switch continues to pass `subpath: nil`.
- Both focused regressions were observed failing with the fixes absent. The empty-migration test also failed on a review-added reopen/write-count assertion before the reconciliation fast path was added. Final direct tests pass for empty migration/reopen, non-empty shared migration compatibility and exact URL/subpath reset.
- Verified `xcodegen generate`, unsigned macOS build, generic iOS Simulator build and macOS build-for-testing. The normal full runner still exits before tests because this managed sandbox blocks Xcode's test-manager/file-coordination services; the original ProjectPage test advances past its former `support` assertion before hitting that known coordination restriction. No visual change or snapshot was needed.
- Independent review found and prompted fixes for repeated empty shared-state rewrites and non-empty downgrade compatibility; its final verdict has no remaining blockers. The commit command was attempted with the required trailer but Git could not create the parent repository's worktree `index.lock` from this sandbox, before staging any file.

## 2026-10-17: iPhone library root and shared state

Finding: the Mac opened `Writing/Imported`, while the iPhone opened its parent, `Writing`. That made the Mac library appear as one phone folder, hid its root-level projects, exposed EC Pad project artifacts as notes, and split Claude-written and journal state by device.

- [x] Detect a direct nested library after scanning and offer an explicit one-tap re-root backed by a bookmark-relative subpath
- [x] Exclude EC Pad project artifacts and history folders from notes, search and AI at any depth
- [x] Share the Claude-written ledger and journal designation through the library's `.ecpad` folder, with migration and remapping
- [x] Use plain curly quotes in prompts and normalize legacy guillemets on Claude display surfaces
- [x] Add the banner snapshot, focused regressions, design documentation, lesson and review
- [x] Gate each numbered commit with XcodeGen, macOS build, iOS Simulator build and the macOS test suite (unsigned builds and focused direct tests pass; the sandbox blocks signed builds and the normal test runner)

### Review

- `3c55c65` offers the detected nested Mac library and persists it as a subpath of the picked parent bookmark; `b23ec20` hides project metadata, histories and iCloud conflict copies at every depth; `524b342` shares provenance and the journal designation; `c83d6cf` gives Claude ordinary quotes. This review and the lesson are the documentation commit.
- Claude-written paths now union-migrate once into coordinated `<library>/.ecpad/claude-notes.json`; the journal designation migrates into `<library>/.ecpad/settings.json`. Both follow moves and Trash, keep shared state authoritative after migration, and request rather than overwrite iCloud placeholders.
- Prompts and generated captions use ordinary curly quotes. Paired legacy guillemets are normalized only while Claude-authored output is displayed (including synthesis, answers, readings, insights and margins); writer-authored note text and conversation turns are unchanged.
- Verified: XcodeGen, unsigned macOS and generic iOS Simulator builds, and unsigned macOS build-for-testing passed. Forty focused tests passed (nested detection/re-root/snapshot, deep artifact exclusions, shared migrations/placeholders/remaps, prompts/persona/quote conversion and compatibility baselines). The full `xcodebuild test` exits 133 before running tests because the sandbox blocks `IDETestProgressNotification` and `com.apple.testmanagerd.control`; direct AppKit text-service tests are likewise sandbox-limited.
- Snapshot read: `apple/build/snapshots/nested-library-banner-light.png` is a single quiet line on white with a compact monochrome rounded “Use It” button. No Mac app, desktop automation, device installation or user library was used.

## 2026-10-14: AI in every facet (margin notes, conversations, persona, model roles, From Claude)

Eddie: "I want to build AI into every facet of this project … Opus 5.5 or whatever the most economical model is
that is frontier to analyze each note to find patterns … footnotes to the right in an orange box … a little bit
of transparency so it doesn't distract … comments on each passage and finds relevant patterns, historical things,
new ways of thinking … that model trained in a certain way … toggle it on and off … have conversations with the
AI so that I can just get smarter … a section … not necessarily inside, but more things that you would like."
Plan approved 2026-10-14 (`~/.claude/plans/functional-stirring-bee.md`). Owner override: one orange pair for
Claude's voice; the text stays monochrome. Web app out of scope.

Pre-flight: the running build 55 (up since Oct 12) has written nothing to the unified log since launch
(`/usr/bin/log show --info`; the bare `log` is a zsh builtin); index.json/insights.json last changed Oct 11.
Owed live after the new build is staged: `ai-*` log lines for margins, a chat and an Insights run.

- [x] 1a Model roles (2c290cd): Reading (`claude-sonnet-5-5`) / Thinking (`claude-opus-5-5`), Haiku 5.5 offered; migration of
      `ecpad.ai.model`; only a Reading change discards the index; Settings › Claude two menu rows + Other…
- [x] 1b Persona (8978c35): `AIPersona` (`ecpad.ai.persona`, default text, cap, Reset), `AIPrompts.system(role:persona:)`,
      Settings › Claude › How Claude reads
- [x] 1c Streaming transport (8a27cfa): `AIClient.stream`, `SSEParser`, `ChatMessage`; retries only before the first byte
- [x] 2 Margin notes (b2be2be, 62176b7): paragraphs (text-hash ids), storage beside index.json, one request per note (reading model,
      library context, ≤ 12 comments, verified quotes), controller (open/save/sweep), Mac overlay as a subview
      of the text view (no layout change), orange tokens, ⌃⌘M + View/"…" menu, iOS list
- [x] 4 From Claude (1bfe2ba): `ClaudeNote` in the Insights run (thinking model + persona, ≤ 8, verified quotes), shared copy
      additive, dismissals, Insights section with Discuss · Dismiss
- [x] 3 Conversations (model b2b5aff, UI edc3fdd): `Conversation`/`ConversationStore`, `ChatEngine` (context caps), Chat tab, Insights chat,
      `openConversation(seed:)` from margin boxes and From Claude
- [x] DESIGN.md Apple section (≤ 180 lines), this Review, build bump to 56, staged in ~/Applications

### Review: AI in every facet

- Commits: `2c290cd` model roles · `8a27cfa` streaming transport · `8978c35` persona · `b2be2be` margin overlay + ⌃⌘M ·
  `62176b7` margin engine/controller + column shift · `b2b5aff` conversation model · `1bfe2ba` From Claude ·
  `edc3fdd` conversations UI · build 56. Seven Opus workers, three in parallel worktrees; one hand-resolved
  conflict (`AIPrompts.rules(for:)`, both the margin and From Claude rule blocks kept).
- Verified: `xcodegen generate`, macOS and iOS Simulator builds with zero Swift warnings (AppIntents notice only)
  after every commit; full macOS suite 626 → 728 tests, 0 failures (merged tree re-run by the orchestrator at 720).
  Snapshots read: `margins-{light,dark}` (1000 pt pane, column + margin centred together, boxes level with their
  paragraphs, one stacked, text pixels identical with notes off), `settings-claude-{light,dark}` (two model rows
  with prices, persona editor), `insights-from-claude-{light,dark}` (library chat, From Claude items with
  Discuss · Dismiss), `chat-{light,dark}` (Chat tab with a streaming reply).
- Live, owed: build 56 is staged at `~/Applications/EC Pad.app` (the running build 55 was moved to the session
  scratchpad; Eddie relaunches). First launch migrates `ecpad.ai.model = claude-opus-5` to Reading Sonnet 5.5 /
  Thinking Opus 5.5, so the index rebuilds once (~614 passages) and the first margin sweep requests every note
  once (one request per note; a few dollars on Sonnet). Then check
  `/usr/bin/log show --last 1h --info --predicate 'subsystem == "com.eddie.ecpad" AND category BEGINSWITH "ai"'`
  for `ai-margins`, `ai-chat` and `ai-insights` lines (the bare `log` is a zsh builtin). Build 55 had logged
  nothing since its Oct 12 launch; if 56 is also silent, that is the next bug.
- Departures from the plan: margins hide unless Library AI is on; the column shift moves x only (no rewrap);
  the persona is global (UserDefaults), not per library; Delete in a conversation row's context menu instead of
  Clear; Return sends and Option-Return inserts a newline (no Shift-Return); the seeded opening is preceded by a
  request-only user turn because the API needs a user first; the single-turn library Ask was removed (⌘K's Ask
  row now starts a chat); a legacy Opus model migrates to the standard pair.
- Not done: iOS chat (key and transcripts are Mac-only); no cap on how many notes one margin sweep requests;
  dismissal file never pruned; orphaned margins file after a first titled rename; Shift-Return newline; no
  live run (safety rules).

## 2026-10-11: Automatic journal rewrite never falls back to an older entry

- [x] Restrict the automatic pass to the newest eligible pre-sync ledger meeting
- [x] Stop permanently, with a clear status, when that newest entry is no longer verbatim
- [x] Keep explicit backfill on every imported meeting and update the Journal help copy
- [x] Cover changed newest entries, pre-sync candidates, empty candidates and existing retry behavior
- [x] Update comments and DESIGN.md without exceeding 180 lines
- [x] Run XcodeGen, both requested builds and the full macOS suite with zero Swift warnings
- [x] Commit `fix(apple): the automatic journal rewrite never falls back to an older entry`

### Review

- The automatic pass now filters to IDs present before the current sync imported anything, chooses
  the newest meeting detail by creation date, and finishes without transcript or Claude requests when
  that one entry changed. Explicit backfill still ignores the filter and checks every imported ID.
- Tests cover an already-Claude latest entry, a one-character edit, empty/pre-sync candidate sets,
  backfill after the automatic pass, and a controller sync that imports a new Claude entry while
  rewriting the older pre-sync entry.
- XcodeGen, macOS and iOS Simulator builds, and the full macOS suite passed: 626 tests, 0 failures,
  0 Swift compiler warnings. DESIGN.md remains 180 lines.

## 2026-10-11: Automatic journal rewrite only touches the latest entry

- [x] Make the one-time automatic pass select only the newest still-verbatim imported entry
- [x] Keep explicit Backfill Older Meetings rewriting every still-verbatim entry
- [x] Apply the automatic flag and singular status rules for success, no match, unavailable transcripts and Claude failures
- [x] Cover newest-only targeting, fallback past an already-Claude entry, failure stops and explicit older-entry backfill
- [x] Update Note Settings copy and DESIGN.md
- [x] Run XcodeGen, both builds and the full macOS suite with zero Swift warnings
- [x] Commit `fix(apple): the automatic journal rewrite only touches the latest entry`

### Review

- The automatic pass fetches the imported meetings' details, applies the folder gate, orders by
  Granola creation time (id tie-break), and gives only the first still-verbatim entry one transcript /
  Claude / guarded-write attempt. It records completion after a rewrite, no match or unusable Claude
  reply; unavailable transcripts, deferrals, changed files, rate limits and thrown errors stay owed.
- Explicit Backfill still rewrites every still-verbatim entry in one guarded write. Its plural status
  and the automatic pass's singular status/copy remain separate; the Journal help is one sentence.
- Tests cover creation-time ordering over ledger-id order, one target/request, skipping an already
  rewritten newest entry, transcript and Claude failures, rate limits/errors, open-editor guards,
  byte preservation, backup reuse and the later explicit rewrite of the older entry.
- Verified with XcodeGen, macOS and iOS Simulator builds, and the full macOS suite: 622 tests,
  0 failures, 0 Swift compiler warnings. The named iPhone destination was unavailable, so the
  specified simulator id was used; its only warning was the non-Swift AppIntents metadata notice.

## 2026-10-11: Journal Granolas are journal entries, not summaries

Eddie: "for journal granolas they should be journal mode not summary".

- [x] Make every Journal entry import use the transcript and Claude's first-person journal style, never Granola's saved note
- [x] Keep individual meeting files consistent: Claude journal body, `## Journal entry (Claude)`, no transcript section or later Granola-note replacement
- [x] Keep the Granola-note normalizer only for recognizing earlier verbatim imports; update tests, explanatory copy and DESIGN.md
- [x] Verify and commit `fix(apple): Claude writes every Journal entry import`
- [x] Add a guarded one-time/explicit journal-entry rewrite pass modeled on the transcript backfill
- [x] Rewrite only byte-identical Granola saved-note bodies; preserve every other byte, privacy gates, recovery guards and a one-time backup
- [x] Record completion, report aggregate status in Note Settings, and cover file/editor/deferred/month-grouped/manual-ID cases
- [x] Verify and commit `feat(apple): rewrite earlier Granola-note journal imports as journal entries`

### Review

- Commit 1: `TherapyNotesSync` and `GranolaSync` no longer use Granola's saved note for Journal entry; with
  saved notes present the transcript is still fetched and Claude writes the entry (no transcript: unavailable,
  nothing written). An updated meeting rewrites its unedited journal file with Claude's entry again. Settings copy
  already said Claude writes the entry: unchanged. Verification also exposed and fixed the Insights engine bypassing
  its injected clock when recording completion, which made the full suite date-dependent.
- Commit 2: `JournalEntryRewrite` (Mac, after a Journal connection's sync; automatic once per connection via the
  ledger's optional `journalEntriesRewritten`, and on every explicit backfill). Per imported meeting (sorted, serial,
  `manual:` skipped): detail, the folder gate, Granola's saved note as the earlier build normalized it, and
  `TherapyNotesCollection.verbatimEntryRange` (day section at the note's layout, month-grouped too, title line as
  `hasEntry`, blank lines skipped, exact UTF-16 match ending at a line break or the end); only then the transcript
  and Claude's entry. One guarded write (`rewriteJournalEntries`: missing/changed/pending guards, ranges found again,
  one-time `<ledger>.before-journal-entries.md` backup, editor applies as one "Rewrite Journal Entries" undo step).
  Unavailable transcripts and unusable Claude replies are counted and left for Backfill; a rate limit, unsaved edits
  or a lock defer the pass (not recorded); errors leave it unrecorded too. Note Settings' transcript line shows
  "Journal entries: N rewritten from Granola's notes · M will retry with Backfill"; the Journal Backfill hint says
  exact Granola notes are rewritten. `JournalEntryRewriteTests` (7): verbatim rewrite with the writer's text before
  and after byte-for-byte, one-character edits, no saved note, out of folder, 404 transcript, invalid Claude reply,
  backup once, open editor, changed note, edit during the pass, month-grouped layout, the pure finder, manual IDs,
  automatic once vs explicit in the controller.
- Verified with `xcodegen generate`, macOS and iPhone 17 Pro Max Simulator builds, and the full macOS
  suite: 617 tests, 0 failures, 0 Swift compiler warnings (the simulator build emitted one AppIntents
  metadata notice). The name-based simulator destination was unavailable, so verification used its specified ID.
- Not done: no live sync or rewrite against the owner's journal, no app launch/install, no desktop automation,
  no access to private note/backup directories, and no push.

## 2026-10-05: Full session transcripts inside the Supporting excerpts fold

Eddie: "For EC pad in my therapy notes put the entire transcript for each session in there just collapsed under supporting excerpts".

- [x] Format (`TranscriptFold`, pure): `> **Full transcript**` then one `> **Speaker:**` quote line per merged turn, blank lines between, after the excerpts (or a new label when a session has none); verbatim text, whitespace normalized; tests for merging, labels, breakout, fold coverage
- [x] Editor: a folded transcript costs no height and stays cheap to lay out; synthetic 3 MB therapy note (40 sessions) measured for open, typing near the top, fold/unfold and scrolling, before/after
- [x] Keep transcripts out of Claude and Personal OS: one shared rule (`TranscriptFold.ranges`) in `AICorpus`, note activities, the dating export, journal titles and note summaries; ⌘K still finds transcript words
- [x] New Summary-style imports (Granola and pasted) carry the transcript in the fold; Journal entry and Transcript styles unchanged
- [x] One-time automatic backfill (Mac) for sessions the ledger ties to a Granola note: guarded write (saved and idle, one undo step when open), one-time backup in Application Support, ledger marks, retry with backoff, counts in Note Settings › Granola
- [x] Snapshots (collapsed/expanded, light/dark), iOS 27 Simulator check, DESIGN.md, review

### Performance: 3 MB therapy note with folded transcripts

`TranscriptPerformanceTests`: 40 sessions, ~70k characters of transcript each (2.73 MB), Debug test
build (what the installed app runs), ms. Before = folded lines 1 pt tall and fully typeset at the hidden
font; after = folded glyphs null (`ECFoldedGlyphs.m`) and folded lines 0.001 pt.

| Measure | Before | After |
| --- | --- | --- |
| Open (load, first chunk styled, visible layout, one draw) | 61.8 | 62.8 |
| Style the rest (background chunks, all of them) | 51.1 | 53.3 |
| Lay out the whole note (background pass or a jump to the end): glyphs + typesetting | 692 (102 + 584) | 140 (99 + 40) |
| Height one collapsed transcript adds | 268.7 pt | 1.6 pt |
| Typing near the top, per key with visible layout | 0.44 | 0.40 |
| Unfold / fold a session (restyle, layout, draw) | 9.6 / 5.3 | 9.5 / 5.9 |
| Scrolling: 40 jumps over the note, layout + draw, mean / worst | 23.1 / 27.8 | 4.5 / 11.3 |

Existing baselines in the same run: open-650k 28.6, typing-650k 1.99, typing-5k 1.18, journal 0.41 (unchanged).

Backfill into the open note (one undoable replace of 40 transcripts, 2.7 MB inserted, layout and draw): 304 ms
once; planning 4 ms, the file's new text 2 ms. iOS 27 Simulator (iPhone 18 Pro), the same synthetic note and a
transcript-free twin via a temporary XCUITest: open 1.43 vs 1.44 s, 20 fast swipes 55.4 vs 54.5 s, scroll
deceleration 2.427 vs 2.434 s (XCUITest timings, no difference), unfold / refold taps 0.36 / 0.63 s.

### Review: full transcripts in the excerpts fold

- `5bfd730` Format (`Model/TranscriptFold.swift`, pure): after a session's last excerpt, `> **Full transcript**`, then
  one `> **Speaker:** words` line per turn (consecutive entries merged; "Me", Granola's other side "Therapist" in
  therapy notes, else "Them" or Granola's name), blank lines between; a session without excerpts gets a label holding
  only the transcript. Words verbatim, whitespace normalized (line/paragraph separators too), control characters
  dropped; every line starts with `> **`, so `#`, fences, lists, labels, links or a second marker in speech stay
  inside their quote line (tested against the highlighter, `NoteOutline` and the fold).
- `1b89be1` Editor: a folded line was 1 pt and typeset, so a collapsed transcript would have left ~270 pt of blank
  space; folded glyphs are now null (`ECFoldedGlyphs.m`, the layout manager's glyph delegate) and folded lines
  0.001 pt (table above).
- `801e03f` One exclusion rule (`TranscriptFold.ranges`): `AICorpus` (Library AI analysis, Insights, Ask, the note's
  Ask, by meaning), note activities and Call Sheet evidence, the dating export, journal titles and note summaries
  never see a transcript; activity hashes and the dating revision do not change when one is added. ⌘K finds
  transcript words. Request-level tests for Library AI and the dating export.
- `5281f2c` New Summary imports (Granola and pasted) carry the transcript in the fold and mark it in the ledger.
- `a468596` Backfill (`TranscriptBackfill`, Mac, in each sync, locked too): due sessions are the ledger's Granola ids
  without a mark; detail first (folder gate), the session found by its Granola link, and a transcript fetched only
  when that session holds none (a marker, or Transcript-style speaker paragraphs: never twice). One guarded write for
  the pass (saved and idle; one "Add Full Transcripts" undo step when open, saved right after; through the file
  when locked), after a one-time `<ledger>.before-full-transcripts.md` copy beside the ledger in Application
  Support. Marks: added / unavailable (404, empty, pasted, left the folder; retried after 1 day doubling to 7) /
  notInNote / failed (retried after 15 min doubling to a day); a rate limit ends the pass. Note Settings › Granola:
  "Full transcripts: N sessions added · M not available from Granola" (+ not found / will retry when non-zero).
- Verified after every commit: `xcodegen generate`, macOS and iOS Simulator builds, zero Swift warnings, full
  macOS suite 579 → 590 → 592 → 598 → 601 → 608 (→ 610 with the snapshot tests), 0 failures; ECPadPhoneUITests 3/3.
- Snapshots inspected: `apple/build/snapshots/transcript-{collapsed,expanded}-{light,dark}.png`,
  `excerpts-{collapsed,expanded}-*.png`, `note-panel-transcripts-settings-{light,dark}.png`; Simulator
  `apple/build/snapshots/iphone-transcripts/transcripts-0{1,2,3,4,5}-*.png` (collapsed, unfolded, transcript
  visible, refolded, scrolled), `iphone-pass3/` (smoke).
- Owed live (not run here): the first backfill happens in the installed build's first sync; check
  `log show --predicate 'subsystem == "com.eddie.ecpad"'` category granola-sync for "Transcript backfill: N due, …"
  and the Note Settings line. The pasted 2025 sessions count as not available from Granola.
- Open: the footer word count includes transcript words (524k on the synthetic note); Library AI re-summarizes the
  therapy note's passages once (chunks now end at each transcript); a ⌘F match inside a collapsed fold still selects
  the fold instead of opening it; Ask About Selection and Send to Personal OS send whatever the writer selects, even
  transcript text; individual meeting files (`Granola/<Folder>/…`) in Summary style still carry no transcript;
  macOS continuous spell checking may check folded text in view (not measured; its marks are invisible).

## 2026-10-05: AI Insights, Library AI folded in, note panel and selection asks

Eddie: "a section in the app that is AI Insights that goes thru my notes and provides insights. it should also take date written into consideration." Spec approved 2026-10-05 (journal opens collapsed: rejected; outline starts expanded and the new drawer order were already shipped).

- [x] Written date for every passage: day heading it sits under, else a date in the title/first line, else file creation (else modification) date; tested precedence
- [x] `InsightsEngine` + cache: this week/month, themes over time (local month counts), people, patterns across dates, on this day; verified dated quotes, incremental, at most daily or on Refresh, stale replies dropped
- [x] Insights page (Mac full width from the drawer's Insights row, iPhone pushed, iOS read-only) with Ask on top; snapshots light/dark
- [x] Library AI sheet removed: status/progress/Refresh/Pause/Reorganize in Settings › Claude; View › Insights; ⌘K Ask opens Insights
- [x] Note panel: Contents and AI tabs; Options becomes a Note Settings… sheet (title-bar “…” menu, File › Note Settings…)
- [x] Ask About Selection (Edit menu): popover anchored to the selection with a grounded answer from the note

### Review: AI Insights

- `f1967c7` Written dates: `WrittenDate` (day heading in effect, any level/format, until the next date or a shallower heading; else first line/title date; else creation, else modification), `AIChunk.writtenDay`/`dayRuns` (derived, out of ids, request JSON and equality), `SheetMeta.created` from the same `stat`.
- `fa0442b` `InsightsEngine` + `InsightsController` (`insights.json` beside the index): runs 60 s after an analysis completes when not written today, or on Refresh; journal passages sorted per passage into the AI folders, other notes take their folder; local month counts, mentions, last days, On this day; verified, dated quotes; unchanged sections skipped; retry once then skip; stale runs publish nothing.
- `a4b054a` Insights page + drawer row (`lightbulb`, between Journal and Folders, always shown), Mac/iPad in place of the note, iPhone pushed, iOS read-only; dated quotes in Library AI answers too.
- `dd6f3c3` Library AI sheet removed: Ask on the Insights page, status/progress/Refresh/Pause/Reorganize in Settings › Claude, View › Insights ⇧⌘I + Back to Note ⌘[, ⌘K Ask opens Insights; the analysis no longer writes cross-note connections (Patterns replace them).
- `45419aa` Note panel: Contents and AI; Note Settings… sheet from the note's muted “…” (always visible beside `sidebar.right`: discoverable and reachable by keyboard/VoiceOver, unlike a hover reveal) and File › Note Settings… (⌘; is Check Spelling, so no shortcut).
- Ask About Selection (commit 6): Edit › Ask About Selection… ⇧⌘A (Mac), transient popover at the selection's first line, `askNote` with the selection as focus.
- Verified after each commit: `xcodegen generate`, macOS and iOS Simulator builds, zero Swift warnings (AppIntents notice only), full suite 511 → 520 → 529 → 531 → 533 tests, 0 failures. `TypographyTests.testChangeKeepsTheFirstVisibleCharacterAndTheSelection` failed twice in full runs (639 vs 640 pt container) and passed alone and on rerun: pre-existing flake, not touched.
- Snapshots inspected: `insights-page-light`, `window-insights-dark`, `library-ai-working-light` (Settings › Claude while organizing), `library-ai-insights-off-dark`, `note-panel-backfill-settings-light`, `window-open-light` (drawer order, “…”, two tabs), `selection-ask-light`.
- Not done / open: no live Claude run of Insights yet (owed: check `log show --predicate 'subsystem == "com.eddie.ecpad"'`, category ai-insights, after the first daily run); iOS read-only path built, not run in the Simulator, and the cache lives in each device's Application Support, so iOS will normally say “Insights are written on your Mac”; People uses names Claude finds, not the Personal OS directory; Insights cache is a sibling `insights.json`, not inside `index.json`.

## 2026-10-05: Live feedback on build 47

- [x] Contents outline: every section starts expanded, the journal too (chevrons and per-note session choices stay)
- [x] Drawer: Journal row under Search; no All Notes row (click the selected folder again or Esc clears it); no Library AI row (View menu and ⌘K Ask keep it reachable)
- [x] Journal spacing: one blank line above the first day and between days from every insertion path; Sort Newest First tidies existing runs

### Review: live feedback on build 47

- `774d262` Outline: `OutlineTree.defaultCollapsed` removed; `collapsed(overrides:)` only folds what the writer folded. Snapshot `note-panel-contents-journal-{light,dark}.png` shows every day expanded.
- `679c9b4` Drawer: Search, then Journal (`book.closed`, only with a designated journal, opens today's entry, selected while open), then the scroll. All Notes and Library AI rows gone; `toggleDrawerGroup` / `toggleAIFolder` (click the selected folder, AI folder or Trash row again) and Esc (`clearDrawerFilter`) clear the filter, iOS included (Inbox + disk folders follow the same rule). View › Library AI… (no shortcut, Mac and iPad menus) plus ⌘K's Ask row reach the workspace; the analysis spinner sits on the Folders header or the organizing status row. Snapshots inspected: `window-open-light`, `window-journal-dark`, `window-open-organizing-light`.
- Journal spacing (commit 3): `TherapyNotesCollection.insertion` now replaces the blank-line gap above a new day (`blankGap`) with exactly one blank line (⇧⌘J, auto-dating, Granola/pasted imports; same-day merges collapse the day's trailing blank lines too). Sort Newest First (`reordering`) always rewrites with one blank line above the first day and between days, inner blank lines untouched, and reports "Tidied spacing." when nothing moved. Tests: three days of auto-dating with extra Returns + sort + imports; three ⇧⌘J days over a piled-up gap; tidy-only sort and its status.
- Verified after each commit: `xcodegen generate`, macOS + iOS Simulator builds with zero compiler warnings (AppIntents notice only); full macOS suite 511 tests, 0 failures.
- Not done: the iPhone drawer was built, not run in the Simulator; ⇧⌘J on a day it leaves empty still keeps its typing line (two blank lines above the older day) until text is typed or Sort Newest First runs.

## 2026-10-05: Text preferences

Eddie: "allow me to also change formatting like text size, font style, spacing (between lines, line breaks, etc)". Owner override: Helvetica Neue stays the default editor font, the writer may choose another; UI chrome stays Helvetica Neue; monochrome stays.

- [x] `TypographyPreferences` (pure, Codable, clamped, defaults = today's tokens) and `Theme` tokens derived from it
- [x] Highlighter / layout manager / caret / Typewriter / footer inset follow; a change restyles the open note in place, first visible character anchored
- [x] Settings › Writing › Text: font, size, line spacing, paragraph spacing, blank line height, line width, heading size, live preview, Reset to Defaults (Mac pane + iOS sheet)
- [x] View menu: Make Text Bigger ⌘+, Make Text Smaller ⌘−, Actual Size ⌘0
- [x] Docs: DESIGN.md, ec-pad-improver product rule

### Review: text preferences

- `694595b` Text preferences: `Theme/TypographyPreferences.swift` (pure, Codable with per-field fallback for unknown/missing values, clamped to whole points 13–24 and 0.05 steps 1.2–2.0, `ecpad.typography` in UserDefaults; saving the defaults removes the key). `Theme` keeps one `typography` value and derives `editorSize`, `editorLineHeight`, `editorMeasure`, `editorParagraphSpacing`, h1–h4 and the editor face from it (`theme.with(_:)`); `Theme.standard` is unchanged. Fonts: named families only when installed (`Theme.availableEditorFonts`), system designs (New York serif, SF Pro, SF Mono) always; bold/italic fall back to descriptor traits when `NSFontManager` cannot convert a system design. Paragraph spacing goes after body, list, quote and excerpts-label lines (never blank lines, headings, code). Blank Line Height: Full = today's behaviour (a blank line under a heading keeps a whole line, only later blank lines in a run shrink); Half = every blank line at `blankRunScale`. Line width Full fills the pane minus `editorPadX`; the iOS compact padding now keys off a fixed `editorCompactWidth` (520, the old default measure) instead of the measure. `EditorController.setTypography`: new highlighter via `replaceHighlighter` (attributes only, no undo step), layout manager and text view themes, typing attributes, column inset, Typewriter insets; first visible character kept (`viewportAnchor` / `restoreViewportAnchor`, now shared with `insertQuietly`), or with Typewriter holding the caret an instant re-center. Footer inset reads `theme.with(model.typography)`. Settings › Writing › Text (`Views/TextSettings.swift`, Mac pane and iOS sheet): pickers, size slider + stepper, line spacing slider with clickable Tight / Normal / Relaxed stops placed at 1.2 / 1.55 / 2.0, live preview by `MarkdownTextStorage` + `MarkdownLayoutManager`, Reset to Defaults.
- View menu (commit 2): Make Text Bigger ⌘+, Make Text Smaller ⌘− (1 pt, disabled at the bounds), Actual Size ⌘0 (size only; ⌥⌘0 stays Paragraph), rows in `AppShortcut`.
- Verified after each commit: `xcodegen generate`, macOS and iOS Simulator (43FBC0B5…) builds with zero compiler warnings (AppIntents notice only), full macOS suite 489 → 505 → 507 tests, 0 failures. New: `TypographyTests` (defaults = tokens, round trip/clamp/foreign JSON, installed-font filter, every available face's body/bold heading/italic/monospaced code, size + line height, paragraph spacing per line kind, blank line Full/Half, line width insets, heading scale, anchor + selection + no undo + typing attributes + container width on change, caret height in the new font, Typewriter re-center, model persistence, ⌘+/⌘−/⌘0 bounds), `AutoDateScrollTests.testTypedLineStaysPutWithTextPreferences` (Typewriter case measures the line's middle, which Typewriter holds: a Half blank line grows when typed into), `AppShortcutTests.testTextSizeShortcuts`, `PerformanceTests.testTextPreferenceChange`: 7.2 ms (5 KB), 395 ms (650 KB, Debug, whole-note restyle); typing 1.88 / 0.95 ms per key (650k / 5k), open 650k 29 ms, unchanged.
- Snapshots inspected: `apple/build/snapshots/editor-text-preferences-{light,dark}.png` (Georgia 20 / 1.8, medium paragraph spacing, half blank lines, wide, large headings), `settings-writing-{light,dark}.png`.
- Not done / not verified: the iOS Settings sheet and editor were built, not run in the Simulator; ⌘+ is bound as "+" (AppKit should match ⌘= on US layouts; not checked live, safety rules); a change on a very long note restyles it synchronously (~0.4 s Debug on 650 KB).

## 2026-10-04: Journal entries from Granola, Library AI repair, AI-organized folders

Findings (metadata and logs only, no note contents read):
- Therapy connection `Inbox/therapy-transcripts.md` (Summary style): Granola lists 15 sessions (2026-01 to 2026-09); 14 imported, 1 has no transcript in Granola. Ledger holds 3 manual 2025 imports; the other 9 pasted 2025 sessions failed on quote punctuation before build 27 and were never re-imported (ledger untouched since 2026-09-29 14:29).
- Granola "Journal" folder (1 note, 2026-10-03) is not connected to any EC Pad note, so nothing from it can arrive.
- Library AI analysis has never finished: every run pauses on the first summary batch (`invalidResponse` after an HTTP 200 reply of 50–70 s; 613 passages, 0 summaries, 0 collections in the index). "AI folders" are therefore always empty. Library AI requests do not use structured outputs; only the transcript summary path does.

- [x] Journal entry import style: a third Granola import style that turns a narrated Granola note into a first-person journal entry (prose paragraphs, no category bullets), for connected notes, pasted imports and individual files.
- [x] Library AI repair: structured-output JSON for every Library AI request, fence-tolerant decoding, per-batch retry and skip instead of pausing the whole analysis, diagnostics that log shape only.
- [x] AI-organized folders (decided 2026-10-04: virtual folders; the manual folder tree is hidden from the drawer).
- [x] Send to Personal OS: selection or paragraph → smart capture
- [x] Note panel AI tab: Summarize, Related notes, Ask this note, Send to Personal OS
- [x] Library AI: concurrent summary batches (4) and 429/529 backoff
- [x] Journal: designate a note, ⌘J opens today's entry, same-day Granola merge
- [x] Journal folder defaults; Ask Library AI from ⌘K
- [x] Review fixes: summaries below text, journal/rollback/drawer safety, visible per-note actions
- [x] Journal: auto-date entries on typing; Claude titles entries
- [x] Granola → journal: template notes verbatim, no link, Claude fallback
- [x] Journal review fixes: new-entry-only auto-date, keystroke-only interception, title-based duplicate guard, quiet titles
- [x] Journal: mixed date formats recognized, always newest first, headings in the note's style, Newest first button
- [x] Design pass: rule fixes, typography, drawer, panels and copy
- [x] AI-only Mac drawer, folders first, no restart on edits, full-height caret
- [x] HIG pass: menus/shortcuts, accessibility, Settings panes, progress
- [x] Journal imports and Match Date Style use the journal's date format
- [x] Journal days follow the note's heading level (live bug: Sort Newest First wrote 0)
- [x] Contents outline: collapse sections (chevrons, Option-click siblings, journal days folded but the newest)
- [x] Auto-dating no longer jumps the page (typed line keeps its on-screen y; measured 96 pt jump before)
- [x] Drawer: collapsible Folders section, fixed search/All Notes/Library AI, sticky date headers
- [x] Dating board: journal and therapy notes included automatically (replaces the per-note toggle, per Eddie)

### Review: collapse, auto-date jump, drawer scroll, dating toggle
Contents rows with child headings fold (chevron, Option-click folds siblings, ←/→ with the outline focused); the journal opens with every day but the newest folded; state is per note, in memory, keyed by level/title/occurrence (`OutlineTree`). Auto-date jump, measured offscreen in an 800×600 window (`AutoDateScrollTests`, level-3 newest-first journal, caret on the blank line under `# Journal`): the first key inserted `### 10.4.26` + blank lines above the caret while the scroll origin stayed at 0, so the typed line dropped 96.3 pt (132.8 → 229.1); with Typewriter on, the same 96 pt came back as an animated re-center (origin 37 → 133). `interceptTyping` now scrolls instantly by what went in above the caret: 0.0 pt for newest-first, oldest-first, Typewriter and the redirect under an existing today heading. A note shorter than the window cannot scroll (empty: 56.9 pt, title-only: 78.2 pt), so there the heading takes the caret's place. Drawer: search, All Notes and Library AI are fixed; a "Folders" header folds the folders (`ecpad.drawer.foldersCollapsed`, collapsed by default above 8, selected folder stays); date headers are sticky. Item 4 changed scope per Eddie: no "Send to Dating board" switch; the journal and therapy-connected notes feed the dating board automatically when paired (`datingAutomaticPaths` unioned into the export's effective selection, carved out of the Granola exclusion; checkpoints unchanged; therapy-named folder IDs remembered from the last folder refresh). Snapshots: note-panel-contents(-journal, -journal-folded), window-folders-{collapsed,selected,expanded}, settings-personalOS, light/dark. 440 → 458 tests.

### Review: journal heading level

Eddie's journal writes its days one level deeper (`### 1.12.26`, the Contents outline showed them below the app's `## 2026-10-03`), so every journal path that assumed `## date` saw no days: Sort Newest First found nothing to sort ("0 written"), the import wrote ISO because the style count looked only at level 2, and Match Date Style had no style to match. New `JournalLayout` (pure): `dayLevel` = the level of most date headings at 2–4 (ties the shallowest, else 2), titles at `dayLevel + 1`, a day's section ends at the next heading at `dayLevel` or above. The designated journal only (`TherapyNotesCollection.isJournal`, set from `journalPath` in sync, pasted import and the rewrite flow; `reorderCurrentNote` now passes `journalPath` too) uses it for import sections, newest-first placement, the same-day merge and the `title` duplicate check; ⇧⌘J, auto-dating, `hasEntry` and `JournalTitles` (days, title detection, title insertion) always do (they only run on the journal). Match Date Style (`JournalLayout.dateStyleChange`) restyles exact-ISO day headings at `dayLevel`, and moves an exact-ISO heading at a shallower level (EC Pad's old `## yyyy-MM-dd`) to `dayLevel` in the dominant style together with its section's headings (`### title` → `#### title`, capped at 6; the section ends at the next heading at its level or above or the next date heading at `dayLevel` or above), body bytes untouched; the count is date headings changed. Sort Newest First first applies only that level move, then sorts days at `dayLevel`; headings at levels 2 to `dayLevel − 1` (`## January 2026`) are groups that keep their heading and text with their days, days sort within a group and groups by their newest day, days before the first group stay first. Level-2 journals and ordinary notes behave exactly as before. Departures: ISO headings deeper than `dayLevel` are left alone (the app never wrote deeper than level 2, and the existing test keeps a nested `### 2026-10-02` in a level-2 journal); behavior change: a note whose only date headings are level 3 now has its days there (the "level-3 headings are not days" ⇧⌘J assertion was updated). Not verified on Eddie's real journal (safety rules); nothing installed.

### Review: journal date format for imports

A Granola journal import wrote `## 2026-10-03` into a `## 1.12.26`-style journal. `TherapyNotesCollection.matchesDateStyle` (set with `newestFirst` from `journalPath` in sync and pasted import) builds each section inside the coordinated write, so its heading uses `NoteOutline.dominantDateStyle` of the note as it is then (ISO when it has no dated heading); other connected notes stay ISO. The same-day merge now recognizes the section's own heading by `dateKey` instead of the literal `## yyyy-MM-dd` (the only raw-text comparison found; `hasEntry(titled:day:in:)`, `restoreMissingMeetingHistory`, ⇧⌘J and auto-dating already used `dateKey`). Journal Options (Mac) gained “Match Date Style”: level-2 headings whose whole title is an ISO day go to the dominant non-ISO style; titled ISO headings, other levels, fenced code and body text are untouched. It shares the reorder flow's turn-taking, unsaved-edit, changed-content and ledger guards (`GranolaController.rewriteNote`), applies in the open editor as one quiet “Match Date Style” undo step (`EditorController.replaceQuietly`) and otherwise as a coordinated file update, and reports “Updated N date headings.” / “Dates already match.”. Behavior change: the oldest-first pasted-import test now expects the journal's `10/4/26` heading. Verified with `xcodegen generate`, macOS and iOS Simulator builds and the full macOS suite (logs `/tmp/ec-pad-style-*.log`); no live run against Eddie's journal, nothing installed.

### Review: HIG pass

Three commits, each verified with `xcodegen generate`, the macOS and iOS Simulator (43FBC0B5…) builds (zero compiler warnings; AppIntents notice only) and the full macOS suite: 417 → 422 → 428 → 428 tests, 0 failures; typing 0.43 / 1.00 / 1.95 ms per key (journal / 5k / 650k).
- Menus and shortcuts (commit 1), all done: one table `App/AppShortcuts.swift` drives the menus and Help › EC Pad Keyboard Shortcuts (new window) and is tested for duplicates and system keys. Today's Journal Entry ⇧⌘J, Insert Granola Meeting ⌃⌘G, Show/Hide Note Panel ⌥⌘I (state title, off with no note or in Focus; glyph help says ⌥⌘I). Close ⌘W restored: `.saveItem` holds Close, so extra File items now go `after: .saveItem`. File: Rename…, Duplicate ⌘D, Move To ▸ (iOS only), Pin/Unpin Note, Move to Trash with "Undo Move to Trash" (restores into its folder; tested); row menus say Move to Trash. Empty Trash is the Finder alert (no destructive role). Touch ID and Appearance left the View menu (Appearance in Settings › Writing). Send to Personal OS moved to File. Window title = open note. Copy: title case, Rename Note / Rename Folder / New Folder / Folder name, specific error titles (`report(_:title:)`), iOS wording for Mac-only shortcut hints, note panel tab Options. Skipped: the ⌘⌫ shortcut on Move to Trash, because menu shortcuts fire while typing and ⌘⌫ is the text view's Delete to Beginning of Line (now in the reserved list).
- Accessibility (commit 2): Reduce Motion (`Motion`): drawer, Focus and iPhone drawer change at once, Mac drawer transition falls back to opacity, typewriter re-centering jumps; sheets are system presentations and already follow the setting. Increase Contrast: ThemeColor high-contrast pairs with the spec's values, normal checked tasks #8A8A8A, 1 pt iconFg outline on the selected row; contrast test extended (all HC pairs ≥ AA, never weaker). VoiceOver: editor named after the note, Headings rotor (Mac NSAccessibilityCustomRotor, iOS UIAccessibilityCustomRotor), `SectionTitle` headers, "Sidebar"/"Note Panel" containers, Expanded/Collapsed values, selected search/picker rows, `.help(title)` on drawer rows. Hidden Markdown was spoken (it is in the text storage); the Mac text view now strips it in `accessibilityString(for:)` / `accessibilityAttributedString(for:)` (tested). Keyboard: drawer rows are Buttons (`DrawerRowStyle`) with a 2 pt textPrimary ring under keyboard focus, ←/→ fold folders (iOS tree). iPhone: modal drawer with escape, "Close Sidebar" scrim button, custom toolbarBackground removed, live Dynamic Type restyle, footer height `@ScaledMetric`, search header minHeight, 44 pt close/compose. Partly skipped: (a) the ScrollView keeps `focusEffectDisabled` because the system focus ring uses the system accent hue (monochrome rule); the ink ring is drawn on the focused or keyboard-selected row instead; (b) iOS still speaks hidden Markdown: UITextView has no per-range string accessor to override without breaking its text coordinates; (c) views' labels/traits are tested through the constants they use, since SwiftUI builds no accessibility tree for an offscreen test window; the HC appearance can't be instantiated in tests (the names only match), so the name → pair mapping is tested instead of live resolution.
- Settings and progress (commit 3), all done: Mac Settings is a TabView of five panes (monochrome SF Symbols, 520 pt, height fitting content, last pane in `ecpad.settingsPane`); iOS one Form in a NavigationStack with inline "Settings" and a Done confirmation button. Library AI shows a determinate gray bar while working, its drawer row a mini spinner, Sync Now and Refresh Folders a spinner while busy. iPhone note panel detents medium/large. About: NSHumanReadableCopyright "© 2026 Eddie Cohen" (project.yml).
- Snapshots inspected (light + dark): `shortcuts`, `window-open`, `window-open-organizing` (drawer spinner), `library-ai-working`, `settings-{writing,privacy,claude,granola,personalOS}`; Simulator `iphone-open.png`, `iphone-closed.png`, `iphone-closed-dark.png` (system glass bars). Not verified live: menus in the running Mac app (no desktop driving), VoiceOver output, Increase Contrast and Reduce Motion on a device.

### Review: AI-only drawer and caret

Eddie: "this is smaller than the text … i dont need these folders … i want all the folders to be ai generated whats taking so long". (1) `953c6d6` The Mac drawer never shows the disk tree, Inbox, Move to Folder or New Folder (File › New Folder… removed again); until AI folders exist it shows one muted row from `LibraryAIController.folderPlaceholder` ("Organizing your notes · N of M", "Turn on Library AI to organize your notes", "Organizing paused · Refresh"; the last two open Library AI). iOS keeps the tree. Snapshot `window-open-organizing-{light,dark}` replaces `window-open-tree-*`. (2) `cbbdb67`: with no folders (first read, Reorganize) the theme + assignment passes run before any summary, on title + first 600 characters where summaries are missing, and are published at once; note revisions are passage ids, so later summaries never rebuild or re-sort. Theme and assignment batches run in parallel (6 at a time, as summaries now do). An edit mid-run no longer cancels: `needsRerun`, then one follow-up 20 s after the run ends (also after an unusable-reply failure); library/lock/disable/model/Refresh/Pause still cancel. For ~200 notes that is about 4 theme + 1 merge + 5 assignment requests in roughly three round trips, instead of ~15 minutes of summaries first. (3) this commit: the 2 pt caret spans ascender to descender of the font at the caret, from the line's baseline (`location(forGlyphAt:)`), excluding `paragraphSpacingBefore` and line-height padding; empty lines use their paragraph's font; Mac invalidates the old drawn caret on moves and blinks. Snapshots `caret-heading-{light,dark}`.

### Review: design pass

- A (`75cccfb`): Personal OS origin placeholders are `Text(verbatim:)` (no longer parsed as a blue link); the note panel's close X is gone (`sidebar.right` stays as the one allowed third glyph, with the View menu command; iOS keeps its sheet). The iPhone Simulator fixture was reset: the old screenshots came from the legacy app's container, EC Pad's own held one test file; it now seeds only the repo's Welcome note.
- B (`4d8e9ea`): editor 16 → 17 pt, line height 1.6 → 1.55, measure 580 → 520; h1/h2/h3 1.25/1.1/1.0 → 1.5/1.25/1.06 em, heading line height 1.3 → 1.2, space before/after 1.1/0.5 → 1.0/0.2 em; selection gray200/gray750 → #D9D9D9 (`gray250`) / #474747 (`gray650`); list markers gray500/gray600 → gray600/gray500 (5.33 / 5.79:1); dark code blocks gray850 → gray800; fold chevron 0.3 → 0.4 em; `caretWidth` 2 pt (macOS `drawInsertionPoint` fills a 2 pt rect and widens invalidation; iOS `caretRect`).
- C (`121299d`): Mac rows 34 → 30 pt (`drawerRowHeightPad` keeps iPad at 34; iOS rows use a minimum height); section gap 18 → 14; header bottom 4 → 8; hover `rowHover` #F3F3F3 / #2A2A2A, selection stays `rowHighlight`; search row is a plain row; footer inset = `Theme.editorColumnInset` (shared with both text views); iPhone hides the note's compose button while the drawer is open.
- D: note panel and Library AI actions `.controlSize(.small)`, one primary per section through `PrimaryButtonStyle` (ink fill, accentFg label, muted on rowHighlight when disabled; 19.4 / 16.5:1 and 4.51 / 4.82:1); section titles get space6; Library AI title 17.5 semibold, insight titles 13 medium, stats one line, Refresh + “…” (Reorganize, Pause), folders as hover rows with a muted count, no outer insight card, “Possible connection”; Contents “No headings / Add one with ⌥⌘1.”, title H1 omitted (`NoteOutline.panelEntries`), 28 pt one-line rows; copy per the spec; Settings order Writing, Privacy, Claude, Granola, Personal OS (Dating + Capture merged; one origin field, capture's saved origin or the paired one).
- Verified after each commit: `xcodegen generate`, macOS and iOS Simulator (43FBC0B5…) builds with zero compiler warnings (AppIntents notice only), full macOS suite 408 → 409 → 410 → 412 tests, 0 failures; typing 0.41 / 0.99 / 1.98 ms per key (journal / 5k / 650k). New tests: 2 pt draw-only caret, text column = footer inset, panel outline without the title, enabled/disabled primary buttons, contrast for list markers, selection, code blocks, rowHover and the primary button. Snapshots inspected (light + dark): `apple/build/snapshots/{editor,rhythm,excerpts-collapsed,typewriter-paragraph,typewriter-sentence,window-open,settings,note-panel-contents,note-panel-ai,note-panel-settings,note-panel-empty,note-panel-buttons,library-ai-insights}-*.png`, Simulator `iphone-open.png` / `iphone-closed.png`.
- Skipped: half-height blank line under a heading (spec item 5): `HeadingSpacingTests.testBlankLineUnderHeadingKeepsItsHeight` pins Eddie's earlier report that the blank line under a heading must keep a full line; headingSpaceAfter 0.2 tightens the gap instead. `.borderedProminent` replaced by `PrimaryButtonStyle`: the system style renders gray in inactive windows (unverifiable offscreen) and puts a white label on the dark-mode paper tint. The Mac caret path was verified by drawing into a bitmap, not in a key window (safety rules). Simulator lock turned off in its defaults to capture screenshots. No build staged or installed.

### Review: journal date formats

- Bug (Eddie): mixed hand-written day headings made `dateOrder` misjudge the journal, so new days landed at the bottom. `NoteOutline.dateKey` now also reads `Oct 4, 2026` / `Oct. 4, 2026`, `M/d/yy`, `M-d-yyyy`, `M-d-yy`, `yyyy/MM/dd`, `yyyy.MM.dd`, `d MMMM yyyy`, `d MMM yyyy`, a leading weekday (with or without comma), ordinal days and a trailing title after ` - `/` – `/` — `/`: `/` · `; year-less `October 4` / `Oct 4` / `4 October` resolve to the latest such day not after today (local calendar); numeric dates without a year (`10/4`) are not days. Regexes compile once, a digit pre-check skips most headings, and validation is one cached gregorian/POSIX/UTC non-lenient formatter. The journal is always newest first: `TherapyNotesCollection.newestFirst` (set from `journalPath` in GranolaController's sync and pasted import) and `insertion(newestFirst:)` place a new day before the first older dated heading regardless of detected order; ⌘J and auto-dating use it too (the auto-date redirect no longer checks `dateOrder`); the same-day merge is unchanged; other connected notes keep detected order. ⌘J/auto-dating write the heading in the note's dominant style (`NoteOutline.dominantDateStyle`: most frequent writable style among level-2 date headings, ties to the latest day's, else ISO; titled headings count for their date style). Journal settings (Mac) gained “Newest first” (`AppModel.reorderJournal` → `GranolaController.reorderNote(journalPath:)`), which works without a Granola connection (waits for a running sync, same unsaved-edit and expected-content guards, ledger check only when connected) and reports “Sections are now newest first.” / “Already newest first.” under the button when the note is not connected (connected journals show it in the Granola block).
- Behavior change: an oldest-first journal now gets new days at the top (four existing tests that pinned bottom placement were updated: entry placement, auto-date at the top of an oldest-first journal, its "anywhere else" case, and the ⌘J model test).
- Verified: `xcodegen generate`, macOS and iOS Simulator (43FBC0B5…) builds with zero compiler warnings (only the AppIntents metadata notice), full macOS suite 407 tests, 0 failures, PerformanceTests and typing benchmarks within their bounds. New tests: every format and the negatives (`2026-13-01`, `Version 2.3.4`, `Meeting notes`, `10/4`, Feb 29 on a non-leap year, title-first headings), year-less resolution, style round trips for all nine output styles, dominant style and ties, a 2,000-heading speed check, the mixed-format journal getting today on top (⌘J and auto-date), journal vs ordinary placement for Granola sections and pasted imports, the reorder of a mixed-format journal (`October 1, 2026`, `10/3/26`, `2026-10-02` → 10/3, 10/2, 10/1, sections byte-identical, an unrecognized `## Thoughts` kept with its day) without a connection, with unsaved/changed guards, and the model's Newest first button. Logs `/tmp/ec-pad-dates-{macos,ios,tests}.log`.
- Not done: Granola imports keep ISO `## yyyy-MM-dd` headings (style matching is for ⌘J/auto-dating only); the Newest first button is Mac-only like the rest of the reorder flow; no live run against Eddie's journal (safety rules); no build staged or installed.

### Review: journal review fixes

- Done, commit 1 (`fix(apple): auto-date only at the new entry and keep journal imports unique`): (1) journal-style sections (no link) count as present when that day's section has the same `### title` line (trimmed, case-insensitive), so a fresh ledger records the ID and inserts nothing; other styles keep the link check (`TherapyNotesCollection.hasEntry(titled:day:in:)`). (2) Auto-date only at the new-entry position (top of a newest-first journal, end of an oldest-first one, empty or H1-only note); typing elsewhere adds nothing; a journal with under two dated headings is newest-first (`insertion(newestFirstWhenUnknown:)`, also ⌘J). (3) Only real keystrokes are intercepted: `EditorController.shouldAutoDate` (macOS key-down, no marked text, no foreign replacement range; iOS one grapheme, no marked text, no dictation or zh/ja/ko). The heading and typed text are one edit, so a refused edit falls through to the native insertion. (4) Granola entries: lone `\r` normalized, bare `##` dropped, bold `*`/`_` escaped, ≤ 20,000 characters cut at a paragraph boundary outside fences.
- Done, commit 2 (`fix(apple): place journal titles quietly and retry fairly`): (5) `EditorController.insertQuietly`: no scroll, the first visible line keeps its screen position (scroll origin moved by the laid-out inserted height), caret shifted with its text, its own “Add Title” undo group, and `isQuietEdit` makes `textDidChange` skip `transcriptSummary.cancel()`, the title idle restart and Typewriter re-centering (macOS only; titling is Mac-only). (6) A `path|day|hash` settles only after a validated title is placed; failures, unusable and discarded replies retry at the next pause, at most 3 tries per key a session. (7) Title allowlist after stripping Unicode format/control characters. (8) With today's heading present (Granola's `### Title` first), a keystroke at the new-entry position above it goes under today's heading; a cheap `JournalNote.mayRedirect` pre-check keeps cached keystrokes off the outline scan.
- Verified after each commit: `xcodegen generate`, macOS (clean) and iOS Simulator (43FBC0B5…) builds with zero compiler warnings (only the AppIntents metadata notice), full macOS suite 391 then 395 tests, 0 failures. New tests: fresh-ledger title guard (same title adds nothing and records the ID; another day or a different title is added), entry hygiene, one-entry/elsewhere/title-line auto-date, keystroke gating predicates and non-keystroke inserts in the editor, redirect under today's Granola section (pure + editor), offscreen quiet title (same visible text at the same offset with the view scrolled >1,000 pt down, caret shifted, undo removes only the title, then the typing), retry cap, allowlist and stripping. Typing benchmarks: journal 0.42 ms, 5k 1.00 ms, 650k 2.33 ms per key (ceilings 6 / 6 / 24).
- Not done: the iOS keystroke gating and the quiet path were not exercised on a device (iOS has no titling; gating is covered by the pure predicate tests and the iOS build). No build staged or installed.

### Review: Granola journal flow

- Journal entry imports now use Granola's own saved note (`summary_markdown`, else `summary_text`) as the entry: `GranolaNoteDetail.journalEntry(title:)` trims, drops a leading H1/H2 equal to the title (case-insensitive), turns other headings into bold lines (fenced code untouched) and collapses blank-line runs. With notes present `TherapyNotesSync` never requests the transcript or Claude and reports "Adding Granola notes"; without them it falls back to transcript → Claude journal entry, and with neither the meeting is reported unavailable as before. Journal sections (sync, Claude fallback and pasted imports) are `## date` / `### Title` / body with no "Open in Granola" line (`TherapyNotesCollection.includesSourceLink`, from `GranolaImportStyle.includesSourceLink`); other styles keep the link. Duplicates stay prevented by the ledger; explicit backfill skips a journal day whose date heading remains. Individual journal files use Granola's notes under `## Journal entry` (Claude's keep `## Journal entry (Claude)`), no transcript, metadata and link unchanged; an unedited Claude-written journal file can be rewritten with Granola's notes when the meeting next changes.
- Verified: XcodeGen, macOS and iOS Simulator (device id) builds and the full macOS test suite with zero compiler warnings; new tests for verbatim notes (no transcript request, no Claude, no link, progress copy), title/heading/blank-line normalization, Claude fallback without link, notes and transcript both missing → unavailable, re-sync ledger hit and backfill with a kept date heading, pasted journal without link, and the individual file heading. Logs `/tmp/ec-pad-gjournal-{macos,ios,tests}.log`.
- Not done: no live run against Granola (safety rules), so real template notes are unverified; no build staged or installed.

### Review: Journal entry style

- `GranolaImportStyle.journal` ("Journal entry", persisted raw value) joins Transcript and Summary, with `usesClaude` and `summaryStyle` replacing every `== .summary` check in connected-note sync, pasted imports and individual files. `TranscriptSummaryStyle.journal` (category Entry) adds prompt rules for a first-person entry in my own words and order, with no advice or interpretation; all grounding rules stay. It renders as prose paragraphs with `[n]` references and the usual Supporting excerpts, no bold label or bullets. Individual files get `## Journal entry (Claude)` and no transcript. The structured-output category enum is now derived from every style. Note Settings and Settings explain the new style.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, all 300 macOS tests with zero compiler warnings; new tests for journal render, prompt, schema categories, connected/pasted journal imports and the individual file. Note-panel snapshot unchanged (`apple/build/snapshots/note-panel-summary-import-settings-light.png`). Logs `/tmp/ec-pad-journal-{macos,ios,tests}.log`.
- Not done: no live run (safety rules); the Granola "Journal" folder still needs connecting to a note in the app, and no build was staged or installed.

### Review: Library AI repair

- Every Library AI request now sends a provider-enforced JSON schema (`LibraryAIFormat`: summaries, collections, theme matches, ids, insights; closed objects with required keys). `LibraryAIEngine` takes an `AIStructuredRequest` (system, input, schema); `init(request:)` keeps schema-unaware transports working, and `LibraryAIController.transport` passes the schema to `AIClient.generate(outputSchema:)`.
- Decoding tolerates Markdown fences and commentary around one JSON object and logs only the reply's shape (length, first-character class, fenced). Summary batches are bounded by 18,000 characters and 4 passages instead of a fixed 6. A batch keeps its usable summaries, retries the rest once with a correction line, then records them in `failedChunkIDs` and moves on; grouping, matching and selection steps retry once then skip, and synthesis keeps the earlier connections. Network/HTTP errors still pause with the existing message. A finished run with skips reports "Up to date · N passages could not be analyzed; Refresh retries them"; Refresh clears the skip list. Older caches without the new field still load.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds (by device id; the name-based destination resolved to a watch simulator), all 307 macOS tests with zero compiler warnings. New tests: fenced/commented JSON decodes and prose is rejected, character-budget batching, a batch that fails twice is skipped and the run completes (and stays skipped until Refresh), retry asks only for missed passages, HTTP failure still pauses, closed schemas, and every request body carries `output_config` (summaries, collections, ids, insights) through `AIClient`. Logs `/tmp/ec-pad-ai-{macos,ios,tests}.log`.
- Not done: no live run (safety rules), so the 50–70 s first batch and the provider's handling of the new schemas are unverified against the real library.

### Review: AI folders

- Collections are replaced by virtual `AIFolder`s (name, explanation, note paths); the cache schema is 2, so the empty v1 cache is discarded. Pass A proposes themes per 60 note digests (each note's summaries joined, ≤ 600 characters) and one merge request settles 6–15 non-overlapping folders (2–6 for libraries under 20 notes; names ≤ 40, explanations ≤ 160, "Unsorted" reserved); an unusable merge falls back to the most common candidates. Pass B assigns each note to exactly one folder per 40 digests with a schema enum of folder names + "Unsorted"; unknown names and omitted notes land in Unsorted. Per-note revisions make later runs assign only new or changed notes against the existing taxonomy; a full rebuild runs with no taxonomy, when more than 25% of notes changed, or on the new Reorganize button.
- Drawer: All Notes, Library AI, AI folders by name, Unsorted (only when folders exist and it is non-empty), then Trash. The Inbox row, the on-disk folder tree with its menus, "New Folder…" (drawer, iOS "…" menu and File menu ⇧⌘N) and "Move to Folder" are gone; `DrawerRow` lost its unused disclosure/indent and `drawerIndent` was removed. `selectedAIFolderID` filters recents by folder paths; ↑/↓ walk the filtered list; ⌘K reveal keeps the folder when the note is in it and widens to All Notes otherwise; a new note clears the folder filter; Restore now selects All Notes. Files on disk and new-note placement (library root) are unchanged; the model's group/move APIs remain for tests and the store.
- Library AI workspace: "Folders" with note counts and the copy "Folders are views of your library. Your Markdown files stay where they are.", Reorganize beside Refresh/Pause, "unsorted" in coverage.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, all 311 macOS tests with zero compiler warnings. New tests: taxonomy batching (60/40), one-folder-per-note with unknown/missing → Unsorted and the enum schema; incremental assignment reuses the taxonomy, Reorganize and >25% change rebuild it; merge fallback; recents filter by folder and Unsorted, reveal behavior, files unmoved; v1 cache discarded without error. Inspected `apple/build/snapshots/window-open-{light,dark}.png` (new row structure) and `library-ai-insights-light.png`. Logs `/tmp/ec-pad-ai-{macos,ios,tests}.log`.
- Not done: no live run, so real taxonomy quality is unknown; empty folders are hidden rather than deleted; no build staged or installed.

### Review: build 29 installed

- Commits d94631a (Journal entry style), 707ae45 (Library AI survives bad batches), dde111e (AI folders in the drawer), 2f95000 (build 29). Staged at `apple/build/releases/1.0-29/EC Pad.app`, installed to `~/Applications/EC Pad.app` (signature verified), previous build kept at `apple/build/releases/rollback-20261004-150442/`. The running app is still build 28 until it is reopened; nothing was quit or launched.
- Live checks still owed: AI folders on the real library (log category ai-analysis), the Journal folder connection in Note Settings, and re-importing the nine 2025 therapy files.

### Review: Send to Personal OS

- New `PersonalOSCaptureClient` (validated HTTPS origin, ephemeral session, redirects refused, 60 s timeout, bearer header, JSON `{text}` with no `url` key when nil; 401/403 → "Personal OS rejected the capture token.", other statuses → "Personal OS returned <status>."; logs counts and status codes only, category `personal-os-capture`) and `PersonalOSCaptureController` (generation token, cancelled on lock and library change). Keychain item `personalOSCaptureToken`; origin in `ecpad.personalOS.origin`, falling back to the paired Dating origin. `AppModel.sendSelectionToPersonalOS()` sends the selection or the caret's paragraph (trimmed, ≤ 12,000 characters) without touching the note. Format menu "Send to Personal OS" (⌥⌘P), a Personal OS block in Note Settings with the last status, a "Capture · Personal OS" Settings section (origin, Save Token, Test Connection via `/api/capture/call-sheet`), and one-line iOS hints.
- Verified: XcodeGen, macOS and iPhone Simulator builds, all 320 macOS tests (9 new) with zero compiler warnings. Logs `/tmp/ec-pad-capture-{macos,ios,tests}.log`. Settings snapshot frame raised to 1400 pt; inspected `apple/build/snapshots/settings-{light,dark}.png`.
- Not done: no live send to Personal OS (safety rules), and no build staged or installed.

### Review: Note AI tab

- `NotePanelTab.ai` sits between Contents and Settings. Mac: **Summarize** (style picker + button for `summarizeTranscripts(style:)`, which had no UI before, with "Summarizing…" and the status line), **Related notes**, **Ask this note**, and **Personal OS** (button and status moved out of Settings, which now holds only the Granola connection). iOS: Related notes plus "Summarize, Ask this note and Send to Personal OS run in EC Pad on your Mac."
- Summaries of ordinary notes: `TranscriptSections.Source.note` ("AI summary of this note.") applies when a note has no dated sections, no Transcript/Summary heading and fewer than 3 speaker-labeled lines (`**Name:**` / `Name:`, 1–40 characters, clock times and links excluded). The summary goes right after the H1 with no `## Transcript` heading inserted; the prompt calls it "a written note". Speaker-labeled notes behave as before.
- `RelatedNotes` (pure, no request): one document per note (title + passage summaries, else the first 600 characters), UTF-8 tokenizer (lowercased words of 3+ letters, stopwords dropped), smoothed TF-IDF cosine, +0.15 for the open note's AI folder, self excluded, top 5 by score/title/path, with the reason "Same folder · X" or "Shares: a, b, c". `RelatedNotes.Index` is built once per `LibraryAIController.revision` (bumped when chunks, state or live notes change) and the ranking is memoized per (path, revision) in `AppModel.relatedNotes()`. While a saved edit is being re-read, the last list stays. Rows open with `reveal`. Empty copy: "Related notes appear once Library AI has read your notes." / "No related notes yet."
- `LibraryAIController.askNote(path:question:)` sends `LibraryAIEngine.answer` only that note's passages (`crossNote` false), using Library AI summaries where they exist and passage text where analysis has not reached them. Results go to `noteAnswer`/`noteAnswerError`/`isAskingNote`, so the library Ask is untouched. It has its own generation, cancelled on note switch (`open`/`closeSheet`), lock, library change, disable and model change. Ordinary edits do not cancel it. Answer evidence opens through `source(for:)`, which also searches the asked note's passages. `InsightCard` is extracted from `LibraryAIView` and shared.
- Verified: XcodeGen, macOS and iOS Simulator (device id) builds, all 330 macOS tests (10 new), zero compiler warnings. Logs `/tmp/ec-pad-aitab-{macos,ios,tests}.log`. New tests: prose vs transcript detection and insertion; RelatedNotes order, self exclusion, folder boost, stopwords/tokenizer, summary fallback, determinism, performance; askNote sends only the note's ids/paths, and a stale reply after switch/lock/library change never publishes; AI tab snapshot with a seeded analysis and a fake answer. Performance: a 500-note × 2-passage library measured 1.8 ms to build the index and 0.07 ms to rank in an optimized build. The unoptimized test build measured about 42 ms for the build and 11 ms to rank, against ceilings of 120 and 30 ms. Inspected `apple/build/snapshots/note-panel-ai-{light,dark}.png` and `note-panel-settings-light.png`.
- Not done: no live run (safety rules), so real Claude answers and related-note quality on the real library are unverified. No build staged or installed.

### Review: analysis concurrency

- `LibraryAIEngine.analyze(concurrency:)` (default `summaryConcurrency` 4) runs summary batches in a `TaskGroup` with at most that many in flight. Each child task (main actor, so the transport and decoding stay where they were) sends its batch, retries the missed passages once, and returns its usable summaries and skipped ids; the caller applies results as `group.next()` delivers them, so `state` and `publish` are only touched by the caller and the merged state does not depend on completion order. After each finished batch the caller re-checks `isCurrent`/cancellation; a stale run cancels the group, launches nothing more and never publishes (in-flight replies are discarded). Status reads "Reading notes · N of M passages · up to 4 at a time". The taxonomy and assignment passes stay serial. At 4 in flight the first read of ~613 passages (~150 batches) should take roughly a quarter of the serial time, subject to provider rate limits.
- `AIClient.generate` retries HTTP 429, 503 and 529 up to 3 attempts in total, waiting `Retry-After` seconds (numeric only, capped at 30 s) or else 2 s then 6 s; the wait is an injectable throwing `sleep`, so cancellation ends it. Other statuses are not retried; logs carry attempt numbers, status codes and waits only. The `max_tokens` and no-text rejections are unchanged.
- Verified: XcodeGen, macOS and iOS Simulator (device id) builds and all 337 macOS tests (7 new) with zero compiler warnings (one Swift 6 isolation warning on the default argument was fixed by making `summaryConcurrency` nonisolated). New tests: peak in-flight equals the limit for 1, 2 and 4 with one running-count publication per batch and identical summaries/folders across limits; a batch failing twice is skipped (exactly its four ids) while other batches run concurrently; a run turning stale mid-way launches no more batches and publishes nothing afterwards; AIClient 429→200 with one retry honoring `Retry-After`, 503 with an over-cap `Retry-After` waits 30 s, three 529s surface `http(529)` after waits of 2 and 6 s, 500 is not retried, cancellation during the wait stops retrying. The existing "HTTP failure does not retry" test now uses 500. Logs `/tmp/ec-pad-conc-{macos,ios,tests}.log`.
- Not done: no live run (safety rules), so real throughput and the provider's rate limits at 4 concurrent requests are unverified; no build staged or installed.

### Review: Today's journal entry

- `JournalNote` (Application Support `EC Pad/Journal/<library hash>.json`, one optional path) is loaded on library open, remapped with pins on rename/move/trash/restore and cleared on Empty Trash; a trashed journal counts as none. Note Settings (Mac and iOS) opens with a "Journal" toggle, "Use this note as my journal", that moves the designation. `AppModel.openTodaysJournalEntry()` (File › Today's Journal Entry ⌘J, the All Notes context menu, the iOS "…" menu) flushes unsaved edits, reveals the journal (clearing an AI folder filter that hides it), and either places the caret under an existing `## <today>` heading (any `NoteOutline.dateKey` format) or inserts `## yyyy-MM-dd` + blank line through `TherapyNotesCollection.inserting` as one undoable `editor.replace`, so it marks the note dirty and autosaves. An empty journal gets the heading as line one; an H1 stays on top. With no journal it opens the note panel's Settings tab and shows an 8 s footer hint (also on the empty-note screen); no modal. `TherapyNotesCollection.mergesSameDay` (set by GranolaController for connected sync and pasted imports when `record.path == journalPath`) puts a session under an existing same-day heading, after the day's last line and before the next `#`/`##`; ledger and duplicate checks are unchanged.
- Verified: XcodeGen, macOS and iOS Simulator (device id) builds and all 348 macOS tests (11 new in `JournalNoteTests`) with zero compiler warnings. Tests cover the store (set/move/clear/remap/folder boundaries/trash/empty trash/reload/corrupt file), entry placement (newest-first, oldest-first, empty, H1-only, existing handwritten heading, no duplicate, caret), the model (no journal changes nothing and opens Settings; another note's unsaved edit is flushed; AI filter cleared; dirty then autosaved to disk; undo restores; rename/trash/restore/empty trash) and same-day merge (pure, and pasted import into journal vs. ordinary note). Inspected `apple/build/snapshots/note-panel-settings-{light,dark}.png` and `note-panel-backfill-settings-{light,dark}.png` (journal on). Logs `/tmp/ec-pad-journalcmd-{macos,ios,tests}.log`.
- Not done: no live run (safety rules), so ⌘J in the running app and a real Granola Journal-folder merge are unverified; the Journal note still needs designating and connecting in the app; no build staged or installed.

### Review: journal defaults and search Ask

- Journal folder defaults: `AppModel.connectCurrentNote` checks the chosen folder in `granola.folders` (`GranolaFolder.isJournal`, name contains "journal", any case). When the note's connection has no stored style (`importStyle == nil`) it stores `.journal` and, if no journal is designated, makes the note the journal, before the first sync starts (so that sync already merges same-day sessions). A one-line `connectionNotices[path]` shows under the folder picker ("Journal folder: Journal entry style and ⌘J journal set for this note." or "…style set for this note."); changing the style or the journal toggle clears it. Once the style is stored, reconnecting never reapplies it.
- Ask from ⌘K (Mac): `GlobalSearch.offersAsk(query:aiReady:)` (trimmed query with a letter or digit, 3+ words or a trailing "?", Library AI on with at least one analyzed passage) adds a last row "Ask Library AI: “query”" built by the same row function as results, so hover, highlight and ↑/↓/Return reach it. Choosing it calls `AppModel.askLibraryAI`, which stores the trimmed question in `libraryAIQuestion`, sets `libraryAITab = .ask`, runs `libraryAI.ask` and closes search; the workspace opens from the search sheet's `onDismiss` (`searchDidClose`) so two sheets never present at once. `LibraryAIView` now reads its tab and Ask field from the model; the tab returns to Insights when the workspace closes, while the question stays beside its answer for the session (cleared on library change).
- Verified: XcodeGen, macOS and iOS Simulator (device id) builds and the full macOS suite after each commit (349, then 351 tests, 0 failures) with zero compiler warnings (only the AppIntents metadata notice). New tests: Journal folder → journal style + journal; Work untouched; explicit Summary kept; a second note keeps the first as journal; reconnect after changes reapplies nothing; the Ask predicate; asking from search sets the tab and question, asks with the trimmed query (fake request records `Question: …`) and opens the workspace only after search closes. Logs `/tmp/ec-pad-polish-{macos,ios,tests}.log`.
- Not done: no snapshot of the search row (no search snapshot test exists); no live run (safety rules), so the sheet hand-off from ⌘K to Library AI is unverified on screen; no build staged or installed.

### Review: review fixes

Three commits on codex/therapy-notes, after a review of cb6e7ee..6ec0bb9.
- A done: a prose note's summary is appended after the writer's text (`## Summary (Claude)`, "AI summary of this note.", no Transcript heading). A note with no heading at all gets a bold `**Summary (Claude)**` label instead, because `MarkdownText.titleFromContent` takes the first heading anywhere and a `##` would become its drawer title; the bold label also marks the note as summarized.
- B done: dated regions use `isTranscriptLike` per day; a prose day (no marker, labels or Granola link) gets a level-4 summary at the end of that day, transcript days keep `#### Transcript`.
- C done: a Journal-folder connection picks Journal entry only when `requestForNoteSummary()` returns a request; otherwise Transcript with "Journal folder: add a Claude key in Settings to get journal entries instead of transcripts." The journal designation default still applies.
- D done: `NoteConnection.init(from:)` reads an unknown `importStyle` as nil (Transcript); a schema-1 AI cache keeps its passage summaries and drops collections (another model's cache is still discarded).
- E done: `AppModel.showsAIFolders` (Mac, Library AI on, folders exist). Otherwise the drawer shows Inbox + the disk tree with disclosure, folder menus, Move to Folder and New Folder… (All Notes menu, iOS "…" menu). File › New Folder… ⇧⌘N is back and disabled while AI folders replace the tree (picked over creating an invisible folder). `LibraryAIController.onChange` (revision or enabled) clears a vanished or hidden folder filter. iOS AI tab: "Related notes, Summarize, Ask this note and Send to Personal OS are available in EC Pad on your Mac…" (Related notes no longer shows on iOS, where no index exists).
- F done: new Meetings copy; a taxonomy rebuild needs >25% and ≥ 3 changed notes; default backoff waits get 0–25% jitter (`AIClient.jitter`, injectable; `Retry-After` unchanged).
- G done: send statuses also show in the footer (`journalStatus`; "Sending…" stays until the result, which auto-clears after 8 s, as do refusals); `canSendToPersonalOS` disables ⌥⌘P and the button mid-send; `saveToken` during a send leaves it running and says "Token saved; the send in progress will finish."
- H done: `askNote(path:question:text:)` builds chunks from the editor's flushed text.
- I done: `LibraryAIController.canAsk` (enabled, not paused, analyzed) gates the ⌘K row; `cancel()` keeps `answer`, which clears on a new ask, library change, model change or disabling.
- Verified after each commit: XcodeGen, macOS and iOS Simulator (device id) builds and the full macOS suite (354, 358, then 360 tests, 0 failures) with zero compiler warnings (only the AppIntents metadata notice). New tests: prose placement with and without a title (first line and drawer title unchanged), journal days, therapy regions; Journal folder without a key; unknown-style JSON fixture; schema-1 summaries kept; drawer state with AI on/off and a vanished folder filter; tiny-library rebuild; jitter; send disabled mid-send with footer status and token wording; edit-then-ask input; answer kept across edits and Ask hidden while paused. Inspected `apple/build/snapshots/window-open-{light,dark}.png` (AI rows) and `window-open-tree-{light,dark}.png` (Inbox, Personal, Work with chevrons). Logs `/tmp/ec-pad-fixes-{macos,ios,tests}.log`.
- Not done: no live run (safety rules); builds not staged or installed. Rollback safety only helps from this build onward: builds 29–34 already on disk still fail on an unknown style.

### Review: journal auto-date and titles

- Auto-date (`feat(apple): date journal entries automatically`): `EditorController.willType` sees typed text before it lands (macOS `insertText(_:replacementRange:)` without marked text, iOS `shouldChangeTextIn`), never loads or the editor's own `replace`. In the journal with “Date entries automatically” on (new `autoDates` in the JournalNote JSON, default on, Note Settings › Journal), the first keystroke with a visible character on a day with no level-2 heading for it becomes `JournalNote.autoDateEdits`: today's `## yyyy-MM-dd` at ⌘J's place (`TherapyNotesCollection.insertion`, now the exact point `inserting` uses) plus the keystroke, as one undo group. Rule: at the new-entry position (the blank lines or line start where the heading goes: top of a newest-first journal, end of an oldest-first one, an empty note) the text goes under the heading after a blank line, with a blank line kept before the next day; anywhere else (inside an older day, the title, the end of a sentence with no line break) the heading is still added in date order and the typed text and caret stay put. Bare whitespace, deletions and a selection across the insertion point never date. Cost: a path compare plus a cached "dated today" flag keyed by day and `ECBackedTextStorage.headingEditCount`, which bumps only on edits that insert/delete `#`, backticks, tildes or line breaks, replace everything, or touch a line starting with heading/fence markup.
- Titles (`feat(apple): title journal entries with Claude`, Mac): every journal edit restarts a 60 s idle task; it saves, then picks today or a day whose prose hash differs from the session's first-edit baseline, untitled (`###` as the first non-blank line under the date), with ≥ 40 words of the writer's own prose (`JournalTitles.prose` drops headings, `[Open in Granola](…)` lines, Claude summary blocks by heading or bold label, and Supporting excerpts). One structured request (`LibraryAIController.requestForNoteTitle`, schema `{title}`, untrusted-data framing, ≤ 6,000 characters of that day's prose only) per day and revision, even on failure. Valid titles are non-empty, ≤ 60 characters, one line, no `#*_[]()<>`, not the first line again; failures log shape only (category journal-titles). Open journal: an undoable `editor.replace` only if the text is still exactly what was sent (marks dirty, autosaves); closed: `store.updateFile` guarded by the same text. The titled (day, normalized prose hash) goes in the JournalNote JSON (newest 120 days, cleared when the journal moves to another note), so a deleted title is not re-added until the words change. “Title my entries” toggle (default on) in Note Settings › Journal.
- Verified after each commit: XcodeGen, macOS and iOS Simulator (device id) builds with zero compiler warnings (only the AppIntents metadata notice), full macOS suite (370, then 381 tests, 0 failures). New tests: auto-date pure cases (newest-first top caret, oldest-first end, inside an older day, title-only, empty, dated → nil, deletion/whitespace/straddling selection → nil), `headingEditCount`, typing "H" into a newest-first journal (heading + "H" under the title, autosaved, undo removes typing then heading+letter), heading removed then re-added mid-sentence (one undo step), toggle off persisted, ordinary note untouched; titles: prose exclusions and word count, title detection, validation, placement, candidates (today/edited/40 words/titled hash/normalized hash), request framing, open-note title from that day's prose only (autosaved, undoable, deleted title not re-added), no request when titled/short/off/no key, stale reply discarded then the new revision titled, closed journal updated on disk only when unchanged. Typing benchmark unchanged (typing-650k 2.57 then 2.62 ms vs 2.65 ms at 6c28503, typing-5k 1.03–1.06 vs 1.17); a dated journal types at 0.43 ms per key in the test build. Logs `/tmp/ec-pad-autodate-{macos,ios,tests}.log`.
- Not done: no live run (safety rules), so real Claude titles and the feel of the auto-dated first keystroke are unverified; titles are Mac-only (iOS has no Claude path for notes); no build staged or installed.

- [ ] Call Sheet integration (proposal below, awaiting Eddie)

### Review: builds 34–37

- Installed builds 34 (journal folder defaults, ⌘K Ask), 35 (review fixes), 36 (auto-dating, Claude titles, Granola template notes verbatim without links) and 37 (journal review fixes: title-based duplicate guard, new-entry-only auto-date, keystroke-only interception, quiet title insertion). Each staged under `apple/build/releases/1.0-<n>/` with a rollback copy. 395 tests green, zero compiler warnings. The running app was still build 28 at 17:10; every live check is still owed to a reopen.

### Review: builds 30–33

- Installed builds 30 (Send to Personal OS), 31 (note AI tab), 32 (concurrent analysis + backoff) and 33 (journal designation, ⌘J, same-day merge) to `~/Applications/EC Pad.app`, each staged under `apple/build/releases/1.0-<n>/` with a rollback copy. The running app was still build 28 through 15:50; every live check is owed to a reopen.

### Proposal: EC Pad as a Call Sheet evidence source (needs Eddie's go-ahead; touches personal-os)

Personal OS's Daily Call Sheet (personal-os/src/lib/call-sheet/) ranks people to reach out to from
evidence cues. Today the only sources are iMessage and WhatsApp: `CallSheetSource = "imessage" | "whatsapp"`,
`SOURCES` in policy.ts, `CapturePerson.messages` (guid, sentAt, fromMe, text) → `extractCallSheetCues`
(Claude, quotes only from supplied messages) → `EvidenceCue[]` on the sheet.

Idea: notes are the richest signal about who Eddie is thinking about. Add `"ecpad"` as a third source:
- **Personal OS (small, no schema change):** widen `CallSheetSource` to include `"ecpad"`, add it to
  `SOURCES`, the settings/source-health UI and `CaptureConfig.sources`. `sourceData` is already Json.
  The cue prompt gets one sentence: "ecpad messages are the owner's own note excerpts (fromMe), not a
  conversation; suggest topics, never infer obligations from them."
- **EC Pad (Mac):** a `CallSheetSync` next to the dating export, reusing its pairing/token pattern:
  pull `GET /api/capture/call-sheet` (people + identityKeys), find each person's name in the saved
  notes Eddie selected for this purpose (same folder/note selection UI as Dating), and POST
  `CapturePerson` records with `messages` = the matching paragraphs (guid = chunk id + offset,
  sentAt = note mtime, fromMe true, ≤ 2,000 chars each, ≤ 20 per person, 90-day window), plus a
  health record. Incremental by note revision; nothing leaves the Mac for unselected notes.
- Result: the call sheet can say "You wrote about Sam's move on Sep 28 — ask how it went."

Open questions for Eddie: (1) OK to change personal-os for this? (2) Which notes may feed it: the
journal only, selected folders, or everything except Granola imports? (3) Name matching only, or also
Claude-based mention detection (costs requests per note revision)?


## 2026-09-29: Manual transcript import for sessions Granola's API cannot list

- [x] Note Settings (Mac, connected notes): "Import transcript…" sheet with date, title, optional Granola link and pasted transcript; summarizes with the connection's style and inserts the section in date order.
- [x] Never duplicate: skip API meetings whose Granola link is already in the note and mark them imported.
- [x] Tests, both builds, full suite, snapshot of the sheet; stage build 25.

### Review: Manual transcript import

- Cause of the missing 2025 sessions, established with metadata-only probes of the public API (key read from the Keychain with Eddie present): the key lists 328 notes from 2025 and the folder filter works for other folders, but twelve Therapy sessions (2025-07-07 to 2025-12-08) and at least one ad hoc C2 note are absent from both the API and Granola's own general listing; only Granola's folder view shows them. Renaming a note did not surface it and its link sharing cannot be changed. This is Granola-side; the app cannot reach those notes.
- New Note Settings action "Import transcript…" (Mac) opens a sheet: date, title, optional Granola link, pasted transcript. Batch paste: each session under a `## yyyy-MM-dd Title` line, optional link line. Sessions are parsed into speaker paragraphs, summarized with the connection's style (Claude for Summary, verbatim for Transcript), and inserted in date order among the existing `## date` sections with one blank line around each. Manual IDs go into the same durable ledger; a session already present (by ID or link) is skipped before any Claude call. Status reports added/skipped counts and summary failures by date.
- API meetings whose Granola link is already in the note are marked imported and never appended, so a later Granola fix cannot duplicate manually imported sessions.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, all 280 macOS tests (14 new import tests plus a sheet snapshot) with zero compiler warnings. Inspected `apple/build/snapshots/transcript-import-sheet-{light,dark}.png` and the regenerated note-panel settings snapshot. Logs `/tmp/ec-pad-import-{macos,ios,tests}.log`. Commits 7c0e325, 519b90c. Build 25 staged at `apple/build/releases/1.0-25/EC Pad.app`.
- Not done: no live run (safety rules); the sheet does not visibly signal that Date/link fields are ignored for batch pastes (hint only). Pending backfill and import requests for the same note replace each other; the buttons disable while one is pending.
- Next three possible improvements: a visible batch indicator in the sheet, per-session retry after a failed summary, and a Granola support ticket for the twelve hidden sessions.

### Review: Choose transcript files

- The import sheet gained "Choose files…": any number of text or Markdown files load into the batch box; a file named like `2025-09-29 Therapy.md` gets its date/title header from the name, so exported files import untouched. Unit-tested header derivation (names with and without titles, undated names, files already carrying a header, CRLF).
- Xcode was deleted and reinstalled mid-task (now Xcode 27.0, iOS 26.5 runtime). The new compiler flagged one mismatched weak capture in `AppModel.syncGranola`; the guard closure now lives outside the task. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds and all 281 macOS tests pass with zero compiler warnings (the AppIntents notice and xctest `linkd` connection chatter are not compiler warnings). Inspected `apple/build/snapshots/transcript-import-sheet-dark.png`. Logs `/tmp/ec-pad-files-{macos,ios,tests}.log`. Commit 94eec1a. Build 26 staged and installed with a rollback copy.
- A prefilled batch skeleton for the twelve hidden 2025 sessions (dates, titles, Granola links, no content) was written to `~/Desktop/therapy-2025-batch.md` for Eddie to paste transcripts into.

### Review: Typographic punctuation in quotes

- Live batch import of twelve pasted 2025 transcripts (plain ASCII files) finished at 14:30 with 3 added and 9 summary failures, every rejection `exactQuotesOK=false` with source IDs fine: Claude quotes back with curly apostrophes/quotes/dashes where the source has straight ones. Granola API transcripts already carry curly punctuation, so this never surfaced before.
- `canonicalEvidence` now matches apostrophe, double-quote, dash and ellipsis classes interchangeably and still replaces the quote with the exact source substring; paraphrases still fail. Three new tests. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds and all 284 macOS tests pass with zero compiler warnings. Logs `/tmp/ec-pad-quotes-{macos,ios,tests}.log`. Commit e612652. Build 27 installed with a rollback copy.
- Re-running the same file import retries only the nine failed sessions; the three added are skipped by their manual IDs.

### Review: Newest-first ordering

- Eddie wants the newest session at the top. Placement now follows the note's own direction (first vs last dated `##` heading): newest-first notes get new sessions above the first earlier date, oldest-first or undetermined notes keep today's before-first-later rule; the automatic Granola sync path uses the same placement instead of appending. Same-day sections keep arrival order.
- New Note Settings action "Newest first" (Mac) reorders the date sections once, preamble and section text byte-identical, one blank line between sections; refuses unsaved edits, stale content or a pending write, and reports "Already newest first" when nothing changes. No ledger changes.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, all 294 macOS tests, zero compiler warnings; inspected `apple/build/snapshots/note-panel-backfill-settings-dark.png` (Backfill, Import transcript…, Newest first, Disconnect). Logs `/tmp/ec-pad-order-{macos,ios,tests}.log`. Commits 183204d, fc88bda. Build 28 installed with a rollback copy. One existing expectation updated: a retried older meeting now lands above a newer section in a one-heading note.
- Known copy gap: the inspector still says meetings "append"; DESIGN.md untouched at 179 lines.


## 2026-09-29: Fold Supporting excerpts blocks

- [x] Spike: fold quote lines under a `**Supporting excerpts**` label to ~1 pt via hidden runs + `foldedLineHeight`; prove it offscreen.
- [x] HiddenMarkup `.folded`: one caret step, never deleted by keys, visible to selection.
- [x] Storage `restyle`, cascade correctness on edits, chunk-boundary parity.
- [x] Chevron in the list gutter; click (Mac) / tap (iOS) on the label toggles; selection setter expands folds.
- [x] DESIGN.md bullet, builds, full tests, snapshots; stage build 24.

### Review: Folded excerpts

- A `**Supporting excerpts**` label followed by quotes folds the quotes and the blank lines between them into 1 pt hidden runs (`HiddenKind.folded`); trailing blank lines stay visible so the caret always has a normal resting spot. Collapsed on every open, nothing persisted; the Markdown file is untouched. A label without quotes, or inside a code fence, is plain bold text.
- Expanded state is one attribute on the label paragraph that survives restyles and moves with edits; the fold state cascades line to line like code fences, and edits around a block (deleting the label, typing a non-quote line inside, adding a quote after a trailing blank) restyle to the same result as a fresh highlight, including across the 24k-character chunk frontier.
- A chevron drawn in the list gutter shows the state; a single unmodified click on the label (Mac) or a tap (iOS) toggles that block without moving the caret. Arrow keys cross a fold as one step, Shift-arrow selects it whole, backspace/delete never remove folded text, and programmatic selections inside a fold expand it. Known gap: a ⌘F match inside a collapsed block selects the fold instead of opening it.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, all 264 macOS tests (20 new in `ExcerptsFoldTests`) passed with zero compiler warnings. Measured folded fragments at 1.0 pt each; label 25.5 pt, trailing blank 24.5 pt. Inspected `apple/build/snapshots/excerpts-collapsed-{light,dark}.png` and `excerpts-expanded-dark.png`. Logs `/tmp/ec-pad-fold-{macos,ios,tests}.log`. Commit cc5556d. DESIGN.md stays at 179 lines. No live Simulator run.
- Build 24 staged (signed, verified) at `apple/build/releases/1.0-24/EC Pad.app`; not installed (install permission is denied in this session). It also carries this morning's first-person summary, section format and history-listing changes.
- Next three possible improvements: open a fold when ⌘F lands inside it, a menu command to fold or unfold every block in the note, and remembering expanded blocks per note.


## 2026-09-29: First-person summaries, screenshot format, older-history listing

- [x] Write connected-note summaries from my perspective (first person as the note-taker), never "the client".
- [x] Match the requested section format: date heading, meeting title, Open in Granola link, then bold category lists; no "Summary (Claude)" sub-heading in connected notes.
- [x] Ask Granola for the full history explicitly (created_after floor) when listing a connected folder, and log the listing's date span (metadata only) so missing 2025 sessions can be diagnosed.
- [x] Verify with unit tests, XcodeGen, macOS and iOS Simulator builds, full macOS tests; install the signed build per the established procedure.

### Review: First-person summaries and explicit history listing

- Connected-note sections are now `## date`, `### title`, `[Open in Granola](…)`, then the bold category lists and supporting excerpts, with no "Summary (Claude)" sub-heading (matches the requested screenshot). Existing sections are not rewritten. The manual summarize path recognizes such sections as already summarized via the fixed `**Supporting excerpts**` line, so they are never summarized twice.
- The Claude prompt now writes every point in the first person as the note-taker (the Me speaker, Eddie as the client), refers to others by name or evident role, and forbids "the client". Applies to new imports and retries only.
- Full-history listings send an explicit `created_after=2024-01-01T00:00:00Z` with the folder filter, and the metadata-only "Note sync finished" log now ends with the listed month span. Evidence gathered: the Granola Therapy folder holds 27 sessions (2025-07-07 to 2026-09-28) while the public API has only ever listed the 2026 ones; the desktop cache is encrypted and no key exists outside the app Keychain, so the API could not be probed directly. If the span still starts at 2026-01 after this build syncs, the public API index lacks 2025 and a different source is needed.
- Yesterday (2026-09-28) the app kept syncing every 15 minutes; the connection ledger committed a 15th import at 21:12, most likely that session. One listed meeting still has no transcript in the API and is retried automatically.
- Verified: XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, all 244 macOS tests passed, zero compiler warnings (existing AppIntents notice remains). Logs `/tmp/ec-pad-first-person-{macos,ios,tests}.log`. Commits ea4c449, 49035c0, 4f3b892. No private-note reads, desktop input/capture or push.
- Build 23 is staged at `apple/build/releases/1.0-23/EC Pad.app` (signed, verified) but NOT installed: the tool permission for quitting and replacing the running `~/Applications/EC Pad.app` was denied this session. Install by quitting EC Pad, copying the staged app over `~/Applications/EC Pad.app`, and reopening; then unlock and choose Backfill older meetings.
- Next three possible improvements: import 2025 sessions from another Granola source if the API index confirms the gap, per-meeting retry for the unavailable transcript, and resumable summaries.


## 2026-09-28: Restore missing sections in partially populated notes

- [x] Reproduce stale import history skipping deleted sections when some meetings remain.
- [x] On explicit backfill, reconcile saved history against source links/date headings, back up history, and preserve existing writing; keep automatic sync append-only.
- [x] Verify recovery, deduplication, edited sections and stale-write safeguards; run both builds/full tests and install.

### Review: Recover partially missing imports

- User sees two meetings, while live metadata logs at 17:17 report 13 previously imported and zero additions. Reproduced with a previously imported section removed but another section retained: existing backfill wrote nothing. The prior title-only recovery stopped applying once new content was appended.
- Explicit backfill now checks previously imported meeting details against retained date headings or source URLs before skipping them. Only absent sections have their imported ID released for restoration, with a durable history backup first. Existing body text is never rewritten, edited titles/date formats are conservatively retained, pending writes and stale expected text block restoration. Automatic sync continues to respect removed sections. Date-only matching is deliberately conservative for multiple meetings on the same day; matching date headings retain the import even if its original title/link was edited away.
- Added reproduction plus preservation/stale-content/interrupted-write tests. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds and all 243 macOS tests passed; zero compiler warnings (existing AppIntents notice remains). Logs `/tmp/ec-pad-partial-restore-{red,macos,ios,tests}.log`; result `apple/build/Logs/Test/Test-ECPad-2026.09.28_17-21-14--0400.xcresult`. Inspected regenerated synthetic offscreen `apple/build/snapshots/note-panel-backfill-settings-dark.png`. One initial command used the wrong working directory and changed nothing; the real regression then failed as expected before the fix. No code reverted.
- Installed/reopened signed build 22 normally; release `apple/build/releases/1.0-22/EC Pad.app`, rollback `apple/build/releases/rollback-20260928-172211/EC Pad.app`. Live recovery requires unlock and explicit Backfill; no claim that missing sections are already restored. No private-note reads, desktop input/capture or force quit. Older meetings omitted by Granola's public API remain unresolved.
- Next three possible improvements: per-meeting durable identity for same-day edited sections, historical API omission diagnosis, and resumable summaries.

## 2026-09-28: Keep backfill available during automatic sync

- [x] Let the note backfill action queue during an active sync and identify queued requests clearly.
- [x] Verify same-note queuing without duplicate imports, both builds, full tests and offscreen previews; install.

### Review: Selectable backfill

- Removed the same-note syncing disable condition. During any sync, the enabled action reads Queue backfill; only an already queued request (or unavailable editor/library) disables it. Queued state takes precedence over active-sync state. A help hint explains when it starts; import behavior is unchanged.
- Added a regression holding an automatic same-note Claude request open, queuing backfill, then verifying a fresh folder check with exactly one summary/write and cleared queue state. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds and all 240 macOS tests passed, zero compiler warnings (existing AppIntents notice remains). Logs `/tmp/ec-pad-backfill-button-{macos,ios,tests}.log`; result `apple/build/Logs/Test/Test-ECPad-2026.09.28_17-02-03--0400.xcresult`. Inspected regenerated synthetic offscreen `apple/build/snapshots/note-panel-backfill-settings-dark.png`.
- Installed/reopened signed build 21 normally; release `apple/build/releases/1.0-21/EC Pad.app`, rollback `apple/build/releases/rollback-20260928-170301/EC Pad.app`. No private-note reads, desktop input/capture, force quit, or reverted code. The missing historical API meetings remain a separate unresolved issue.
- Next three possible improvements: cancel active imports, resume interrupted summaries, and diagnose historical API omissions.

## 2026-09-28: Accept valid summary length and preserve unchanged connections

- [x] Remove the brittle requested-point-count rejection while keeping per-point evidence checks.
- [x] Keep connection revisions stable when folder/style is unchanged.
- [x] Reproduce both cases, verify both builds and all tests, install and observe the live result.

Build 19 live diagnostics: at 16:50:35 the response was rejected solely because it contained 14 points against the requested target of 12. Earlier cancellation had libraryAvailable=true, noteReady=true, connectionUnchanged=false. Do not conflate a requested summary length with invalid content, and unchanged setting selections should not replace connection revisions.

### Review: Summary acceptance and unchanged selections

- Removed the soft 12-point target as an import validity gate: all supported points are retained, with the existing provider output-token budget and individual text/evidence checks. Quotes can resolve to the actual original text despite whitespace formatting; a mistaken source ID is corrected only when the quote uniquely resolves elsewhere in the supplied passages. Paraphrases/invented evidence remain rejected.
- Re-selecting the same folder/style no longer changes connection revisions, clears status or queues duplicate work. Real configuration changes still invalidate the old import. Live diagnostics showed a connection-change cancellation with an available library and writable note.
- Reproduced the point-count rejection, unchanged-setting revision changes and quote whitespace/source-ID issue before fixing them. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds passed; all 239 macOS tests passed, zero compiler warnings (existing AppIntents notice remains). Logs: `/tmp/ec-pad-summary-validity-{macos,ios,tests}.log`; result `apple/build/Logs/Test/Test-ECPad-2026.09.28_16-54-25--0400.xcresult`. Existing offscreen snapshots regenerated; no visual changes or reverted code.
- Build 19 live run did successfully append one meeting at 16:51:40 (confirmed by durable imported-ID count increasing from 12 to 13); one summary still failed after the count/quote checks. Installed/reopened signed build 20 normally at 16:55:20 to verify the remaining fix. Release `apple/build/releases/1.0-20/EC Pad.app`; rollback `apple/build/releases/rollback-20260928-165520/EC Pad.app`. No private note reads, desktop input/capture or force quit.
- Live build 20 verification at 16:57:08: 14 available, 12 previously imported, 1 added, 1 unavailable, zero summary failures. The first response failed quote checking; its bounded retry succeeded. Durable imported-ID count increased from 13 to 14 with no pending write (one historical ID is outside the current folder results). Combined with the build 19 successful append, both previously blocked summaries were saved. The API-unavailable transcript and missing 2025 folder results remain unresolved.
- Next three possible improvements: resolve historical API omissions, resume summary work after interruption, and cancel active imports without disconnecting.

## 2026-09-28: Identify the remaining live summary rejection

- [x] Record content-free validation reasons and cancellation guard states.
- [x] Run both builds and full tests; install a diagnostic build and inspect a live retry if available.

Live build 18 evidence: Claude returned HTTP 200; one attempt was cancelled. The subsequent completed attempt reported 14 available, 11 previously imported, zero added, one unavailable transcript and two failed summaries after their bounded retries. The precise rejection reason is not yet known; do not claim repaired backfill.

### Review: Diagnostic build for unresolved backfill

- Added metadata-only reasons for JSON shape, point count, category/text/evidence validation, source-ID/quote mismatches, truncated/empty provider responses, and cancellation guard state. No validation behavior was relaxed and no content/keys/paths are logged. This is diagnosis, not a claimed backfill repair.
- XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 236 macOS tests passed with zero compiler warnings (existing AppIntents notice remains). Logs: `/tmp/ec-pad-summary-diagnostic-{macos,ios,tests}.log`; result: `apple/build/Logs/Test/Test-ECPad-2026.09.28_16-47-50--0400.xcresult`. Existing offscreen snapshots regenerated; no visual changes. No reverted code.
- Installed/reopened signed build 19 normally. Release `apple/build/releases/1.0-19/EC Pad.app`; rollback `apple/build/releases/rollback-20260928-164842/EC Pad.app`. Asked for one unlocked live retry to determine the actual rejection cause. No desktop input/capture, private-note file reads or force quit.
- Next three steps: capture the live failure reason, reproduce that specific case, then implement and verify the matching fix.

## 2026-09-28: Repair rejected Claude summaries and cleared-note backfill

- [x] Use schema-constrained Claude output for note summaries, short evidence IDs, and safe JSON fence handling; keep evidence checks.
- [x] Allow explicit backfill to restore an empty/title-only note, preserving a backup of its import history and all nonempty writing.
- [x] Verify API request shape, malformed/grounding responses, restoration safeguards, both builds and full tests; install.

Evidence: build 17 logs show repeated HTTP 200 Claude responses rejected as invalid JSON/shape or ungrounded evidence. User's supplied screenshot shows a title-only note while the external ledger counts 11 imported meetings. Speed/progress was not the actual remaining blocker. No Writing files were inspected.

### Review: Recover empty notes and rejected summaries

- Added documented Claude `output_config.format` JSON schema for note-summary requests only, short source IDs, exact outer JSON-fence handling and one bounded format/evidence retry. Removed a prompt contradiction that suggested a category outside the chosen style. Exact quote/category validation remains mandatory; invalid summaries are never saved. Connected-note imports continue to later meetings after an unreadable/unverified summary and leave failed IDs eligible for retry.
- Explicit note backfill restores import history only when the coordinated destination is empty or a single H1 title; prior history is backed up outside Markdown. Any body writing is retained, stale expected text and interrupted writes block resetting history. Automatic sync never restores deleted material and now pauses a cleared note with an actionable backfill message. Counts say previously imported rather than claiming the content remains in the note.
- Reproduced JSON-fence rejection and cleared-note skipping before fixes. XcodeGen, macOS and iPhone 17 Pro Max Simulator builds passed; all 236 macOS tests passed with zero compiler warnings (existing AppIntents notice remains). Logs: `/tmp/ec-pad-summary-repair-{macos,ios,tests}.log`; result: `apple/build/Logs/Test/Test-ECPad-2026.09.28_13-06-37--0400.xcresult`. Inspected the regenerated synthetic `apple/build/snapshots/note-panel-backfill-settings-dark.png`. Corrected a missing folder name in the new mocked API fixture before the final run; also fixed two compile errors and regenerated the project to include the new schema source.
- A separate synthetic live-connection check did not complete outside the app and was stopped with TERM. It produced no verified result; live import success is not claimed. No private note files were read, no desktop input/capture was used, and no live transcript was submitted by a diagnostic. Provider format follows `https://platform.claude.com/docs/en/build-with-claude/structured-outputs`.
- Installed/reopened signed build 18 after normal termination, verified installed version/process. Release: `apple/build/releases/1.0-18/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-130734/EC Pad.app`. User must unlock and explicitly backfill to restore cleared content. Missing historical API results remain unresolved. No force quit, push or unrelated reverts.
- Next three possible improvements: diagnose historical API omissions, cancel a running backfill, and resumable summary work after interruption.

## 2026-09-28: Reduce stalled-looking Granola summary work

- [x] Batch transcript passages into bounded Claude requests, preserving complete coverage and evidence validation.
- [x] Show actual folder availability, imported/skipped counts and summary phases; add content-free timing diagnostics.
- [x] Verify regression tests, both builds and full suite; install under existing authorization.

Investigation: the API returns 14 Therapy meetings (11 already imported, one empty transcript, two remaining transcripts of roughly 36k characters each). The user-supplied December 8, 2025 share page exists, but that meeting is absent from both folder and date-filtered public API listings. The UUID share ID is rejected by the public note endpoint (400); its schema requires a not_ ID. No API cutoff or cause for the missing history is established. Old summarization sends each 6k passage separately, then reduces results, without exposing this work in note progress. Live diagnostics used metadata/counts, never read Writing files or sent test Claude requests.

# EC Pad — plan

### Review: Faster and clearer summary imports

- Bounded groups of eight evidence passages (up to 48k transcript characters) replace one serial Claude call per 6k passage. Full input is preserved, long transcripts still reduce in bounded groups, quotes remain validated and cancellation guards remain intact. A ~36k-character regression reproduced eight requests before the change and passes with one afterward. Long-transcript coverage checks every character, request bounds and the final reflection across multiple reductions.
- Progress separates meetings returned by Granola, previous imports, remaining work, new additions and unavailable transcripts, and surfaces reading/combining phases. Completion says folder check finished rather than claiming all dates are present. Added metadata-only request timing/status and sync error/count logs; no keys, bodies, titles or paths are logged.
- XcodeGen, macOS and iPhone 17 Pro Max Simulator builds passed; all 230 macOS tests passed, zero compiler warnings. Existing AppIntents metadata notice remains. Logs: `/tmp/ec-pad-summary-batching-{macos,ios,tests}.log`; result: `apple/build/Logs/Test/Test-ECPad-2026.09.28_12-15-33--0400.xcresult`. Inspected the regenerated synthetic offscreen `apple/build/snapshots/note-panel-backfill-settings-dark.png`; no layout changes. Two initial editing commands used the wrong working directory and made no changes; the expected failing regression was then run correctly. No code changes were reverted.
- Installed/reopened signed build 17 after normal termination under existing authorization. Release: `apple/build/releases/1.0-17/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-121630/EC Pad.app`. Live completion awaits unlock; missing 2025 meetings remain unexplained API omissions, not claimed fixed. No desktop input/capture, Writing reads, test Claude requests, force quit or push.
- Next three possible improvements: resolve API access to historical meetings, cancel an active backfill, and resume partial long summaries after interruption.

## 2026-09-28: Continue backfill past unavailable transcripts

- [x] Skip empty/not-found transcripts without consuming import history; continue remaining meetings and report partial completion.
- [x] Verify both import styles, retry/deduplication, both builds, full tests and offscreen previews; install.

### Review: Missing transcripts do not stop backfill

- Connected-note imports skip whitespace/empty transcripts and transcript-endpoint 404s, then continue later meetings. Neither case calls Claude, writes a placeholder or consumes the meeting ID. Retry imports recovered transcripts exactly once. Authentication, rate-limit, malformed-response and other errors still surface normally.
- Completion reports added counts and unavailable-transcript counts, with up to three bounded meeting titles to identify the skipped sessions. Partial runs never claim Up to date. All-empty runs explicitly show zero imports; deferred runs preserve partial results. Both Summary and Transcript styles and the legacy collection route share this behavior.
- Confirmed the endpoint and response shape against official `https://docs.granola.ai/api-reference/get-transcript.md`; no endpoint change was needed. The screenshot establishes an empty usable transcript, not why Granola lacks it. No live/private meeting contents were read for diagnosis.
- Verified XcodeGen, macOS/iPhone 17 Pro Max Simulator builds and all 229 macOS tests, zero failures or compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-missing-transcripts-{macos,ios,tests}.log`. New fixtures cover both styles, empty/404 transcripts before a valid meeting, later recovery without duplication, all-unavailable status and no Claude access for unavailable input. Corrected actor isolation on the new test's local fixture helper before the successful full run.
- Existing synthetic offscreen previews regenerated, including `apple/build/snapshots/note-panel-backfill-settings-{light,dark}.png`; layout remains unchanged. No changes reverted, real notes read, desktop input/capture or test AI requests sent.
- Installed/reopened signed build 16 after normal termination under existing authorization. Release: `apple/build/releases/1.0-16/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-115000/EC Pad.app`. Verified installed signature/version and running executable. No force quit or push.
- Next three possible improvements: links to unavailable Granola meetings, per-meeting retry, and optional reviewed fallback to Granola's saved notes when no transcript exists.

## 2026-09-28: Request only the connected Granola folder

- [x] Use documented folder_id filtering on every page of connected-note imports and backfills.
- [x] Verify pagination, membership safeguards, no unfiltered fallback, both builds and all tests; install.

### Review: Folder-scoped Granola requests

- Corrected an outdated assumption in GranolaClient. Current official documentation (`https://docs.granola.ai/api-reference/list-notes.md`, retrieved September 28) supports `folder_id` and `page_size` up to 30. Each connected-note and legacy-collection list page now sends its selected folder and page size 30, including subsequent cursor requests. Normal individual-file import behavior is unchanged.
- Retained exact detail-membership checks before fetching transcripts, since Granola's folder filter includes child folders. Errors surface without falling back to an account-wide request. Existing content/history is preserved. Progress now describes finding meetings in the selected folder.
- Verified XcodeGen, macOS/iPhone 17 Pro Max Simulator builds and all 227 macOS tests, zero failures or compiler warnings; existing AppIntents metadata notices remain. Logs: `/tmp/ec-pad-folder-filter-{macos,ios,tests}.log`. New tests cover filter retention across opaque cursors, old-meeting backfill, excluded-folder transcript protection and no fallback on a rejected filter. Offscreen note-panel previews regenerated by the full suite; no layout changes.
- Installed/reopened signed build 15 after normal termination under existing authorization. Release: `apple/build/releases/1.0-15/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-114512/EC Pad.app`. Verified installed signature, version and running executable. No private-note reads, desktop input/capture, live test API calls, force quit or push. No changes reverted.
- Next three possible improvements: folder-scoped individual-file imports, incremental updated-note checks, and cancelable backfills.

## 2026-09-28: Explicit note backfill and progress

- [x] Add a note-scoped full-history backfill action, queue behind running syncs, and show real progress.
- [x] Preserve saved content/import history and verify scoped writes, queuing, progress, both builds, full tests and previews; install.

### Review: Backfill and sync visibility

- Per-note Backfill older meetings scans all available dates for that destination only. New connections use the same scoped route; requests queue behind current work instead of being silently dropped. Queued requests retain their connection revision and library guards, and newer queued requests supersede older requests for the same path.
- Progress distinguishes listing, checking membership, fetching transcripts and Claude summarization; completion reports all dates checked and the added count. The panel explains immediate connection sync and 15-minute checks while open/unlocked. Saved edits/import ledgers remain authoritative: existing imports are skipped, never converted or duplicated by backfill. Explicit backfill flushes pending editor saves first; append guards still defer failed/unsaved edits.
- Verified XcodeGen, macOS/iPhone 17 Pro Max Simulator builds and all 225 macOS tests, zero failures or compiler warnings (existing AppIntents metadata notices remain). Result bundle: `apple/build/Logs/Test/Test-ECPad-2026.09.28_11-25-03--0400.xcresult`; summary `/tmp/ec-pad-backfill-results.json`. Tests cover scoped writes, all-history requests, deduplication, queued work, disconnection cancellation and live Claude-stage status with mocked responses. Corrected a new test's URL assertion: an unfiltered first page has no query string.
- Inspected synthetic offscreen `apple/build/snapshots/note-panel-backfill-settings-dark.png`; light/dark snapshots regenerated. No real notes read or external AI requests made during development. No changes reverted.
- Installed/reopened signed build 14 after normal termination under existing authorization; verified signature, version and running executable. Release: `apple/build/releases/1.0-14/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-112613/EC Pad.app`. No force quit, push or desktop input/capture.
- Next three possible improvements: retry failed individual meetings, reviewable conversion of previously imported transcripts, and canceling a long backfill.

## 2026-09-28: Date parents in note contents

- [x] Nest same-level sections beneath date headings in the contents panel without changing Markdown or navigation.
- [x] Verify date boundaries, existing nesting, offscreen previews, both builds and full tests; install the update.

### Review: Date hierarchy

- Contents nests peer-level sections beneath date headings, preserving deeper headings, source text, heading IDs and navigation offsets. Date boundaries and higher-level headings reset grouping. Supports dotted, ISO, slash and written-month dates. Ordinary outlines retain their Markdown hierarchy.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 223 macOS tests with zero failures or compiler warnings (the existing AppIntents metadata notice remains). Logs: `/tmp/ec-pad-date-outline-{macos,ios,tests}.log`. The 11 outline tests also passed independently during diagnosis.
- Inspected synthetic offscreen `apple/build/snapshots/note-panel-contents-dark.png`; light/dark previews regenerated. The fixture includes dotted dates and peer sections, plus an already nested date section. No real-note reads, desktop screenshots/input or live AI calls.
- Earlier Xcode compiler-discovery runs stalled; direct clang worked while the build service was idle with blocked compiler-output pipes. Task-owned build processes were stopped normally. A later ordinary build completed without any toolchain or persistent settings changes, so the underlying transient stall is not claimed fixed. Terminal/service-mode attempts were not retained.
- Installed and reopened signed build 13 after normal termination under existing authorization. Verified installed version/signature and running executable. Release: `apple/build/releases/1.0-13/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-111451/EC Pad.app`. No force quit or push.
- Next three possible improvements: collapsible date groups, highlighting the current section, and quick contents filtering. No unrelated feature changes.

## 2026-09-28: Granola import style, not a note view

- [x] Restore the normal editable note and remove Summary / Transcript viewing behavior.
- [x] Persist Granola import style per connection; write full transcripts or Claude summaries under date/title headings.
- [x] Apply the same choice to individual meeting imports; preserve existing text/history and fail safely when summary creation fails.
- [x] Verify mocked import output, settings persistence, cancellation, both builds and full tests; install.

### Review: Granola import format

- Corrected the model: Therapy is an ordinary destination note; Transcript / Summary is the Granola import style. Removed the read-only projections, view preference loading, Edit Note detour and related UI. Notes always show their actual saved Markdown and remain editable, with contents/word count for that text.
- Each folder connection persists its import style and invalidates in-flight imports when configuration changes. Transcript appends the complete speaker paragraphs; Summary fetches the full transcript and uses the existing grounded Claude engine, then appends only its summary under the existing date/title hierarchy. Choosing a style before connecting a folder is supported. New individual meeting files use the Granola settings default; their original style is retained in the ownership ledger for later updates.
- Old view/type preferences are ignored and never interpreted as permission for automatic Claude calls. Default import style is Transcript. Claude credentials are acquired lazily only for Summary imports, after folder and current-context checks. Missing Claude setup, empty transcripts, invalid responses or stale context do not consume import history or write blank summaries. Existing notes and previously imported sessions are not rewritten when style changes.
- Connections retain their IDs/import ledgers through style changes and path remapping. Choosing a style on the old collection adopts its saved folder/history, while disconnected records stay disconnected. A style-only preference does not classify an ordinary journal as imported Granola content for Personal OS exclusions.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 220 macOS tests with zero failures or compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-import-style-{macos,ios,tests}.log`. Eight new tests cover actual saved output in both import paths, separate styles per note, no Claude access for transcripts, failed-import retry, changed-style cancellation, persistent history, legacy connections, and normal editing despite obsolete view preferences.
- Inspected synthetic offscreen `apple/build/snapshots/note-panel-summary-import-settings-dark.png`; light/dark settings/window snapshots regenerated. Updated a legacy ordinary-import fixture to provide the transcript now requested by the explicit Transcript format. Reverted the earlier viewing-mode implementation as requested; no unrelated changes reverted. No real-note reads, desktop screenshots/input or live Claude calls.
- Installed and reopened signed build 12 after normal termination under existing authorization. Verified installed version/signature and PID 32815. Release: `apple/build/releases/1.0-12/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-104801/EC Pad.app`. Next three possible improvements: reviewable conversion of existing sessions, custom summary instructions, and individual-session retry controls.

## 2026-09-28: Remove special therapy note types

- [x] Remove the type selector and automatic therapy classification; keep Summary / Transcript.
- [x] Preserve existing notes, summaries, view preferences and connected-folder history.
- [x] Verify compatibility, both builds, full tests and offscreen previews; install the simplified update.

### Review: Ordinary notes, two views

- Removed the Type selector, General/Therapy classification and automatic name/filename recognition. All new summaries use the general, content-aware format. Summary / Transcript remains the only content-view choice. Existing notes named Therapy Notes are ordinary files; their names, content and existing summaries were not changed.
- Build 10's obsolete type metadata is ignored while saved view choices still load. Both build 9's string map and build 10's structured preferences remain compatible. Existing legacy collection setup uses generic Folder / Existing Collection wording; its connection and import history remain intact. Legacy summary headings are still recognized to preserve readability and avoid duplicates.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 222 macOS tests with zero failures or compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-simple-notes-{macos,ios,tests}.log`. Regression tests cover old preference formats, ignored types, and general extraction in a note titled Therapy Notes without changing its title or transcript.
- Inspected synthetic offscreen `apple/build/snapshots/note-panel-settings-dark.png`; related light/dark previews regenerated. No real-note reads, desktop screenshots/input or live Claude calls. Removed the prior type feature as requested; no unrelated changes reverted.
- Installed and reopened signed build 11 after normal termination under existing authorization. Verified installed version/signature and PID 6932. Release: `apple/build/releases/1.0-11/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-103511/EC Pad.app`. Next three possible improvements remain optional automatic summaries, direct summary editing and reviewable regeneration.

## 2026-09-28: Therapy is a note type

- [x] Separate General / Therapy note type from Summary / Transcript view.
- [x] Recognize the existing Therapy Notes note and choose therapy-specific Claude extraction automatically.
- [x] Verify metadata migration, preservation, cancellation, previews, both builds and all tests; install.

### Review: Therapy note identity and type

- Added General / Therapy as a per-note type, independent of the existing Summary / Transcript view. Create Summary selects the type's extraction format automatically. Therapy uses supported themes, reflections, therapist observations, agreed next steps and questions raised; General retains its general-purpose categories.
- Recognizes the existing Therapy Notes title, canonical therapy-notes.md filename and legacy therapy connection. Recognition happens on open and after a titled save, then persists so in-app moves/renames retain the type. Explicit General overrides recognition. A type change cancels an in-flight summary and never rewrites original content or existing summaries.
- Migrates build 9's view-only preference map on the next settings write, retaining view choices. Types and views share library-local metadata outside Markdown; remapping preserves both. Corrupt metadata is not overwritten.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 224 macOS tests with zero failures or compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-note-type-{macos,ios,tests}.log`. Tests cover specific recognition, legacy preference migration, independence/persistence/remapping, automatic therapy extraction, explicit override and cancellation without file changes.
- Inspected synthetic offscreen `apple/build/snapshots/note-panel-therapy-settings-dark.png`; both light/dark previews regenerated. No real-note reads, desktop screenshots/input or live Claude calls. No changes reverted.
- Installed and reopened signed build 10 after normal termination under existing authorization. Verified installed version/signature and PID 98738. Release: `apple/build/releases/1.0-10/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-103126/EC Pad.app`. Next three improvements: optional automatic summaries, editing a summary directly, and reviewable regeneration.

## 2026-09-28: Summary or Transcript viewing

- [x] Replace the summary-style menu with a per-note Summary / Transcript viewing choice.
- [x] Keep complete Markdown saved, show only the selected content, and retain an explicit editing action.
- [x] Verify source preservation, navigation, remembered choice, offscreen previews, both builds and all tests; install the update.

### Review: Summary / Transcript

- Replaced the Therapy notes / Summary style picker with exactly Summary and Transcript. The choice controls a read-only view of the open note and is remembered per note/library; it follows in-app moves and renames. Claude's Create Summary action appears in Summary view, using the general format and existing connection. Existing therapy summaries remain readable without a separate menu choice.
- `NoteContentView` projects the chosen content while keeping date/title headers. Summary prefers an existing Claude summary, then Granola's saved notes; missing summaries/transcripts have explicit empty states. Original Markdown, manual text and complete transcripts stay saved. Edit Note returns to the complete editable file. Formatting commands are disabled while viewing a projection; contents navigation and word count refer to the displayed text. AI source citations return to the complete source for exact navigation.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 220 macOS tests with zero failures or compiler warnings (existing AppIntents metadata notice remains). Logs: `/tmp/ec-pad-content-mode-{macos,ios,tests}.log`. Tests cover mutually exclusive views, same-day sessions, missing sources, Unicode/fences, metadata persistence/remapping/corruption, summary creation from preview and unchanged source files after switching views/saving.
- Inspected offscreen `apple/build/snapshots/window-summary-view-light.png` and `window-transcript-view-dark.png`, plus regenerated settings/summary previews. All fixtures are synthetic. No real note contents, desktop screenshots/input or live Claude requests were used.
- Installed and reopened signed build 9 after a successful normal app termination under existing authorization. Verified installed version, signature and PID 87792. Staged release: `apple/build/releases/1.0-9/EC Pad.app`; rollback: `apple/build/releases/rollback-20260928-102612/EC Pad.app`. No force quit or push.
- No changes reverted. During review, kept the source editor's editable state independent of the lock so it remains editable after unlock. Next three improvements: optional summaries after import, editing a summary directly in its view, and reviewable regeneration.

## 2026-09-28: Integrate approved Personal OS connector

- [x] Commit universal Granola summaries, then merge the approved dating-intake branch without replacing either feature.
- [x] Verify combined macOS/iOS builds and all tests, then prepare the signed update.
- [ ] Pair Personal OS and select journals in the installed app after delivery; no setup or private-source transfer claimed.

### Review: Combined native delivery

- Merged approved connector head `1684299` after committing universal Granola summaries as `2ebbff7`. Both implementations remain intact. Settings now includes the separately tested Personal OS pairing and selected-journal controls; no pairing, source selection or private-source transfer was performed here.
- Regenerated Xcode project and verified macOS and iPhone 17 Pro Max Simulator builds plus all 212 macOS tests. Zero failures or compiler warnings; existing AppIntents metadata notices remain. Logs: `/tmp/ec-pad-combined-{macos,ios,tests}.log`. Existing offscreen previews regenerated from synthetic fixtures; inspected summary/settings previews during this change.
- Signed version 1.0 (8) is staged at `apple/build/releases/1.0-8/EC Pad.app` and signature-verified at `/Users/eddie/Applications/.EC Pad update.app`. The previous prepared build 7 is retained in `apple/build/releases/prepared-1.0-7/EC Pad.app`. Installed build 5 closed on its own after packaging. Rechecked that no EC Pad process remained, then used the existing explicit installation/relaunch authorization to install and reopen build 8. Verified installed version, signature and running executable. Rollback: `apple/build/releases/rollback-20260928-101702/EC Pad.app`. No force quit, desktop screenshots/input or private note reads.
- Merge required no conflict resolution. Kept DESIGN.md under 180 lines. No changes reverted. Next three steps: pair the approved Personal OS connector, choose journals for export, and verify the first user-triggered sync.

## 2026-09-28: Summaries for every Granola note

- [x] Make general summaries the default for every note, with therapy as an optional format.
- [x] Support Granola notes without an imported transcript, accurately label the source, and preserve the originals.
- [x] Verify general extraction for individual imports and folder collections, both builds and full tests; package the update.

### Review: All Granola notes

- General Summary is now the default on each opened note, with key points, decisions, next steps and open questions; Therapy notes remains an explicit option. The action is named Summarize Note and works with individual imports and collections from any folder.
- Full transcripts take precedence. When an individual import contains only Granola's saved Summary, Claude reads those saved notes and the result explicitly says a full transcript was not included. Original sections and text remain intact. Nested/date headings inside Granola summaries are retained; metadata-only imports are not sent to Claude.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and 199 macOS tests with zero failures and compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-all-summaries-{macos,ios,tests}.log`. Synthetic fixtures cover both import types, general extraction, multiple sessions on the same date, preservation and duplicate prevention. No real notes or live Claude calls.
- Inspected offscreen `apple/build/snapshots/note-panel-settings-light.png` and `granola-note-summary-dark.png`. A regression test caught repeat-summary detection after nested date headings; corrected before final verification. No unrelated changes reverted.
- Build 8 is ready for packaging alongside the separately approved Personal OS connector. The installed build 5 remains open; no force quit or live app replacement. Next three improvements: optional summaries after import, custom formats, and reviewable regeneration.

## 2026-09-28: Claude transcript summaries inside notes

- [x] Add session-aware, fully chunked Claude extraction with therapy/general formats and exact evidence validation.
- [x] Add an explicit note-panel action that inserts summaries above transcripts, skips existing summaries, and cancels stale work.
- [x] Verify synthetic summaries, preservation, lifecycle safety, offscreen UI, both builds and full tests; package the update.

### Review: Summaries inside transcript notes

- Note Settings now offers Claude summary with Therapy notes and Summary formats. The explicit action uses the existing Claude key/model without enabling library-wide analysis. Therapy notes extract supported themes, personal reflections, therapist observations, agreed next steps and questions actually raised; unsupported categories are omitted. Prompts prohibit invented diagnoses, advice, commitments or speaker roles.
- ISO-dated Granola collection sessions are summarized individually; individual imports use their Transcript section; plain pasted transcripts are supported. Long sessions are fully chunked and extracted before bounded reduction. Every generated point requires exact source evidence, and reductions may only reuse supplied evidence. The saved note includes supporting excerpts with inline formatting normalized for readability.
- Summaries are inserted above full transcripts as ordinary Markdown; date/title headers, manual notes, links and original transcript text are preserved. Recognized existing Claude summaries are skipped, including after manual edits. New sessions can be summarized later with the same action. This is an explicit action, not automatic background summarization after every import.
- Work is canceled or rejected after typing, switching notes/libraries, locking, canceling, model changes or outside edits. A coordinated comparison checks the on-disk original immediately before the insertion. No partial results are committed if a later session fails. Granola appends to the open note defer while its summary is in progress.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 196 macOS tests with zero failures and compiler warnings; existing AppIntents metadata notices remain. Logs: `/tmp/ec-pad-summary-{macos,ios,tests}.log`. Fixtures cover long transcript endings across multiple reduction batches, dated/new sessions, individual imports, exact evidence rejection, delayed cancellation, external writes, persistence and duplicate prevention. All AI responses were mocked; no real therapy content or credentials were read.
- Inspected synthetic offscreen `apple/build/snapshots/note-panel-settings-{light,dark}.png` and `transcript-summary-{light,dark}.png`. Preview inspection exposed visible Markdown escape slashes in source excerpts; normalized inline formatting instead. No unrelated changes reverted.
- Version 1.0 (7), including pinning, is staged at `apple/build/releases/1.0-7/EC Pad.app` and prepared for installation. The old installed process remains running; installation still waits for the normal quit requested previously. No force quit, desktop input/screenshots or live summary request was performed.
- Next three improvements: opt-in summaries after Granola import, custom extraction formats, and a reviewable regenerate action for edited transcripts.

## 2026-09-28: Pin favorite notes

- [x] Add library-scoped persisted pins with rename/move/Trash lifecycle handling.
- [x] Add Pin / Unpin menus and a Pinned section above folders and recents on Mac/iOS.
- [x] Verify persistence, filtering, lifecycle, offscreen views, both builds and full tests.
- [x] Installed and reopened build 8 after EC Pad closed; verified version, signature and running process under the existing authorization.

### Review: Pinned notes

- Added Pin Note / Unpin Note to each live note’s existing right-click, hover menu and iOS long-press menu. Pinned notes appear above folders and dated recents, stay available across folder/AI filters, and appear only once. Arrow-key navigation includes pins; Trash shows normal trashed rows without the Pinned section.
- `NotePins` stores ordered, atomic per-library JSON metadata outside Markdown. The newest pin goes first; edits do not reorder pins. In-app renames, moves, automatic untitled renaming and folder renames preserve membership. Trashed pins are hidden, restore retains them, and emptying Trash removes their metadata. Duplicating a note does not copy its pin. Pins are local to this device; external filesystem moves are not tracked.
- Persistence failures are surfaced and do not mutate in-memory pins; corrupt pin files are not overwritten. Tests cover relaunch persistence, unpin, folder-prefix boundaries, move/Trash/restore, failed writes, corrupt storage, library isolation and duplicate-free recents.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and 187 macOS tests with zero failures and zero compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-pins-{macos,ios,tests}.log`. Inspected synthetic offscreen `apple/build/snapshots/window-pinned-{light,dark}.png`; no live desktop input, screenshots or real-note reads.
- Staged signed build 6 at `apple/build/releases/1.0-6/EC Pad.app` and prepared `/Users/eddie/Applications/.EC Pad update.app`. The installed build 5 (PID 65456) did not finish a normal termination within 20 seconds; no force quit or replacement occurred. Asked the owner to save/quit so the prepared update can be installed.
- Revised section spacing after preview inspection: padding on the folders ViewBuilder affected each child, so the final spacing wraps the folder group in a stack. No unrelated changes reverted.
- Next three improvements: drag to reorder pins, a keyboard shortcut to pin the current note, and optional pin synchronization between devices.

## 2026-09-27: Install and activate Library AI

- [x] User explicitly authorized installation/relaunch after the repository restriction was explained.
- [x] Locate the existing Personal OS Claude key without displaying its value.
- [x] Add a one-time launch setup that waits for the selected library and unlock; test without real notes.
- [x] Verify builds/tests, install with a rollback copy and reopen.
- [ ] Complete AI activation after the owner unlocks EC Pad.

### Review: Installation and one-time activation

- The user explicitly said “do it for me” after installation/relaunch and the desktop restriction were explained. Replaced the installed app using normal application termination (allowing its save lifecycle), retained a rollback, and reopened version 1.0 (5), initially PID 65456. Verified installed version, process path and code signature. No synthetic desktop input or screenshots.
- Reused Personal OS’s existing configured Anthropic key without printing it or placing it in arguments/files. A read-only authenticated model lookup confirmed availability of `claude-sonnet-5`; it sent no notes. The local launcher supplied the key only in the launch environment; EC Pad removes that entry immediately and retains it in memory only until the one-time setup runs. Configuration is saved by the app to its own Keychain after unlock, followed by per-library enablement. Normal launches do not activate AI. Setup cannot run twice or transfer to a later library, and failed credential storage cannot enable analysis.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and 182 macOS tests, zero failures and compiler warnings. Existing AppIntents metadata notices remain. Logs: `/tmp/ec-pad-activation-{macos,ios,tests}.log`. Existing offscreen snapshots regenerated; no visual change. Added tests for the explicit flag, waiting for unlock, one-time consumption and failed storage.
- Installed `/Users/eddie/Applications/EC Pad.app`; staged `apple/build/releases/1.0-5/EC Pad.app`; rollback `apple/build/releases/rollback-20260927-185630/EC Pad.app`. App diagnostics confirm the saved library loaded normally. AI activation is queued until the owner unlocks EC Pad; no activation success is claimed yet.
- No unrelated changes reverted. Next three improvements: verify first analysis after unlock, finish Personal OS journal routing, and add richer follow-up questions.

## 2026-09-27: Automatic folders and library intelligence

- [x] Clarify: AI discovers groups itself, synthesizes connections, and answers questions.
- [x] Implement full-note corpus, grounded source links and incremental AI analysis.
- [x] Add automatic collections, synthesis and Ask UI; Claude is the initial provider.
- [x] Verify synthetic fixtures, offscreen previews, both builds and full tests; review and commit.

### Review: Automatic collections and Library AI

- Library AI discovers virtual folders without user-defined rules, synthesizes connections across distinct notes, and answers questions with exact supporting passages. Saved journal notes and collected Granola transcripts participate automatically when they are in the chosen library. Original Markdown stays in place; virtual membership never becomes a filesystem destination.
- Full notes are split into verbatim Unicode-safe passages. Hash-keyed summaries are reused; all summaries participate in semantic retrieval. Discovery and synonym reconciliation use bounded contexts across the entire catalog, including themes discovered in distant batches. Answers use up to 12 retrieved original passages; synthesis is explicitly tentative and does not claim to read the whole library in one request.
- Derived caches and enablement are library-local and outside Markdown; Claude credentials stay in Keychain. Settings explain note-text transmission and provider billing before explicit enablement. Disabled/locked operation does not obtain credentials. iOS explains that analysis is Mac-hosted; Personal OS routing is still a separate pending integration.
- Source IDs and exact quotes are checked locally; navigation resolves within the cited chunk and refuses edited sources. Removed/unavailable passages disappear from live results. Coverage reports unreadable notes/folders, pending downloads and ungrouped notes. A completed fingerprint is cleared during changed-corpus progress so interruption/reversion cannot look complete. Generation guards reject late responses after lock, disable, library/content/model change or pause.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 180 macOS tests with zero failures and zero compiler warnings (existing AppIntents metadata notices remain). Logs: `/tmp/ec-pad-ai-{macos,ios,tests}.log`. Synthetic fixtures cover long-note endings, 180 passages/40 groups across catalog boundaries, retrieval across 75 sources, cache recovery, malformed HTTP/AI responses, cancellation and repeated-quote navigation. Read-only code review is clear.
- Inspected offscreen light/dark Library AI setup, settings and populated insights previews at `apple/build/snapshots/library-ai-{setup,settings,insights}-{light,dark}.png`; no desktop screenshots or interaction. Version 1.0 (4) is staged at `apple/build/releases/1.0-4/EC Pad.app`. No real notes or credentials were read, and no live AI request, install/relaunch, push or deployment was performed.
- Tried/revised: replaced independent catalog-batch reconciliation with a bounded pass comparing each candidate against all previous groups; changed global nearest-quote navigation to chunk-local offsets; cleared in-progress completion fingerprints. No unrelated changes reverted.
- Next three improvements: install/activate the staged build once the desktop restriction is explicitly overridden; connect the journal corpus to Personal OS dating extraction; add optional collection feedback and richer follow-up questions.

## 2026-09-27: Per-note Granola and contents

- [x] User approved Contents/Settings right panel and date/title transcript hierarchy.
- [x] Generalize collection destinations and persist per-note connections safely.
- [x] Add heading navigation and hideable panel on Mac; sheet on iPhone.
- [x] Verify mock sync, lifecycle safety, offscreen snapshots and both builds; review and commit.

### Review: Per-note connections and contents

- Any editable Mac note can connect to one Granola folder from its Contents/Settings panel. Existing and future transcripts append once as H2 dates and H3 meeting titles. Connections use all available history; ordinary individual-meeting imports retain their existing window. The account key remains in global Settings.
- Connection metadata is library-scoped and outside Markdown. Moves, automatic title renames, Trash and restore retain each note's history; disconnected records never silently reconnect. Path reuse archives stale metadata. The legacy therapy ledger has one owner, including after moves, and migration works even if legacy sync was disabled.
- Open clean notes refresh synchronously after append, retaining selection. Dirty notes defer; coordinated comparison protects outside edits. A successful disk write refreshes the editor even if the following history commit fails. Post-network guards reject changed library, lock and connection state.
- Contents shows ATX headings outside code fences, supports Unicode positions and duplicate titles, and releases Typewriter Scrolling before navigation. Panel visibility is remembered on Mac and hidden during Focus. iPhone/iPad use a sheet; connection setup remains Mac-only because Mac owns sync.
- Verified XcodeGen; macOS and iPhone 17 Pro Max Simulator builds; all 152 macOS tests with zero failures and zero compiler warnings. The existing AppIntents metadata extraction notice remains. Logs: `/tmp/ec-pad-note-{macos,ios,tests}.log`. Signature-verified version 1.0 (3) is staged at `apple/build/releases/1.0-3/EC Pad.app`.
- Inspected offscreen light/dark panel and whole-window previews at `apple/build/snapshots/note-panel-{contents,settings,empty}-{light,dark}.png` and `window-open-{light,dark}.png`. Spec and code-quality reviews passed after targeted regression fixes. No desktop screenshots, live app control, real-note reads, pushes or deployments.
- Tried/revised: open-note sync preparation initially considered flushing; final implementation defers unsaved edits and compares within the write. Initial path remapping ran after asynchronous refresh; regression coverage led to immediate metadata updates before awaiting. No unrelated changes reverted.
- Next three steps: install/relaunch the staged app after explicit override of the repository desktop restriction; connect a real note to its chosen Granola folder; identify the journal source and finish Personal OS dating extraction.

## 2026-09-27: Photo icon and running-build diagnosis

- [x] Use the supplied party-hat photo for the macOS and iOS app icon.
- [x] Check running app copies: installed copy started September 26; build-directory copy started September 27 at 11:40, before the pagination fix built at 11:46. Both still run old code.
- [x] Verify icon assets, macOS/iOS builds and full tests; package a clearly identifiable updated build.
- [ ] Install/relaunch only after resolving the repository's explicit no-quit/no-launch instruction with the user.

### Review: Photo icon

- Replaced the macOS and iOS icon assets with a square photo-based edit of the supplied party-hat image. Build number is now 2 (version 1.0). Final assets live in `apple/ECPad/Resources/Assets.xcassets/AppIcon.appiconset/`; the compiled macOS icon was inspected offscreen at `apple/build/icon-preview/compiled-mac-icon.png`.
- Image generation used edit mode with the attached photo as the sole reference. Prompt: “Prepare this exact supplied photo as a square app-icon master for EC Pad. The image is the edit target, not a style reference. Make only a minimal square crop (trim a little off the top and bottom of this near-square photo). Preserve the child's exact face, identity, expression, proportions, party hat including its full tip, adult thumb, clothing, original colors, grain, brick and door background and all other photo content. No redrawing, no stylization, no retouching, no invented details, no text or logo, no rounded corners, no border, no shadow. Full bleed opaque square photo, suitable for 1024 by 1024 icon packaging. Return one square image.” The generated master was mechanically resized for the asset catalog; it is a generated edit, not a guarantee of pixel-identical cropping.
- Verified XcodeGen, macOS and iPhone 17 Pro Max Simulator builds, and all 129 macOS tests with zero failures and no compiler warnings. Verified opaque 1024px iOS artwork, compiled macOS icon, bundle version and code signature. Logs: `/tmp/ec-pad-photo-icon-{macos,ios,tests}.log`.
- Signed app staged at `apple/build/releases/1.0-2/EC Pad.app`. Both already-running copies predate the pagination fix; neither has been closed or relaunched, and the installed bundle has not been replaced. No attempted changes were reverted.
- Next three steps: install/relaunch the verified build once the desktop restriction is resolved; refresh folders and select the therapy source; connect the identified journal to Personal OS dating extraction.

## 2026-09-27: Complete Granola pagination

- [x] Reproduce folder-list truncation and incomplete transcripts with paginated API fixtures.
- [x] Follow every folder and transcript cursor; reject malformed or looping pagination without returning partial data.
- [x] Run macOS/iOS builds and all macOS tests, review, and commit the fix.

### Review: Granola pagination

- Official List Folders API returns 10 folders per page by default; Get Transcript returns 50 items per page. The old client discarded both endpoints' `hasMore` and `cursor` values. Tests reproduced missing later folders and truncated speech before the fix.
- Fetch all pages, preserve opaque cursor values through URLComponents, preserve repeated transcript text, deduplicate folder IDs, and reject missing/repeated cursors and malformed collections. Later-page errors propagate, so a partial transcript is not considered complete.
- Full-suite validation exposed credential lookup before checking whether sync was configured. Added a failing regression proving the unnecessary lookup, then moved that check before accessing the key. Startup tests pass after this change; no real credentials or private notes were used as fixtures.
- Verified XcodeGen, macOS build, iPhone 17 Pro Max Simulator build, and 129 macOS tests with zero failures and zero compiler warnings (the existing AppIntents metadata notice remains). Independent review found no actionable pagination issues. No UI changes; offscreen snapshots regenerated by the existing tests. No attempted fixes were reverted.
- Updated build is at `apple/build/Build/Products/Debug/EC Pad.app`; the running installed app was not replaced or restarted. Previously imported Markdown is not rewritten by this fix.
- Next three steps remain: refresh the live folder list using the new build, choose the therapy source and verify activation, then connect the identified journal to Personal OS dating extraction.

### Review: Therapy Notes (2026-09-27)

- Added the Therapy folder picker and one append-only `therapy-notes.md` collection, with dated speaker transcripts. Folder selection is explicit; the general transcript toggle does not suppress therapy transcripts. Existing individual imports are preserved.
- Library-scoped write-ahead hashes recover interrupted writes without duplicating sessions. Existing unrelated files, deleted collections, corrupt state, and conflicting recovery edits are never overwritten. Appends defer while the note is open, the app is locked, or the library changes.
- Independent review found collection failures blocking other imports; fixed and covered by a regression that failed before the fix. Final review found no actionable issues.
- Verified: XcodeGen; macOS build; iPhone 17 Pro Max Simulator build; 123 macOS tests, zero failures; zero compiler warnings. Xcode's existing AppIntents metadata notice remains. Checked expanded offscreen Settings snapshots at `apple/build/snapshots/settings-{light,dark}.png`; no desktop interaction.
- Tried and reverted: moving timer scheduling into initialization; the existing lock-disabled bootstrap already schedules it correctly.
- Not activated against the real library or Granola account, installed, pushed, or deployed. Automatic collection uses the existing 60-day lookback and runs while the Mac app is running and unlocked. Journal routing needs the exact journal note/folder or Personal OS source.
- Next three steps: connect the identified journal to Personal OS dating extraction; configure and verify the real therapy source; add an explicit historical backfill if older transcripts are wanted.


## 2026-09-27: Granola therapy collection and Personal OS journal routing

- [x] Collect the selected Granola therapy folder in one Therapy Notes note; preserve edits and avoid duplicate sessions.
- [x] Verify collection behavior with synthetic fixtures, macOS/iOS builds and the full macOS tests.
- [ ] Connect journal dating extraction after the user identifies the journal source; reuse Personal OS's existing Granola extraction.
- [x] Record verification and commit the Therapy Notes improvement; journal integration remains pending.

## 2026-10-05: Notes → Personal OS activities and Call Sheet

- [x] Find people and activities in notes: day sections of dated notes, else whole notes (not `Granola/`, Trash or hidden folders); Claude structured output with the untrusted-data framing; verbatim quotes, known person ids, date fallback; stable `ecpad:` keys (`PersonalOS/NoteActivities.swift`).
- [x] Sync activities (`POST /api/capture/activities`, upserts + deletes from per-passage checkpoints) and Call Sheet evidence (`CapturePerson`, source `ecpad`), Mac only, 60 s debounce, every 15 minutes while unlocked; inert on a 404 (6 h back-off); Settings status + Pause.
- [x] Review new people from notes: Settings › Personal OS › People to add (Add via smart capture, Dismiss remembered).
- [x] Tests (validation, checkpoints, unpaired/locked, Granola excluded, request shapes, review list), settings snapshots light/dark, DESIGN.md.

### Review

- Contract refined by the Personal OS side mid-task: people come from `GET /api/capture/people/context` (ids and names only); the Call Sheet config (`GET /api/capture/call-sheet`) only supplies `sources.ecpad`, its epoch and identity keys. Evidence records carry `handles: []` and go only for people with quotes; without the ecpad source, Settings says "Turn on EC Pad notes in Personal OS Call Sheet settings to add note topics." `occurredAt` is 12:00:00Z on the written day; a 409 from activities is retried once after 1 s; the capability probe deletes a key no activity can have (`ecpad:` + 64 zeros) because an empty body is rejected.
- Checkpoints are per passage (day section or whole note), not per note: editing today's entry rereads only that day. Same person + day + part keeps its key, so an edited activity is replaced in place; a removed one is deleted.
- Verified with synthetic notes and a URLProtocol mock only (no live Personal OS, no real notes): `NoteActivitiesTests` (10), `PersonalOSActivitiesTests` (8), settings snapshots `apple/build/snapshots/settings-personal-os-activities-{light,dark}.png` and `settings-personalOS-{light,dark}.png`.
- Not done: an end-to-end run against the deployed Personal OS (needs the new endpoint deployed and the "EC Pad notes" source turned on); the AI cost of the first 365-day backfill is unmeasured.

### Fix: live `activities run stopped: status400` (send activities Personal OS accepts)

- [x] Cause: a note with two sections of the same day gave both the same `externalKey` (the key used the day, not the passage's `#n`); Personal OS refuses a batch that names a key twice ("Each externalKey may appear only once", `ecpad-activities.ts:105-106`), so the single 76-activity batch failed on every run. Confirmed from the saved checkpoints by counts only (one key held by `…|day` and `…|day#1` of the same note); no note text read. Keys now use the section id; checkpoints that already share a key reread the later section (`rereadSharedKeys`), and a key any passage still holds is never deleted.
- [x] Latent 400s fixed: limits counted in characters, not UTF-16 units (title 120, notes 600, sourceTitle 200; emoji count 2-11 units); occurredAt allowed 5 × 366 days (server 5 × 365.25); Call Sheet messages on the 90-day edge judged by the server's later clock; duplicate message guids; sourceRef over 1,000 units is now left out.
- [x] `PersonalOSRules` mirrors both validators (cited file:line); every payload/record is checked before sending, with a day of clock slack on lower bounds. Batches are cut by count and bytes (160,000).
- [x] A 400/413 on an activities batch is bisected down to the refused activity, which is skipped and remembered on its passage until it changes; a 400 on a Call Sheet person skips that person until their evidence changes. 401 still stops the run. 4xx replies log endpoint, request kind and the server's `error` (≤ 120 characters, public).
- [x] Tests: `PersonalOSRulesTests` (13) against an independent port of the server validators (`PersonalOSServerPort`) served by the URLProtocol mock; full macOS suite 489 passing, zero compiler warnings, iOS Simulator build green.

- [x] Scaffold Next.js (pnpm, TS, Tailwind v4, ESLint), dev on port 3715
- [x] Design tokens in `src/styles/theme.css` (light, dark, `data-theme` overrides)
- [x] Filesystem library layer (`src/lib/library.ts`) with path-traversal guard, seeding, trash
- [x] API routes: `/api/tree`, `/api/sheet`, `/api/group`, `/api/search`, `/api/trash`, `/api/login`, `/api/logout`
- [x] Auth: `proxy.ts` password gate (hashed HttpOnly cookie), `/login` page, bypass + warning when `APP_PASSWORD` unset
- [x] Library pane: tree, counts, All Sheets, Inbox, Trash, context menu (rename, delete, new subgroup)
- [x] Sheet list pane: title/excerpt/date rows, group filter, context menu (rename, trash, duplicate)
- [x] Editor: CodeMirror 6 markdown with visible-but-dimmed markup styling
- [x] Autosave (600ms debounce, blur, sheet switch flush, tab hide)
- [x] Resizable panes persisted; Cmd+1/2/3 pane toggles persisted
- [x] Shortcuts: Cmd+N, Cmd+Shift+N, Cmd+S, Cmd+F, Cmd+Shift+F global search
- [x] Status bar: words, characters, reading time, save state, theme toggle
- [x] DESIGN.md, README.md, `.env.example`, `.env.local`
- [x] Verify: lint, build, curl API walkthrough, auth 401, traversal refused
- [x] Initial commit

## Review

- Built on Next.js 16.3.6: auth gate is `src/proxy.ts` (Middleware was renamed to Proxy in v16). Route handlers are uncached by default, so no segment config is needed; the client fetches with `cache: "no-store"`.
- Verified: `pnpm lint` clean, `tsc` clean, `pnpm build` passes. A curl walkthrough covered login, tree, create, save (untitled.md renamed to harbor-notes.md), read, search, rename, duplicate, trash, empty trash, a 401 without a cookie, and traversal attempts (`../`, absolute paths) returning 403. A headless browser covered typing with autosave, switching sheets mid-edit (text saved), the theme toggle, Cmd+2/3/N/S/F, Cmd+Shift+F search, and the rename dialog.
- Known limits: browsers may reserve Cmd+N / Cmd+Shift+N / Cmd+1..3 (Chrome does in normal windows). Cmd+Option+N works as a fallback, Ctrl+1/2/3 always work, and the pane toggles are also in the footer. `~/Documents` is iCloud-synced on this Mac: during a burst of millisecond-apart folder renames/deletes, iCloud once brought a renamed folder back. At normal speed it behaves correctly.
- Not done: typewriter scrolling (out of scope), restoring from Trash (only viewing and duplicating are supported).

# Phase 2: native macOS + iOS app (`apple/`)

- [x] XcodeGen `apple/project.yml`: one multi-destination target (iOS + macOS), team 3564WUFN5X, iOS/macOS 26.0, Swift 5 mode
- [x] Mac sandbox entitlements (user-selected read-write, app-scoped bookmarks); iOS `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`
- [x] `Theme.swift` tokens named after `theme.css`, light/dark pairs, System/Light/Dark mode (persisted)
- [x] `LibraryStore` port of `library.ts` with NSFileCoordinator + security scope; `MarkdownText` port of `text.ts`
- [x] Library location: bookmark in UserDefaults; Mac NSOpenPanel at ~/Documents/Writing + File > Change Library Folder…; iOS Documents default + iCloud Drive folder picker
- [x] Watcher: NSFilePresenter (both) + FSEvents (macOS); refresh on activation and after own writes
- [x] Three-column NavigationSplitView: library tree, sheet list (+ filter, global search), editor
- [x] Context menus: new sheet/group, rename, duplicate, trash; Trash restore + empty (confirmed); trashed sheets read-only
- [x] Editor: NSTextView/UITextView (TextKit 1) + `MarkdownTextStorage` per-paragraph highlighting + layout manager for code panels and quote rules
- [x] Autosave 600ms, flush on switch / inactive / quit / Cmd+S; untitled.md renamed to slug on first titled save
- [x] Menus: File (Cmd+N, Cmd+Shift+N, Cmd+S, Change Library Folder…), View (Cmd+1/2/3, theme), Edit > Find
- [x] Parity unit tests against web `text.ts` outputs + on-disk lifecycle test
- [x] Verify: macOS build + run, iOS Simulator build + run, device install, round-trip against ~/Documents/Writing
- [x] DESIGN.md Apple section, README

## Review (phase 2)

- Builds: macOS and iOS Simulator build with 0 compiler warnings; 3/3 unit tests pass; installed on the EC PRO iPhone.
- Seen running: the iOS Simulator shows the seeded Welcome sheet with styled headings, bold, code and quote rule. The Mac app, after choosing ~/Documents/Writing, shows all three panes with the web-seeded `Welcome/Welcome.md`.
- Round-trip: the Mac app created `untitled.md` in the shared folder. The untitled-to-slug rename is covered by unit tests and matches the web's output (`round-trip-test.md`). A live typing test was aborted: synthetic keystrokes landed in another app. Don't drive the keyboard on a shared desktop.
- Rough edges: the highlighter is regex, line-based (no setext headings, indented code blocks, nested emphasis like `***x***`, or lists inside quotes). Library scans read every sheet on each refresh. When both apps edit the same open sheet, the last write wins. iCloud Drive access from iPhone is built but untested on device.

# Phase 3: EC Pad, a truly minimal Markdown editor (2026-09-26)

- [x] 1. Offscreen snapshot harness: editor sources in the test target; 900×1200 light + dark PNGs in `apple/build/snapshots/`
- [x] 2. Safe editing around hidden markup: arrows skip hidden runs, delete jumps over them, selection snaps (NSTextView + UITextView), pure range tests
- [x] 3. Formatting shortcuts (Format menu): Cmd+B, Cmd+I, Cmd+K, Cmd+Shift+C, Cmd+Option+0…3, toggling; pure tests
- [x] 4. List bullets: hide `-`/`*`/`+`, draw •, dim numbers, draw task squares; no caret-driven layout change
- [x] 5. List continuation: Return continues / ends a list, Tab / Shift-Tab indent and outdent
- [x] 6. Quieter Mac chrome: hidden title, no toolbar background, full-height editor, filter only on demand
- [x] 7. Typography polish (spacing, code panel, measure) via snapshots; tokens only in Theme.swift
- [x] 8. Performance: own writes update one sheet's metadata instead of rescanning; test

## Review (phase 3)

- 8 commits, one per item; macOS + iOS Simulator builds with 0 warnings; 47 tests pass (was 3); the only build "warning" is the pre-existing appintents metadata notice, not a compiler warning.
- Seen: offscreen snapshots `apple/build/snapshots/editor-{light,dark}.png` after every visual change; iPad Simulator screenshot shows drawn bullets on iOS. Mac chrome (item 6) is not screenshotted by rule; it is described in the commit.
- Found on the way: `***bold italic***` leaked stray stars (fixed); a sheet opening with `# Title` put the caret before the `#` (fixed: load snaps after the prefix); our own atomic saves echo through FSEvents as `name.md.sb-…` temp files (handled by the ledger).
- Limits: iOS arrow keys get snap + one-visible-step correction after the fact, Shift-arrow on iOS only snaps; nesting levels are drawn at columns/2, so numbered-under-numbered at depth 2+ is one gutter too deep; Cmd+K on iOS always prompts (no clipboard read to avoid the paste banner).

# Phase 4: import, chat-app layout, app lock, Granola, EC Pad naming (2026-09-26)

- [x] 1. One-time legacy library import: `apple/tools/import_legacy_library.py` -> `~/Documents/Writing/Imported/` (464 notes, 464/464 >= 98% word match)
- [x] 5. Chat-app layout, HIG-correct: one drawer + the note (details and audit below)
- [x] 2. Touch ID / Face ID app lock (`LockPolicy` pure + tested, `AppLock` LocalAuthentication, `LockView`, iOS app-switcher cover)
- [x] 3. Granola one-way sync (allow-listed folders only; Mac writes, iOS reads; ledger in Application Support; ⇧⌘G insert link)
- [x] 4. Remove the old product name everywhere (ECPad target + bundle id `com.eddie.ecpad`, web branding + `ecpad_session`, docs, agent file)
- [ ] App icon (party-hat drawing): blocked, see Review

## Audit: chat-app layout, HIG-correct

The HIG pages are rendered client-side; WebFetch returned only their titles, so
this audit is written from the published HIG guidance as known, checked against
offscreen renders (`apple/build/snapshots/window-*.png`) and the iPhone Simulator.

| Guideline | Before | Now |
| --- | --- | --- |
| Sidebars: people must be able to hide/show the sidebar with a visible button and ⌃⌘S | toggle removed, only ⌘1/2/3 + swipe | `sidebar.left` button beside the traffic lights (drawer open) or floating top-left (closed); View > Hide/Show Sidebar ⌃⌘S with a flipping title; iPad uses the same button in the split view's bar |
| Sidebars: use the standard material / vibrancy | flat fill | **Owner conflict:** kept a flat monochrome drawer (#F9F9F9 / #171717) to match the chat-app target; noted here |
| Selection must be visible | selection was a faint tint, 3 panes of it | one soft rounded highlight (#ECECEC / #2F2F2F, radius 8, inset 8) on the open note and on hover; All Notes is never highlighted, so only one row reads as "current" |
| Lists: comfortable row heights, no heavy separators | 28pt rows + two-line rows with excerpts | 34pt single-line rows (44pt on iPhone for touch), no dividers, muted date headers (Today / Yesterday / Previous 7 Days / Previous 30 Days / months / years) |
| Toolbars: few, clear items; prefer SF Symbols | toolbar hidden entirely | only two title-bar glyphs (sidebar, compose `square.and.pencil`), with tooltips naming their shortcuts |
| Windows: sensible minimum size, full screen | no minimum | 640×420 minimum; Window scene keeps native full screen (⌃⌘F) |
| Focus / full-screen experiences need an obvious exit | "editor only" had no exit hint | View > Enter/Exit Focus (⇧⌘↩), Esc exits Focus (Mac + iPad hardware keyboard); Focus hides drawer, title-bar glyphs and word count |
| Keyboard: every command reachable from the keyboard | pane toggles only | ⌘N, ⌘K search (↑/↓/Return/Esc), ↑/↓ in the drawer, Return to the note, ⌥⌘← / ⌥⌘→ Go to Sidebar / Go to Note. Link moved to ⇧⌘K to free ⌘K |
| Menus: standard titles | "Toggle Library", "Toggle Sheet List", "New Sheet" | Hide/Show Sidebar, Enter/Exit Focus, New Note, New Folder…, Search Notes…, Appearance |
| Color / contrast: text at least 4.5:1 (AA) | muted text #9E9E9E on white = 2.7:1 | muted #6B6B6B / #9B9B9B: 5.06 / 6.45 on the drawer, 5.33 / 5.79 on the note, 4.51 / 4.82 on a highlighted row; primary text 11.3–19.4:1. Pinned by `DrawerTests.testTextContrastMeetsAA` |
| Dark Mode: every color has a dark pair | yes | yes; note surface #212121, drawer #171717 |
| Typography: Dynamic Type on iOS | fixed sizes | UI (`Font.custom(relativeTo: .body)`) and the editor (`UIFontMetrics`) scale from the Helvetica Neue base. **Owner conflict:** Helvetica Neue instead of SF, kept |
| iPad pointer / hover | none | rows and title-bar glyphs highlight on hover; the "…" row menu appears on hover; right-click / long-press gives the same menu |
| Empty states: short, actionable | stock `ContentUnavailableView` | "No note open" + New Note; empty drawer says how to start; empty Trash says so |
| Motion: only meaningful animation | pane animations | the drawer slides (0.25 s ease); nothing else animates; the note column stays centered and never reflows |

**Trackpad swipe (diagnosed):** the app-level local `.scrollWheel` monitor logged
"installed" but never saw an event. The fix routes the gesture where scroll events
are certainly delivered: `EditorScrollView.scrollWheel(with:)` (the editor's own
NSScrollView) feeds a pure `SwipeDetector` before scrolling normally, and
`swipe(with:)` handles three-finger swipes. Unit-tested with in-memory
`CGEvent(scrollWheelEvent2Source:)` events (never posted). Not verified on a real
trackpad (desktop is off-limits); the sidebar button, ⌃⌘S and Esc are the dependable path.

## Review (phase 4)

- Commits: swipe diagnostics; importer; chat-app layout + HIG pass; app lock; Granola sync; ECPad rename; web branding; docs.
- Import: 464 live notes (+52 folders) into `~/Documents/Writing/Imported/`, 208 trashed skipped, 1 stray non-note entry skipped; 449/464 exact word match, 464/464 >= 98% (mean 0.9999); 208 images, 3 videos, 2 attachments copied, all links resolve. 66 annotations and 107 keyword sets dropped (annotated text kept).
- Seen: `apple/build/snapshots/window-{open,closed,focus,locked}-{light,dark}.png`, `settings-{light,dark}.png`, `drawer-only.png`; iPhone Simulator `iphone-{closed,open,locked}.png`.
- Not verifiable here: real trackpad swipe, real Touch ID (Simulator used the passcode fallback), live Granola API (no key; URLProtocol fixtures only).
- Blocked: the new app icon (replacing AppIcon files was refused by the environment's safety check); nothing changed in the asset catalog.

# Phase 5: Typewriter, performance, heading spacing (2026-09-26)

- [x] 0. Improver rules refreshed for the drawer layout
- [x] 1. Typewriter: Typewriter Scrolling (⌃⌘T), Focus On Line / Sentence / Paragraph (⌃⌘P), Settings > Writing
  - [x] found on the way: typing mid-paragraph threw the caret to the paragraph end (NSLayoutManager selection fix-up after the highlighter widened `editedRange`); fixed with a regression test
- [x] URGENT: "app is not working" (empty drawer, Cmd-N opens nothing): fixed, installed, verified in the app's log
- [x] 2. Performance on a synthetic 465-note library (benchmarks, hot spots, before/after table)
- [x] 3. Spacing under headings; vertical rhythm pass

## Incident: empty drawer, "No notes yet" (fixed in 1f85d00)

Root cause (inferred from evidence, not caught in the act: the old build had no
library logging): the library is in ~/Documents, which is iCloud Drive (File
Provider domain). `LibraryStore.scan()` did a coordinated `NSFileCoordinator`
read of every note; each waits on fileproviderd, which was busy uploading the
295 MB import. The background scan never finished, so the snapshot was never
published (empty drawer), and New Note awaited that same rescan before opening
the note (untitled files written, nothing opened). Ruled out: sandbox denials
(none logged), unreadable library (fresh scans list it), lock ordering (tests).
Fix: uncoordinated scan reads that never force downloads; scan failures keep
the last snapshot and alert once; New Note opens at once; `Logger`
com.eddie.ecpad/library logs scan counts, timings and error codes only. After
install the app logged: 66 folders, 471 notes, 0 unreadable, 774 ms.
Also found: a view built over an already-loaded long note (restored behind the
lock screen) laid it out in full inside NSTextView.init; the layout manager now
joins the storage last.

## Performance (synthetic library, Release, Apple silicon; ms)

| Measure | Target | Before | After |
| --- | --- | --- | --- |
| Typing, 650 KB note (per keystroke, incl. visible layout) | < 8 | 78.6 | 2.4 |
| Typing, 5 KB note | < 2 | 5.5 | 1.0 |
| `processEditing` alone, 650 KB | | 44.2 | 0.06 |
| Open 650 KB note (read, load, highlight, first layout, draw) | < 150 | ~180 (156 of it the full highlight) | 28.5 |
| Cold scan, 465 notes | < 300 | 410 (Debug, coordinated) / 60 (Release, after the incident fix) | 35 |
| Drawer grouping (465 rows) | | 11.8 | 3.6, then memoized per snapshot |
| Word count on 650 KB | | 4.8 every keystroke | after a 300 ms pause (live below 50k chars) |
| Autosave + snapshot upsert, 650 KB / 5 KB | | 5.5 / 1.0 | 1.1 / 0.9 |
| Drawer body evaluations per 20 keystrokes | 0 | 0 | 0 (status bar: 20) |

Hot spots found by sampling, in order: eager attribute fixing (44 ms per
keystroke), Swift bridging of every `attributes(at:)` call (moved to an ObjC
base class), full synchronous highlight on open (now chunked), per-row
DateFormatter, per-keystroke word count on long notes, resource-value IPC per
note in iCloud. Checked and left alone: re-highlighting stays within the edited
paragraph (fence cascades now stop at unstyled text); drawing enumerates only
the visible glyph range; the drawer already ignores keystrokes (Observation is
per property), so no state split was needed; non-contiguous layout not enabled
(targets met, and Typewriter needs exact document height).
Real library after the incident fix: scan 774 ms in the app's log (iCloud reads);
the stat()-based scan in b45666f is not installed yet.

## Review (phase 5)

- Spacing: the reported shape could not be reproduced as a zero-height blank line in
  any variant (LF/CRLF/CR, whitespace or NBSP lines, trailing spaces; loaded, typed,
  loaded-before-view; old and new builds). Heading-then-text had no gap at all:
  fixed with space after headings; before is now clearly larger; blank runs collapse.
  Snapshots: before `apple/build/snapshots/rhythm-before-{light,dark}.png`, after
  `rhythm-{light,dark}.png`.
- Typewriter snapshots: `typewriter-{paragraph,sentence}-{light,dark}.png`, iOS
  Simulator `typewriter-ios-sentence.png`.

## Incident: opening a note crashed on iPhone (iOS 27, build 49), 2026-10-05

- [x] Root cause: `MarkdownTextStorage.processEditing` invalidated glyphs, layout and
  display for its re-styled range after `super.processEditing`, still inside
  `endEditing`. `invalidateDisplay(forCharacterRange:)` (and UITextView's caret update
  under `invalidateLayout`) maps characters to glyphs, filling the hole just made, and
  TextKit raises `NSInternalInconsistencyException` "attempted glyph generation while
  textStorage is editing". UITextView lays out non-contiguously, so every load and
  keystroke on iOS could hit it; macOS NSTextView is contiguous and never did. Not new
  in iOS 27: a bare storage + non-contiguous NSLayoutManager raises on iOS 26.5 and
  macOS too.
- [x] Fix: collect the re-styled range in `processEditing`, invalidate in an
  `endEditing` override after `super.endEditing()`. `editedRange` is still not widened
  (1366045 caret fix kept).
- [x] Regression: `ECPadTests/LayoutWhileEditingTests` (non-contiguous layout manager:
  note switch, typing, restyle, replaceHighlighter); both fail on the old code with
  the device's exception.
- Simulator reproduction (iOS 27.0, iPhone 18 Pro): `defaults write com.eddie.ecpad
  ecpad.requireAuth -bool false` (via `simctl spawn`), seed long synthetic notes in the
  app's Documents container, launch, then rewrite the open note's file: the watcher
  reloads it through `storage.load`, the same path as a drawer tap. The old build
  aborted with the exception; the fixed build survives repeated reloads.

## Mac: background work while locked; Open at Login (2026-10-05)

"Locked" was only EC Pad's own App Lock (`LockPolicy`: locked at launch when on, re-locked on
becoming active after 5 min away; no idle timer, no screen-lock or sleep trigger). While it was
engaged the Mac stopped: Granola/therapy sync (`syncGranola` guard, `canUseLibrary`, and the
periodic timer only started in `onUnlock`, so a locked launch never synced), the dating export and
activities (`unlocked: false` cancels and waits), Library AI + Insights (`unlocked: false` cancels,
`isCurrent` fails) and journal titles (`isUsable`).

- [x] `AppModel.backgroundWorkAllowed` (Mac: always; iOS: unlocked) feeds every job's gate;
  Granola sync + timer start at launch (`startBackgroundSync`), activation syncs even when it locks.
- [x] UI stays locked: `LockView` only, commands off, locking saves, closes search/sheets,
  cancels the note Ask; error alerts wait for unlock (no file names over the lock screen).
- [x] Locked writes to the open note: journal titles use the coordinated file update, never
  the hidden editor; Granola keeps its guards; the editor reconciles at once and on unlock.
- [x] Keychain: items live in the file-based login keychain (`no-timeout`, not lock-on-sleep), so
  they read while the screen is locked (`kSecAttrAccessible` is ignored there). Reads now pass a
  non-interactive `LAContext`, log failures by status code only, and the jobs retry next run.
- [x] Settings › Privacy: "Sync keeps running while EC Pad is locked." (Mac).
- [x] Open at Login (`LoginItem` over `SMAppService.mainApp`, protocol-wrapped for tests): the
  first row of Settings › Writing; default on via a one-time register at launch when
  `ecpad.openAtLogin` was never set, Off respected afterwards; pending approval shows a line
  and Open Login Items…; unavailable says so. Launch at login still opens the lock screen first
  when the App Lock is on (no note text). Detecting a login launch to stay hidden is not
  supported for `SMAppService` apps, so it is not attempted.

### Review
- 545 macOS tests (535 + 10), zero Swift warnings, iOS Simulator build green.
- Snapshots: `settings-privacy-{light,dark}.png`, `settings-writing-login-{on,approval}-{light,dark}.png`.
- Owner: after installing, approve EC Pad in System Settings › General › Login Items if macOS asks.

## Keep improving: flaky test, iPhone pass, Insights on iPhone, Personal OS people, journal gaps (2026-10-05)

- [x] Flaky `testChangeKeepsTheFirstVisibleCharacterAndTheSelection` (639 vs 640): not test order but
  the scroller. In a full run AppKit has learned a mouse is connected, so the system scroller style is
  legacy (alone the test runs before that: overlay). The scroll bar takes 17 pt, the 1000 pt pane
  leaves a 983 pt text view, and `editorColumnInset` rounded (983 − 640) / 2 = 171.5 to 172, so the
  column was 639 pt: wrapping really depended on whether a mouse was connected. Fix: the inset rounds
  to half points (a device pixel on Retina), so any whole-point pane keeps the whole measure;
  `testOddPaneWidthKeepsTheWholeMeasure` pins it without depending on the machine's scroller.
- [x] iPhone pass on the iOS 27 Simulator (iPhone 18 Pro, synthetic library: a 59-day `### M.d.yy` journal,
  notes in two folders, no AI folders). New `ECPadPhoneUITests` target + scheme (iOS only, kept out of the
  macOS test run): opens/writes/switches notes from the drawer, Insights push/pop, Note Settings, Settings.
  Checked by screenshot: launch, drawer, folder filter and tap-again clear (works), note switching,
  Journal designation + Journal row (today's heading inserted), Note menu, Note Settings, Insights
  ("Not written yet", On this day local), library menu, Settings. Fixed: (1) opening the drawer left the
  keyboard up, covering Trash and the library "…" menu (Settings unreachable): the drawer now lowers it;
  (2) the iOS journal hint pointed at "the sidebar's … menu"; it now names the Journal row.
  Found: per-library state is keyed by the library's absolute path, and the app container's path changes
  on reinstall/update, so an On My iPhone library loses its journal, pins and caches. Fixed:
  `LibraryLocation.storageKey` keys a library inside the container by its path within it (iCloud and
  Mac libraries keep their absolute-path keys, so nothing on the Mac moves). One-time cost: an existing
  On My iPhone library's state, already orphaned by each update, is not carried over.
  XCUITest still lists the closed drawer's controls (x < 0) despite `accessibilityHidden(!open)`; not
  confirmed with VoiceOver, left as is. Screenshots: `apple/build/snapshots/iphone-pass/`.
- [x] Insights on iPhone: the Mac copies what the page shows into `<library>/.ecpad/insights.json`
  (`SharedInsights`: schema 1, `updated`, recent/themes/people/patterns with their quotes; no index,
  fingerprints, passage themes, model or key), coordinated + atomic off the main thread, on library load
  and every publish, skipped when the copy has the same date. The Application Support cache stays the
  source of truth. iOS reads it (uncoordinated, like the scan) on load and when the page opens; an iCloud
  placeholder (`.insights.json.icloud` or not-downloaded status) requests a download and polls; a missing,
  damaged or other-schema copy is ignored; the last copy read is kept in iOS Application Support and
  shown at once. Page: “Updated <time> on your Mac”, “· Downloading newer…”, and an empty-state line
  that says the Mac writes them (Simulator: `apple/build/snapshots/iphone-pass/insights-from-mac.png`). Dotfolder verified ignored by `LibraryStore.scan`, `LibraryWatcher.ignores`
  and the web app's `isHidden`. Quotes are the writer's own text already in the same folder.
- [x] People in Insights use Personal OS (Mac, paired): the activities controller keeps the people directory it
  reads (`GET /api/capture/people/context`, ids, names, aliases if any) and the Insights page rereads it when
  opened (≤ every 5 min; no token: nothing sent, names as written). `PersonalOSPeopleMatch`: a name or alias
  equal to a Personal OS name/alias (case, accents, spacing ignored), else a one-word name that is exactly one
  person's first name; ambiguous → unchanged. Matched people show their Personal OS name and a muted “Open in
  Personal OS” link to `/friends?person=<id>` (the route the Call Sheet links to; checked read-only in
  personal-os `friends-list.tsx`). Snapshot `personalos-people-{light,dark}.png`. Not shared to the iPhone
  copy (it has no directory): the iPhone shows names as written.
- [x] Journal gaps: `JournalLayout.dayGapTidy` turns a run of 2+ blank/whitespace lines above a day heading
  into one (CRLF kept; text, the top of the note, title/non-date headings and code untouched). Applied to
  the open journal at the 600 ms autosave pause, sparing the gap the selection is in or touches (the ⇧⌘J
  typing line), and with nothing spared when the writer opens another note. `replaceQuietly` is now
  cross-platform and keeps the first visible line on screen (mapped through the edits); one undo step.
  Gaps of zero blank lines are left as written (only pile-ups are tidied).
  iOS 27 Simulator: five piled-up gaps plus the unused ⇧⌘J line in the synthetic journal were tidied on
  the iPhone after opening the Journal row and switching notes; across two reinstalls (container moved)
  the journal designation stayed, confirming the storage-key fix.

## Health check, open loops → Personal OS, People on iPhone, closed drawer, ⌘K meaning (2026-10-05)

- [x] Live health check (app log, 10:02–14:55 today; earlier entries have aged out of the unified log).
  Granola sync ran every 15 min in every app session (15 + 1 notes, 0 added, 1 unavailable each time, no
  failures), including 3 s after the 14:45 launch, while the App Lock (on by default) still had the app
  locked. Library AI ran twice at 13:07 (612 of 614 passages, 2 skipped, 15 folders; one run started and
  was cancelled 0.3 s in by the next trigger, no error). Insights ran once at 11:51 (forced Refresh):
  8 recent, 10 themes, 10 people, 7 patterns, but **people and patterns each hit the 8,192-token output
  limit** after 83–90 s (`invalidResponse`), then succeeded on the retry. Fix: every list in those two
  replies states its bound in the schema and the prompt (≤ 10 people, ≤ 3 aliases, 1–3 quotes; ≤ 6
  patterns of 2–4 sentences with 2–4 quotes; quotes are a sentence or two), since structured outputs
  cannot enforce `maxItems`. Activities: one 200, no errors.
- [x] Open loops → Personal OS (Mac, paired). Checked read-only in personal-os
  `src/app/api/capture/smart/auto/route.ts`: the text is classified by Claude and committed as a to-do (Inbox
  project, To Do list), asset, person, trip or interaction; `url` is appended to the text and to a to-do's
  notes. So the label stays “Send to Personal OS” (not “Add task”) and the footer says what it became.
  Each Open loop (Insights page, and the AI tab's “Open loops” for loops quoting the open note) gets a
  quiet muted action when a Personal OS origin is set; the text is the title plus each quote with its
  written day and note, `url` = `ecpad://note/<path>`. Sent = any of its quotes sent (hashes of note path +
  quote in Application Support, no text), so a reworded loop never goes twice. Errors show under the loop
  (the Insights page has no footer). iOS: hidden. Tests: `OpenLoopSendsTests` (mock transport). Snapshots:
  `open-loop-{send,sent}-{light,dark}.png`, `note-panel-open-loops-{light,dark}.png`.
- [x] People matches in the shared iPhone copy: `PersonTrend.personalOS` (optional `PersonalOSLink` {name, url}),
  schema stays 1 (old readers ignore the key, new readers tolerate its absence; both pinned by tests). The Mac
  fills it at share time from `PersonalOSActivitiesController.links(for:)` (nil until the directory was read this
  session, so a launch never strips links the copy already has; read-and-empty = unpaired clears them), and
  `onDirectoryChange` relinks a same-day copy (only when the people are the same names, so a run in progress
  never shares partial sections). The iPhone reapplies a copy whose content changed at the same date and shows
  the Personal OS name plus “Open in Personal OS” (HTTPS only). iOS 27 Simulator, synthetic copy:
  `apple/build/snapshots/iphone-pass2/smoke-03b-insights-people.png`; Open loop shows no Send there.
- [x] Found while checking the log: the unit tests run hosted in EC Pad, and the login keychain holds the owner's
  real capture token and Claude key, so any test that built a default controller (e.g. the Insights page's
  directory read, activity runs) could use them; the test-run log showed `xctest` Personal OS replies.
  `KeychainItem` now shields the app's three items in the test host (read nil, save refused); tests inject
  tokens or use their own items. Also fixed a retain cycle from the links closure that kept a test's Library AI
  alive until its 60 s Insights timer fired in a later test.
- [x] VoiceOver: closed iPhone drawer. Probe (`testTheClosedDrawerIsOutOfTheAccessibilityTree`, the tree XCUITest
  and VoiceOver read): before the fix, with the drawer closed, the "Sidebar" container and its New Note, Search,
  Journal, Insights, Trash and Library Settings buttons were in the tree at x < 0, so `.accessibilityHidden(!open)`
  did not keep them out. Fix: the drawer and scrim leave the hierarchy once the close slide ends (`drawerMounted`,
  0.25 s, at once with Reduce Motion), and slide in with a leading move transition; an edge drag mounts them.
  After: nothing off screen, one New Note, the drawer's rows hittable when open and gone when closed again.
  Mac: the collapsed drawer was already removed (`if showDrawer`), nothing to do.
- [x] ⌘K by meaning. ⌘K had literal text matches plus the Ask row only. Now, on the Mac with Library AI on, up to
  5 passages follow under “By meaning”: query words (stopwords out, 4+ letters match as prefixes) against each
  passage's summary and summary quotes, and its AI folder's name/explanation (journal passages: their own
  Insights theme), IDF-weighted, half the words required, ≤ 2 per note, newest first on ties; a passage whose
  text contains the query is left to the text results. Each row: note title, then written day · summary; it
  opens with the summary's quote (else the passage's first line) selected. No request; the word index is
  built once per index revision. Tests `MeaningSearchTests`; snapshots `search-meaning-{light,dark}.png`.

### Review
- 579 macOS tests (566 + 13), zero Swift warnings, iOS Simulator build green; ECPadPhoneUITests 3/3 on the
  iOS 27 Simulator (shots in `apple/build/snapshots/iphone-pass2/`).
- Owed live: the next forced Insights refresh should show people/patterns without "output token limit reached"
  in the ai-request log; open loops and ⌘K by meaning need the installed build (not installed here).

## Pad changes (2026-10-15): spacing, new-note header + dates, pins in dates, password, hide margin notes, Draft with Claude

Eddie's list (screenshot `~/Desktop/CleanShot 2026-10-15 at 12.05.19 PM@2x.png`: a heading sitting tight on its paragraph).

- [x] 1. Spacing: more room under a heading (`headingSpaceAfter` 0.2 → 0.5 em); snapshot + fragment test.
- [x] 2. New note starts as a title heading (`# `, caret after it); footer and Note Settings show Created · Edited (file dates, nothing written into the note).
- [x] 3. Pinned notes also appear in their date section (drawer keeps the Pinned section on top).
- [x] 4. Password lock: Settings › Privacy › Unlock with: Touch ID (system) or an EC Pad password (PBKDF2 hash in the Keychain); lock screen takes the password; turning off / changing needs it.
- [x] 5. Margin notes: × on hover (and context menu) hides one comment for good (ids beside the margins cache); Note Settings restores a note's hidden comments; iOS list gets Hide.
- [x] 6. Draft with Claude (Mac): File › Draft with Claude… — a brief + everything in the note (pasted material, linked Granola meetings) goes to the Thinking model (Opus 5.5); the draft streams into a new note beside the source; revisions rewrite that draft as one undo step.
- [x] Builds (xcodegen, macOS, iOS Simulator), full test suite, zero warnings; DESIGN.md updated; one commit per item.

### Review (2026-10-15)
- Commits: 1104afb heading room · 462c146 pins under their date · ce10c1d new-note heading + Created · Edited · 0c4eca0 EC Pad password · 70721a9 hide a margin note · ed7e44d Draft with Claude.
- Verified: xcodegen, macOS build, iOS Simulator build (by id 43FBC0B5…, the name lookup fails), 744 macOS tests green, zero Swift warnings.
  Snapshots: `heading-title-{light,dark}.png` (the owner's case), `rhythm-*`, `window-locked-password-*`, `settings-privacy-password-*`, `draft-sheet-*`.
- Found on the way: `TypographyTests.testChangeKeepsTheFirstVisibleCharacterAndTheSelection` measured its anchor before setting a
  selection that scrolls a clipped line into view; the larger heading gap moved which line was clipped. It now measures after.
- Decisions to confirm with Eddie: the title heading is `# ` (not a date); dates come from the file (nothing written into notes);
  the EC Pad password replaces Touch ID when chosen (Touch ID would let anyone with the Mac password in); a draft goes to a new
  note beside the source rather than into it.
- Not done: install (`apple/build/releases`, see the install memory) and a live run of Draft with Claude against the real key.

## Follow-ups (2026-10-15, 12:30 screenshots): slow note loading, stray bullets

- [x] Bullets: an empty `- ` item is all hidden 0.01 pt glyphs, so its line collapsed to 6 pt (0.0001 at the end of the note)
  and the bullet was drawn between the lines; a new note's `# ` had the same squashed line. Every paragraph style now
  carries `minimumLineHeight` = the font's measured TextKit line (`layoutLineHeight`: `defaultLineHeight(for:)` rounds up
  and the ascender − descender + leading formula keeps leading the editor drops, both would have grown text lines), and an
  empty item's marker uses the body baseline. Text lines are unchanged to the decimal (`testEmptyItemsAndTitlesKeepAFullLine`);
  snapshots `list-empty-item-{light,dark}.png`.
- [ ] Slow to load new notes: not reproduced in-process (`PerformanceTests.testNewNoteAndSwitching`: new note 4–5 ms,
  switching 5 KB notes 6 ms, 650 KB 33 ms, 465-note library). The installed build logged nothing usable (the store's scan
  timings are info level, which `log show` does not keep). `open note: save/read/load ms`, `new note: create ms` and
  `rescan: N notes, ms` are now notice lines in the `library` category; after installing, read them with
  `/usr/bin/log show --last 1h --predicate 'subsystem == "com.eddie.ecpad" AND category == "library"'`. Suspects: the
  coordinated write of the previous note and the coordinated read on an iCloud library.

## Projects = folders (2026-10-15, Eddie: "use the existing folder structure, dump a lot there, not one document")

- [x] A project is a top-level folder; Mac drawer “Projects” section, File › New Project… ⌥⌘N, Move to Project in every
  note menu (shared `MoveNoteMenu`), selecting a project filters the notes and new notes go into it.
- [x] Draft with Claude reads the whole project by default (This note only as the other choice); the draft lands in the
  project folder; the session follows any of the project's notes. `DraftTests.testProjectsAreFoldersAndADraftReadsTheWholeProject`.
- Also this round: pinned rows in date sections were blank (shared SwiftUI identity) → fixed; builds 58, 59 installed.

## Voice memos → journal entries (2026-10-15, Eddie: "a voice memo as the material, Opus turns it into an entry, just like I use Granola")

- [x] File › Record Voice Memo… ⌃⌘R: record (AVAudioRecorder, kept in Application Support/EC Pad/Voice Memos), transcribe on
  this Mac (SpeechAnalyzer), then the Granola `.journal` import path writes it into the journal as today's entry with the
  transcript folded under it; its own ledger, no Granola connection needed. `VoiceMemoTests` (controller + journal end to end).
- [x] iPhone too (Eddie: "get it a Claude key, like Granola"): Settings › Claude on iOS holds the key; the phone records,
  transcribes on-device and writes the entry itself; mic button in the toolbar and drawer once a journal exists.
  Recordings kept 30 days (`VoiceMemoStore.prune`). Device build installed on EC PRO with `devicectl`.
- [ ] Owed live: the first recording needs the microphone prompt and the speech model download; check the `voice` log category.
- Note panel folded to Contents + Chat (Send to Personal OS in “…”); the AI-tab snapshot tests were trimmed.

## Project page + material (2026-10-15, Eddie: "click into a project and see all notes; add Granola links, online resources, previous notes")

- [x] Model: `ProjectLinks` (material = Markdown links in the project's notes; the page writes them under `## Material` in
  `<Project>/<project>.md`) and `WebSource` (a linked page's text, `URLSessionWebFetcher`); `ProjectLinksTests`, `WebSourceTests`.
- [x] Project page (Mac, iPad): a project row opens it in place of the note (again: closes it and clears the filter); Notes
  (newest first) and Material (note / meeting / web, × removes the page's own links); Draft with Claude, New Note,
  Add › Note… / Granola Meeting… / Link…; ⌘[ leaves it; locking clears it. `ProjectPageTests`, `project-page-*` snapshots.
- [x] Draft with Claude from the page (no open note needed) reads the project's notes, the linked notes and meetings, and
  the linked web pages (fetched first: “Reading N linked pages…”; a failed page is skipped).
- [x] Builds (xcodegen, macOS, iOS Simulator), full suite, zero warnings; DESIGN.md (≤ 180 lines).

## Draft pane (2026-10-15, Eddie: "enrich a note with Opus 5.5 in a side viewer so I can edit and tweak it")

- [x] Draft with Claude moves from a sheet into a Mac side pane right of the note or project page (`Views/DraftPane.swift`;
  `DraftSheet.swift` deleted): equal widths, 1 pt divider, note panel hidden, window minimum + `draftPaneMinWidth` (420);
  hidden in Focus and Insights; ⇧⌘D / File / the “…” toggle it, × closes it and keeps the session.
- [x] A second `EditorController` (`AppModel.draftEditor`, own undo manager, the writer's typography, no margins) backed by
  the draft note: streaming loads read-only, the first document is created as before and shown in the pane (the source stays
  open), revisions replace the pane's text as one undo step, pane edits save after 600 ms (`flushDraftSave`, also from every
  `flushSave`) and are what the next revision starts from (`DraftController.amendLatestDraft`); Stop/errors restore the last draft.
- [x] Open as Note; the note side opening the draft note closes the pane first; ⇧⌘D on the draft note brings back its source;
  a trashed draft note empties the pane and the next document makes a new note. Format menu acts on the focused editor.
- [x] Tests (`DraftTests`, `ProjectPageTests`), snapshots `draft-pane-{light,dark}`, `draft-pane-project-light`; DESIGN.md (180 lines).

### Review (Draft pane)
- Verified: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, full macOS suite 765 tests, 0 failures.
  Snapshots read: source note left, draft with two instructions in the pane, footer “Draft 2 · in “…” · 75 words”.
- Decisions: the pane editor gets its own `UndoManager` (sharing the window's let either editor's load clear the other's
  history); the Format menu follows the focused editor so ⌘B in the pane never touches the source. ⇧⌘D on the draft note
  itself opens the session's source on the note side (else closes it and shows the project page) so one file is never in
  two editors.
- Not done: install and a live run against the real key; the pane editor keeps the note's generous top padding.

## Enhance Selection (2026-10-15, Eddie: "I want to be able to select text and enhance it with AI")

- [x] Edit › Enhance Selection… ⇧⌘E (Mac, above Ask About Selection; not in the note's “…”, which has no Ask) and the
  editor's right-click menu (Enhance / Ask at the top, main editor only); `canEnhanceSelection` = Ask's gate + a writable note.
- [x] `EnhanceEngine` (role `.enhance`, the persona applies; one user turn: `<note>` without transcripts, ≤ 60,000
  characters around the selection, `<selection>`, the instruction) and `EnhanceController` (Draft's streaming shape, the
  thinking model, 4,096 tokens, `ai-enhance` log of counts only).
- [x] `SelectionEnhanceView` in a semitransient popover: presets Clearer / Tighter / Expand / Fix Writing, a free
  instruction, the rewrite streaming in, then Replace (⌘↩) / Insert Below / Try Again; closing cancels, nothing is written
  until Replace or Insert Below, each one undo step named “Enhance”; a moved passage is found again, a vanished one refused.
- [x] `EnhanceTests`, snapshots `selection-enhance-{light,dark}`, DESIGN.md (≤ 180 lines), full gate.

### Review (Enhance Selection)
- Verified: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, full macOS suite green (`EnhanceTests`:
  engine, controller, Replace / Insert Below / undo / moved / vanished passage, gates, right-click menu). Snapshots read:
  `apple/build/snapshots/selection-enhance-{light,dark}.png` (presets, field, finished rewrite in ink, Replace / Insert Below / Try Again).
- Decisions: the passage is the selection without the whitespace around it (so Replace never eats the line break after it);
  the right-click items are dimmed when their command cannot run (Library AI off, trashed note); a re-lock closes the popover
  and forgets the passage; `replace(…, undoName:)` names the step “Enhance”. Esc closes the popover (`onExitCommand`).
- `SelectionAskTests` failed on HEAD too (3 of 3 runs): a margin-notes request from Library AI landed before the
  “opening the popover sends nothing” check; it now counts only what the popover sends.
- Not done: install and a live run against the real key (check the `ai-enhance` log category after installing).

## Claude's reading (2026-10-15, Eddie: "I don't love the whole chat feature")

Chose "Claude's reading, not chat": the note panel's Chat tab (recents list, threads, bubbles, "Talk about this note")
becomes **Claude**: what Claude sees in the open note, one field to ask or tell it something, the answer as a block.

- [x] `Model/Reading.swift`, `ReadingEngine.swift`, `ReadingController.swift`: one structured Reading-model request
  per note (reflection ≤ 400, 2–3 questions ≤ 160, ≤ 5 connections to candidate notes with a quote verified against
  that note's text through the store), role `.reading` + persona, 3 s after open/save, cached at
  `Intelligence/<key>/reading/<hash>.json` on note + candidates + model + persona; needs only a key; `reading` log.
- [x] `Views/ClaudeReadingView.swift` (Mac) on the panel's Claude tab (`NotePanelTab.claude`, stored raw value kept):
  reflection, Questions (click fills the field), Connections (open the note), the "Ask or tell Claude" field and
  one streamed answer block with Add to Note / Make a Draft / Ask Again; follow-ups in memory only (`ReadingExchange`).
- [x] Margin box click: Claude tab, the comment as the answer block (caption), field focused, seed in the history.
- [x] View › Claude ⌃⌘A (panel on the Claude tab, field focused); Keyboard Shortcuts lists it.
- [x] Remove the note chat: `ConversationScope.note`, the note branch of the chat context, the panel's ChatView,
  its tests and the `chat-*` snapshots; Insights keeps its library conversation.
- [x] Tests (`ReadingTests`, pane tests), snapshots `claude-reading-{light,dark}`, DESIGN.md (≤ 180 lines), full gate.

### Review (Claude's reading)
- Commits: b2f1107 reading engine + controller · 3721d5f the Claude tab · the note-chat removal (this commit).
- Verified: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, full macOS suite 786 tests, 0 failures
  (`ReadingTests`, `ClaudeReadingTests`; conversation tests now library-only). Snapshots read:
  `apple/build/snapshots/claude-reading-{light,dark}.png` (reflection, 3 questions, 2 connections, a finished answer
  with Add to Note and, on a second row at 280 pt, Make a Draft / Ask Again, the field).
- Decisions: the reading is requested only while the Claude tab shows (opening notes with the panel elsewhere reads no
  key and sends nothing; showing the tab reads a stale note at once, edits wait 3 s); connections from related notes
  need Library AI on with summaries, linked notes need nothing; a margin box starts a fresh exchange (its comment is
  Claude's first turn); the margin note block has no Add/Draft/Again buttons (it answers no question); Add to Note
  inserts after a selection, never over it; the Insights chat keeps `focusChatComposer`, the tab has `focusClaudeField`.
- Removed: `ConversationScope.note` (older note conversation files stay on disk, skipped), the note branch of the chat
  context, the panel's ChatView/recents, `askAboutNote` without a selection, `ChatSnapshotTests` and its `chat-*` PNGs.
- Not done: install and a live run against the real key (check the `reading` log category after installing).


## Claude-written notes (2026-10-15, Eddie: "I don't think a Claude-generated note should be treated the same way as a note I made")

The drawer listed “IM 2026 Thinking”, “IM 2026 Thoughts [AI]” and “IM 2026 Thoughts” alike: Draft with Claude made a
plain note beside the source the moment the first document arrived, so Library AI, Insights, margin notes,
activities and exports read Claude's prose as his thinking.

- [x] Drafts outside the library: `DraftStore` at `Application Support/EC Pad/Drafts/<key>/<id>/` (`draft.md` +
  `session.json`: id, source, project, label, brief, instructions, dates; id = digest of the source or project), the pane
  editor backed by that file (600 ms), ⇧⌘D on the source / project page / a project note reopens it after relaunch,
  pruned after 30 days at launch. `draftPath`, `setDraftPath`, `draftNoteExists`, `reconcileDraftNote` go.
- [x] Pane actions: Keep as Note (note in the project folder else beside the source, Claude-written, opened, draft deleted),
  Insert at Caret (one “Insert Draft” undo step), × keeps the draft, Discard Draft deletes it; footer “Draft N · M words”.
- [x] `ClaudeNoteLedger` (`Intelligence/<key>/claude-notes.json`) remapped on rename/move/trash/restore, dropped by Empty
  Trash; `isClaudeWritten`/`markClaudeWritten`; `NoteProvenance.isExcludedFromAI` the one check.
- [x] Exclusions: Library AI index (folders, Insights, From Claude, meaning search), margin notes (no request, cached
  hidden), the Claude tab (a message + Mark as Mine), related/linked candidates, project draft material, activities,
  dating export, open loops. ⌘K text search still finds it; Draft and Enhance still work on it.
- [x] Drawer “Claude” tag (every note row, search hits), footer and Note Settings “Written by Claude”, the toggle in the
  note's “…” and Note Settings.
- [x] Tests (`DraftTests`, `ClaudeNotesTests`), snapshots `drawer-claude-tag-light`, `draft-pane-{light,dark}`; DESIGN.md
  (≤ 180 lines); full gate before each commit.

### Review (Claude-written notes)
- Commits: e024893 the ledger and exclusions · 91156be drafts outside the library · the drawer tag, footer and toggles (this commit).
- Verified: xcodegen, macOS and iOS Simulator builds with zero Swift warnings; full macOS suite 795+ tests. Every failure
  in the full runs was a timing threshold (the Mac's load average was 300–470 from other work): PerformanceTests,
  RelatedNotesTests ranking, TranscriptPerformanceTests, JournalNoteTests/NoteOutlineTests typing. Each passed rerun on
  its own; none of them touches changed code. One `testNewNoteAndSwitching` timing failure left 3 `untitled*.md` in the
  shared benchmark library (its cleanup runs after the asserts), which made 4 more PerformanceTests fail on the count;
  removed by hand.
- Snapshots read: `apple/build/snapshots/drawer-claude-tag-light.png` (muted “Claude” at the right of “IM 2026 Thoughts
  [AI]” only), `draft-pane-{light,dark}.png` (Discard by the ×, footer “Draft 2 · 75 words” with Insert at Caret and
  Keep as Note, the drawer showing only the source note).
- Decisions: Keep as Note and Insert at Caret sit in the pane's footer (the header keeps room for the title at the 420 pt
  minimum), Discard is a muted button by the ×; Insert at Caret needs the note itself on the note side (off on any
  project page). A restored session (after relaunch) keeps its instructions and the latest draft only; the next
  revision reads the material again and sends brief + that draft + the instruction. Notes Claude wrote are not project
  draft material (they were the “current draft left out” before). The ledger is never dropped on a write failure (that
  would hand Claude's notes to the index). The dating export keeps Claude's notes out without recording them as
  imports, so unmarking one exports it again. Duplicate keeps the flag.
- Not done: install and a live check; the existing “IM 2026 Thoughts [AI]” note must be marked by hand (… › Written by
  Claude). Older draft notes made before this change stay plain notes until marked.

## Navigation: one scope (2026-10-15)

- [x] Replace the drawer's separate disk/AI selections with one persisted `NoteScope`: All Notes, a project or an AI folder; fall back to All Notes when a saved folder is gone.
- [x] Put Library (All Notes, Projects, optional AI Folders) before one sticky named notes list; make project rows one-way navigation and include Library rows in keyboard traversal.
- [x] Keep a project scope while its note is open, widen search/link opens outside the scope to All Notes, and create project-scoped notes in that folder.
- [x] Add the shared Back to note action to the project and Insights pages when a note is open.
- [ ] Cover the model and page behavior, regenerate and inspect the drawer/page snapshots, update DESIGN.md, and run the full Mac/iOS gate with zero Swift warnings.

### Review

- Implemented one persisted Library scope, one-way project navigation, the sticky scoped list, unified keyboard traversal,
  scope-aware note creation/opening and the shared visible/⌘[ Back to note action.
- Offscreen snapshots inspected: `drawer-scope-all-light`, `drawer-scope-project-dark`, `window-project-dark` and
  `insights-page-{light,dark}` show the selected Library row, named/count header and quiet Back affordance.
- `xcodegen`, ad-hoc macOS, generic iOS Simulator and test compilation pass without Swift warnings; 7 focused model and
  snapshot tests pass. The exact signed/device/full-suite gate is still unchecked because this host cannot access the
  Mac Development certificate, CoreSimulator or `testmanagerd` (logs under `apple/build/final-*`).

## Projects: drag and one-click material (2026-10-15)

- [x] Make every drawer note row transferable and let project rows move dropped notes, with the specified targeted treatment.
- [x] Make the project page's Notes and Material sections distinct move/link drop zones, backed by testable model decisions.
- [x] Make the project Add menu's Note and Granola choices anchored popovers on Mac; a row click or Return adds once and closes, while caret Granola insertion stays unchanged.
- [ ] Cover transfer, drop and picker actions, regenerate and inspect the requested snapshots, update DESIGN.md, and run the full Mac/iOS gate with zero Swift warnings.

### Review

- Added `NoteDragItem` with the private note UTType and title proxy; drawer notes drag, project rows move, and project-page
  Notes/Material zones share tested accept/perform logic, exact empty copy, hints and monochrome focus-ring targets.
- Add › Note and Granola Meeting are anchored Mac popovers; row/Return commits and closes, iOS keeps one-tap sheets with
  Cancel, and caret Granola retains its explicit Insert action. Picker row write tests remain in the full suite.
- Offscreen snapshots inspected: `drawer-project-drop-dark` shows the targeted Work row and `project-page-drop-light`
  shows the Notes border/fill plus “Move here”, with no layout collision. The same host gate limitation above prevents an
  exact full-suite result and commits; source builds and the focused 7-test run are green.

## Project workspace + voice (2026-10-16, Eddie on the “IM 2026 Thinking” page: “I want an AI Draft section”, “a summary based on all the info attached”, “a universal box to ask questions and add items”, “all materials with tags, date, and author”; “I don't see the voice. I want voice to be a big part of this.”)

- [x] Summary engine: `ProjectSummary*` (one structured Reading request: where it stands, ≤ 5 points citing their item,
  ≤ 3 open questions; persona; notes Claude wrote left out), cached at `Intelligence/<key>/projects/<hash>.json` on the
  material fingerprint + model + persona, shown at once, refreshed 5 s after a material change only while the page
  shows, Refresh / Updated; no key → a message. `ProjectSummaryTests`.
- [x] The box (`Views/ProjectBox.swift`): add link / note / meeting, Ask Claude (answer block: Save as Note, Make a Draft,
  Ask Again), “Draft: …” for write/draft, Browse notes / meetings; the Add menu goes. `ProjectBoxTests`.
- [x] Drafts section (saved Draft pane session, Claude-written notes, New Draft) replaces Draft with Claude; one Material
  list (type, tags, author, date; All · Notes · Meetings · Links · Voice) replaces Notes + Material.
- [x] Voice destinations (journal / this note / project / new note), a voice-notes ledger, the Mac title-row mic, the
  iPhone mic always.
- [x] Dictation into the box and the Claude tab's field (live on-device `SpeechAnalyzer`).
- [x] Snapshots `project-workspace-{light,dark}`, `voice-sheet-destinations-light`, `window-title-mic-dark`; DESIGN.md
  (≤ 180 lines); full gate before each commit.

### Review (Project workspace + voice)
- Commits: f1b399f summary engine · 7b91d6c the box · 7a89ed6 Drafts + one Material list · 9958faf voice destinations
  and the title-row mic · dictation (this commit).
- Verified each commit: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, full macOS suite green
  (818 tests at the last gate). `TypewriterTests.testTypingKeepsCaretLineAtTheTypewriterPosition` failed once in the
  first gate and alone, and failed the same way on a clean HEAD worktree; it passed in every later full run (timing).
- Snapshots read: `apple/build/snapshots/project-workspace-{light,dark}.png` (box with “Add note “Pricing”” / “Ask
  Claude: pri” dropping under it, summary with cited points, Drafts with the saved session, a Claude note and New Draft,
  Material with tags, authors, dates and the filter), `project-page-drop-light.png` (Move into project / Link as
  material), `voice-sheet-destinations-light.png` (Save to “This note “Garden””), `window-title-mic-dark.png` (mic
  beside compose), `claude-reading-light.png` (the field's mic).
- Decisions: meeting attendees come from the synced file's date line (the ledger keeps none); a web link has no date
  (Markdown links carry none); the summary's fingerprint covers web addresses, not page text (pages are read only when a
  summary is made); New Draft clears the pane but the project's saved draft stays on disk until a new document replaces
  it (one session per project, as before); Save as Note keeps the page and lists the note under Drafts; the box's Draft
  and the pane are Mac-only, so iPad's Drafts list Claude's notes only; the destination is read when the words are
  ready (changeable while recording); a cleaning reply that keeps < 60% or adds > 15% of the words is refused.
- Not done: install and a live run (the first dictation asks for the microphone and may download the speech model;
  check the `voice` and `project-summary` log categories); Liquid Glass styling is the other worker's pass.

## Liquid Glass pass (2026-10-16, Eddie: "I want the design to feel more liquid glass")

Monochrome Liquid Glass over the chrome (macOS 26 / iOS 26), Helvetica Neue, no tint; the note stays solid for reading.

- [x] Tokens: `GlassKind` control / panel / chrome, `View.ecGlass(_:in:)` (no tint; solid fallback with Reduce
  Transparency or the `\.solidGlass` snapshot switch; Increase Contrast strokes), `glassPanelRadius` 16, `glassInset` 8.
- [x] Mac window: the drawer floats as `glassChrome` (8 pt inset, 16 pt corners) over the window background; the title
  row moves to the shell (traffic-light aligned) with glass circle `TitleIcon`s in one `GlassEffectContainer` per side;
  the note panel and Draft pane float as `glassPanel` (8 pt inset) instead of the 1 pt divider; segmented picker native.
- [x] Rows: the selected drawer row is a non-interactive `glassControl` (fallback `rowHighlight`); hover keeps `rowHover`.
- [x] Buttons: `primaryAction` → `.glassProminent` tinted ink (solid `PrimaryButtonStyle` as fallback), secondary `.glass`.
- [x] Floating surfaces: ⌘K panel, Enhance/Ask popover content, the Claude tab's field + answer block, Draft header,
  Insights quotes, status bar.
- [x] iPhone: glass toolbar/drawer buttons, the overlay drawer on `glassChrome`, the note panel sheet on the system sheet glass.
- [x] Tests: fallback unit test; `window-glass-{light,dark}`, `title-row-glass-dark` (+ solid variants); regenerate snapshots.
- [x] DESIGN.md look note + tokens (≤ 180 lines); full gate green, zero warnings; 2–3 commits.

### Review

- Three commits on `glass/liquid`: tokens + Mac chrome, floating surfaces + buttons, iPhone. Departures: the drawer is
  full-height glass, not an inset panel (its glass buttons would straddle an inset edge, since the traffic lights cannot
  move), and the note panel/Draft pane start under the 32 pt title row (8 pt from the sides and bottom) for the same
  reason; the sticky scope header sits on `.ultraThinMaterial` (`.bar` read as a white band in the Simulator); the
  iPhone drawer is an overlay, so it gets `glassChrome` rather than a sheet background; status bar = chrome glass.
- Seen: `glass-tokens-*` and `title-row-glass-dark` (ImageRenderer draws glass: ink/white prominent capsules, rimmed
  circles, a visible selected-row glass); `window-glass-*` (cacheDisplay: every position right, glass surfaces empty)
  and `window-glass-solid-*` (Reduce Transparency: outlined floating panel, old fills). Real glass only in the iPhone
  Simulator (phone UI tests on a cloned device): frosted drawer over the dimmed note, glass selected rows, two toolbar
  glass groups, glass Insights quotes, no band under the sticky header.
- Not verified: real Mac glass (no safe offscreen path), `.glassProminent` in an inactive Mac window, Increase Contrast.


## Images (2026-10-16, Eddie: "When I paste an image in, it should have a preview like Ulysses does.")

Paste or drop a picture into a note (Mac + iOS): the file lands beside the note, the note gets a standard
`![](name.png)` paragraph, and the editor shows the picture in place of the hidden syntax.

- [x] `Model/NoteImages.swift` (pure): image-line parsing, insertion with blank lines, file names
  (`<stem>-image-<yyyyMMdd-HHmmss>[-n].<ext>`), formats (heic → jpg, tiff → png), the 20 MB limit, references.
- [x] `LibraryStore.writeImage` (coordinated, create-only, never in Trash); `AppModel` records it in `ownWrites`;
  one undo step “Paste Image” / “Drop Image”; trashed/read-only notes refuse quietly; > 20 MB → footer message.
- [x] Input: Mac `EditorTextView` paste (⌘V, Paste enabled for image-only pasteboards) and drag-and-drop (image
  files, bitmap data); iOS paste (`UIPasteboard` images) and drop (`UITextDropDelegate`). The Draft pane writes next
  to its draft; Keep as Note copies the referenced images into the note's folder.
- [x] Rendering: a line that is exactly one image hides its syntax (`HiddenKind.image`, caret before/after, one arrow
  step, Backspace/Delete take it whole, a selected image deletes with its line), reserves the scaled height
  (`editorImageMaxHeight` 420, `editorImageSpacing` 12, never upscaled) and is drawn by `MarkdownLayoutManager`;
  missing → 80 pt “Image not found · name”; http(s) → host placeholder, loaded once (≤ 10 MB); thumbnails decoded
  off the main thread, `NSCache`d by URL + mtime + width; width changes restyle image lines only.
- [x] Click selects the image, double-click opens Quick Look (Mac `QLPreviewPanel`, iOS `QLPreviewController`);
  VoiceOver reads “Image, <alt or file name>”.
- [x] Moves (Move to Project/Folder, drag, Trash/Restore) take the note's pasted images no other note there uses.
- [x] Stats, `AICorpus`, Claude prompts (“[image]”), search ignore image lines; the outline never lists them.
- [x] Tests (temp libraries), snapshots `editor-image-{light,dark}`, `editor-image-missing-light`; DESIGN.md ≤ 180.

### Review (Images)
- Commits: 8b49092 paste/drop + storage + moves · 5a121b8 rendering · stats/AI/search + docs (this commit).
- Verified each commit: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, the full macOS suite green
  (830 → 837 → 841 tests; in the last gate `PerformanceTests.testNewNoteAndSwitching` failed once under load at
  49.7 ms vs 30, passed alone 3/3 at 12 ms and in a second full run). New: `NoteImagesTests` (names, insertion, heic/tiff, private pasteboards, the store's file,
  moves/Trash/Restore, the app's one undo step, 20 MB and Trash refusals), `EditorImageTests` (hidden syntax and
  reserved heights with a non-contiguous layout manager: wide fits, small not upscaled, tall capped at 420, missing 80;
  caret/arrow/delete; click/double-click/Delete/undo in a real view; column changes; remote placeholder with a fake
  fetch), `ImageElsewhereTests` (word counts, passages, prompts, search, outline, a moved note's link).
- Snapshots read: `apple/build/snapshots/editor-image-{light,dark}.png` (the picture at the column's full 520 pt,
  rounded, one blank line + 12 pt from the paragraphs above and below, nothing overlapping or clipped),
  `editor-image-selected-light.png` (tinted; the first render showed a 1 px selection sliver down the image line's
  left edge, now filtered in `fillBackgroundRectArray`), `editor-image-missing-light.png` (the 80 pt box, “Image not
  found · harbor-image-gone.png” centered, muted).
- Departures: images move with a note when they are EC Pad pastes (`-image-yyyyMMdd-HHmmss` names) it links and no
  other note in its folder links, whatever stem they carry (a stem test would strand images after the untitled → slug
  rename); one whose name is taken at the destination stays put (logged). The 12 pt above and below is inside the
  line's min = max height (the picture is drawn 12 pt below the line top), not paragraph spacing. iOS opens the
  preview on a tap on the already-selected picture (a double-tap recognizer would delay every tap in the text).
  Insert at Caret also copies the draft's pictures. Search skips matches inside image syntax only; inline images
  (text around them) render as before and count as words.
- Not done: no live run (no install by brief) and no Simulator paste/drop run (iOS paths are build-verified only);
  Quick Look panels are never opened in tests; typing right after a picture joins its line (Markdown), so the picture
  turns back into syntax until a Return; no pruning of image files a note no longer links.

- [ ] Moves (Move to Project/Folder, drag, Trash/Restore) take the note's pasted images no other note there uses.
- [ ] Stats, `AICorpus`, Claude prompts (“[image]”), search ignore image lines; the outline never lists them.
- [ ] Tests (temp libraries), snapshots `editor-image-{light,dark}`, `editor-image-missing-light`; DESIGN.md ≤ 180.

## Voice on the iPhone (2026-10-16, Eddie: "Make voice more prominent of a feature on mobile with live transcription, etc.")

One tap to record on the iPhone, the words on screen as they are spoken, and Shortcuts / Spotlight / the Action
Button; the Mac sheet shares the live transcript and the level meter.

- [x] Live transcription in the recorder: one `AVAudioEngine` input tap writes the `.m4a` (30-day safety net, as
  before) and feeds the on-device `SpeechAnalyzer`/`SpeechTranscriber` (volatile results; the pipeline shared with
  Dictation as `LiveSpeech`) and the level meter. `LiveTranscript` (finalized + volatile, revision for the scroll
  anchor); Stop uses the live words, and transcribes the file as before only when the live pipeline failed or heard
  nothing. Pause / Resume (elapsed time excludes pauses; the iPhone pauses when the app leaves the foreground).
- [x] iPhone recording screen (full-screen cover): “Save to: Journal ▾” menu, the live transcript (finalized ink,
  volatile muted, auto-scrolling, large Helvetica Neue), a 24-bar level meter (static with Reduce Motion), the 76 pt
  glass Record/Stop, elapsed time, Pause/Resume, Discard; after Stop “Saving to …” then the result with Open and Done
  (Claude's part carries on in the background).
- [x] One tap from anywhere: a 64 pt floating glass mic (bottom-centre over the empty state, bottom-trailing over a
  note; hidden with the keyboard, the drawer, Insights, Focus); long-press = the destination menu first. The drawer's
  mic stays (and records at once); the toolbar mic goes.
- [x] `RecordVoiceMemoIntent` + `AppShortcutsProvider` (Shortcuts, Spotlight, Action Button): opens the app into
  recording, journal when designated else a new Inbox note; waits for unlock and for the app to be in front.
- [x] Mac sheet: the same live transcript and level meter; title-row mic and ⌃⌘R unchanged.
- [x] Tests: live transcript model, live vs file fallback, destinations unchanged, intent routing, deferred while
  locked, floating mic visibility; iPhone UI test (cloned Simulator, microphone revoked so no real audio is ever
  captured) with screenshots; snapshots `voice-live-phone-{light,dark}`, `phone-floating-mic-light`,
  `voice-live-mac-dark`. DESIGN.md (≤ 180 lines). Full gate before each commit.

### Review (Voice on the iPhone)
- Commits on `voice/mobile`: 139f150 live transcription in the recorder · 5d68ba2 the iPhone recording screen ·
  21f8034 floating mic + `RecordVoiceMemoIntent` / App Shortcuts · the Mac sheet + DESIGN.md (this commit).
- Verified each commit: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, full macOS suite green
  (842 → 843 → 848 → 849 tests). iPhone UI tests 4/4 on a cloned iPhone 17 Pro Max with the app's microphone
  revoked (`simctl privacy revoke microphone`), so no audio was ever captured from this Mac.
- Seen: `apple/build/snapshots/voice-live-phone-{light,dark}.png` (Save to: Journal, two finalized sentences in ink, a
  muted tail, the 24-bar meter, 1:52, Discard · Stop · Pause), `voice-saved-phone-light.png` (the words, the result
  line, Open Note + Done), `phone-floating-mic-light.png` (mic bottom trailing above the word count) and
  `phone-floating-mic-empty-light.png` (centred under “No note open”), `voice-live-mac-dark.png` (Mac sheet with the
  live words and meter). Simulator (real glass): `voice-01` frosted floating mic over Welcome, toolbar without a mic;
  `voice-02` the full-screen screen (menu, placeholder, the microphone message, the glass Record); `voice-03` the
  destinations menu; `voice-04` touch and hold: “Record to” menu over the note; `voice-05` the open drawer with its
  own mic and no floating one.
- Decisions: one `AVAudioEngine` tap records, meters and transcribes (two clients on the microphone were the risk
  with `AVAudioRecorder`); the file is mono AAC at the input rate (≤ 48 kHz); a heard-nothing live result also falls
  back to the file; the iPhone pauses a recording when the app leaves the foreground (no background audio mode);
  the intent uses `supportedModes = .foreground(.immediate)` (`openAppWhenRun` is deprecated in iOS 26) and
  `.requiresAuthentication`; Shortcuts record into the journal (or Inbox) regardless of the open note; the iPhone
  always has a note open (a library is never empty), so the centred mic shows only after the open note is trashed;
  the done state shows the result line (“Saved as … in Inbox.”, “Added to your journal …”) rather than a bare
  “Saved”; transcript 22 pt on iPhone, 15 pt on the Mac; the drawer's mic now records at once too.
- Not done: a Control Center control (`ControlWidget` needs a widget extension target: skipped); a live run on a
  device (microphone prompt, speech model download, a real Action Button press, the lock-wait on hardware; check the
  `voice` log category); recording while the iPhone is locked or in the background.


## Open: flaky Typewriter test (2026-10-16)
- [ ] `TypewriterTests.testTypingKeepsCaretLineAtTheTypewriterPosition` fails in about half of full-suite runs
  (caret line at ~5,600 pt instead of 360) and passes every time alone; it failed the same way on a clean
  checkout before the image and voice work. Likely an ordering/shared-state leak from an earlier test
  (window size or typewriter scroll state). Find the leaking test and fix it rather than loosening the assert.

## Folders and Projects (2026-10-16, Eddie: "a project is a compilation of notes, of links, of PDFs … folders are where the things live … almost like Apple Notes")

Eddie's four decisions: (1) **storage**: each project is `Projects/<name>/project.md` (`# Name`, optional
description, `## Notes` / `## Links` / `## Meetings` / `## Files` as relative Markdown links) plus the files dropped
into it, beside `project.md`; EC Pad hides `Projects/` from Folders, lists, search and the AI index; notes stay in
their folders. (2) **migration**: every top-level folder stays a Folder; one EC Pad used as a project (its
`<folder>/<slug>.md` container note with `## Material`) also becomes `Projects/<folder>/project.md` linking every
note in it plus the Material items, and the container note goes to the Trash; once per library, idempotent, counts
logged. (3) **auto-classify**: Claude suggests a project for a new or edited note (Reading model, cached, 10 s after
the last edit, one request per change, never for Claude's notes); nothing joins until Add; Not now / Dismiss is
remembered per note + project outside the notes. (4) **three columns**: sidebar (Search, Journal, Insights,
Projects, Folders with All Notes and Inbox, Themes) · list (a folder's notes, or a project's header, box, summary,
Drafts, items, Suggested) · detail (the note, a link preview, a PDF, Quick Look, or the project overview); iPad a
three-column split, iPhone a navigation stack.

- [x] 1. Project model: `ProjectFile` (parse/edit `project.md`), `Project` in the scan (Projects/ hidden), membership
  (add, remove, move between projects, files copied in), links kept valid on move/rename/Trash/restore/Empty Trash;
  material, drafts, Save as Note, voice "This project" on the new model; the container note goes.
- [x] 2. Migration of folders EC Pad used as projects (Mac; marker in Application Support).
- [x] 3. Mac three columns + iPad split: sidebar, list column (resizable), detail (note, overview, link preview, PDF,
  Quick Look); Tab sidebar → list → note; ⌃⌘S as today.
- [x] 4. Drag: onto a folder moves, onto a project adds, project → project moves (Option keeps both); Finder files onto
  a project; Add to Project ▸ (checkmarks) and Move to Folder ▸ menus; the note's project chips.
- [x] 5. Auto-classify suggestions (engine, controller, dismissals, the note's line, the project's Suggested section).
- [x] 6. iPhone navigation stack (sidebar → list → note), projects first-class; UI test with screenshots.
- [x] 7. DESIGN.md (≤ 180 lines) and the review here.

### Review (Folders and Projects)
- Commits: fe0a4fd project model + project.md + membership + link upkeep (+ the folder's generated `CLAUDE.md`,
  `Synthesis.md` reserved) · 5b0b8d5 migration · 6771141 Mac three columns + iPad · 31b7663 drag and drop + menus +
  chips · 88d7501 auto-classify · 4a8e2ec iPhone stack + UI tests · docs (this commit).
- Verified each commit: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, the full macOS suite
  (857 → 859 → 863 → 866 → 870 → 869 tests; 0 failures in the final gates). Timing failures under load (load
  average 370–390 from other work: PerformanceTests, RelatedNotes ranking, TranscriptPerformance, the known
  Typewriter flake) passed when rerun alone; `ProjectSummaryTests`' debounce test indexed a request a superseded
  refresh had not made yet (a crash under load): it now waits for the request. iPhone UI tests 5/5 on a cloned
  iPhone 17 Pro Max with the microphone revoked.
- New tests: `ProjectFileTests`, `ProjectMaterialTests` (items), `ProjectPageTests` (hidden from folders, lists,
  search and index; membership; links on move, folder rename, Trash, restore, Empty Trash, note and project rename;
  files copied + PDF text; drafts), `ProjectMigrationTests`, `ThreeColumnTests` (sidebar → list, one selection,
  items → detail, Tab order, list width, the iPhone stack), `ProjectDragTests`, `ProjectSuggestTests`.
- Snapshots read (`apple/build/snapshots/`): `window-three-columns-{light,dark}` (Work selected in the folder tree,
  its three notes, Harbor Notes open), `window-project-columns-{light,dark}` (Deal selected; box, summary's first
  paragraph + More, Drafts, six items with folder/host and date; the overview with the full summary),
  `project-column-{light,dark}` (suggestions open over the summary), `window-note-suggestion-light` (Suggested
  section; “Belongs in Deal? Add · Not now” under the footer), `window-project-note-light` (the footer's Deal chip),
  `phone-project-list-light`, `sidebar-*`. Simulator: `scratchpad/phone-projects/projects-01…06` (sidebar with
  Projects/Folders, the new project's list with box and mic, the new note, the project listing it with its Inbox
  line, the note opened from the project with its project chip, the sidebar with the project).
- Decisions: the box lives in the list column; its answers show in the overview beside it (under the box on the
  iPhone), so there are never two fields; ⌃⌘S hides sidebar and list together (the note alone, as before); the
  migration runs on the Mac only (the iPhone would race the Mac's iCloud copy) and leaves a marker only when it
  migrated something; the sidebar and header counts are the project's items (Claude's drafts apart); a listed note in
  the Trash stays listed (“In Trash”) until restored or Empty Trash; files listed in project.md that are gone show as
  “Not found”, files copied into the folder by hand show too; links keep their labels on move (a rename relabels).
- Not done: install and a live run (the migration of “IM 2026 Thinking” on the real library, a real auto-classify
  request; check the `projects` and `project-suggest` log categories); iPad was only built, not run in a Simulator;
  Finder file drops and the Option copy cursor are build-verified (the drop decisions are tested at the model).

## Editor: dates, Polish, margin threads (2026-10-16)
Eddie on the IM 2026 Thoughts window: "what's the point of this" (the footer's "Created 3:19 PM · Edited 3:19 PM"),
"formatting bug" (a thin gray line above a bold heading), "I want to be able to comment on specific points in here and
have a conversation with Claude in the margins", and "a feature on top right that said Claude … analyze my document,
ask me questions and turn it into a more polished document with better thinking". Branch `editor/claude`.

- [x] Dates: every atomic replace of a note (`writeSheet`, renames, `updateFile`, sync writers) reads the file's
  creation date first and sets it back (`LibraryStore.replaceKeepingCreationDate`, same coordination). Notes already
  reset cannot be recovered from the file. The footer shows one relative date (`NoteDates.footer`: "Edited just now /
  5 min ago / today 3:22 PM / Oct 15", read every minute); a note never edited since made shows only its word count;
  Created and exact times stay in the hover help and Note Settings.
- [x] The stray line: the top half-point row of an earlier selection band. AppKit fills the selection on whole
  points (each rect rounded outward) but invalidates the fractional line rects when the selection collapses, so on
  Retina that row was never repainted. `EditorTextView.setNeedsDisplay` rounds every invalidation out to whole
  points. `SelectionRedrawTests` records fills and invalidations (swizzled, restored after each test): before the
  fix 15 selections of the sample note left rows behind.
- [x] Polish (the note's top-right "Claude" glass capsule; Mac): the Draft pane opens on a first stage. Claude
  (thinking model, persona) reads the note's blocks (`MarginParagraphs.blocks`, numbered) and its linked notes in one
  structured request (`PolishEngine`, retried once when unusable): a read (≤ 500 chars) and 3–6 questions (≤ 160,
  each tied to a block id). Each question has a multi-line answer field (⌘↩ next), a mic (`DictationController`
  `.polishAnswer`) and Skip; "Write the polished version" sends the note, the read and the answered questions
  (skipped and empty ones left out) with `polishRules` and streams the document into the pane as a first draft;
  Revise, Insert at Caret, Keep as Note and Discard work as before. Questions and answers live only in the session
  file (`DraftSession.polish`, its own id `DraftStore.polishID`, so a Draft with Claude session on the same note is
  never replaced); they come back after relaunch without a new reading. ⇧⌘D is unchanged.
- [x] Conversations in the margin (`MarginThread*`): Edit › Comment… ⇧⌘M (⌥⌘M is the system's Minimize All),
  right-click Comment… (caret or selection), or Comment in the Ask/Enhance popovers starts a thread on the selection
  (quoted exactly) beside its block; clicking one of Claude's margin notes opens its thread with the comment as the
  first turn (replacing "opens the Claude tab"; the note's box gives way to the thread). Return sends; Claude
  (thinking model, persona, `marginThreadRules`, ≤ 120 words; the note, the passage and, with Library AI on,
  related summaries) streams into the card; replies follow; past four turns the older ones fold to "N earlier".
  Cards are SwiftUI (`MarginThreadCard`) in the margin overlay, collapsed to a one-line marker (first words, count)
  unless focused; a click in the text folds them. Anchoring: block id + quote; the editor shifts each thread's range
  through edits and each save re-anchors it to the block there; a deleted block makes it Detached (Note Settings ›
  Comments, with Delete); Resolve hides it (Show Resolved, Reopen). Stored outside the note at
  `Intelligence/<key>/threads/<hash(path)>.json`, remapped on move/rename. iPhone: the note panel's Margin Notes
  tab lists threads (open, with reply) and a Reply on each margin note. A conversation also shows the margin column
  when Library AI or the margin-notes toggle is off.
- [x] Tests (temp libraries only): creation date across writes; footer strings; selection invalidation; Polish
  parse/input/opening, the app flow with fake providers (session persistence, relaunch, skipped answers left out);
  threads store/remap, anchors through edits and deletion, messages, the app flow (start from a selection, streamed
  reply, reply again, follow an edit, resolve, move, detach, delete, never in the note), a margin note's thread.
- [x] Snapshots (`apple/build/snapshots/`): `footer-edited-light`, `draft-polish-questions-{light,dark}`,
  `margin-thread-{light,dark}`.

### Review
- Departures: Comment is ⇧⌘M, not ⌥⌘M (reserved by Window › Minimize All; `AppShortcutTests` forbids it). The
  footer keeps "Written by Claude ·" before "Edited …" on a note Claude wrote. Polish and the threads are one
  commit each, not two. The iPhone Claude button for Polish is not built: the Draft pane is Mac-only; the iPhone
  lists and replies to threads.
- Not verified live: no request was sent to Claude (fake streams and structured replies only); the cards' keyboard
  behavior (Return sends in the multi-line field, Esc folds) is by SwiftUI's defaults, not driven in a test.
- Changed tests: `MarginNotesControllerTests` (a box's click now opens its conversation, not the Claude tab) and
  `EnhanceTests` (the Edit menu and the right-click menu gained Comment). The first full run showed
  `testOpenBigNote` at 455 ms over its 450 ms ceiling: anchoring split the 650 KB note on open even with no
  threads; `MarginThreadsController.anchor` now returns at once when a note has none.
- The 2026-10-15 lesson (no threads, no recents list) still holds where it was about: there is no chat panel and no
  list of conversations; each conversation lives on the passage it is about, as briefed.

## Project synthesis and hand-offs (2026-10-16, Eddie: "all the shit dumped there … it should come up and give me a synthesis of all of my thinking … and I don't want to continuously drop things in"; "send it to Claude Code, or send it to regular Claude")

Plan (one commit each, full gate before each):
- [x] 1. Synthesis.md, a living document: `ProjectSynthesisEngine` (every item clipped ≤ 12k, ≤ 150k total,
  truncation disclosed; C2 report recipe: Where it stands · What I think · What others said · What the data says ·
  Tensions and open questions · Next decisions · Sources; inline `[Title](link)` citations; nothing from outside;
  `[missing: …]`), `ProjectSynthesisController` (3 min quiet period per project, one at a time, Update, cancelled by
  lock/library change; Mac automatic), `.history/` (≤ 10), Claude ledger, CLAUDE.md date + counts; replaces the
  Summary (its cache dropped); overview + iPhone list + Open as Note (read-only).
- [x] 2. Item kinds (Thinking · Conversations · Research · Data · Drafts): defaults, Claude's classification
  (cached per item fingerprint), writer override as project.md sections, filter chips with counts, row chips.
- [x] 3. People: attendees + Claude's (≤ 12, why) in project.md `## People`; chips under the title; filter.
- [x] 4. Link enrichment (2–3 sentences, description line), PDF text cached in Application Support, CSV/TSV rows.
- [x] 5. Status (idea · active · on hold · done) in project.md; sidebar chip, sort and dim.
- [x] 6. Suggestions for new meetings and journal passages (Suggested section + the note's line; kind sections).
- [x] 7. Hand-offs: Open in Claude Code (`.command`, Mac), Export for Claude… (Mac folder, iOS share sheet).
- [x] 8. The project's big mic; "This project" voice notes as Thinking items.
- [x] 9. DESIGN.md, review.

### Review (Project synthesis and hand-offs)
- Commits: a652b83 Synthesis.md (replaces the Summary) · 524b39f kinds + chips · f29ed45 people · 2fa03a5 link summaries,
  PDF text cache, CSV rows · 6fca4a8 status · dd00d3c meetings and journal passages suggested · 21ce4dc Open in Claude
  Code + Export for Claude · cc8ec45 the project's big mic · docs (this commit).
- Verified each commit: xcodegen, macOS and iOS Simulator builds with zero Swift warnings, the full macOS suite
  (885 at the start → 890 → 893 → 895 → 897 → 900 → 902 → 905 → 905; 0 failures in the final gates).
  `JournalTitlesTests.testAStaleReplyIsDiscarded` failed once under load (a 20 ms wait) and passed 3/3 alone.
- New tests: `ProjectSynthesisTests` (clipping + truncation note, finished document + Sources, history names ≤ 10,
  blocks, Update with every item's text and no transcript, Claude ledger, CLAUDE.md date + counts, citations open
  items, Open as Note, history rotation, quiet period: no request per add and one after, no key, the lock cancels),
  `ProjectKindTests` (defaults, the writer's kind as a section with its description, Claude's kinds cached and not
  asked again, chips), `ProjectPeopleTests`, `ProjectEnrichmentTests` (link summary written, generated PDF through
  PDFKit + the cache, CSV rows), `ProjectStatusTests`, `ProjectSuggestTests` (passages and meetings), `ProjectHandoffTests`
  (`.command` file through a fake launcher and a fake clipboard; the export folder).
- Snapshots read (`apple/build/snapshots/`): `project-synthesis-{light,dark}` (sidebar, the list with people chips, kind
  chips and rows with kind + people chips; the overview with people, description and the synthesis: headings, linked
  citations underlined, Sources), `project-items-chips-dark` (All 4 · Thinking 1 · Conversations 0 (dimmed) · Research
  · Data · Drafts; rows Data / Drafts / Thinking / Research), `phone-project-synthesis-light` (iPhone list: title and
  “…”, people, the box with the big glass mic, the synthesis' first blocks + More, chips, items),
  `sidebar-project-status-light` (Deal “active”, Archive “done” last and dimmed), `window-project-columns-*`.
- Decisions: the synthesis' fingerprint covers items (title, link, kind, type, text), name and description, not the
  model, persona, people or linked pages' text (a persona change waits for the next material change or Update);
  automatic runs are Mac only (one writer of `Synthesis.md` per library), Update works on the iPhone; history files are
  named by the replaced version's date; Claude's Sources list is kept, ours is appended only when it has none; items
  added by the box, drops and pickers still go under their type sections (Claude classifies them), accepted
  suggestions and project voice memos go under a kind section (the writer's choice); Claude's notes are items of kind
  Drafts (the Drafts section keeps only the Draft pane's session); people: listed ones stay first, attendees and
  Claude's are appended (≤ 12), a name Claude gives must be in the material; a removed person can come back at the
  next synthesis; journal passages are offered only for today and yesterday; `Open in Claude Code` looks for `claude`
  where its installers put it (the sandbox has no login PATH) and strips the quarantine flag before Launch Services
  opens the `.command` file with Terminal; Export writes into the picked folder directly (“ 2” when taken).
- Not done / not verified live: no request was sent to Claude (fake models only); Terminal opening the `.command`
  file from the sandbox (quarantine removal, Launch Services) is build-verified only; the iOS share sheet and the big
  mic on the iPhone were built, not run in the Simulator; check the `project-synthesis`, `project-kinds` and `projects`
  log categories after install.

## iPhone navigation (2026-10-17, Eddie on build 80: "The navigation for mobile is still not good. First of all, I don't see any projects here, or folders. Second, when I click into it, there's just a lot of redundant notes that [say] IM 2026 Thinking, a lot of the same note. Doesn't make sense to me.")

Later the same evening, on the Mac: All Notes listed “IM 2026 Thoughts”, “Therapy Notes” and “2026 Journal” under Pinned and
again under their dates (two rows drawn selected) and “IM 2026 Thoughts [AI]” among his own notes (“this is weird as well”);
and on the project page: “this should be a plus which triggers a new text or voice note”, “this should be a collection of
artifacts”, “spacing is weird”, and two “Inbox” rows in Folders.

### Reproduction (fixture, iPhone 17 Pro Simulator clone, before any change)
`ECPadTests/PhoneFixtureLibrary.swift` builds a library shaped like his in a temp folder: 12 folders of dated notes, a journal,
Granola meetings, three pinned notes edited recently, “IM 2026 Thinking” (12 notes, three under the first heading “IM 2026
Thinking”, untitled ones, two voice notes, Claude's “IM 2026 Thoughts [AI]”) with the container note and its `## Material`;
the real Mac migration (`AppModel` on macOS), then what later builds wrote (kinds, a link summary, People, Status, Synthesis.md,
.history/, CLAUDE.md, a data file, two more projects), then iCloud and the phone's build 75 (the container written again, its
`im-2026-thinking 2.md`, `therapy-notes 2.md`, `project 2.md` / `Synthesis 2.md` / `CLAUDE 2.md`, a whole
`Projects/IM 2026 Thinking 2/`, `.icloud` placeholders incl. a project's `project.md`). Exported as the iPhone's container
and walked by `PhoneNavigationUITests` from a cold launch (`scratchpad/phone-nav/before/nav-*.png`). Found:
- (a) Projects and Folders out of reach: the phone opened on the last note over its list (`phonePath = [.list, .detail]`);
  the root, the only screen with Projects and Folders, was two Backs away behind unlabeled chevrons (the root had no title),
  and the list it backed into (the folder “IM 2026 Thinking”) gave no sign it was not the top (nav-01, nav-02).
- (b) The same note twice: a pinned note was listed under Pinned and again under its date (`recentSections`, by design
  since 2026-10-15) in All Notes, Inbox and folders, both rows drawn selected (nav-13; his Mac screenshot).
- (c) Rows that read the same: the folder list was one line per note, five titled “IM 2026 Thinking” (the container note, its
  iCloud copy, three notes under that heading); the project's rows all said “IM 2026 Thinking” as their second line (the
  folder, `ProjectItems.folderName`, 11 of 16 rows); two sidebar projects named “IM 2026 Thinking” (the folder copy's
  project.md has the same title) and two identical project chips under the note (nav-02, nav-05, nav-08, nav-01).
- (d) EC Pad's files as notes: the container note written again after the migration and its copy were notes in the folder,
  in All Notes and in search (the scan hid nothing of the kind); `project 2.md`, `Synthesis 2.md`, `CLAUDE 2.md` were
  “files” of the project (`ProjectClaudeFile.isReserved` matched exact names only).

### Plan
- [x] 1. Fixture + reproduction (macOS tests, the Simulator walk).
- [x] 2. The iPhone opens at the root every cold launch (the last note loaded, not pushed; anything opened later pushes);
  the root is “EC Pad” (large title; mic and compose in its bar); lists get their name as a large title; back buttons name
  where they go; the project header drops its repeated name.
- [x] 3. Rows: iPhone note rows “<date> · <first words>”; project rows' second line the first words, the folder only when it
  is not the project's usual one; empty notes “New Note”; search rows dated; an iCloud copy says so.
- [x] 4. One row per note (`NoteList`): Pinned only once; Claude's notes in a collapsed “Written by Claude (N)” at the bottom
  (title without “[AI]”), in a project only under Drafts; Suggested never repeats an item; one selected row.
- [x] 5. Hidden: returned container notes (and copies), EC Pad's files and their copies under Projects/; a copied project folder
  is its own project named by its folder; the Mac folds a returned container's Material into the project and trashes it
  (idempotent, counts logged).
- [x] 6. Project page: one “+” (New Text Note, New Voice Note, Add Files…, Add Link…) for the round mic and New Note; items as
  artifact cards (synthesis card first; 2 to a row from 340 pt, 1 on the iPhone; drop zone under few); kind chips only for
  kinds with items; the note's first line level with the list's title on the Mac; the root's notes are “Unfiled” and a
  project's new notes go to a real “Inbox” folder when there is one.
- [x] 7. DESIGN.md, lessons, this review.

### Review (iPhone navigation)
- Commits: 227f400 code and tests (one commit: the phone stack, rows, dedupe, hidden files, the fold and the project-page
  requests share `AppModel`, `ProjectColumn`, `ListColumn` and the scan, and each full gate took 30–60 min under a load
  average of 100–550 with the Simulator service hanging; see Departures) · docs (this commit).
- Gate on the final tree: xcodegen, macOS and iOS Simulator (id 43FBC0B5…) builds with zero warnings, the full macOS suite
  918 tests, 0 failures (two runs). iPhone walk `PhoneNavigationUITests` passed on a clone of the iPhone 17 Pro, dark and
  light, the microphone revoked.
- After (scratchpad `phone-nav/after-dark/`, `after-light/`): nav-01 the root at launch (“EC Pad”, Search, Journal,
  Insights, Projects with counts and status, “IM 2026 Thinking” and “IM 2026 Thinking 2” apart, Folders with Unfiled);
  nav-07 the project (large title, no repeated name, the “+”, Drafts holding Claude's note, cards); nav-07b the “+” menu;
  nav-10 a note opened from it, Back reads “IM 2026 Thinking”; nav-11b Pad Launch's artifacts (synthesis, PDF thumbnail,
  meeting attendees, link summary); nav-12 the folder (two-line rows, the three “IM 2026 Thinking” rows told apart by date
  and first words, “Written by Claude (1)” collapsed); nav-13 All Notes (Pinned once, Back reads “EC Pad”); nav-15 search
  (dated rows).
- Snapshots (`apple/build/snapshots/`): `phone-root-{light,dark}`, `phone-folder-list-light`, `phone-project-items-light`,
  `phone-project-artifacts-light` (offscreen, `\.phoneLayout`), `window-all-notes-dark` (Pinned once, one selected row),
  `window-note-aligned-dark` (the title level with “All Notes”), `list-written-by-claude-dark`, `project-artifacts-{light,dark}`
  (two to a row at 400 pt), and from the Simulator `project-plus-menu-light`, `phone-sim-root-{light,dark}`,
  `phone-sim-project-artifacts-light`. Existing window and sidebar snapshots regenerated in the suite (Unfiled, Pinned once).
- Departures: fewer commits than briefed (above); the root keeps Search, Journal and Insights above Projects; voice cards
  show the date, not a duration (the note does not keep the recording's length); the iPhone does not know Claude's notes
  (the ledger is per device), so there “IM 2026 Thoughts [AI]” is listed with his notes until marked; the Mac's fold runs
  whenever a returned container is seen, not only after the marker (a project of the folder's name is the condition);
  a note's own iCloud copy (`therapy-notes 2.md`) stays listed, marked “iCloud copy” on the iPhone.
- Not done / not verified: install and a live run on his phone and library; iPad was built, not run (its note's top and
  list are unchanged); Add Files… was tested at the model (the system importer was not driven); Finder drops on the drop
  zone are build-verified. Check the `library` log line (container notes hidden, EC Pad files hidden, project folder
  copies) and `projects` (“Returned containers: …”) after install.

## Files into projects (2026-10-17, Eddie: "I want to be able to drop a PDF in the project as well.")

Plan (one focused commit and full gate per step):
- [x] 1. Make the entire project list column and overview one monochrome multi-file drop target while preserving note drags.
- [x] 2. Expose one system file importer through a paperclip beside the box mic, project context/“…” menus and the Mac File menu, plus box paste for file URLs / PDF data.
- [x] 3. Register Open in EC Pad and route incoming files through the project-or-new-project sheet, removing only verified app-owned iOS Inbox copies after success.
- [x] 4. Finish batch behavior: 200 MB guard, readable errors, ` 2` names, kind sections, one synthesis schedule and status copy.
- [x] 5. Render and inspect the three requested snapshots; update `DESIGN.md` and finish this section with the gated review.

### Review (Files into projects)
- Implemented whole-column and overview drops, one shared multi-file importer reached from the box paperclip, project context/“…” and File menus, box file/PDF paste, and Open With/Share routing to a recent-project chooser or New Project. Attachments are copied security-scoped in one batch metadata write, named with ` 2`, limited to 200 MB, placed immediately in Research/Data, surfaced with a short status, and continue through cached PDFKit text and the existing detail previews.
- Added coverage for drop/provider types; picker shortcut uniqueness; file URL/PDF-data paste; multiple files, collision, missing/oversize errors, Markdown-safe names, kind sections, PDF synthesis material and one debounce schedule; Inbox ownership, queued arrivals, stale actions, rollback and New Project retention; plus the three focused snapshots.
- Protected generated, hidden and Markdown-sensitive project paths (`project.md`, `CLAUDE.md`, `Synthesis.md`, dotfiles/control characters) with visible safe names; copies run off-main, claim names atomically, roll back by filesystem identity if the one index write fails, and queue simultaneous Open-in arrivals. Verification here: XcodeGen; unsigned macOS app/test-bundle and generic iOS Simulator builds with no compiler warnings; the built iOS plist was checked as Boolean `false`; 8 direct focused tests, 0 failures.
- Gate limitation: this managed sandbox has no Mac Development signing identity, no CoreSimulator service, and blocks Xcode's test-manager/file-provider XPC. The exact signed macOS build/test and named Simulator gate were attempted and logged; unsigned macOS app and test-bundle builds use Swift's compiler-only `-disable-sandbox` flag. Direct XCTest runs cover tests that do not require `NSFileCoordinator`; coordinated copy/rollback integrations remain build-verified because direct `xctest` cannot vend their sandbox extensions here.
- Commit `5df0f8a` contains the implementation, snapshots, design notes and initial review with the required attribution trailers. Intermittent index permissions prevented splitting that verified staged snapshot into the requested per-step commits, so this review correction follows separately.

## iPhone home (2026-10-17, Eddie on build 82: "a mobile home screen ... create a new note, record a voice, and then under that should be the most recent notes ... top left ... projects and folders")

Plan (one focused, gated commit per step):
- [x] 1. Make Home the cold-launch root and put Unfiled New Note / Record capture first, with model tests for destinations and stack behavior.
- [x] 2. Add the 25-note recent feed, exclusions, two-line rows, actions, refresh, empty state and All Notes handoff; cover ordering and cap first.
- [x] 3. Replace the root sidebar with the leading-edge Library drawer, including project/folder/detail routing, Settings and close gestures.
- [x] 4. Polish Liquid Glass, Reduce Motion/Transparency, Dynamic Type and VoiceOver; render and inspect the five requested offscreen snapshots.
- [x] 5. Add the end-to-end `PhoneHomeUITests`, update existing phone coverage and docs, then run the complete gate and record the review.

### Review (iPhone home)
- Home is the cold-launch root with a date, 104 pt New Note / Record glass capture tiles (stacked at accessibility sizes), the newest 25 writer-authored notes, folder context, pull-to-refresh, See All, and Pin / Move / Project / Trash actions. Record has a matched tile zoom into the existing live screen; Home capture always targets Unfiled. Existing note/project/editor/Shortcut flows remain above Home.
- Library is an 84%, ≤ 360 pt left overlay of the existing sidebar with a dimming scrim, tap/left-swipe close, Home-only edge swipe, and Settings replacing the old ellipsis. Reduce Motion removes drawer/record transitions; Reduce Transparency uses `ecGlass` fallbacks; opening the drawer hides dimmed Home from VoiceOver.
- Rendered and visually inspected `phone-home-{light,dark}.png`, `phone-home-ax-light.png`, and `phone-drawer-{light,dark}.png` in `apple/build/snapshots/`: the compact tiles and Recent alignment are balanced, dark contrast is clear, the drawer edge and dim remain readable, and the AX stack has no clipping. These are solid-glass macOS-host renders without the real iOS navigation bar or scaled iOS font metrics; the Simulator test is the authority for those.
- Verification here: XcodeGen; unsigned macOS and generic iOS Simulator app builds succeeded with no compiler warnings; the iOS UI-test target built; direct `PhoneHomeTests` passed 5/5 and the Home snapshot test passed 1/1, writing all five images. The normal macOS `xcodebuild test` runner cannot start under this sandbox (test-manager/distributed-notification XPC is denied); raw XCTest cannot vend file-coordination services, so the pre-existing voice/fixture suites time out there. CoreSimulator is unavailable, so `PhoneHomeUITests` was build-verified but not run and its light/dark Simulator screenshots were not produced here.

## 2026-10-18: Send to Notion

Eddie: "Build a feature that allows me to send to a Notion page."

- [x] Add a Keychain-backed Notion connection, official integration link, page-access test and test-host credential shielding.
- [x] Convert Markdown into Notion blocks, including rich text, lists, tasks, tables, remote/local images and folded transcripts.
- [x] Add create/update API flows, block replacement, 100-block chunking, Retry-After handling and sent-page persistence/remapping.
- [x] Add the note, iPhone, File and project-synthesis entry points plus a searchable send sheet.
- [ ] Complete focused tests, unsigned macOS/iOS builds and the requested snapshot (local Xcode macro plugin currently fails before compilation).

### Review

- Uses the verified 2026-03-11 Notion API and File Upload API. Tests inject a fake transport and never contact Notion.
- The sent-page ledger lives at Application Support/Notion/sent.json and follows note moves and renames.
- Verification evidence and any remaining departures are recorded in the final report.

## Margin comment card polish (2026-10-18, Eddie: "Make this look better.")

- [x] Replace the bordered form with a soft 12-pt panel, orange leading rule, compact header actions and confirmation for Delete.
- [x] Restyle turns as compact reading paragraphs with speaker-change labels, orange Claude text and a streaming caret.
- [x] Build the four-line composer with mic, conditional round send action, Return/Shift-Return and Escape behavior.
- [x] Draw the open thread's anchored passage as a rounded quiet tint plus orange underline; leave collapsed passages unfilled.
- [x] Keep the collapsed capsule and iPhone margin-note list in the same visual language.
- [x] Add focused behavior coverage, regenerate and inspect light/dark/composing offscreen snapshots, then run the fast build/test gate.
- [x] Update `DESIGN.md`, finish this section with a Review and commit once with the required trailers.

### Review (Margin comment card polish)

- The card is now a soft panel with one orange edge, a balanced one-line quote, quiet ellipsis/close actions and confirmed deletion. Turns read as labeled paragraphs rather than bubbles; Claude stays orange. The composer grows to four lines, preserves Shift-Return, sends on Return, closes on Escape and reveals a round send action only for nonblank text. The same SwiftUI card remains the iPhone Margin Notes row.
- The open passage alone gets a 7%/10% per-line ink tint and exact-quote orange underline; collapsed threads keep only their orange-rule capsule. Light, dark and dark composing offscreen snapshots were regenerated and inspected after correcting the fixture's prose anchor and removing the menu chevron.
- Verification: XcodeGen; unsigned macOS app + test-bundle build; unsigned generic iOS Simulator build; quote-preview and snapshot tests (2 tests, 0 failures). The normal Xcode test runner was attempted but this managed sandbox blocks `testmanagerd`; direct XCTest can render the snapshots but app-model tests that select a file time out on blocked file coordination. No app or Simulator was launched.

## Live version and version number (2026-10-18)

Eddie: “Allow me to see version number on bottom left. It would also be cool to see a split screen here that as I edited the one on the left, a Claude generated (with Opus 5.5 or Gemini 4) version was constantly being updated on the right.”

Plan (one focused, gated commit per step):
- [x] 1. Show the runtime app version in the Mac sidebar, iPhone Library drawer and Settings; copy it on click/tap; cover formatting and snapshots.
- [x] 2. Add the persisted Live session, prompt, paragraph diff and injected-clock scheduler with debounce, thresholds, spacing, cap, staleness and pause rules.
- [x] 3. Add the Gemini 4 Argon streaming client, Google key storage/settings and first-use disclosure; verify request JSON and recorded SSE chunks without network tests.
- [x] 4. Add Live mode to the shared Mac Draft pane, menu and split Claude control, including status, model, pause, actions, progress, highlights and caret-relative following.
- [x] 5. Add the iPhone Note | Live segmented paging surface, with the floating mic confined to Note.
- [x] 6. Render and inspect the five requested snapshots, update `DESIGN.md`, complete this review, and run the final gate.

### Review
- Runtime `EC Pad 1.0 (82)` is a quiet copy button at the bottom of the Mac sidebar and iPhone Library drawer and in Settings › General; Help also has Copy version. Live opens from View › Live Version (⌥⌘L), the note menu or the Polish split capsule. Mac reuses the Draft column; iPhone reveals a swipeable Note | Live glass control only after Live is opened and keeps the mic on Note.
- `LiveScheduler` owns the immediate start, 4-second/40-character-or-paragraph debounce, one-stream rule, stale follow-up, >50% cancellation, 15-second spacing and persisted 120/hour cap. The provider-neutral request frames current/prior text as untrusted under safety + cached Live rules + persona. Opus 5.5 streams through Anthropic; Gemini 4 Argon has a separate Keychain key, exact first-use disclosure and canned-only tests. Generated text and starts stay in `DraftStore.liveID`, prune with drafts, and only Keep as Note enters the library/Claude ledger.
- Visually inspected `live-split-{light,dark}.png`: balanced source/generated columns, streaming line and header, with the changed “What changes” paragraph visibly washed in both appearances. `phone-live-light.png` shows the selected Live segment, compact model/pause controls and readable generated document. `sidebar-version-dark.png` and `phone-drawer-version-light.png` keep the version quiet and pinned below navigation (the phone copy sits under Settings). These are solid-glass macOS-host offscreen renders; CoreSimulator was unavailable, so real iOS navigation chrome/font metrics and swipe behavior were build-verified, not runtime-verified.
- Verified Gemini's wire against Google's official Generate Content documentation: the exact `v1beta/models/gemini-4-argon:streamGenerateContent?alt=sse` endpoint, `x-goog-api-key`, `systemInstruction.parts`, user `contents[].role/parts[].text`, and streamed `candidates[].content.parts[].text` plus `finishReason`. No real AI request ran.
- Final verification: XcodeGen passed; unsigned macOS app/test-bundle and generic iOS Simulator builds passed with no compiler warnings; 28 focused behavior/client tests and four offscreen snapshot tests passed. The exact signed macOS build/test cannot pass here because the Mac Development identity is absent; the normal test runner is blocked by testmanagerd sandbox XPC, and the exact iOS build's macro plugin is blocked until the compiler-only `-disable-sandbox` fallback is used. Intermittent index permissions prevented the requested six-way commit split, so the final verified snapshot is one commit; no push was attempted.

### Provider router addition
- [x] Offer Opus, Sonnet, Haiku, Fable and Gemini in provider-grouped Reading, Thinking and Live pickers, with missing-key labels and the one-time Google disclosure; unknown Fable/Gemini prices stay hidden.
- [x] Route every structured, streaming and Live feature through `AIRouter`, choosing only the selected provider's key while preserving prompts/persona and existing errors.
- [x] Verify both providers with injected fake transports for streamed Draft, structured Reading and errors; no real provider request.

# Markup round trip (2026-10-18)

- [x] Render a numbered, wide-margin markup PDF with footer and decodable QR id
- [x] Persist the exact sent note and paragraph map in a coordinated `.ecpad/markup/<id>` sidecar
- [x] Add provider-neutral image input and verify Anthropic/Gemini payloads without network calls
- [x] Read up to eight annotated pages into grounded structured edit proposals
- [x] Match and apply replace/insert/delete edits, surface conflicts, and turn comments into margin threads
- [x] Add note-menu actions, print/scan entry points, the iPad/iPhone annotation inbox, and review UI
- [x] Delete discarded markup immediately and applied markup after 30 days
- [x] Add focused tests and offscreen PDF/review snapshots
- [x] Update DESIGN.md, run XcodeGen, unsigned macOS/iOS builds, and focused macOS tests
- [ ] Commit the reviewed change (managed sandbox cannot write the worktree index in the parent repository)

### Review

- The synced package owns the exact source note, paragraph map, PDF, PencilKit drawings and flattened/scanned pages; writer Markdown remains untouched until an accepted proposal calls the editor's replace API.
- The Mac review occupies the existing Draft-side column; iPhone/iPad use sheets and a full-screen PencilKit annotator. The monochrome strike/underline cards keep EC Pad's no-extra-color rule.
- Core Image generates the normal QR matrix. A deterministic Version-1 encoder and narrow axis-aligned decoder keep export and focused tests working when sandboxed Core Image/Vision compute services are unavailable; production scan matching still uses Vision first for perspective handling.
- `xcodegen generate`, fresh unsigned macOS and generic iOS Simulator builds, macOS build-for-testing, and 10 focused direct tests passed. The command-line Swift macro sandbox required `OTHER_SWIFT_FLAGS=-disable-sandbox`; Xcode's normal test runner was not used because this environment blocks its test-manager notifications.
- Read the offscreen `markup-pdf-page.png` and `markup-review-light.png` snapshots: the PDF has the narrow Helvetica Neue writer column, generous writing margin, numbered paragraphs, footer and QR; the light review has compact monochrome cards with strike/underline changes and Accept/Edit/Reject controls.
- The requested commit (with both exact trailers) was attempted after `git diff --check`; Git could not create the parent repository's worktree `index.lock`, before staging any file. The complete reviewed change remains uncommitted in `markup/roundtrip`.

# iPad note ink (2026-10-18)

- [x] Persist Pencil ink outside Markdown with paragraph anchors and a Detached list
- [x] Shift anchored ink when text above changes and detach ink when its paragraph is deleted
- [x] Overlay a pencil-only canvas on the iPad editor; keep finger editing/scrolling and Scribble when off
- [x] Toggle ink from a glass Pencil toolbar button, auto-enable on Pencil contact, and show tools on Pencil Pro squeeze
- [x] Render one image per inked paragraph (maximum eight) and send it through the shared `MarkupReader`
- [x] Clear only applied ink after review, leaving unapplied ink in place
- [x] Keep the iPad note visible with review cards in a right-side panel
- [x] Add focused anchoring, detached, rendering, shared-reader, and offscreen iPad ink snapshot coverage
- [x] Run XcodeGen, unsigned macOS build, generic iOS Simulator build, focused tests, and `git diff --check`
- [ ] Commit focused changes when the sandbox permits it

### Review

- The iPad note editor owns a pencil-only `PKCanvasView` in the text view's content coordinates. Finger hit-testing falls through to native scrolling and editing, the hidden/off state leaves Scribble alone, first Pencil contact enables ink, and Pencil Pro squeeze reveals the tool picker.
- `.ecpad/ink/<note id>.json` stores paragraph-relative PKDrawing clusters. Stable paragraph ids shift anchors after edits above; deleted anchors remain under Detached. Review clears only paragraphs whose proposals were all accepted and re-anchors remaining ink after applied text changes.
- Adjust with Claude renders one text-and-ink PNG per inked paragraph (maximum eight), sends the full numbered paragraph map through the same `MarkupReader`, and shows review in a 360 pt iPad side panel without replacing the note.
- XcodeGen, fresh unsigned macOS and generic iOS Simulator builds, macOS build-for-testing, 7 direct `InkTests`, 10 direct `MarkupTests`, and `git diff --check` passed. The host still reports unavailable CoreSimulator services; no Simulator was booted or run.
- Inspected snapshots: `apple/build/snapshots/ipad-ink-light.png`, `markup-pdf-page.png`, and `markup-review-light.png`. No app was launched, installed, or driven; no real AI request ran.
- A focused commit with the brief's exact trailers was attempted after verification; Git could not create the parent repository's worktree `index.lock`, before staging any file. The complete change remains uncommitted on `markup/roundtrip`.

## Project tags (2026-10-18)

Eddie: “These should be tagged dynamically. For example, one is raw thoughts, others are Granola transcript, some may be voice, some are AI generated recaps based on my thoughts. They should autotag and allow me to also tag.”

Plan:
- [x] Add deterministic provenance tags, one batched Claude content-tag request per project, fingerprinted `tags.json` caching, a twelve-tag project vocabulary cap and kind derivation.
- [x] Round-trip writer-confirmed `Tags:` lines in `project.md`; add item tag editing, reset, project-wide rename and tag filtering.
- [x] Replace kind chips and card badges with compact tag chips on Mac and iPhone; add the requested offscreen snapshots.
- [x] Frame AI recaps honestly in synthesis material and prompt rules; update the design handbook.
- [x] Run XcodeGen, unsigned macOS and generic iOS Simulator builds, plus the focused project-tag tests, with zero compiler warnings.

### Review (Project tags)

- Implemented provenance-first tags plus one or two Reading-model content tags, one request per changed project, per-item fingerprint caching in `projects/tags.json`, project vocabulary reuse/cap, and no-key/writer-override guards. Writer-confirmed sets (including removing every automatic tag) round-trip as one readable `Tags:` line; menus add, toggle, reset and rename tags across a project.
- Replaced visible kinds with counted tag filters and compact clickable card/row capsules on Mac and iPhone; kinds remain internal and derive from tags for synthesis sections. AI recap / Written by Claude items are explicitly framed as “AI-written (not the writer's own words)” in material and prompt rules.
- Verified XcodeGen, unsigned macOS and generic iOS Simulator builds (`-jobs 4`, compiler sandbox disabled) with no Swift compiler warnings; direct focused XCTest: 8 tests, 0 failures (provenance, batching, vocabulary reuse/cap, cache, no key, writer override, `Tags:` storage/rename, filtering/counts, kind derivation, synthesis honesty, snapshots). The sandbox's unavailable CoreSimulator service emitted tool-level diagnostics but neither build used or launched a Simulator.
- Inspected offscreen snapshots: `apple/build/snapshots/project-tags-dark.png` (dark Mac, All + seven counted tags, two-column cards) and `phone-project-tags-light.png` (light phone layout, the same filters and one-column cards). No desktop capture or live app run.
- Git could not create the shared worktree `index.lock` outside this managed sandbox, so the requested commits were not made; all source, test and documentation changes remain in this worktree for the orchestrator to commit with the required trailers.

## Meetings in EC Pad (2026-10-18)

Eddie: “For Granola notes I want it to pull the transcript and clean it up so it can be used for the synthesis as well as I can see a formatted view. I don't like that it redirects me to Granola.”

### Plan

- [x] Make a Granola meeting an ordinary editable Markdown note in its existing `Granola/<Folder>` (or `Meetings`), with the saved summary, a persona-free cleaned transcript and the verbatim transcript folded below it.
- [x] Open meeting notes inside EC Pad, keep Open in Granola in menus only, lazily backfill five per sync pass, and show the calm Mac-sync placeholder on iPhone.
- [x] Feed projects the meeting note's summary and cleaned transcript; retain Conversations kind, attendee extraction, Granola-id dedupe and Therapy connection behavior.
- [x] Recognize Granola share URLs as meetings, resolve by document id then title/date on the Mac, and never fetch or summarize them as web pages.
- [x] Cover document shape, project rewrite/dedupe, backfill, resolver, cleanup chunking/cache/failure/cancellation/no-key behavior and Granola-page exclusion with fake data only; render the three offscreen snapshots.

### Review

- Meeting notes use `<yyyy-MM-dd> <title>.md` in the Granola folder already chosen by the importer, falling back to top-level `Meetings`; only the Application Support ledger retains Granola ids and source URLs.
- Cleaning uses the Reading model without the writing persona, splits only between turns near 12k characters, passes the prior topic heading for continuity, serializes one meeting at a time, caches by transcript fingerprint and always preserves the folded raw transcript for retry.
- Project entries are rewritten to the readable note under Conversations and synthesis receives the Summary plus cleaned Transcript with the folded raw removed. Unresolved Granola share links remain meetings with “Granola meeting · open on the Mac to bring it in” and carry no web summary.
- Final speed-mode gate: XcodeGen, unsigned macOS build, generic iOS Simulator build and unsigned test-bundle build all succeeded with no compiler warnings; 13 focused meetings tests ran with 0 failures (the coordinated-open assertion skipped under direct `xctest`). No Simulator or app was run.
- Snapshots in `apple/build/snapshots/`: `meeting-note-{light,dark}.png` show the summary, two topic headings, three named speakers and the collapsed Full transcript fold with clear hierarchy in both appearances; `phone-meeting-light.png` shows the same note wrapping cleanly at phone width.
- The existing Therapy sync class was additionally attempted directly, but this sandbox blocks its `NSFileCoordinator`, spelling and test-manager XPC dependencies; those failures occurred before behavior assertions. Per orchestrator speed mode, the full suite and Simulator run were not performed. No real API, device install, live app, desktop automation or personal library was used.

## Polish interview layout (2026-10-18)

- [x] Make the interview fill the Draft pane with one scroll view and no empty editor beneath it.
- [x] Center a calm 680 pt reading column; add the read callout and quiet question cards.
- [x] Put the mic inside each answer field; show Skip / Skipped · Undo and answered checks.
- [x] Move Discard and Read Again into the header menu; add the sticky progress footer.
- [x] Ask for curly quotes and display matched guillemets from restored sessions as curly quotes.
- [x] Update the focused snapshots, DESIGN.md and this section; run the brief's fast verification gate.

### Review (Polish interview layout)
- The interview now owns the whole pane until writing starts: a centered read callout and five question cards share one scroll, with inset dictation, quiet skip/undo and answered states, and sticky progress/action chrome. The normal Draft flow is unchanged.
- Offscreen 900 × 1100 light/dark snapshots cover one answer, one skipped question and curly display conversion. XcodeGen, unsigned macOS app/test-bundle and generic iOS Simulator builds passed without compiler warnings; three focused Polish tests passed directly.
- Gate limitation: this managed sandbox denies Xcode test-manager and file-coordination services. The full-flow Polish test therefore cannot open its temporary library under raw `xctest`; its bundle builds, while the pure flow, prompt and snapshot coverage passes.

## Tables (2026-10-18)

Eddie: “Build in support for tables like this” — a Claude.ai-style rounded table with a medium-weight header,
wrapped cells, bold first column, inline emphasis, generous padding and hairline dividers. Strategy notes pasted
from Claude and Granola must stay ordinary GFM pipe tables on disk while reading and editing as real tables on Mac
and iPhone.

- [x] Pure GFM table parser/writer: outer-pipe-free input, escapes, alignment, ragged rows, inline spans and minimal diffs.
- [x] Shared editor grid rendering: theme tokens, wrapping, horizontal overflow, accessibility and offscreen snapshots.
- [x] Cell editing and structure commands: navigation, undo, rows/columns, alignment, raw Markdown mode and Insert Table.
- [x] Paste HTML tables and TSV/CSV as GFM without changing existing image/link/plain-text paste behavior.
- [x] Reuse table rendering in Draft, Polish, Live/read-only editors, synthesis and other Markdown surfaces.
- [x] Performance/layout/shortcut coverage; XcodeGen, unsigned macOS build/test bundle, generic iOS Simulator build and focused table tests in speed mode.
- [x] Review: commits, gates, rendering choice, inspected snapshots, departures and remaining work.

### Review (Tables)
- Pipe Markdown remains the source of truth. `MarkdownTables` parses escaped pipes, outer-pipe-free and ragged rows, alignment and inline strong/emphasis/code/link spans; cell edits preserve untouched spacing and structure edits keep at least two columns.
- The shared editor uses custom `MarkdownLayoutManager` drawing over null source glyphs: it preserves native selection/copy/save semantics, reserves exact wrapped height, and keeps wide grids in an internal clipped/scrollable viewport. Draft, Polish and read-only editors inherit it; synthesis renders the same parsed model with SwiftUI Grid.
- Cell overlays, keyboard navigation, row/column/alignment actions, raw mode, ⌥⌘T insertion, iPhone keyboard access, HTML/TSV/CSV paste and spoken row/header content are covered. Mac exposes structure actions through the table context menu; iOS uses long-press. A persistent hover-only “…” glyph was not added because it would add chrome to the writing surface.
- Offscreen snapshots inspected against Eddie's reference: `editor-table-{light,dark}.png`, `editor-table-editing-light.png`, `phone-editor-table-light.png`, `synthesis-table-dark.png`. EC Pad keeps its denser 17-pt note typography; the phone/synthesis images show the clipped horizontal viewport.
- Speed-mode verification: XcodeGen; unsigned macOS app/test-bundle build; generic iOS Simulator build; focused parser, paste, editor/layout/performance/snapshot, shortcut and synthesis tests. Signed tests and Simulator runs are unavailable in this sandbox; the full suite was intentionally not run per the brief.

## 2026-10-18: Table performance regression

- [x] Reproduce the 3 MB table-free typing regression and add focused no-table / ten-table budget coverage.
- [x] Cache table block ranges, shift them with edits, and parse only the edited table candidate while skipping folded transcripts.
- [x] Verify XcodeGen, unsigned macOS and generic iOS Simulator builds, the focused regression, and `TranscriptPerformanceTests` in speed mode.
- [x] Commit one focused fix. Final combined metrics: open 227 ms, glyphs + layout 372 ms, typing 1.69 ms/key, backfill 1743 ms; focused typing 1.27 ms without tables and 1.26 ms with ten tables. All unchanged budgets pass.

## Open Beside (2026-10-18)

- [x] Add focused failing tests for Open Beside eligibility, option-click routing, Swap, right-note autosave and the ⌥⌘O shortcut/no-clash invariant.
- [x] Add a dedicated right-note editor/save lifecycle and PDF-only beside preview while preserving Draft, Polish and Live sessions.
- [x] Add the Mac Open Beside pane header, title, Swap and close controls; wire note/project/search menus and option-clicks.
- [x] Add Live Version to every note menu on Mac and iPhone, while omitting Open Beside on iPhone and omitting both note actions for links/ordinary files.
- [x] Render and inspect `open-beside-dark.png`; update the Apple design handbook.
- [x] Run XcodeGen, the focused tests, unsigned macOS build and generic iOS Simulator build with `-jobs 4`; record warnings and unavailable checks.

### Review

- Open Beside reuses the right-hand writing slot with its own `EditorController`, undo manager, image destination and 600 ms coordinated save; Swap flushes both documents before exchanging their paths. Opening it puts Draft/Polish/Live away without deleting their stored sessions. PDFs use PDFKit there; links and ordinary files receive no note actions.
- Note menus in lists, project rows/cards, Home and search share one action policy: Mac gets Open Beside + Live Version, iPhone gets Live Version, and Live first opens that menu's note on the left. Option-click routes Mac rows/cards/search hits beside; ⌥⌘O is in the centralized shortcut table and passes its collision assertion.
- Visually inspected `apple/build/snapshots/open-beside-dark.png`: two balanced dark writing columns, a quiet center divider, distinct readable documents, and a compact right header with the title, Swap and ×; no clipping or stray chrome.
- Verification: XcodeGen, unsigned macOS and generic iOS Simulator builds passed with `-jobs 4` and no compiler warnings. The focused test bundle built; direct XCTest passed the three file-I/O-free tests (menu policy, shortcut clash, offscreen snapshot). Three coordinated-library integrations (option-click state, right-note save, Swap) are compiled but skipped only in the direct fallback because this sandbox cannot vend `NSFileCoordinator` extensions; normal `xcodebuild test` was attempted but `testmanagerd` XPC is sandbox-blocked. No Simulator run or full suite was attempted per speed mode.

## One navigation, two spaces (2026-10-18)

Eddie chose the same navigation structure on Mac, iPad and iPhone: Home first, then a clearly
separate Projects | Folders switcher that shows one space at a time instead of one long list.

- [x] Add model-first coverage for Home selection, persisted space choice, visible rows, drawer Home,
  menu shortcuts and the 0.6-second drag-hover switch.
- [x] Make `SidebarView` the identical ordered Home · Search · Journal · Insights surface on every
  idiom, followed by the shared switcher and only its chosen Projects or Folders content.
- [x] Reuse Home in the Mac list column with compact capture tiles and the open note retained in detail;
  make every cold launch select Home while restoring the last detail note.
- [x] Update the iPhone drawer routing, keyboard movement, View menu and focused snapshots.
- [x] Rewrite the navigation handbook in place, run the fast build/test gate, inspect snapshots and
  record the review and any departures here.

### Review (One navigation, two spaces)

- One `SidebarView` now owns the Mac/iPad sidebar and iPhone drawer: Home, Search, Journal and Insights
  lead into a glass Projects | Folders switcher, only the selected space is rendered, and Settings is
  pinned last. The per-device choice defaults to Projects and persists; note drags switch after 0.6 seconds.
- Mac Home reuses the iPhone Home surface with compact capture tiles in the list column while leaving the
  selected note in detail. Cold launch selects Home and independently restores the last valid detail note;
  drawer Home closes back to the phone root. Project rows now consistently show status and note count.
- Projects and Folders use ⌥⌘1 and ⌥⌘2. Heading shortcuts moved to ⇧⌥⌘1–3 to remove the
  collision. Keyboard traversal follows the visible space, and left/right switches the focused control.
- Verified XcodeGen, unsigned macOS build-for-testing, unsigned macOS build and generic iOS Simulator build.
  Nine focused navigation tests and two focused snapshot tests passed with zero failures. The normal Xcode
  test manager remains unavailable in the sandbox, so the focused bundle ran directly; no full suite or
  Simulator UI run was attempted under the brief's limits.
- Visually inspected `mac-home-dark.png`, `mac-folders-light.png` and
  `phone-drawer-switcher-light.png` in `apple/build/snapshots/`. The first clean test-build retry collided
  with a still-finishing build database; a fresh DerivedData directory completed cleanly. No product change
  was reverted. Next improvements: add a real-device keyboard-focus pass, add VoiceOver rotor coverage for
  the switcher, and add an iPad-width offscreen snapshot.

## iPhone Apple Notes-style lists (2026-10-18)

- [x] Add failing focused tests for the compact-list date and folder-line rules.
- [x] Add compact-only grouped sections and spacious, Dynamic Type-safe note rows with first-image thumbnails.
- [x] Reuse the compact row in Home Recent and phone search while preserving swipe/context actions.
- [x] Render and inspect `phone-list-applenotes-{light,dark}.png`, then refine the hierarchy and spacing.
- [x] Update `DESIGN.md`; run XcodeGen, unsigned macOS and generic iOS Simulator builds, and the macOS tests with zero compiler warnings.
- [ ] Review and commit the focused improvement with the requested message and trailers (managed sandbox cannot create the worktree `index.lock`).

### Review

- Compact iPhone lists now use native inset-grouped sections on the grouped system-like canvas; Mac and iPad
  retain their existing list paths. Pinned notes have one section-level pin, dates use time/weekday/date by
  recency, folder context appears only in library-wide surfaces, and first local or remote images become quiet
  40-point thumbnails. The shared row keeps native press feedback, context menus, drag, and all four swipe actions.
- Focused date, folder-context, grouping, and light/dark snapshot tests pass. The existing Home accessibility-size
  snapshot also confirms the three-line variant grows without clipping. Both requested snapshots were inspected;
  the first pass's individually boxed rows were refined into one rounded surface per section.
- Verified `xcodegen generate`, unsigned macOS build, and generic iOS Simulator build with no Swift compiler
  warnings. The normal `xcodebuild test` built the test bundle but the managed sandbox denied `testmanagerd`;
  direct full XCTest then reached an unrelated existing `AIAppModelTests` range failure and allocator abort.
  All four focused tests pass directly. No app, Simulator UI, desktop automation, user library, or push was used.
- The requested commit (including both exact trailers) was attempted after review, but Git could not create the
  parent repository's worktree `index.lock`; the complete change is left uncommitted.
- Next improvements: add a native iOS snapshot host for exact UIKit separator geometry, cover remote thumbnail
  failure placeholders, and add VoiceOver ordering assertions for the optional folder and thumbnail metadata.

## iPhone note-list cards shared with Mac projects (2026-10-18)

- [x] Add a failing regression for card previews skipping duplicate titles and meeting boilerplate.
- [x] Extract one shared artifact-card body for Mac project items and iPhone note lists.
- [x] Replace inset-grouped phone cells with full-width cards under the existing spacious date headers.
- [x] Preserve phone actions, press feedback, Dynamic Type, folder context, project tags/people, and image thumbnails.
- [x] Replace and inspect the requested light/dark offscreen card snapshots; remove obsolete Apple Notes snapshots.
- [x] Update DESIGN.md, run XcodeGen, unsigned Mac/iOS builds and macOS tests with zero Swift warnings.
- [ ] Stage and commit the complete change with the requested message and exact trailers (managed sandbox cannot create the final `index.lock`).

### Review

- Mac project items and every compact iPhone note list now compose the same artifact-card body: kind glyph,
  bold title, three preview lines, date footer and optional folder/project capsules. Phone lists retain native
  Button semantics and all Pin/Move/Add to Project/Delete actions without the former inset-group shell.
- The shared preview removes a repeated title and Markdown heading syntax; meetings additionally drop their
  generated leading heading, date/attendees line and Summary heading. Focused date, folder-context, preview
  and snapshot coverage passed 5/5.
- Inspected `phone-list-cards-light.png` and `phone-list-cards-dark.png`: one quiet full-width card per row,
  12-point vertical rhythm, clear Pinned/Today/Previous 7 Days/month hierarchy, and the image thumbnail on the
  preview's right. The first render's nested native Button surface was removed; no product change was reverted.
- XcodeGen, the unsigned macOS build, generic iOS Simulator build and test-bundle build passed with `-jobs 4`
  and zero compiler warnings. Normal `xcodebuild test` was attempted but the managed sandbox denied
  `com.apple.testmanagerd.control`; the focused bundle ran directly. No app or Simulator UI was launched.
- Git staged the implementation once, but the final history update and commit could not create the parent
  repository's worktree `index.lock`; the complete change is therefore left uncommitted as requested.
- Next improvements: cache project metadata for very large note lists, add accessibility-size card snapshots,
  and add VoiceOver ordering assertions for footer capsules and thumbnails.

## Cards in every Apple note list (2026-10-18)

- [x] Red tests: shared card type rendered by every list, boilerplate-free cached previews, tag counts/filter, date sections, one card per file.
- [x] One `NoteCard` (`Views/NoteCard.swift`, extracted from project Items) in the Mac/iPad list column, iPhone lists, Home, ⌘K search and project Items.
- [x] One tag-filter chip row (`NoteTagFilterChips`) above every list with two or more tags.
- [x] Apple Notes date headers (Today … Previous 30 Days, then Month Year) as plain rows on one page gutter.
- [x] Lazy lists with stable ids; cards and metadata built off the render path and memoized; 500-note perf test.
- [x] Owner's Home feedback: two preview lines, folder chip only when informative, preview junk skipped (dates, stamps, labels, paths, Markdown), Recent = last 30 days ≤ 20 cards + See All Notes, one gutter and no dividers, tiles 35% shorter (icon + title), one card per file + Granola dedupe test.
- [x] DESIGN.md; XcodeGen, macOS and iOS Simulator builds with zero warnings; focused tests and snapshots.

### Review

- One card everywhere: `NoteCard` + `NoteCardRow` keep selection, the note menu, drag, hover, ⌥-click Open Beside,
  the ↑/↓ focus ring and iPhone swipes. `NoteCardList` (pure) builds Pinned + `Recents.sections` and the chip
  counts from the same resolved project tags project Items use (`ProjectTags.counts(tagLists:)`);
  `AppModel.noteCardMetadata` / `noteCards` memoize per snapshot, projects, tag revision and filter, so ↑/↓
  never rescans projects or reads a linked session while drawing.
- Previews: `NotePreview` runs inside `MarkdownText.excerpt` while the library is read; web parity cases still pass.
- Home: rows only (no List sections/dividers), the tiles, “Recent”, chips, headers and cards on `pageGutter`.
- Snapshots inspected: `apple/build/snapshots/{phone-list-cards,list-cards,home-cards-iphone,home-cards-ipad}-{light,dark}.png`.
  Offscreen hosts never run a card's `.task`, so the snapshot test warms the thumbnail cache first.
- Next: real-device pass of swipe actions on the card rows; VoiceOver rotor check of header rows.
## Projects sidebar notes (2026-10-18)

- [x] Add focused model-first coverage for pinned/recent contents, ordering, limits and exclusions.
- [x] Add Pinned and Last 7 Days rows beneath projects, with note actions, selection and Show All routing.
- [x] Include the note and Show All rows in shared keyboard traversal without changing Folders.
- [x] Fix the iPad launch crash by splitting SidebarView's Debug-heavy inline tree into section views.
- [x] Render and inspect `sidebar-projects-filled-dark.png` with one project, three pinned and five recent notes.
- [x] Run XcodeGen, attempt the macOS test gate, and run unsigned macOS and generic iOS Simulator builds with zero Swift warnings.
- [ ] Commit the focused improvement with the requested message and trailers (sandbox cannot create the worktree's external `index.lock`).

### Review (Projects sidebar notes)

- Projects now stays primary while filling the rest of its space with every pinned note and up to eight
  writer-authored, unpinned edits from the trailing seven days. Empty sections disappear and Show All opens
  the All Notes list without switching away from Projects; Folders is unchanged.
- The shared rows open the note in the containing folder's list and detail, push detail on iPhone, highlight
  the open note, participate in ↑/↓ traversal, drag like other note rows, and expose the standard note menus.
- iPad launch crash: SidebarView split into section views (Debug main-thread stack overflow). Fixed rows,
  Projects, Pinned, Last 7 Days, Folders, Themes and the footer now each own a small concrete SwiftUI tree.
- Four focused tests passed directly from the built XCTest bundle after the section split. Xcode's normal test
  action compiled cleanly but its runner was stopped by the sandboxed `testmanagerd`/distributed-notification
  service before executing; this is the same environment limitation recorded above. XcodeGen, unsigned macOS
  and generic iOS Simulator builds succeeded with zero Swift compiler warnings.
- Visually inspected `sidebar-projects-filled-dark.png`: one Harbor project, three pinned rows (one selected),
  five recent rows and muted Show All fit cleanly in the dark 800-point sidebar.
- The requested commit was attempted with the exact subject, iPad crash body and trailers, but the sandbox
  denied creation of the parent repository's worktree `index.lock`; nothing was staged or pushed.

## One iCloud library on every device (2026-10-18)

- [x] EC Pad's own iCloud Documents container (entitlements for macOS + iOS, `NSUbiquitousContainers`) and off-main `CloudLibrary.resolve()`.
- [x] Launch choice: saved bookmark wins + "Your EC Pad library is in iCloud. Use It" banner; no bookmark opens the iCloud library (never seeded); iCloud off keeps today's behavior + "Turn on iCloud Drive to sync EC Pad".
- [x] Mac Move Library to iCloud… (File menu, Settings › General): copy, verify paths/sizes/SHA-256, roll back on failure, copy library-keyed Application Support state, switch; the old folder is untouched.
- [x] Keep the whole iCloud library downloaded (`CloudLibraryDownloads`, metadata query + watcher), sidebar "Downloading N from iCloud…".
- [x] API keys in iCloud Keychain (legacy local items upgraded on first read); lock password per device; tests shielded.
- [x] App-wide prefs mirrored through `NSUbiquitousKeyValueStore`; device UI state local.
- [x] DESIGN.md library section.

### Review

- Focused tests (CloudLibraryTests and the library, keychain and settings suites) pass; xcodegen, macOS and iOS Simulator builds green with zero warnings.
- Needs the owner: the macOS build now needs a provisioning profile with the iCloud container, key-value store and keychain group. Xcode automatic signing registers `iCloud.com.eddie.ecpad` on the next signed build (Xcode or `-allowProvisioningUpdates`); until then CLI builds pass with `CODE_SIGNING_ALLOWED=NO`.

## Project page cleanup + choose My Doc (2026-10-18)

- [x] Add failing coverage for the page order, compact responsive master-doc cards, person filtering/owner exclusion, and one My Doc resolver.
- [x] Round-trip `My Doc:` in `project.md`; designate, rename/move, trash fallback, and preserve note bytes while retiring only an untouched generated doc.
- [x] Put the Ask field directly below the title, master docs below it, and people after tag filters; mark the chosen item.
- [x] Add note/card menus and the project-note / Any Note picker flow.
- [x] Regenerate and inspect Mac and iPhone project snapshots in light and dark.
- [x] Update DESIGN.md; run XcodeGen, macOS/iOS builds and focused tests with zero warnings; commit if the sandbox permits.

### Review

- The project page now flows title/count → Ask + → compact responsive My Doc/AI Doc cards → AI blocks → Items on every size. Person filters follow tags, and the Granola owner/byline plus legacy “Eddie Cohen” entries are excluded.
- `project.md` owns one relative `My Doc:` pointer. The resolver drives opening, paired docs, synthesis and export; moves/renames remap it, Trash falls back, Any Note is added as an item, and choosing never edits its bytes. An untouched generated heading goes to normal Trash; edited text remains an item.
- Seven focused resolver/layout/people/meeting/snapshot tests pass. The designation integration cases compile, but the direct runner cannot execute their coordinated filesystem writes in this sandbox (Cocoa 512), and Xcode's runner is blocked by `testmanagerd`; both constraints are documented in the test logs.
- XcodeGen, unsigned macOS, generic iOS Simulator and macOS test-bundle builds pass with zero Swift compiler warnings. Mac/iPhone light/dark snapshots were regenerated and visually inspected offscreen under `apple/build/snapshots/project-page-*`.
## 2026-10-18: Split master notes and read projects by date

- [x] Add pure, exact-byte split detection with heading precedence, all existing date formats and preamble preview
- [x] Add no-write preview UI to Mac/iOS note menus and context menus
- [x] Add verified transactional writes, project propagation, dated files, recoverable Trash, rollback and one-step undo
- [x] Add virtual project Read All with note-only filtering, date order/toggle, month jumps and live cached text
- [x] Add focused model/UI/performance tests and inspect Mac/iPhone light/dark snapshots
- [x] Update DESIGN.md, run XcodeGen, both builds and the focused test gate with zero Swift compiler warnings
- [x] Commit the focused improvement with the required trailer

### Review

- Split detection reuses `NoteOutline.dateKey`, preserves exact UTF-8 ranges (including CRLF), previews the preamble and selected entries, and writes sibling notes only after confirmation. The transaction verifies bytes and creation dates, rewrites every containing project, then uses normal Trash; failures remove partial notes and restore project bytes, while Undo restores the master and removes unchanged generated notes.
- Every project now has a compact All Notes card. Its virtual, cached document filters non-text items, derives each semantic note date with `WrittenDate`, supports stable newest/oldest order and month jumps, and rebuilds from snapshot text without creating a file or an AI/search duplicate. The 100-note × 2,000-word model test completes in 0.08 seconds here.
- Mac/iPhone-sized light/dark snapshots for both screens were regenerated under `apple/build/snapshots/` and visually inspected offscreen. The exact iOS Simulator runtime remains unavailable in this sandbox; the generic two-architecture Simulator build is used for compile verification.
- XcodeGen and clean unsigned macOS arm64 / generic iOS Simulator builds pass. The focused direct XCTest gate passes 25 tests with zero failures (four coordinated-filesystem integration cases are skipped because direct XCTest cannot obtain sandbox extensions); the 100-note performance case completes in 0.07 seconds. A full `xcodebuild test` compiles the test bundle, then the outer sandbox aborts Xcode while it posts `IDETestProgressNotification` and rejects `testmanagerd`, so the full runner cannot execute here.

## 2026-10-18: Build 89 real AppKit note drops

- [x] Reproduce the real pasteboard boundary where a note drag can arrive as only its plain library-relative path.
- [x] Export `com.eddie.ecpad.note` from the app plist and keep the source/provider identifier exact.
- [x] Decode typed notes, in-library note file URLs and exact relative-path text through one shared note decoder.
- [x] Restrict project file drops to outside-library `public.file-url` values; never turn arbitrary text/data into files.
- [x] Cover every project surface and folder moves with pasteboard-backed regression tests.
- [x] Update DESIGN.md; run XcodeGen, signed macOS and generic iOS Simulator builds plus the focused tests with zero warnings.
- [x] Commit the focused fix with the required trailer; never push.

### Review

- The app now exports `com.eddie.ecpad.note` as `public.data`, and the note source's plain-text
  fallback is its library-relative path. One decoder applies typed → in-library file URL → exact
  existing relative-path precedence for project rows, Items, the dashed zone and folders.
- Project drops import only real outside-library `public.file-url` values. Plain text and arbitrary
  data cannot reach the file importer, so a degraded note drag cannot create `text.txt`; mixed
  note/Finder drops handle both, while folder drops advertise move only when every provider is a
  typed note.
- XcodeGen, the unsigned macOS build, generic iOS Simulator build and macOS test-bundle build pass
  with zero Swift compiler warnings. Seven decoder/configuration/proposal tests pass directly.
  The signed build and signed focused runner cannot start here because Xcode has no account or Mac
  Development certificate. The direct runner cannot publish a private AppKit pasteboard or perform
  coordinated project writes in this sandbox, so the pasteboard regression and existing coordinated
  filesystem tests compile but require the normal signed Xcode runner on the owner's Mac.

## 2026-10-18: Simpler projects and complete iPad interactions

- [x] Replace project master-document cards and duplicated synthesis with one compact Docs group
- [x] Move Read All to the Items header; hide empty-state AI/filter noise; require two distinct filters
- [x] Share native iOS note-list swipe actions across iPhone and iPad, including project Remove/Delete
- [x] Re-offer a delivered iCloud library on foreground and metadata-query changes; safely auto-switch an untouched seed
- [x] Add tested iPad split-view swipe navigation that does not compete with rows or vertical scrolling
- [x] Reduce the iPad/iPhone note toolbar to Edit/Done, labeled Claude, and overflow
- [x] Regenerate and inspect Mac/iPhone/iPad project and iPad toolbar snapshots in light and dark
- [x] Update DESIGN.md; run XcodeGen, macOS and generic iOS builds, and focused tests with zero compiler warnings
- [ ] Run the full macOS test suite outside the managed sandbox (`xcodebuild test` compiles, then its distributed test-progress notification is denied)
- [ ] Commit the documentation update with the required trailer; never push (feature commits are complete; sandbox denied the final index lock)

### Review

- The project page now reads title/count → Ask → compact Docs rows → Items, with Read All in the Items header and the empty/filter rules above.
- All iOS note-list surfaces, including search, use the shared native `List` rows; project artifacts use one shared iPhone/iPad reveal for Remove/Delete. Mac remains hover/context-menu based.
- Late iCloud delivery is covered through both foreground and injected metadata-query paths. Only the app-owned byte-identical Welcome seed auto-switches; real writing and picked folders retain the banner choice.
- The split gesture uses a 60 pt, mostly-horizontal threshold and an edge-only right reveal. The note toolbar is Edit/Done, labeled Claude, and overflow.
- XcodeGen, the unsigned macOS build with `-allowProvisioningUpdates`, and the generic iOS Simulator build pass with no compiler warnings. Twelve focused tests pass; all eight requested light/dark snapshots were regenerated and inspected offscreen.
- The full `xcodebuild test` attempt rebuilt the test bundle, then the outer sandbox aborted Xcode while it posted `IDETestProgressNotification` and rejected `testmanagerd`; rerun that one gate outside the managed sandbox.
- Four local feature commits separate the project page, shared note swipes, late iCloud discovery, and iPad workspace controls. The sandbox denied the final documentation commit's index lock; nothing was pushed.
# 2026-10-18: finish project and note chrome simplification

- [x] Move project add/menu controls into the title row and pin the Ask composer to the bottom
- [x] Show AI Doc only when a project contains a non-empty note; keep page order title, count, Docs, Items
- [x] Replace note chrome with ✦ Claude and …; route Polish, Draft, Live and Margin Notes through one pane
- [x] Make the shared note menu structure/order exact, with on-demand full-text splitting and an empty preview
- [x] Hide empty Markup and duplicate Show All sidebar rows
- [x] Add regressions for presentation policy, menus, split loading, Claude modes and sidebar visibility
- [ ] Complete the Xcode build/test/snapshot gate outside the managed sandbox (XcodeGen and full Swift parsing pass here; the macro plugin service is blocked before app compilation)
- [x] Attempt commit `feat(apple): finish the simpler project and note chrome` (sandbox denied the parent worktree's `index.lock`; changes remain uncommitted)

Choice: keep “Docs” limited to My Doc plus a meaningful AI Doc; an empty AI Doc placeholder is hidden. The Claude pane uses the existing right-hand side-workflow column as the single entry point and places Options last.

### Review

- Project pages now contain only title controls, count, Docs, Items and the bottom Ask composer. AI Doc eligibility follows a non-empty `.note` item, not the total item count.
- Mac note chrome is ✦ Claude + “…”. Claude's segmented pane owns Polish, Draft, Live and Margin Notes; My Doc's side-by-side action and Options moved inside it. iOS keeps Edit/Done · Claude · “…”.
- Toolbar and row overflow menus share one ordered builder. Split is always offered, reads the coordinated full file only on demand and presents “Nothing to split” instead of disappearing.
- XcodeGen, full-tree Swift parsing for both platform conditions, `git diff --check`, and the 180-line DESIGN.md limit pass. Signed Mac build stops at missing account/certificate; unsigned Mac build, generic iOS build and focused/full tests all stop earlier than app compilation because this managed sandbox rejects the Swift macro-plugin service (`sandbox_apply: Operation not permitted`). Consequently no new offscreen/Simulator snapshots could be built or inspected here.

## 2026-10-18: Background voice, split suggestions and daily journal notes

- [x] Keep iPhone/iPad audio capture and its audio session alive when EC Pad backgrounds
- [x] Pause visibly for audio interruptions, resume when allowed, and recover every backgrounded word from the file
- [x] Add focused voice lifecycle, interruption, catch-up and Info.plist regressions
- [x] Suggest Split into Notes for eligible large dated notes and remember per-note dismissals outside Markdown
- [x] Exclude split-created, AI Doc, My Doc and Claude-written notes from the suggestion
- [x] Convert a split configured journal to shared daily mode with its detected date style and folder
- [x] Route Today’s Journal Entry and voice Journal recordings to today’s daily note
- [x] Migrate project passages, Insights and dating/Personal OS journal keys to daily note paths
- [x] Reuse existing daily notes when another yearly journal is split into the same folder
- [x] Update DESIGN.md; run XcodeGen, macOS/iOS builds and focused/full tests with zero compiler warnings
- [x] Commit the focused improvement with the required trailer; never push

### Review

- Mobile recordings now retain one active record-category audio session and continuously written AAC file across background transitions. Calls/Siri pause with an explicit state and resume only when iOS supplies `shouldResume`; any background stretch makes the complete file transcript authoritative at Stop.
- Long dated writer notes get a persisted, dismissible split offer. Splitting the configured journal stores a shared daily-folder/day map, reuses overlapping days, routes ⇧⌘J and voice Journal to today's note, and migrates project passage, Insights, suggestion and Dating export paths.
- XcodeGen, the macOS app/test-bundle compile, and the generic arm64 iOS Simulator build pass with zero Swift compiler warnings; the built iOS Info.plist contains the audio background mode. Direct focused pure tests pass. Normal `xcodebuild test` is blocked by this sandbox's `testmanagerd`/distributed-notification restriction, and direct XCTest skips file-coordination integration cases; those tests do compile in the test bundle.

## Pencil markup revised by Opus 5.5 (2026-10-18)

- [x] Add red tests for the fixed Opus route, missing-key state, streamed tolerant parsing, revision kinds, word diff, and batch size.
- [x] Make iPhone/iPad Mark Up with Pencil open directly with first-use guidance, visible Pencil tools, keep/discard cancellation, Save for Later, and Revise with Claude.
- [x] Stream high-effort Opus 5.5 vision revisions from legible page images, with the full note and numbered paragraph grounding; retain extraction rules for paper scans.
- [x] Present summary-first redline review beside the note on Mac/iPad and as an iPhone sheet, including suggestion opt-in and per-change decisions.
- [x] Apply Accept All as one undoable edit, exclude unchecked suggestions, report the applied result, and retire the markup copy from the inbox.
- [x] Add and inspect page/progress/review snapshots for Mac, iPad, and iPhone in light and dark.
- [x] Update DESIGN.md; run XcodeGen, signed macOS build, generic iOS Simulator build, focused markup tests and the full macOS test gate with zero warnings.
- [x] Commit the focused improvement with the required Opus co-author trailer; never push.

### Review

- iPad and iPhone now open the numbered PDF directly from “Mark Up with Pencil,” show the one-time
  Pencil hint and tool picker, preserve marked copies on request, and send the saved flattened pages
  directly into the nonblocking revision flow. Mac retains its paper print/scan path.
- Pencil revision is pinned to `claude-opus-5-5`, uses extended thinking, streams grounded cards as
  valid JSON objects arrive, keeps 1,600 px handwriting images in batches of eight, and directs
  missing-key users to Settings › Claude without a provider fallback.
- The responsive review presents Claude's summary, inline word redlines, Expanded and optional
  Suggestion cards, review-only question answers, per-card decisions and a one-transaction Accept All.
  Applied copies leave the inbox immediately; unchecked suggestions never change the note.
- XcodeGen, the unsigned macOS arm64 build, generic iOS Simulator build and macOS test-bundle build
  pass with no Swift compiler warnings. All 21 focused markup tests pass directly. The signed build
  was attempted with `-allowProvisioningUpdates`, but this sandbox has no Apple account or matching
  Mac Development certificate. The normal Xcode runner compiles, then exits 133 because the sandbox
  blocks `IDETestProgressNotification` and `testmanagerd`; direct XCTest provides the passing gate.
- Six review, four Pencil-page and six progress snapshots (light/dark across their applicable Mac,
  iPad and iPhone sizes) were regenerated under `apple/build/snapshots/` and inspected offscreen.

## 2026-10-18: Simple and clear iPhone/iPad UI

- [x] Add failing regressions for the Home header/chips/card metadata, shared list headers, sidebar rows, note footer and floating mic visibility.
- [x] Simplify Home to drawer/search plus the muted date, dated sections and nonduplicated folder metadata.
- [x] Remove duplicate sidebar destinations while keeping platform-specific Search behavior.
- [x] Reduce the iPhone note footer to word count and show its mic only at the resting end with the keyboard hidden.
- [x] Repair affected phone UI flows without weakening their destination assertions.
- [x] Regenerate and inspect offscreen iPhone snapshots; update DESIGN.md.
- [x] Run XcodeGen, macOS/iOS builds, phone UI build-for-testing and focused tests with zero compiler warnings.
- [x] Commit the focused improvement with the required trailer; never push.

### Review

- Home now starts with only Library/Search chrome and the muted date, followed by the unchanged capture tiles and small muted date sections. It has no Recent title or tag-filter row, and folder metadata never repeats the note title.
- All is the one every-note drawer destination everywhere. The iPhone drawer also omits Search; iPad and Mac retain Search and Command-K. The iPhone note footer is just its left-aligned word count, while the mic waits for the keyboard to be down and the editor to settle at its end.
- The three drifted phone smoke flows now reach All, Projects/New Project and Folders/Unfiled through the current navigation. The entire phone UI bundle compiles for the generic iOS Simulator.
- XcodeGen, unsigned macOS, generic iOS Simulator, macOS test-bundle and phone UI test-bundle builds pass with zero Swift compiler warnings. Seven Home tests and six focused sidebar/footer/mic tests pass directly.
- Regenerated and inspected the light/dark Home, drawer, shared list-card and Home-card renders under `apple/build/snapshots/`; they show the smaller hierarchy and removed drawer duplicates. CoreSimulator is unavailable in this sandbox, and the model-backed half of the older mic snapshot test times out under raw `xctest` because file coordination is sandboxed; its pure visibility/end-position regressions pass and its empty-state image regenerated.
## 2026-10-18: Simplify Apple app code-quality findings

- [x] 1. Remove confirmed dead project/synthesis/sidebar-swipe code and obsolete tests
- [x] 2. Compute project items once per render and make one presentation policy drive all project UI
- [x] 3. Replace custom project swipes with native actions and share real note swipe descriptors with tests
- [x] 4. Render note menus from one tested action descriptor list
- [x] 5. Share the margin-notes presentation between Claude pane and note inspector
- [x] 6. Make the side-writing mode authoritative and derive the Claude picker mode
- [x] 7. Centralize voice-recorder interruption monitoring in the audio-session abstraction
- [x] 8. Give CloudLibrary one metadata monitor and debounce one cancellable AppModel recheck
- [x] 9. Debounce split analysis, reuse outline date style and migrate split paths into NotePathLedger
- [x] 10. Model journal designation as one enum and move split journal work into a coordinator
- [x] 11. Reuse project file URL decoding and resolve drag providers concurrently in source order
- [x] 12. Hide and disable iPhone Home toolbar actions while the drawer is open
- [x] Run XcodeGen, unsigned macOS build, generic iOS Simulator build, focused tests, full macOS tests where the sandbox permits, and warning checks
- [x] Commit each numbered group separately where the worktree index permits; never push

Review: All twelve simplifications are implemented without changing note/project persistence formats; the old split-suggestion file migrates once into the existing path-ledger format. Project rendering resolves items once, native swipes and descriptor-backed menus replace shadow policies, margin notes and pane mode have one source of truth, voice/iCloud observers are centralized, split analysis is debounced off-main, journal split work is coordinated separately, and ordered drag decoding is concurrent. The phone UI regression now asserts that `library-drawer` remains reachable while Home's Library/Search toolbar actions are absent. XcodeGen, unsigned macOS, generic iOS Simulator, macOS test-bundle, and phone UI-test-bundle builds pass with no Swift compiler warnings; 108 focused direct tests pass. Raw `xctest` still cannot run file-coordinated model/snapshot cases in this managed sandbox, so those are build-verified. The worktree Git metadata is read-only here, so changes remain uncommitted; nothing was pushed.

## 2026-10-19: Project Items swipe like every note list (iOS)

Owner (build 91): swiping a note in a project to remove it did nothing; project items should have the same swipes as regular notes. Root cause: the iPhone/iPad project page drew Items in a `LazyVGrid`, and `.swipeActions` only works on `List` rows.

- [x] iPhone/iPad project page is one `List` (title row, Docs, Items header and a row per item; the Ask box stays pinned below); the Mac keeps its grid
- [x] One swipe source: `NoteCardSwipeAction.actions(context:edge:)` for note lists, project notes (+ Remove), copied files (Delete) and other items (Remove); `NoteCardSwipeActions` and the row chrome shared with `NoteCardRow`
- [x] Delete keeps the row gone: the iOS page hides Items already in the Trash; a copied file's Delete moves it to Trash with Undo
- [x] Unit tests (descriptors, immediate Remove/Delete) and a phone UI test (Remove + Delete in "IM 2026 Thinking")
- [x] Full ECPadPhoneUITests run, focused macOS tests, DESIGN.md, commit

### Review

- The iPhone/iPad project page is a `List` (`ProjectPageList`); each item is a `ProjectArtifactRow` (the unchanged artifact card + `NoteCardSwipeActions` + `NoteCardListRow`, shared with `NoteCardRow`). The Mac keeps its scroll view and grid.
- `NoteCardSwipeAction.actions(context:edge:)` is the only swipe list: note lists Add to Project | Delete, Move, Pin; project notes the same plus Remove (Delete · Remove · Move · Pin; all four fit readably on an iPhone 17 Pro); copied files Delete; links, passages, sessions and missing items Remove. A passage never gets the journal's Delete/Move/Pin.
- A copied file's Remove could not stick (the scan lists every file beside `project.md`), so it gets Delete instead: `trashProjectFile` moves it to `.trash/`, drops its entry, hides it at once via `pendingRemovals`, Undo moves it back and relists it under its section. The Mac's “Remove from Project” menu item on a live file has the same no-op behaviour and is left as it was.
- Deleted notes no longer come back as “In Trash” on the iOS page (`ProjectColumn.listedItems(hidesTrashed:)`); the Mac keeps that card.
- Tests: ProjectArtifactTests (descriptors and contexts), NoteRemovalTests (iOS page delete stays gone after the rescan, file delete + undo, link remove), AppShortcutTests updated; new `PhoneProjectSwipeUITests` (Remove “Risks”, Delete “Pricing” in IM 2026 Thinking, both gone at once and after 2 s, Risks still under All). Full ECPadPhoneUITests: 10/10 pass. macOS focused classes: 87 tests pass. Zero warnings on macOS and iOS.

## 2026-10-19: Project-page detail consistency

- [x] Make one visible-Items helper drive the project subtitle count and Items list
- [x] Choose exactly one provenance tag per card while preserving content and people tags
- [x] Count mutually exclusive provenance correctly in project filter chips
- [x] Rename the AI Doc badge and accessibility label to singular/plural suggestions
- [x] Skip short leading preview labels without dropping a real opening sentence
- [x] Add red-then-green focused regressions for every behavior
- [x] Update DESIGN.md; run XcodeGen, macOS and generic iOS Simulator builds, focused tests, full macOS tests, and warning checks
- [x] Commit one focused fix with the required trailer; never push

### Review

- `ProjectColumn.listedItems` now supplies both the rendered Items and subtitle count, excluding the selected My Doc, AI Doc, Claude-ledger drafts, and platform-hidden Trash entries.
- Project cards resolve exactly one dominant source tag (AI disclosure/Claude authorship, meeting kind, or Raw thoughts) and retain independent content/person tags; filter-chip counts use that same resolved list.
- AI Doc badges and accessibility text use `1 suggestion` / `N suggestions`. Previews skip a short Title-Case label only when a sentence follows, preserving sentence-like openings.
- XcodeGen, unsigned macOS, generic iOS Simulator, and macOS test-bundle builds pass with zero source compiler warnings. The 29 directly executable focused tests pass. Xcode's test runner cannot start under the managed sandbox because its distributed notification and `testmanagerd` connections are denied; direct XCTest execution covers the focused cases.

## 2026-10-19: Bring On My iPad notes into the iCloud library

- [x] Add red temp-directory tests for local-note detection, untouched Welcome exclusion, verified sidecar copying, collision suffixes, and idempotency
- [x] Add red AppModel tests for Use It / Settings offers, automatic-switch interception, completion navigation, stranded-note status, and confirmed local trashing
- [x] Extend the shared checksum migration primitive with a merge-safe iOS import under `From <device>`
- [x] Wire the iOS offer, success action, Settings recovery row, and destructive confirmation without changing Mac migration behavior
- [x] Update `DESIGN.md` and finish this section with a concise review
- [x] Run XcodeGen, unsigned macOS test build, generic iOS Simulator build, focused CloudLibrary/new tests, and warning checks; record the sandboxed full-test runner limitation
- [x] Commit one focused fix with the required trailer if the sandbox permits; never push

### Review

- Every route from the app-owned iPhone/iPad folder to iCloud now checks for real local notes first. An untouched seeded Welcome note still switches automatically; real writing turns banner Use It, Settings Use iCloud Library, and late-iCloud automatic switching into the explicit Bring Them / Not Now offer. Not Now continues into iCloud without copying, leaving the local source and Settings recovery row intact. The explicit iCloud choice survives relaunch, so retained copies cannot become the active library again.
- `OnDeviceLibraryTransfer` copies the visible tree into `From iPhone` or `From iPad`, remaps matching markup packages, preserves legacy ink sidecars, and delegates every file copy to the Mac migration's size-and-SHA-256 verifier. Byte-identical reruns skip existing copies, conflicts take the usual ` 2` suffix, and the source remains untouched.
- iCloud Settings recounts stranded local notes and exposes Bring Them plus confirmed Delete Them. Delete moves the visible local tree into its own `.trash/`; it never permanently erases the source. The completion alert reports the note count and opens the imported folder.
- XcodeGen, the unsigned macOS test-bundle build, and the generic iOS Simulator build pass with no compiler warnings. All 36 `CloudLibraryTests` pass directly, including the new temp-directory and model coverage. The normal `xcodebuild test` runner is blocked by this managed sandbox's distributed-notification / `testmanagerd` restriction; the orchestrator remains responsible for the phone UI suite.

## Follow-ups from the 2026-10-20 /simplify altitude review (not applied; each is a redesign)
- [ ] Snapshot owns removals/restores (notes, project files, membership, counts) so `pendingRemovals` overlays disappear from lists, search, Items and cache keys.
- [ ] Library-wide reconciliation of moves/trash/availability after scans, feeding `remapConnection`; Granola consumes the resolved state instead of repairing paths itself.
- [ ] Resolve a project item's kind from provenance + content tags + classifier + override before building the capped display-tag array (`ProjectKind.derived` must stop reading presentation chips).
- [ ] One command-descriptor policy resolving permitted actions/targets once; swipes, context menus and accessibility actions render subsets.
- [ ] Project visible-item selection (incl. trash visibility) in the shared presentation model, not tied to `usesNativeList`.
- [ ] Perf: move note hashing on meeting adoption and the retained-notes delete off the main actor; read the Granola key asynchronously after the library opens; cache the source-tag disclosure flag with sheet metadata.

## 2026-10-20 — builds 94–96
- 94: dated meeting cards, transcript-free previews, Granola summary fill; 95: /simplify pass 2; 96: never block on evicted iCloud files (shipped to the Mac on Eddie's call before the test run finished — he was offline on a plane with 95 frozen).
- [ ] 96 gate: 1281 tests, 7 failures (ledger/NoteConnections state read before the async load publishes). Fix in flight → build 97. Run the iPhone UI suite on 96/97 before any iOS install.
- [ ] After landing: 221 evicted files (10 notes, markup package 745f70d0-910 parked at .ecpad/markup-pending, images) download on their own; move the markup package back to .ecpad/markup when `ls -lO` shows no `dataless`.
- [ ] NoteHistoryStore: `im-where-we-are.md` has 23 history folders with one version each (stableID not reused across saves; index lookup by path probably fails after the first write, see NoteHistory.swift findIndex/record). Should be one folder per note. Also: history reads must use the dataless fast-fail (versions were all evicted on 2026-10-20).
- [ ] Test host must not share com.eddie.ecpad: add a test configuration / TEST_HOST bundle id (e.g. com.eddie.ecpad.tests) so `xcodebuild test` never quits the live app. Until then gates wait for the app to be closed.


## 2026-10-20 — Journal split by day (Eddie)

Eddie: "when splitting the journal notes it should split by date not by title, and then I think we can remove the auto date add and the other one-doc weird rules."

- [x] Split by date: a journal (or any note with date headings) splits into one note per day (`NoteSplitPlan`, `NoteOutline.dateKey`/`bareDateKey`): a date heading at any level, or a plain line that is only a date, starts a day that runs to the next date; topic headings stay inside; repeated days combine; title = ISO day, preview = first prose line, words = whole day. A designated journal never splits by topic; ordinary undated notes keep the split by heading.
- [x] Journal splits write exactly the notes daily mode creates (`yyyy-MM-dd.md` in the daily folder, an existing day note appended to, the designation switched to daily). Only the journal's own notes do this (plus, in daily mode, other dated notes that aren't therapy/non-journal Granola collections); any other dated note splits into day-named siblings and never touches the journal.
- [x] Removed (one-document rules daily notes don't need): auto-dating at the new-entry position and its "typed line stays put" scroll (`EditorController.willType`/`interceptTyping`/`shouldAutoDate`), `JournalNote.todaysEntry`/`autoDateEdits`, JournalLayout's new-entry position and `dayGapTidy`, Match Date Style (`JournalLayout.dateStyleChange`, `NoteOutline.dateStyleEdits`), newest-first reordering of the journal (`reorderJournal`, journal mode of `reordering`), same-day merging/newest-first/date-style placement of journal imports, Claude entry titles (`titleJournalEntry`, "Title my entries"), `JournalEntryRewrite` (Model file + tests), the Journal rows in Note Settings, and `AutoDateScrollTests`, `JournalEntryRewriteTests`, `JournalSpacingTests`.
- [x] Kept, re-routed to the day note: ⇧⌘J / sidebar Journal / voice memos (`JournalNote.ensureDailyPath`; a single-note journal converts on first use in its own date style, its file untouched), Granola sync and pasted sessions on the journal's own connection (`TherapyNotesCollection.dailyDestination`, cross-day pending recovery), `Journal.md#yyyy-MM-dd` passages. A Journal-style connection on any other note still writes into that note; Summary-only transcript folding unchanged.
- [x] Builds: macOS app + tests and iOS Simulator (unsigned) with zero warnings. Focused tests (unsigned `com.eddie.ecpad.tests` host): NoteSplit 29, GranolaImportStyle 26, JournalNote 17, JournalTitles 1, VoiceMemo 13, TherapyNotesSync 25, Insights 9, Performance 10, TranscriptPerformance 3, EditorTable 19, SelectionBar 10, TranscriptImport 24, NoteActivities 11, ProjectSuggest 7, NoteOutline 17, all 0 failures.
- [ ] Not run: full suite, ECPadPhoneUITests (NoteSettings/NoteSplitView changed), the signed run.

## Builds 102–104 (2026-10-26)
- [x] 102: project drops no longer stall the list (card catalog mentions cached per item, regexes compiled once, image check by bytes; `NoteCardCatalogPerformanceTests`).
- [x] 103: scroll past the end until the last line sits mid-window, every mode, Mac and iOS (`OverscrollTests`).
- [x] 104: Insights as a daily page: For You Today picks (Learn / Idea / Try / Read), outlined cards, source previews, Ask Claude scrolls into view.
- [ ] Pre-existing failures to look at: `SelectionAskTests.testAskAboutSelection…`, `WindowSnapshotTests` (Library AI progress 0/0), `TypewriterTests.testTypingKeepsCaretLine…` when run after other editor classes, `PerformanceTests` budgets in the unsigned test host.
- [ ] Project synthesis logs "reply unusable; retrying once" repeatedly (06:30–06:49 on 2026-10-22): find why the thinking model's synthesis reply fails the parser.
- [x] 108: journal maintenance at launch: one title style for every entry; therapy sessions out of the journal into `Granola/Therapy` meeting notes, Therapy project repointed, collections trashed, therapy connections closed.
- [ ] Journal Granola folder (fol_RDWF…): first-person "Journal entry" imports into day notes duplicate the `Granola/Journal/…` meeting notes the folder sync writes; decide which stays (same shape of redundancy as therapy).
- [x] 109–113 on Eddie's library (2026-10-26): 37 entries retitled (MM.dd.yy); 15 therapy sessions moved to `Granola/Therapy` (15 notes), 11 entries trimmed, 4 session-only entries trashed, 4 duplicates from 111 repaired by 113; Therapy project lists the 15 meeting notes plus 4 Inbox notes from 2025 with no Granola link.
- [ ] 113 also added scroll room above the first line (mirrors the bottom). Eddie has not yet confirmed a drag onto a project since the 106 fix: check `category == "drop"` after his next try.

## 2026-10-31 — Phone writing pass (build 114): "make it work seamlessly on mobile and make it great"
Eddie's iPhone list: pad writing is slow · header issue (= Markdown headings) · swipe to indent · weird formatting, cursor moving. Then: "Make the typing experience in mobile much better." Audit report (iPhone Air sim, Release): `~/Code/.worktrees/ec-pad-typing-audit/tasks/typing-audit-2026-10-31.md`.
Round 1
- [x] Headings (fix/phone-headings, merged 745a5aa): caret height after hidden `# `, Return at a heading's start, bare `#` stays visible
- [x] Swipe to indent (feat/swipe-indent, merged 2bb5d4e)
- [x] Typing lag + caret jumps + stray list markers (fix/phone-typing), plus audit #4 list Return flings the viewport, #7 word count per key
Round 2 (from the audit)
- [ ] Autosave off the main thread (perf/async-autosave)
- [x] Tappable checkboxes, Mac + iOS (feat/tap-checkbox)
- [ ] Phone shell: text scrolls under the glass bar, phone idiom always PhoneShell, mic state out of PhoneShell (polish/phone-shell)
- [ ] Caret & scroll (after fix/phone-typing lands): no resign-on-scroll, caret comfort zone above the keyboard, Edit lands visible, reopen where I was, new-note title before `# ` (audit #9) if still present
Release
- [x] Merge completed branches; full ECPadPhoneUITests and standalone macOS test bundle; bump 114; signed Release device build; install on EC PRO when connected. Unfinished autosave and phone-shell experiments stay in their worktrees.
- Known: `PhoneSmokeTests.testTheFloatingMicOpensTheRecordingScreen` crashes in Simulator audio on f6dd070 too (AVAudioEngine.inputNode RPC timeout)

## 2026-10-31 — iPhone "header issue" (Markdown headings), branch fix/phone-headings
Reproduced in the iPhone 17 Simulator with XCUITest typing through the real keyboard path (values + screenshots).
- [x] New note (`# `) and `## ` typed on a last line: the caret was a dot (iPhone) / body height (Mac) until the first letter: typing attributes copied from the hidden prefix's 0.01 pt font → `MarkdownHighlighter.headingTypingAttributes` (2eb8a34).
- [x] Tap at the start of a heading + Return: `# Title` became `# \nTitle` (invisible empty heading above, title turned body) → `MarkdownFormat.newlineBeforeHeading` moves the heading down (69d742f).
- [x] A typed `#` vanished and the line jumped H1 → H2 before the space: a heading now needs the space after its hashes (8cebd19).
- [x] Tests: `HeadingEditingTests` (macOS, red → green for each), `PhoneHeadingUITests` (iPhone keyboard path; Return test red without the fix) (e88572a).
- [x] Already fine: Return at a heading's end / an empty line after it is body (font, spacing, caret); Backspace at a heading's start removes the hidden prefix in one step; heading sizes/spacing at default Text settings.
- [ ] Not driven on the phone: the selection bar's Text style menu (a double tap opened the system edit menu, which suppresses the bar) and Paste (no Paste item found by XCUITest); both go through the shared `MarkdownFormat`/plain-text paths covered on the Mac. iOS undo/redo not exercised (Mac test: one undo step).
- [ ] Same root cause outside headings: an empty `- ` / `> ` line at the very end of a note still gets the hidden prefix's typing font (caret a dot on iPhone). Extend `headingTypingAttributes` to list/quote prefixes if wanted.
- [ ] Autocapitalization after `# ` could not be judged in the Simulator (key taps were not auto-capitalized even after a newline, then were after `\n# `); check on the device.

Review: three heading bugs fixed at their root in shared code (Mac + iPhone), each with a red-then-green test; no layout change on caret moves; files stay plain Markdown (a stored bare `#` line now shows as `#`).

## 2026-10-31: Swipe to indent list items (iPhone/iPad)

Eddie, on his iPhone 17 Pro: "swipe to indent". Branch `feat/swipe-indent` (worktree `ec-pad-swipeindent`).

- [x] Pure logic (`Editor/ListSwipe.swift`): a clearly horizontal pan (|dx| > 2.5·|dy| past a small threshold) away from the leading edge and the caret/selection ends qualifies; commit distance/flick; damped follow; the `MarkdownFormat.Change` for a swiped line (the selection's items when the line is in it, else that line alone with the selection mapped onto the same text); which paragraph a container point hits.
- [x] Red-then-green unit tests (`ListSwipeTests`), plus the controller's one-undo-step apply on the Mac host.
- [x] iOS recognizer on the editor (`ListSwipeInteraction`): list lines only, the scroll view and ancestor pans wait for it there, never near the leading edge; the line follows the finger a little and settles; one light haptic on commit; Reduce Motion = no slide.
- [x] VoiceOver: Indent / Outdent custom actions on the iOS editor while the caret is in a list item.
- [x] Phone UI test: bullets + numbered list, swipe left/right on items, vertical scroll and left-edge back swipe still work.
- [x] Gates: xcodegen, macOS build, iOS Simulator build, focused macOS tests (unsigned host), whole ECPadPhoneUITests on 43FBC0B5; DESIGN.md.

Review:
- A swipe on a list line (bullets, numbers, checklists) nests or un-nests it like Tab / Shift-Tab: inside a multi-line selection every selected item moves, otherwise only that line, with the caret/selection kept on its text, one Indent/Outdent undo step and the viewport held still. Non-list lines, code blocks and tables never take the touch.
- Found on the Simulator: UIKit begins a pan after about 4 pt, so the first 10 pt threshold made `gestureRecognizerShouldBegin` refuse every swipe (now 3 pt, ratio 2.5 unchanged). Reading `tv.textStorage` from the gesture tripped a Swift assertion (SIGTRAP); the interaction reads `controller.storage` / `markdownLayout` only.
- Verified: `ListSwipeTests` (14, red at compile, then green; the follow cap test was tightened to ≤ one step), ListEditing/Accessibility/MarkdownFormat/TypingCaret/HiddenMarkup with them, 59 tests, 0 failures (unsigned host). macOS and iOS Simulator builds with 0 warnings. `PhoneListSwipeUITests` passes: it outdents/indents Beta and Two (renumbered), indents and restores Gamma, a vertical swipe scrolls without editing, a tap edits, the left-edge swipe goes back.
- Whole ECPadPhoneUITests on 43FBC0B5: 6 passed, 4 skipped (fixture), 1 failed: `PhoneSmokeTests.testTheFloatingMicOpensTheRecordingScreen` crashes in `AVAudioEngine.inputNode` (CoreAudio `_ReportRPCTimeout`, VoiceMemo.swift:222). Same crash on the base commit f6dd070 in a temporary worktree, so it predates this branch (Simulator audio; the test assumes the runner revoked the microphone).
- Not verified: the haptic (the Simulator has none), the VoiceOver actions at runtime (pure function tested; XCUITest can't list custom actions), iPad (same UITextView path, not run), iOS 26's content back swipe on non-list lines (untouched by design, not exercised). RTL layouts still use right = indent.

## 2026-10-31: Tap a task's box to check it (iPhone/iPad + Mac)

Owner's goal: EC Pad must feel seamless on the phone; a checklist drew boxes but nothing could tick them. Branch `feat/tap-checkbox` (worktree `ec-pad-checkbox`).

- [x] Pure toggle logic (`Editor/TaskCheck.swift`): the `[ ]`/`[x]`/`[X]` of a task item's line (bullet or numbered, any nesting), the one-character edit, "Check Item" / "Uncheck Item".
- [x] `MarkdownLayoutManager.taskBox(atContainerPoint:minimumTarget:)`: hit test from the same geometry the box is drawn with (drawing refactored onto one `taskBoxRect`); target grows to 44 pt on iOS but stays in the gutter, out of the item's wrapped lines and out of lines with text in that column.
- [x] Controller: `toggleTask(atContainerPoint:)` / `toggleTask(onLineAt:)`: one named undo step through `replace`, caret and viewport unchanged, never in code.
- [x] iOS: `TaskTapGuard` tap (wins over the text view's taps only on a box); keyboard state untouched. Mac: `mouseDown` before selection; arrow cursor over the box.
- [x] VoiceOver: Check Item / Uncheck Item custom actions on a task line (iOS + Mac).
- [x] Red-then-green unit tests (`TaskCheckTests`), offscreen Mac snapshot before/after a click, phone UI test (`PhoneTaskCheckUITests`).
- [x] Gates: xcodegen, macOS + iOS Simulator builds (0 warnings), focused unsigned-host tests, whole ECPadPhoneUITests on 28266582; DESIGN.md.

Review:
- A tap (iOS) or click (Mac) on a task's box flips `[ ]` ↔ `[x]` (an `X` unchecks too) as one "Check Item" / "Uncheck Item" undo step through `replace`; selection and viewport are restored; the edit is one hidden character, so nothing reflows (the text start moves 0.002 pt, the 0.01 pt hidden font's x-vs-space difference); autosave sees it as an ordinary edit (`onChange`, not a quiet edit).
- Hit target comes from the same `listMarker`/`taskBoxRect` geometry the box is drawn with (drawing refactored onto it, pixels unchanged). Mac: box + 3 pt, arrow cursor over it. iOS: 44 pt centered on the box, clipped at the item's text, never on its own wrapped lines, onto a neighbouring line only when that line is a bullet/task whose text starts at or right of the target (so no prose/heading/number is under it); nearest box wins.
- Conflicts: iOS tap only begins on a box and refuses while a long press is active; the text view's taps wait for it, the excerpts/image/table guards are not made to wait (no cycle). Pans (swipe to indent, scroll, selection handles) never become taps. Mac: handled in `mouseDown` before selection, modifier clicks fall through. Proven by `TaskCheckTests` (10) and `PhoneTaskCheckUITests` (keyboard up: tick keeps it up and the caret at the end, typing lands there; keyboard down: tick and untick keep it down; a tap on the item's text edits and ticks nothing).
- Red first: the pure "box with nothing after it" case and the undo/caret test failed on test bugs (fixed); the Mac click test hung in NSTextView's tracking loop before the `mouseDown` hook (now it posts its own mouse-up so a regression fails instead of hanging).
- Found on the Simulator: repeatedly tapping where the caret already is opens the system edit menu over the next line, and the note's vertical position differs with the keyboard up vs down (221 vs 397 pt for the same line), so the UI test finds boxes in its own screenshot after every keyboard change instead of scanning.
- Not done / limits: numbered tasks (`1. [ ] x`) and code draw no box, so there is nothing to tap (VoiceOver's action still checks a numbered task); a double tap ticks twice; iPad and VoiceOver at runtime not exercised (pure + Mac host tested); pre-existing: the word count counts `[x]` as a word but not `[ ]` (web-parity `MarkdownText.stats`).
- Gates: xcodegen; macOS build (`build`) and iOS Simulator build (`build-sim`, iPhone 17 28266582) succeeded, 0 warnings; focused unsigned-host tests (TaskCheck, ListEditing, ListSwipe, MarkdownFormat, EditorSnapshot, Accessibility, HiddenMarkup, TypingCaret) 71 tests, 0 failures; whole ECPadPhoneUITests: 9 passed, 4 skipped (fixture), 1 failed = the known `testTheFloatingMicOpensTheRecordingScreen` Simulator-audio crash from the base commit.

## 2026-10-31 — iPhone typing: slow, caret, stray list markers (fix/phone-typing)

Owner, on build 113 (iPhone 17 Pro): "pad writing is slow", "weird formatting issues should never happen like this.
Cursor moving. Etc.", and a gray `12.` left alone above "Featured". Reproduced in the iPhone 17 Pro Simulator by
tapping the software keyboard's keys (autocorrect, inline predictions, double-space) on a 900-note library, plus the
typing audit's leads (Return fling, per-key word count).

- [x] Measure per-keystroke and per-pause main-thread cost (Time Profiler on the Simulator app, os_log timings)
- [x] Autosave: stop re-hashing every note's text on each snapshot change (Library AI revisions) — d1d9b34
- [x] Autosave: the app's own `.ecpad/history/` writes must not trigger a full library rescan — 788811d
- [x] Autosave: read one note's history index, not every note's — b507a8d
- [x] Inline predictions / marked text: never autosave or count uncommitted text — 39716af
- [x] Return in a list: no fling to the top of a long note and back (audit) — a493428
- [x] iPhone word count after a pause, not per key (audit) — 7df00d4
- [x] Backspace right after a numbered item's marker removes the marker (as bullets do) — d181440
- [x] Regression tests: macOS unit, new `ECPadPhoneTests` (hosted, real UITextView), `PhoneTypingUITests` — de83751
- [x] Gates, DESIGN.md

### Review
- **Slow** was the pause, not the keystroke. A keystroke costs ~1 ms of main thread in the Debug Simulator even in a
  46 KB note (0.31 ms after the word count waits for a pause). Every pause of 0.6 s autosaves, and each save cost
  49-86 ms on the main thread (Library AI SHA-256 of every note's text, plus every note's history index read under a
  file coordinator) and then triggered a full library rescan (~340 ms off-main, then a snapshot publish that hashed the
  library again and re-rendered Home under the note), because the watcher took our own `.ecpad/history/` writes for
  outside changes. Now 18-23 ms per save, no rescan. Both costs grew with the library, so his iCloud library was worse.
- **Inline predictions** (iOS 17+ default) are marked text in the storage: three edits and four `textViewDidChange`
  per keystroke, each treated as the writer's edit, and autosave wrote the gray prediction into the file (typed
  "beauti", file said "beautif"; a new note's file was named after the predicted title).
- **Cursor moving:** Return in a list called `scrollRangeToVisible` on text TextKit had not laid out yet: the viewport
  flew to the title and the next key flew it back (37,966 pt). Also seen, not ours: while a gray prediction shows, the
  first tap elsewhere only dismisses it and the caret stays (a plain `UITextView` does the same).
- **Stray `12.`:** not produced by the editor unasked. Return after 11 → `12. `, Return on it → removed (verified with
  keyboard taps, predictions, autocorrect). Reproduced path: "12. Featured", Return at the start of "Featured"
  (pushes it to `13.`, an empty `12. ` stays, as in any list editor), then backspace to un-number it, which ate the
  visible marker one character a stroke ("13.Featured"). Now one backspace removes the marker; the empty `12. ` is
  the writer's line and is left alone.
- Next (not done here): a far jump (Contents, search) on iOS stops short of its target on estimated line heights
  (pre-existing); the first autosave after launch still scans every history index once; autosave I/O on the main
  thread (~20 ms Debug: write + history), comfort zone above the keyboard, and resign-on-scroll belong to the next
  round.

## 2026-11-02 — Therapy session analysis on arrival (Eddie: "every time I add a note to the therapy Granola folder, compare it to my previous notes and the context it has on me, and give an analysis of the session")

Found first (app log, `granola-sync`): since 12:56 today every 15-minute pass logs five `Meeting import stopped: GranolaError.http.` (115 lines), so five linked-folder meetings never land; the status code is lost by `errorKind`. Possibly today's therapy note among them.

- [x] A. Diagnose the import failures: builds 119 (`detail GranolaError.http 400`, cf03ffa) and 120 (Granola's own text, cd78d53) say `HTTP 400 on notes/id…(36): Invalid path parameters`: the folder listing (`/v1/notes?folder_id=`) returns 36-character UUID ids for these notes, and Get Note (ids `not_` + 14) rejects them. Also shipped: a transcript 404 no longer blocks a note with a saved summary. Open: why those notes carry UUIDs (Granola change at 12:56? a different kind of note?) and a resolver (title/date match via the account listing, as the share-link resolver does) once the probe (`granola-probe.sh`, id shapes only) says what the listing holds.
- [x] B. Session analysis (Mac writer, worktree `ec-pad-session-analysis`, branch `feat/session-analysis`):
  - [x] Pure engine `SessionAnalysisEngine` (`Model/SessionAnalysis.swift`): `## Session analysis (Claude)` section find/insert/replace/remove; `MeetingNoteDocument` summary ends at it; input (session, earlier sessions oldest→newest, the two newest with transcript, My Doc, AI Doc; clipped, 150k cap with a disclosed cut); `AIPromptRole.sessionAnalysis` rules; `finished()`.
  - [x] AI material hygiene: the analysis never reaches synthesis, readings, chat context, suggestions, Library AI/Insights or Personal OS as the owner's words (`AIMaterial`).
  - [x] `SessionAnalysisController` (owned by `LibraryAIController`): Thinking model + persona, one at a time, Mac-only automatic, bookkeeping `Intelligence/<key>/sessions.json` (done, pending with tries), retry on the next pass, coordinated write refused when the note changed, status in the meeting status line with Try Again.
  - [x] Trigger: after each Granola folder pass (and the Therapy catch-up), therapy sessions dated within 14 days with no analysis and not done here are queued; a first link never analyzes history.
  - [x] Mac menu: Analyze Session with Claude (any therapy meeting note; re-analyzes and replaces).
  - [x] Tests: engine, controller with a fake request, folder-sync end to end with the mock Granola API. Gates: xcodegen, macOS + iOS Simulator builds (0 warnings), focused unsigned-host tests (EC Pad is running: never the signed Mac test gate).
  - [x] Scope addition (coordinator, from Eddie's Draft-tab screenshot: "an analysis mode where claude is referencing all my notes"): Claude pane Polish · Draft · Analysis · Live · Margin Notes; `Views/AnalysisPane.swift` + `NoteAnalysisController` (streams, memory only); engine `Kind` `.session`/`.note`, `## Analysis (Claude)`, `noteAnalysisRules`; Add to Note (one undo step, replaced in place) and Keep as Note (Claude-written, beside). Mac only.
- [x] C. DESIGN.md + todo review; release builds from the pinned worktree: 119 (step + status logging), 120 (Granola error text), 121 (session analysis + Analysis tab; Eddie: "nice build it"; the swap evicted 859 iCloud files, recovered with `killall bird` + `brctl download`, see lessons), 122 (All notes material, ✦ Claude toggles its pane, Note Panel tab "Reading", Show Note Panel in the note's “…”; install script keeps the old bundle in `EC Pad Backups.noindex`). Live on 121: one Analysis-tab run against Therapy (138k chars in, 33 s). The automatic session analysis still waits for a session that imports (the UUID-id 400s).
- [x] 122 installed 2026-11-03 09:46 (Eddie ran the script): running, signature verified; the clean double-mv swap still evicted 779 of 1594 library files, recovered to 0 in ~4 min (`killall bird` + recursive `brctl download`). First pass on 122: the same five UUID-id notes fail `HTTP 400 on notes/id…(36): Invalid path parameters`; one Analysis-tab run (149k chars in, 43 s). Next install uses the in-place rsync template (lessons 2026-11-03); the Granola fix waits on the probe output.
- [ ] D. Build 123 (worker, branch fix/granola-folder-ids): Eddie chose "skip the probe" (no new Granola key). Granola's OpenAPI spec defines every note id as `not_`+14 and no UUID anywhere, so the 36-char ids in the Therapy folder listing are entries the public API lists but can't serve. The app gains: (1) an id-shape gate (`GranolaNoteID.isWellFormed`) so malformed ids never reach Get Note; (2) one `granola-api` log line per malformed entry with shape only (object, id shape/length, created date, title length, web_url presence); (3) one search-resolution attempt per pass (`POST /notes/search` folder_id + from/to around created_at, exact title + created_at match → `not_` id, then the normal import); (4) a project-page status "N notes in this folder can't be read through Granola's API" instead of "Some notes couldn't be added. Try Sync Now."; unresolved entries are not recorded as handled, so a later Granola fix still imports them. Install with the in-place template. Merged (93472e2), bumped to 123 (c8cec9f); gates on main: macOS and iOS Simulator builds 0 warnings, 13 unsigned-host suites 0 failures; signed Release 123 staged in the release worktree. Awaiting Eddie's word to install (first run of the in-place method).
  - [x] D1. `GranolaNoteID.isWellFormed` / `shape` (spec pattern, case-insensitive `not_` + 14 ASCII alphanumerics); `failureDescription` names UUID segments `uuid(36)`.
  - [x] D2. Folder pass partition: Get Note only for well-formed ids; one `granola-api` shape line per malformed entry; `GranolaNoteSummary.object` (lenient).
  - [x] D3. `GranolaClient.searchNotes` (POST notes/search over a shared `send` core, ≤ 3 pages) + `GranolaController.resolveFolderEntries` (one search per merged ±1-day window, 400 → ≤ 5 keyword retries, exact title + created_at to the second); resolved entries import under the `not_` id and record both ids.
  - [x] D4. Status "N notes in this folder can't be read through Granola's API" when only unresolved entries remain; unresolved ids stay unhandled.
  - [x] D5. Tests (id gate, shape, decoding, no Get Note on a malformed id, resolver match/reject, status, both ids handled); folder-sync fixtures move to well-formed `not_` ids.
  - [x] D6. DESIGN.md Granola line + this entry.
  - Built (branch `fix/granola-folder-ids`, not merged or installed; D waits for the live check): af83f54 id gate, f778150 partition + shape log, 0901d5e search resolver, 4185736 status. Each pass now logs one `granola-api` line per unhandled malformed entry (`Folder listing entry the API can't serve: object=… id=uuid(36) created=yyyy-mm-dd title_chars=N web_url=yes|no folders=N|-`) and one `granola-sync` line `Resolved N of M folder entries through search.`; search errors log `Folder entry search stopped: <kind>.` and never fail the pass. Folder-sync test fixtures moved to well-formed `not_` ids (the gate skips synthetic ones); the folder mock fails a test that asks Get Note for a malformed id. Gates: xcodegen, macOS + iOS Simulator builds 0 warnings; focused unsigned tests 114/0 failures; broad unsigned sweep (40 Granola/meeting/therapy/project suites) 345/0. Red check: without the gate the new test fails exactly as live (`Get Note … /v1/notes/<uuid>`, then “Some notes couldn't be added”). Live check to read after install: the five lines' `object`/`created`/`web_url` say what the entries are, and the Resolved line says whether search can serve them.

### Review (B, branch `feat/session-analysis`)
- **What happens now:** after each Granola folder pass (and the legacy Therapy catch-up) the Mac queues every meeting of a therapy project (named Therapy, linked to a Granola folder named like it, or under `Granola/Therapy`) dated within the last 14 days that has no `## Session analysis (Claude)` and was not analyzed here before. One Thinking-model request each (Opus 5.5 by default; Fable 5.1 when Settings › Claude says so), persona included: the session (summary + cleaned transcript), earlier sessions oldest first (summaries; the two newest with transcripts), My Doc and the AI Doc, ≤ 150k with the oldest cut first and disclosed. The reply lands after the Summary in one coordinated read-compare-write; it is refused when the note changed meanwhile or the open note is unsaved, and the note is never marked Claude-written.
- **Trigger as a sweep, not "newly added":** iPhone and iPad run the same folder sync. If one of them handles a new id first, the Mac would never see it as "newly added". So the rule is evaluated at the end of every Mac pass and bounded by the 14-day window plus the done/pending bookkeeping. Linking a folder never analyzes history; a second pass sends nothing; sessions from the last 14 days that arrived before this build get analyzed once.
- **Bookkeeping:** `Intelligence/<key>/sessions.json` holds done (kept 60 days) and pending with tries (at most 3 automatic, retried each pass, across relaunches). The status line shows "Analyzing the session…" or "Couldn't analyze the session · Try Again"; the status line now shows each status's own text (it used to say "Couldn't clean the transcript" for any Try Again).
- **Hygiene:** `AIMaterial` replaces fold-only removal for synthesis items and My Doc, Claude's reading (note, candidates, quote check), chat context, project suggestions, Library AI passages (Insights), Personal OS activities and dating export. Both analysis headings are removed.
- **Scope addition:** the Claude pane's Analysis tab (any project note; Add to Note / Keep as Note), on the same engine.
- **Verified:** xcodegen; macOS build and iOS Simulator build (iPhone 17 Pro Max, unsigned), 0 warnings each. Unsigned-host tests: 174 in 17 suites, 0 failures, including the new `SessionAnalysisTests` (18: engine, controller with a fake model, folder sync end to end with the mock Granola API) and `NoteAnalysisTests` (6). Offscreen renders: `apple/build/snapshots/analysis-pane-project-{light,dark}.png`, `analysis-pane-no-project.png`. The signed Mac test gate was not run (EC Pad is running).
- **Not verified here:** a real Opus/Fable reply on a real session (no keys or notes are used in tests); the live Granola import failures (A) are untouched, so a session that fails to import is never analyzed.

## 2026-11-02 (round 2, after build 121) — Analysis against all notes; the two right-hand drawers

Eddie, using build 121: "it should have an option to read all notes as well, not just the project notes" and "not clear how to open up that side drawer, there are two."

- [x] Analysis tab: Material Project “X” · All notes · This note only. All notes is the default outside a project, and the "Add this note to a project" message is gone. Material: every other live note, newest first, each by its Library AI summary else its opening 600 characters; ≤ 150k with "N older notes left out". The `.note` rules carry no scope; the input names it.
- [x] ✦ Claude toggles the Claude pane and reads as pressed while open. Closing the pane restores a note panel that was showing.
- [x] Only the pane is called Claude: the note panel's tab and View › Claude are now Reading (⌃⌘A; the stored key is unchanged).
- [x] The note's "…" starts with Show/Hide Note Panel (⌥⌘I); it and the View command put the Claude pane away.
- [x] Tests, snapshots, DESIGN.md.

### Review
- **All notes:** `SessionAnalysisEngine.libraryNotes` (pure) and `AppModel.analysisLibraryNotes`. Summaries are joined from `LibraryAIController.state.summaries` per passage, in order, while Library AI is on; otherwise the opening (`AIMaterial.text` on a prefix, so a long journal stays cheap). Left out: the open note, Claude-written notes, trashed or pending-removal notes, and notes still downloading. Project files and EC Pad's own files are never sheets. A therapy session analyzed against all notes uses the `.note` recipe; against its project or alone it stays a session.
- **Drawers:** `openClaudePane` no longer sets `notePanelVisible = false`. The pane only covers the panel, so the × or a second ✦ click brings back a panel that was showing, and a hidden one stays hidden. While Open Beside or History is in the column, ✦ opens Claude there instead of closing the column. `MacShell` now reads `isNotePanelShown`, one source of truth. New token `controlOn` (gray250 / gray650). No new glyphs; the "…" keeps its eight policy actions below the new first item, so `NoteMenuPolicy` is unchanged.
- **Verified:** xcodegen; macOS and iOS Simulator builds (unsigned), 0 warnings. The All-notes commit also built on its own (rest stashed). Unsigned-host tests: 251 in 25 suites, 0 failures, including `NoteDrawersTests` (4, new), `NoteAnalysisTests` (8), `SessionAnalysisTests` (18), ClaudeReading, Polish, Draft, NoteInspectorSnapshot, AppShortcut, NoteSplit, Accessibility, Glass and WindowSnapshot. Renders in `apple/build/snapshots/`: `analysis-pane-all-notes.png`, `analysis-pane-project-{light,dark}.png`, `title-row-claude-{closed,open}-{light,dark}.png`, `drawers-claude-{closed,open}.png`. Signed Mac test gate not run (EC Pad is running).

## 2026-11-03 — Disk cleanup: 65 copies of EC Pad.app

Eddie: "why are there so many versions on my computer of this app" → "clean it up". The copies were Xcode build products: 45 worktrees each with its own `apple/build-*` folder, plus ~20 build folders in the main repo, 34 GB in all; Spotlight indexed every folder not ending in `.noindex`, so they all showed up as the app.

- [x] Removed 38 worktrees whose branches were merged into main and whose trees were clean, and deleted those branches. Kept: release (pinned), typing-audit (untracked audit notes), project-drop (unmerged), autosave / phoneshell / phonetyping (uncommitted edits).
- [x] Deleted every build folder in the kept worktrees except `ec-pad-release/apple/build-release` and `build-ios`; in the main repo kept only `apple/build.noindex/releases/` and `testflight/` (the xcarchive).
- [x] Unregistered 75 dead Launch Services paths with `lsregister -u` (no database rebuild). Freed 29 GB. EC Pad kept running throughout.

### Rules going forward
- Name every derived-data folder with a `.noindex` suffix (`apple/build-foo.noindex`) so Spotlight and Open With never see test builds.
- When a branch is merged, remove its worktree in the same step (`git worktree remove`), which deletes its build output.

## 2026-11-06 — iPhone Duo (Eddie: "optimize the pad app for the iphone duo")

Facts (Apple Tech Talk "Prepare your app for iPhone Duo", iOS 27.2 SDK, Xcode 27.2): outer display 466×678 pt, compact width (regular height portrait, compact landscape) = an ordinary iPhone; inner display 669×951 / 951×669 pt, regular × regular in every pose (iPad-like) but still the iPhone idiom; opening/closing the device resizes the scene across the size-class boundary; standard bars lay out vertically on the 27.1+ SDK; `UIScreen.main` is deprecated-to-be; Touch ID, not Face ID; iOS 27.1 adds `onHingeChange`/`UIHingeInteraction`, reserved regions (fold + camera) and `ArrangementView`. The iPhone Duo Simulator (device type present, minimum runtime 27.1) needs the iOS 27.2 runtime (download started 11:31).

Branch `feat/iphone-duo` (worktree `~/Code/.worktrees/ec-pad-duo`, build folder `build-duo.noindex`).

- [x] A. Fold/unfold keeps the writer's place: `usesPhoneStack` follows the shell (reset when `PhoneShell` leaves); closing the phone with a note / Insights / a preview in the detail pushes `.detail` (over `.list` when a scope was chosen), closing on a list shows that list; a recording in progress moves between the phone's `.recording` route and the inner display's `showVoiceMemo` cover in both directions. Pure model functions + `ECPadTests`.
- [x] B. Editor continuity across the view-tree swap: when `makeTextView` replaces a live text view for the same loaded note, carry the selection, the scroll offset and keyboard focus (fresh loads keep `resetSelectionToStart`). Hosted `ECPadPhoneTests` test that drives `ContentView` from `.compact` to `.regular` and back through `\.horizontalSizeClass` (the real swap PhoneShell ↔ split) and asserts the caret, offset, focus and `usesPhoneStack`.
- [x] C. Inner display (669 wide, regular): sidebar · list · note must fit; the Markup review side panel (360 pt) must not squeeze the note under ~300 pt; nothing reads the idiom or `UIScreen.main` for layout.
- [x] D. Verified on the iPhone Duo Simulator (runtime iOS 27.2 24B91016s + the Duo runtime `iOS-27-2-iPhone19-4`, device `136A66CB-…`): it boots on the OUTER display (466×678, compact) with iOS 27.2's vertical bar on the right edge (status bar, Back/Done/… stacked; trailing items fold into a system "More"). Screenshots of main's build through XCUITest (`simctl io screenshot` fails on the Duo): Home, the Library drawer, Folders, a note with the keyboard, the recording screen, Insights all lay out inside the vertical bar's safe area; a probe UI test opened the "More" overflow and the note menu without a crash. No scriptable fold exists (Device Hub only; simctl/devicectl/XCUITest searched), so the inner display and the fold itself are proven by the hosted `PhoneFoldEditorTests` run ON the Duo: 10/10 hosted tests, twice (plus 10/10 on the iPhone 17 Pro Max). Found there and fixed (9af765a): one run died in a keyboard-tracking render ("No Observable object of type AppModel found") because the successor view took the keyboard inside SwiftUI's dismantle; focus now moves on the next run-loop turn. The replacement test compared raw content offsets, which legitimately differ when the old view's layout above the top line was estimated; it now checks the place by text. `ECPadPhoneUITests` on the Duo fail on their `app.navigationBars` queries (no NavigationBar element under the vertical bar), so they stay an iPhone 17 gate.
- [x] E. DESIGN.md Apple-app line for the Duo; review here.

### Review
- A (19865a1): `ContentView` reacts to the size class crossing (`.onChange(of: isCompact)`, no animation): `layoutBecameCompact` rebuilds `phonePath` with the pure `AppModel.phoneRoutes(forLayoutBecomingCompact:detailShowing:)` (note over a scope → `[.list, .detail]`; Home/search note, Insights, journal, sidebar note → `[.detail]`; list only → `[.list]`; nothing → `[]`) and turns the history sheet into the pushed history; `layoutBecameRegular` clears `usesPhoneStack`, turns a pushed `.recording` into the `showVoiceMemo` cover and pushed history into the sheet. A cover stays above `PhoneShell` when folding. `usesPhoneStack` follows the size class, not `PhoneShell`'s presence, so locking keeps it. Cold launches are untouched (onChange never fires for the initial value). Note: a library always has a note open (last, else first; an empty one is seeded with Welcome), so folding from the split nearly always lands on the note; the `[.list]`/`[]` rows are covered by the pure test only.
- B (6068486): `makeTextView` carries `ViewPlace` (selection, top character + offset, first responder) from a view still on screen or still pending; restored after layout in a window, re-applied on the next turns because UITextView puts back its own recorded offset when the container size settles. Found while testing: during the unfold SwiftUI made the split's view, then made a second phone-sized view and dismantled it at once, leaving the storage on the discarded view (the visible split editor would have been empty). `textViewDismantled` now hands storage, place and keyboard back to the newest live view, and each view owns its gesture delegates/interactions (they were controller properties, replaced by every make). Stale begin/end-editing callbacks no longer flip Edit mode.
- C (794581b): the review panel sits beside the note only when `detail − 360 − 1 ≥ 360` (`Theme.markupReviewFitsBeside`, tokens `markupReviewPanelWidth`/`markupReviewMinNoteWidth`); else the existing sheet. On the Duo's inner display it is always the sheet; an 11-inch iPad in landscape with sidebar and list (≈660 pt detail) now also gets the sheet, a 13-inch keeps the panel. Grep: no `UIScreen.main`, no `UIDevice.current.orientation`/`interfaceOrientation`; idiom only for row height, device names and the PencilKit drawing policy (finger drawing on the Duo, as on any iPhone).
- Verified: `ECPadTests/PhoneFoldTests` (7) + the listed Mac classes, 70 passed on the unsigned host; hosted `ECPadPhoneTests/PhoneFoldEditorTests` (3: replacement keeps selection/offset ±1 pt/focus and a load still starts at the top; Back then push starts at the top; `ContentView` compact → regular → compact via `UIHostingController.traitOverrides` at 466×678 / 669×951 keeps caret, top text, keyboard, Edit mode, `usesPhoneStack`, the pushed detail; split not collapsed, note column 429 pt). Environment-only `\.horizontalSizeClass` overrides left UIKit compact (trait 1); trait overrides make both SwiftUI and the split agree, so the test uses those. Whole `ECPadPhoneUITests`: unit 10/10; UI 10 passed, 4 skipped (fixture), 1 failed = known `testTheFloatingMicOpensTheRecordingScreen` (app's accessibility server lost at the microphone prompt, the Simulator-audio crash). Builds: macOS and iOS Simulator, 0 warnings.


## 2026-11-06 — build 124 installed on the physical iPhone Duo (Eddie: "install this on my duo")
- Bumped to 124 (ff87919) at the merged Duo tip and built Release from the release worktree. The Duo ("EC PRO", `00008160-001544692270000A`, iPhone19,4, iOS 27.2 24B91020) was not in the team profile and had Developer Mode off; it needed a cable, the Developer Mode toggle (phone restarts), then a build with `-destination 'platform=iOS,id=<UDID>' -allowProvisioningUpdates -allowProvisioningDeviceRegistration` to register it. `devicectl device install app` then reported `com.eddie.ecpad` 1.0 (124). 0 compiler warnings. Build 123 (Mac) remains staged and uninstalled.

## 2026-11-10 — build 124 installed on the Mac (Eddie: "cool install it")
- The Duo already had 124 (2026-11-06); the Mac was on 122 with 123 staged and never installed. Built signed Release 124 from the release worktree at ff87919 (0 warnings, Apple Development 4K73LK5BX2), staged to `apple/build.noindex/releases/1.0-124` (older releases pruned), backed up 122 to `~/Applications/EC Pad Backups.noindex/EC Pad-122-20261110-094331.app`, installed IN PLACE with `rsync -a -X --delete` (first run of the in-place method), `codesign --verify --deep --strict` OK, opened, alive after 10 s, Library AI ran a pass.
- iCloud: BEFORE the install 1588 of 1600 library files were already dataless (the app had not run for days), so this is the first install where the eviction count was not caused by the swap. Per-file `brctl download` passes brought it to 670 → 92 (a third pass running); the in-place rsync kept the bundle directory, and the count only fell during the install.
- The Duo, once plugged in ("plugged in the duo, install it there too"): the Nov 6 signed iOS Release 124 (same commit ff87919, profile includes the device) reinstalled with `devicectl device install app` and launched with `devicectl device process launch`.

## 2026-11-10 — Import a PDF or a Notion link to annotate with Apple Pencil (Eddie: "import a pdf or notion link to duo so i can annotate it on my iphone duo with apple pencil")

Design (reuses the Markup round trip; branch `feat/annotate-import`, worktree `~/Code/.worktrees/ec-pad-annotate`, build folder `build-annotate.noindex`):
- [x] A. Imported documents are Markup packages of a new kind: `MarkupPackage` gains optional `title`/`sourceURL`/document kind (old packages decode unchanged, schema stays readable by build 124). `MarkupController.importPDF(_:title:)` copies the PDF into the package as its `markup.pdf` (page cap + clear error for locked/empty PDFs); never auto-cleaned while waiting. Pure + ECPadTests.
- [x] B. Annotator for a document package: same full-screen Pencil canvas, but the actions are Done (saves ink; reopening restores the saved drawings) and Share Annotated PDF (flattened pages → one PDF); no "Revise with Claude" (there is no note). Inbox row: title, Open, Share, Discard.
- [x] C. Pencil on the iPhone Duo: finger draws until the first Pencil touch, then the canvas turns pencil-only so a finger scrolls (was: `.anyInput` on every iPhone).
- [x] D. Notion link: `NotionClient` reads a page (title + block children, paged, nested) from a pasted notion.so / notion.site link with the saved integration token; `NotionMarkdown` (pure, tested with fixtures) turns blocks into Markdown; the page lands as a note in Unfiled with its source link and opens straight into Mark Up with Pencil (so Revise with Claude works). Clear errors: no token (link to Settings), page not shared with the integration, not a Notion link.
- [x] E. One entry point: "Import to Annotate…" (iOS: Library drawer above Settings, and the Markup inbox toolbar) → a small sheet: Choose PDF… (file importer) · a link field + Import. A PDF opened from a project (`PDFPreview`) gets "Annotate" too.
- [x] F. Gates (xcodegen, macOS + iOS builds 0 warnings, unsigned Mac tests, hosted/phone UI tests incl. the Duo simulator), offscreen snapshots, DESIGN.md, review.

### Review (2026-11-10, branch `feat/annotate-import`, 10 commits)
- Built as planned, plus three fixes found on the way: ink was stored in canvas points (≈ 360 pt) but flattened at 1600 px, so saved and Claude-read marks shrank into the page's top-left corner; ink is now kept in each page's Pencil space (`MarkupExport`). PencilKit drew black ink white in Dark Mode (invisible on the page, white in flattened pages); the canvas is pinned light and ink renders as on paper. Placing restored ink re-entered itself and counted as an edit ("Modifying state during view update"); fixed and covered on the Simulator.
- Build 124 compatibility: `MarkupStore.load` decodes with the synthesized decoder and requires `schema == 1`; unknown keys are ignored. A document keeps every key 124 requires (schema 1, `notePath ""`, empty paragraphs), so 124 lists it in its Markup inbox (title from an empty path, "Apply with Claude" once pages exist). 124's Mac cannot annotate; a 124 iPhone/iPad that opened one and saved would render a blank note PDF over the import (its `savePage` re-renders), so install the new build on the Duo/iPad before importing there.
- Verified: xcodegen; macOS and iOS Simulator builds with 0 warnings; unsigned Mac tests MarkupTests (43), NotionTests (11), NotionImportFlowTests (2), DrawerTests, PhoneNavigationTests, AccessibilityTests, WindowSnapshotTests, SettingsTests, CloudLibraryTests: 127 tests, 0 failures. ECPadPhoneUITests scheme on the iPhone 17 Pro Max Simulator: ECPadPhoneTests 11/11 (new `PhoneAnnotateTests`: saved ink reopens centred at the Duo's outer and inner sizes), UI tests 16 run, 4 skipped (fixture), 1 failure = the known `testTheFloatingMicOpensTheRecordingScreen`. On the iPhone Duo Simulator: the new UI test and `PhoneAnnotateTests` pass.
- Snapshots (apple/build/snapshots/ in the worktree): `annotate-import-sheet-{,error-,working-}{light,dark}`, `annotate-inbox-{light,dark}`, `annotate-shared-page-2` (ink on the shared PDF), `annotate-duo-{outer,inner}` (annotator, Simulator), `phone/annotate-0{1,2}-*` and `duo/annotate-0{1,2}-*` (drawer row, sheet error). The sheet's buttons were the app's orange accent on first look; it now takes the monochrome ink tint.
- Not exercised: a real Apple Pencil (the Pencil-only switch after the first stroke is unit-tested as a pure rule only), the real Notion API, the Files picker, the share sheet. Notion-hosted images/files become "*Image*"/"*File: name*" lines because their signed links expire within the hour. Note copies still start with blank ink when reopened (ink saved by earlier builds is in canvas points).


## 2026-11-10 — build 125 on the iPhone Duo (Eddie: "install it on the duo when it's done")
- Merged `feat/annotate-import` (aa2657c), bumped to 125 (62988f8), signed iOS Release built from the release worktree (0 warnings), installed with `devicectl`; the Duo reports 1.0 (125) and the app launched. The Mac stays on 124: it decodes document packages but must not be the place PDFs are imported until it is on 125 (an iPad still on 124 could overwrite an imported PDF if it annotated one).
- Not exercised by anyone yet: a real Apple Pencil (the pencil-only switch after the first stroke), the live Notion API, the Files picker and share sheet on the device.
- Mac: 125 installed in place the same day (Eddie: "install 125 on the mac too"); signed Release, codesign verified, alive after 10 s, 124 backed up in `EC Pad Backups.noindex`. Found the real cause of the recurring iCloud evictions: the disk is full (3.2 GB free of 926 GB; see lessons 2026-11-10). Freed my own build folder, build caches and two test simulators; a re-download pass is running.

## 2026-11-10 — Mark Up button on every note + Highlights (Eddie: "i should be able to mark up any note in the app… a mark up button that turns it into a pdf, allows me to edit it and send the results to be marked up - would also be cool if i can have a tab of highlights that pulls in highlights. and links to the original note")

Branch `feat/markup-highlights`, worktree `~/Code/.worktrees/ec-pad-highlights`, build folder `build-highlights.noindex`. Check `df -h /System/Volumes/Data` first (disk was full today).
- [x] A. A labeled **Mark Up** button on every open note (iOS note toolbar beside Edit / Claude; Mac title row prints the numbered copy as today's menu item does). It was only in the "…" menu. Same flow: numbered PDF → Pencil → Revise with Claude.
- [x] B. Highlights: strokes made with the highlighter (marker) tool are read as highlights when marks are saved: the text under each stroke comes from the package's PDF (`PDFPage.selection(for:)` in page space; pure mapping + tests), merged per line run, with page and, for a note copy, the numbered paragraph. Stored outside Markdown in the library's `.ecpad` (synced, survives the copy being applied or discarded only if the writer keeps it; no AI involved).
- [x] C. A **Highlights** destination in the shared sidebar (hidden while there are none): highlights newest first, grouped by source, each with its quote, date and source title; tapping opens the original note at that paragraph (or the imported PDF's copy at that page); swipe / menu to remove one. Mac, iPad, iPhone.
- [x] D. Gates, snapshots, phone UI test, DESIGN.md, review.

### Review (2026-11-10, branch `feat/markup-highlights`)
- A: `MarkUpToolbarButton` ("Mark Up", `pencil.tip.crop.circle`) after Edit in the iPhone/Duo stack and the iPad/inner-display split toolbars; icon-only on the phone, titled on iPad; disabled for a trashed or loading note. The Mac keeps Print for Markup… in "…" (an open Mac note has exactly ✦ and "…"). iPhone Duo outer display, reading: Back, then Edit, Mark Up, Claude, "…" all directly on the vertical bar; typing: the system folds everything after Done into its More menu (Claude and "…" did the same before), so no reorder. The annotator hint and the iOS empty inbox name the button and Highlights.
- B: `Model/Highlights.swift` + `HighlightsController`. Marker strokes only; each stroke is read as thin bands along its centre line in PDF page space (rotation-aware), via `PDFPage.selection(for: rect)` and its text ranges. `PDFPage.string`, `characterBounds(at:)` and `characterIndex(at:)` do not share one index space with `selection(for: NSRange)` (ligatures, inserted spacing): mixing them shifted quotes by a few characters, so only the selection family is used. Same-page touching or consecutive-line strokes merge; hyphenation joined; a note copy reads only its body column; "¶N" stripped. `.ecpad/highlights/<package id>.json` {schema 1, packageID, highlights, removed}; documents replace, note copies merge; removed ids stay removed; dataless skipped; remap follows `remapConnection`; extraction and I/O off the main actor, writes serialized.
- C: `detailPage` (`.insights` / `.highlights`) replaces the stored `showsInsights` (kept read-only); `showsPage` is "a page covers the note". Highlights row (`highlighter`) after Insights only while one exists; ↑/↓ walking, `phoneChose`, fold routes and Back all cover it. `Views/HighlightsPage.swift`: sources newest first (title, "Note"/"PDF", or "No longer in your library"), passages as body text on the `mdHighlightBg` gray, date and "p. N"; tap opens the note with the passage selected (else its paragraph, else the top) or the PDF in the annotator on iOS; context menu Copy / Remove Highlight; last one removed → Home.
- Verified: xcodegen; macOS + iOS Simulator builds, 0 warnings. Unsigned Mac tests: HighlightsTests 17, HighlightsSnapshotTests 1, MarkupTests, DrawerTests, PhoneNavigationTests, PhoneFoldTests, AccessibilityTests, WindowSnapshotTests, ThreeColumnTests, AppShortcutTests, InsightsTests, InsightsSnapshotTests, NoteSplitTests, AIAppModelTests, ProjectPageTests, PhoneHomeTests, NotionTests: 224 run, 1 failure in the combined run (`AppShortcutTests.testMoveToTrashUndoRestores`, passes 3/3 alone and again in the final run). ECPadPhoneUITests on iPhone 17 Pro Max: UI tests 17 run, 4 skipped (fixture), 1 failure = the known floating-mic test; hosted ECPadPhoneTests 11 run, 1 failure on the cold simulator (`PhoneFoldEditorTests.testANewViewOfTheSameNoteKeepsTheCaretScrollAndKeyboard`, passes 2/2 alone). New Mark Up UI test passes on the 17 Pro Max and the iPhone Duo.
- Snapshots (apple/build/snapshots/ in the worktree): `highlights-page-{light,dark}`, `window-highlights-{light,dark}`, `sidebar-highlights-light`, `phone/markup-button-0{0,1,2,3}-*`, `duo/markup-button-0{0,1,2,3}-*`.
- Not exercised: a real Apple Pencil highlighter stroke (synthetic `PKStroke`s with `.marker` ink in tests), scanned paper markup (no ink, so no highlights), iCloud sync of `.ecpad/highlights` between devices.

## 2026-11-10 — build 126 on the iPhone Duo (Eddie: "install it on the duo when it's done")
- Merged `feat/markup-highlights`, bumped to 126 (a010ccf), signed iOS Release (0 warnings) installed with `devicectl`; the Duo reports 1.0 (126) and launched. Mac still on 125 (no Highlights row there until it is updated; it ignores `.ecpad/highlights`).
- Open: two tests flaked once each in full runs and passed alone (`AppShortcutTests.testMoveToTrashUndoRestores`, `PhoneFoldEditorTests.testANewViewOfTheSameNoteKeepsTheCaretScrollAndKeyboard` on a cold simulator); the whole phone UI scheme was not re-run after the last test-only commit; a real Pencil highlighter stroke and iCloud sync of highlights are untested. The usage-reserve hook reported 97% (Eddie: false) and stopped one worker; the hook itself is unexamined.

## 2026-11-10 — build 126 on the Mac (Eddie: "install 126 on the mac too")
- Signed macOS Release of a010ccf built in the release worktree (0 warnings), staged to `apple/build.noindex/releases/1.0-126`, 125 backed up to `~/Applications/EC Pad Backups.noindex/`, rsynced in place, signature verified, reopened; reports 126 and stayed running.
- After the relaunch up to ~950 of 1611 library files showed as dataless with 102 GB free (so not the full-disk cause this time); the count fell to 0 by itself in about 3 minutes with no `brctl` or `killall bird`. Mostly `.ecpad/history`. Cause not established.

## 2026-11-10 — Google Slides link in Import to Annotate; save annotated PDFs to folders and projects
Eddie: "for the markup feature i want to be able to add a link to a google slide to be able to annotate on top of that. it should also save pdfs to projects and folders."
Decisions (Fable): no Google sign-in exists, so a deck is fetched through Google's PDF export of a link-shared deck; a private deck gets a plain-words error telling him to share by link or download the PDF. One link field takes Notion or Google Slides. "Save PDFs" = the annotated PDF (pages with ink) of any markup document or note copy can be saved into a library folder or added to a project, from the annotator and from the markup inbox row.
- [x] `GoogleSlides` link parsing + export download (title from the response), tests with stubbed network
- [x] Import sheet: one "Link" field (Notion or Google Slides), status and errors in the sheet
- [x] "Save PDF to…" in the annotator and inbox row: pick a folder or a project; saving again to the same place replaces the file
- [x] PDFs saved in a folder are visible and open there (reuse the project PDF viewer)
- [x] Added mid-task (Eddie: "i dont like how when i tap the markup button it makes a pdf with markdown notes and it is white. i want it to look like the editor"): note copies drawn like the editor in the app's appearance; ink legible on dark; the tool picker never hides the annotator's actions
- [x] DESIGN.md, tests, UI test, gates (xcodegen, macOS + iOS builds 0 warnings, unsigned Mac tests, phone tests)
- [ ] Review, merge, bump to 127
- Added by Eddie the same day (with two Duo screenshots): "i dont like how when i tap the markup button it makes a pdf with markdown notes and it is white. i want it to look like the editor". Sent to the same worker and branch:
  - [ ] Note copies render with the editor's styling (Markdown hidden, same fonts, theme colors, dark page in Dark Mode); supersedes "renders as on paper in Dark Mode"; old packages unchanged
  - [ ] ¶ labels quiet or removed without hurting Revise with Claude or Highlights
  - [ ] Pencil tool picker no longer covers "Revise with Claude" on the unfolded Duo

### Review (branch `feat/annotate-slides-save`, worktree `~/Code/.worktrees/ec-pad-slides`, build folders `build*.noindex`)
- **Slides:** export URL `https://docs.google.com/presentation/d/<id>/export/pdf`, verified live 2026-11-10 with `curl -sIL` on three public decks: 307 to `doc-…-slides.googleusercontent.com`, then 200 `application/pdf` with `Content-Disposition: attachment; filename="…"; filename*=UTF-8''…` (`/export?format=pdf` behaves the same; a made-up id answers 404 text/html). Published `/d/e/` links have no export and are refused with their own message. Only a 200 whose file starts `%PDF` is a deck; sign-in redirects, HTML, 401/403/404 become the share message; offline text no longer names Notion.
- **Save PDF to…:** folder writes go through `LibraryStore.writeSavedPDF` (replace the remembered file in place, else `name.pdf`, `name 2.pdf`… with `withoutOverwriting`); project saves through `addFilesToProject` (new) or the same in-place replace when the remembered file is still listed. The package's optional `savedPDF` {kind, target, file} survives older builds' decoders (an older build rewriting the sidecar drops it: the next save then writes a numbered file). AI: every flattened export is tagged Creator "EC Pad Annotated PDF" and `ProjectFileText` returns nil for it, so a project's AI Doc / box / Draft never read it (a PDF exported by Share and later dropped into a project is left out too).
- **Folder PDFs:** before this the scan skipped every non-`.md` file, so a PDF in a folder was invisible. Now `buildGroup` collects `*.pdf` (not hidden, not in `.trash`, not inside a project folder) into `LibrarySnapshot.folderPDFs`, memory only; folder counts, search, Library AI and the parity rules are unchanged. ~180 lines including the list cards; no index or schema change.
- **Editor page:** `MarkupEditorPage` (see DESIGN.md). Labels kept (quiet): the reader prompts say "tied to the printed paragraph label" and Claude sees only page images plus the numbered text, so removing visible labels would rest the grounding on text matching. The positional map is stored on the package for Highlights only. Old copies (no `page`) keep the white sheet and are never re-rendered (`savePage` now writes only the sidecar). A build ≤ 126 that saves pages of a new copy would still re-render it as a white sheet (its `write`): install 127 on every device before using Mark Up there.
- **Tool picker:** on an iPad the system keeps a dragged palette below the bar (UI test screenshot `picker-02-top-right`); the Duo inner-display overlap could not be reproduced (no scriptable fold), so the fix is the observed-frame rule (`ToolPickerPlacement`, unit-tested) moving the trailing actions to the bottom bar while the palette covers the top bar.
- **Verified:** xcodegen; clean macOS and iOS Simulator builds, 0 warnings each. Unsigned-host Mac unit suite: 1476 tests, 0 failures (new: GoogleSlidesTests 6, MarkupSavePDFTests 8, MarkupEditorPageTests 8). ECPadPhoneUITests scheme on iPhone 17 Pro Max: hosted 11/11; UI 19 run, 5 skipped (4 fixture + the iPad-only picker test), 1 failure = the known `testTheFloatingMicOpensTheRecordingScreen`. iPhone Duo Simulator: the import sheet, Mark Up and Save PDF to… UI tests and `PhoneAnnotateTests` pass (the first attempt died launching the runner: "the system shell probably crashed"; passed after a reboot of the simulator). iPad Pro 11 Simulator: the tool picker UI test passes. Snapshots in `apple/build/snapshots/`: `annotate-import-sheet-slides{,-error}-{light,dark}`, `save-pdf-sheet{,-first-error}-{light,dark}`, `save-pdf-inbox{,-narrow}-{light,dark}`, `folder-pdfs-{list,phone}-{light,dark}`, `folder-pdfs-only-light`, `markup-editor-page-{1,2}-{light,dark}` beside `markup-editor-compare-{light,dark}`.
- **Not exercised:** a real Apple Pencil on a dark page; a real private deck or a deck behind a Google Workspace domain policy (only public decks and stubbed 401/403/404/sign-in responses); iCloud sync of saved PDFs; pipe tables and pictures on the editor page (tables keep the editor's delegate; pictures draw their placeholder space without the image, no library folder is passed); the Duo inner-display palette overlap itself.
- **Merged and bumped (Fable, 2026-11-10):** re-ran the touched Mac suites unsigned (93 tests, 0 failures), looked at the dark page, compare, save sheet and import sheet snapshots, merged as 395b1dd, build 127 (4d76f72). Signed Release builds for iOS and macOS succeed with 0 warnings in the release worktree. NOT installed: the Duo showed "unavailable" to `devicectl` (unplugged); the Mac install was not requested. Install 127 on the Duo before using Mark Up there.

## 2026-11-11 — builds 127/128 installed; Mark Up text no longer enlarged
- Build 127 installed on the Duo (devicectl, reports 127, launched) and the Mac (126 backed up, signature verified, running, library 0 dataless).
- Eddie: "why does the font get bigger when im marking it up". Cause: the 468 pt editor page was shown up to `markupPageDisplayMax` (640 pt) wide, a 1.37× enlargement on the unfolded Duo. Fix: an editor page is shown at its own stored width (`MarkupPageStyle.width`), never enlarged; older Letter copies keep the 640 cap. Mark Up phone UI test passes on the iPhone 17 Pro Max simulator. Build 128.
- Eddie (2026-11-11): "when i draw and my hand is resting on the screen it scrolls" and "i want to write on the margins and what not but it gets cut off". Build 129: `PalmScrollGuard` (no page scroll while the Pencil is down/hovering, 0.7 s after, or under a palm-sized touch) and a page made as wide as the screen it is made on (≤ 700 pt, editor column, ≥ 96 pt margins). Markup suites pass unsigned (70 tests). Untested with a real Pencil.
- Eddie then asked "is there another solution than converting it to a pdf" and chose the overlay ("go!"): Mark Up on a note becomes a Pencil layer over the live editor. Plan in the next section.

## 2026-11-11 — Mark Up on a note becomes a Pencil layer over the live editor (no PDF)
Eddie: "is there another solution than converting it to a pdf" → "go!". Every complaint (white page, raw Markdown, bigger font, cut-off margins) came from turning the note into a separate fixed page.
Decisions (Fable): iPhone/iPad only; the editor stays as it is, read-only while marking up, with a Pencil canvas over its whole content (margins included); ink is stored on the markup package anchored to paragraphs so it follows the text when the Duo folds; Revise with Claude sends pictures of the note with the ink made at that moment (¶ labels drawn only in those pictures, never on screen); Highlights read the text under highlighter strokes straight from the editor's layout; imported PDFs, decks, old note copies and the Mac's Print for Markup keep the PDF annotator.
- [x] Overlay canvas on the editor (read-only mode, tool picker, palm guard, top bar actions)
- [x] Paragraph-anchored ink storage on the package (backward compatible; older builds and the Mac must cope)
- [x] Revise with Claude / review / Accept from the overlay (pictures with labels made on demand)
- [x] Highlights from the overlay; Save for Later, Share, Save PDF to…
- [x] Reflow (fold, rotation, text size) keeps ink on its paragraphs; tests, snapshots, UI tests, gates, DESIGN.md

Review (Opus, branch `feat/markup-overlay`):
- Mode: `Editor/MarkupOverlayCanvas.swift` puts one viewport-sized `PKCanvasView` inside the note's own `EditorTextView` (pinned to the viewport, its content offset = the text view's), so ink scrolls with the text and reaches both margins and below the last line; the text view goes read-only and unselectable, its own taps and context menus pause, `PalmGuardRecognizer` sits on it, the canvas keeps its own undo. A new view (the Duo's shell swap) gets the canvas on the next turn (inside SwiftUI's update the move made SwiftUI drop a view: `textView` went nil in the hosted fold test).
- Storage: `MarkupPackage.kind = .overlay` + optional versioned `overlay` (`Model/MarkupOverlay.swift`): ink groups anchored to a paragraph character (on the words) or column edge (margins); re-placed whenever width, insets or laid-out height change; reopened after edits by paragraph words, else the nearest paragraph left (stored tops). Builds 126–129 and older Macs fail to decode `kind: overlay` and skip the package whole (tested with their package shape).
- Claude: `MarkupOverlayRender.pictures` (editor TextKit stack at the anchored width, light, ¶N in the margin, pages cut between paragraphs, 1600 px, only pages with marks) → `page-N.png` on the package → the existing streaming review. Share / Save PDF to…: same rendering, no labels, shown appearance; the Mac's inbox draws them (and Apply with Claude's pictures) from stored data.
- Highlights: `OverlayHighlightExtractor` reads characters under marker strokes from the editor's layout manager, hidden Markdown left out, paragraph recorded; replace-on-save like documents.
- Measured (iPhone 17 Pro Max Simulator, 14,534-word note, 69,280 pt tall, 308 strokes): scroll step 0.67 ms mean without the canvas, 0.58–0.88 ms with it; entering 91–173 ms (styles + lays out the whole note once); anchoring all ink 32–60 ms; save 53–84 ms; 99 marked pages of pictures 3.2 s (unmarked pages are no longer drawn).
- Found on the iPhone Duo Simulator and fixed: ink reopened from the inbox was drawn ~27 pt below its words although every frame and offset agreed (PencilKit kept tiles from the sheet's closing transition); the canvas now draws its ink again 0.4 s after any re-placement or move on screen (`scheduleRedraw`), covered by `testReopenedInkSitsOnItsWordsUnderTheInboxBanner`.
- Crash found and fixed by the UI test: `markup.overlay?.savingPDF = try saveMarkUp()` was an overlapping access (Swift exclusivity abort).
- Not verified: a real Apple Pencil (palm guard, pencil-only switch), the Duo's inner display on hardware, iCloud sync of an overlay package between devices.
- Follow-up (coordinator: the unfolded Duo showed sidebar and list over the note): at regular width the mode now shows the note alone (`columnVisibility` reads `.detailOnly` and ignores writes while marking up; ⌃⌘S and the swipe do nothing), so both margins are writable; the drawer setting is untouched and the columns return as they were. Reopened ink stays hidden until the layout settles (no visible jump when the columns collapse). The split's own sidebar button no longer appears on a detail shown alone (`.toolbar(removing: .sidebarToggle)` moved to the sidebar column, where SwiftUI reads it). "Mark Up" shows centred in the split's bar.

- **Merged (Fable, 2026-11-11):** reviewed the screenshots (folded dark, unfolded note-alone, Claude's light picture), sent back the sidebar-over-the-note bug on unfold (fixed in 07cdaba), re-ran the markup suites unsigned (86 tests, 0 failures), merged as 700359e, build 130. Builds 129 and older skip overlay packages entirely, so every device should move to 130.
- Build 130 installed 2026-11-11: Duo (devicectl, reports 130, launched) and Mac (127 backed up to `~/Applications/EC Pad Backups.noindex/`, signature verified, running, library 0 dataless).

## 2026-11-11 — Duo landscape: no way to hide the sidebar; why margin notes don't appear
Eddie: "how do i hide the sidebar in landscape mode on the duo after ive expanded it" and "why dont claude margin notes appear". Branch `fix/duo-landscape-sidebar` (worktree `~/Code/.worktrees/ec-pad-duo-sidebar`, build folders `build-*.noindex`).
- [x] Reproduce at 951 × 669 / 669 × 951 (hosted) and on the iPad Pro 11 Simulator in both orientations
- [x] One labeled sidebar button in the same place open or closed; Show brings the sidebar back; swipe and tap-on-note hide
- [x] Hosted tests (Duo + iPad sims), iPad UI test (landscape/portrait, three and two columns), DESIGN.md
- [x] Margin notes on the Duo: cause and options (no code)

Review:
- **Cause:** SwiftUI's `NavigationSplitView` maps `.all` to `UISplitViewController.preferredDisplayMode = .oneBesideSecondary` (measured on iOS 27.2, every width, every split style; `.doubleColumn` the same). Only the first layout tiles all three columns; after any hide, Show brought back the list and the note only, and the sidebar column, which holds the only Hide Sidebar button, stayed off screen, while the note's bar showed none (`sidebarVisible` was true). Before 07cdaba the system's own toggle (display-mode button) sat on the list column in that state and was the way out; 07cdaba's `.toolbar(removing: .sidebarToggle)` on the sidebar column set it to `.never`, so the list + note state became a dead end on the Duo and on the iPad alike (iPad Pro 11 Simulator, landscape: Hide, then Show, then no sidebar button anywhere; portrait: none from launch).
- **Fix:** `Views/SplitColumns.swift`: `SplitColumnsBridge` sets the split's behavior and display mode while the drawer is open (sidebar + list beside the note while it keeps 360 pt, `Theme.splitColumnsFitBeside`, else over it), keeps the system toggle away, and closes the drawer on a tap on the dimmed note (UIKit's dimming view doesn't dismiss a preferred overlay mode). `SidebarButton` uses `.topBarLeading` in both columns (`.navigation` in the detail landed among the trailing items, at x≈870 on an iPad). SwiftUI's binding still owns open/closed, Focus and Mark Up.
- **Verified:** xcodegen; macOS and iOS Simulator builds 0 warnings. Hosted `ECPadPhoneTests` 21/21 on the iPhone Duo and on the iPhone 17 Pro Max (new `SplitSidebarButtonTests`: 951 × 669 and 669 × 951, three and two columns, Mark Up). iPad Pro 11 Simulator: `SplitSidebarUITests` 4/4 (landscape + portrait, three columns and sidebar | note), `SplitSidebarButtonTests` 5/5, the Mark Up UI tests pass (`testMarkUpDrawsOnTheNoteAndCancels`, `testTheToolPickerNeverHidesMarkUpsActions`). Whole phone scheme on the 17 Pro Max: only the known `testTheFloatingMicOpensTheRecordingScreen` failed apart from the new split UI test, which has been fixed and passes since (a Max iPhone in landscape is regular width too, so the split shows there).
- **Pre-existing, not from this branch:** `PhoneMarkupOverlayTests.testInkStaysOnItsWordsWhenTheDuoFoldsAndUnfolds` also fails on main on the iPad Pro 11 Simulator (it passes on the Duo and on an iPad Air). On a Max iPhone in landscape (440 pt tall) the floating sidebar has no room for the Projects | Folders switcher.
- **Gates:** xcodegen; clean macOS and iOS Simulator builds, 0 warnings. Mac unit suite unsigned: 1489 tests, 0 failures. Hosted `ECPadPhoneTests` on the iPhone Duo Simulator 29/29; `PhoneMarginNotesTests` 8/8 on the iPhone 17 Pro Max. `MarginNotesUITests` 2/2 on the iPad Pro 11. Whole phone scheme on the 17 Pro Max: 53 run, 7 failed, 7 skipped; another session's `xcodebuild` (worktree `build-epub.noindex`) was running the same scheme on the same Simulator at the same time (its `PhoneBookUITests` even appear in this result), and 4 of the failures were "crashed with signal kill"; the 5 runnable failures pass alone (5/5), the other is the known `testTheFloatingMicOpensTheRecordingScreen`. Re-run the whole scheme once the Simulator is free.
- **Not verified:** real Duo hardware, and the inner display in landscape (the fold can't be scripted; the hosted 951 × 669 window keeps the outer display's 84 pt right inset, so there the sidebar and list slide over the note, as a real 84 pt bar would make them do).
- **Margin notes:** iOS has neither the margin boxes (`MarginOverlay` and `marginColumn` are Mac only) nor generation (`MarginNotesController` open/save/sweep are Mac only) and the cache is device-side (Application Support), so the Claude sheet's Margin Notes list is always empty on the Duo regardless of width. Options are in the hand-off; nothing built.
- Build 131 (2026-11-11): merged `fix/duo-landscape-sidebar` (01e8c88). Signed iOS Release builds with 0 warnings; NOT installed, the Duo was "unavailable" to devicectl. Margin notes on iOS: not built (Mac only today); options A/B/C in the entry above await Eddie's choice.

## 2026-11-12 — Margin notes on iPad and the unfolded Duo (Eddie chose option C)
Eddie picked "C": the Mac's margin column on iOS, where the note pane is wide enough (≥ `marginPaneSqueezed`: unfolded Duo in landscape with the sidebar hidden, iPad). The phone generates and caches its own notes (storage stays on the device; no move into the library).
Branch `feat/ios-margin-notes` (worktree `~/Code/.worktrees/ec-pad-margins`, build folders `build-*.noindex`).
- [x] Shared core: the margin column's geometry and each note's first line, one code path for Mac and iOS (Mac unchanged, its tests green)
- [x] Generation and reading on iOS (lift the Mac-only gates in `MarginNotesController`; on iOS a request only while the column can show or the Claude sheet's Margin Notes list is open; Library AI switch + key in Settings › Claude on iOS)
- [x] Show / Hide Margin Notes on iOS (note "…" menu, ⌃⌘M on a hardware keyboard)
- [x] `MarginOverlay` for UIKit with the Mac's column math (column + margin centred together, x only), tap instead of hover (Reply, Hide, ≥ 44 pt, VoiceOver), live across the width threshold
- [x] Hidden in Mark Up (the text column stays put) and Focus; hosted tests (Duo sizes), iPad UI test + screenshots, Mac snapshot to compare, gates, DESIGN.md

Review (Opus, branch `feat/ios-margin-notes`):
- **Requests on iOS:** `MarginNotesController` open/save/schedule/sweep are no longer Mac only; same rules (Library AI on, unlocked, key, paragraphs ≥ 12 words, note not Claude-written), 3 s debounce after open or save, fingerprint cache in the device's Application Support (unchanged location). iOS asks only while `AppModel.marginNotesWanted`: the column can show now (setting on, Library AI on, not Focus, the note's pane ≥ `marginPaneSqueezed`) or the Claude sheet is open on Margin Notes; `wantedChanged` asks once they become visible and never restarts a request waiting or in flight. No sweep on iOS (analysis runs on the Mac). Settings › Claude on iOS lacked Library AI's switch: added ("Enable for this library", footnote says what it does there).
- **Column:** `MarginOverlay.swift` iOS branch (`MarginOverlayView`, `MarginBoxControl`) placed with the shared `MarginLayout.column` + `marginNoteLines`; `EditorTextView.marginColumn` moves only the inset's x (left = `editorColumnLeft`, right = 2·side − left). Measured: hosted 951 × 669 on the iPhone 17 Pro Max sim, pane 951 pt; on the Duo sim the window keeps an 84 pt right inset, pane 867 pt; both ≥ 732, boxes show. Sidebar beside the note (sidebar | note) leaves 721 / 647 pt: hidden, column centred, caret, top line and keyboard kept. Three columns at that width slide over the note by `splitColumnsFitBeside` (pane unchanged), so the column would stay under them (not tested). iPad Pro 11 landscape, note alone: 1210 pt, matches the Mac offscreen render at 1210 pt to the point.
- **Touch:** tap = full opacity + Reply / Hide (44 pt), tap elsewhere rests (`MarginRestTap`), a tap on a box never moves the caret or brings the keyboard (UI test); VoiceOver one button with Reply / Hide Comment actions, its parts once up (found by the UI test). Reply opens the conversation in the Claude sheet (no cards in the iOS margin); an unsent one goes when the sheet closes.
- **Mark Up / Focus:** Mark Up keeps the text column exactly where it was (inset and first-line x unchanged, tested) and the boxes stop drawing; ending it brings them back. Focus centres the column and hides them, as on the Mac.
- **Toggle:** first item of the note's "…" (only with Library AI on; 9 items) and ⌃⌘M (no longer Mac only).
- **Tests:** hosted `PhoneMarginNotesTests` 8 (Duo sizes, stub transport); `MarginNotesUITests` (iPad Pro 11, light + dark, `-ecpad.marginTestNotes YES` answers on the device); Mac `MarginLayoutTests` column-fits check at every line width, `MarginNotesControllerTests` wanted gate, `margins-ipad-width-{light,dark}` snapshot.
- **Gates:** xcodegen; clean macOS and iOS Simulator builds, 0 warnings. Mac unit suite unsigned: 1489 tests, 0 failures. Hosted `ECPadPhoneTests` on the iPhone Duo Simulator 29/29; `PhoneMarginNotesTests` 8/8 on the iPhone 17 Pro Max. `MarginNotesUITests` 2/2 on the iPad Pro 11. Whole phone scheme on the 17 Pro Max: 53 run, 7 failed, 7 skipped; another session's `xcodebuild` (worktree `build-epub.noindex`) was running the same scheme on the same Simulator at the same time (its `PhoneBookUITests` even appear in this result), and 4 of the failures were "crashed with signal kill"; the 5 runnable failures pass alone (5/5), the other is the known `testTheFloatingMicOpensTheRecordingScreen`. Re-run the whole scheme once the Simulator is free.
- **Not verified:** real Duo hardware and its real inner-landscape safe areas; a real Claude request from iOS (stubbed everywhere); a Max iPhone in landscape with the note alone may also reach 732 pt (width rule only, no device check).


### Build 132 (2026-11-12): margin notes on iPad and the unfolded Duo, merged

- Fable's check: iPad screenshots (light, dark, tapped) reviewed; Mac margin suites 27/27 on the unsigned host; whole phone scheme on the iPhone 18 Pro Max simulator (the 17 Pro Max was in use by another session).
- Phone scheme result there: UI tests 27 run, 1 failure (the known floating-mic test). Hosted tests 29 run, 2 tests failing: `SplitSidebarButtonTests.testLandscapeThreeColumnsHideAndShowAgain` fails on main too on that simulator (passes on the Duo simulator), and `testLandscapeSidebarAndNoteHideAndShowAgain` failed in the full run but passes when the class runs alone, on the branch and on main.
- Turning on "Enable for this library" on iOS starts no analysis and no Reading requests (both stay Mac-only); only margin notes for the open note.
- Not verified: real Duo, a real Claude request from iOS, finger taps on hardware.

## 2026-11-11 — Read EPUB books with Apple Pencil highlights and margin notes (iPhone Duo first)
Owner (via Fable): an e-reader inside EC Pad for DRM-free EPUB: read, highlight with Apple Pencil, write in the margins, keep it all in EC Pad. Kindle (DRM) is a separate app: a DRM-protected EPUB is refused with "This book is copy-protected and can't be opened."
Branch `feat/epub-reader`, worktree `~/Code/.worktrees/ec-pad-epub`, build folder `build-epub.noindex`. Land in order, each step green and committed:
- [x] a1. Zip reader (in repo, Compression's raw DEFLATE, CRC-checked, `../` and absolute entries refused, size caps) + EPUB 2/3 parser (container.xml, OPF metadata/manifest/spine, nav or NCX contents, cover, percent-encoded paths; DRM via `encryption.xml`/`rights.xml`, font obfuscation ignored). Pure; fixtures built in tests (EPUB 2 + NCX, EPUB 3 + nav, no cover, spaces/percent paths, DRM, corrupt zip, traversal).
- [x] a2. Books in the library: `.epub` files (and unzipped `.epub` folders) in a folder are listed after its notes under "Books" as cards (cover, title, author, progress), never notes (not counted, searched or read by Library AI). Imported books (Import to Annotate…, Open In / Share) go to a top-level `Books/` folder, so they sync with the library. `org.idpf.epub-container` document type.
- [x] a3. Reader: WKWebView, one spine item at a time paged with CSS columns, content scripts off, no network (a custom scheme serves only the unzipped copy; CSP), Helvetica Neue (the writer's font), monochrome, Dark Mode, text size, contents, progress, page turns by edge tap / swipe / keys. Position per book per library (spine + text offset + quote, never a page number) in `.ecpad/books/<id>.json`; survives reflow (fold, rotation, text size).
- [x] b. Highlights: Pencil strokes over the text select the characters under them (`caretRangeFromPoint` + char rects), finger/Mac selection → Highlight; stored anchored to text (spine, offsets, quote, context), rendered with CSS highlights that reflow; mirrored to `.ecpad/highlights/book-<id>.json` so the Highlights page lists them (title, chapter) and opens the book there; remove/undo.
- [x] c. Margin notes: a writing margin beside the text at regular width (toggle at compact width), Pencil ink grouped and anchored to the line beside it (PencilInputPolicy on iPhone), typed notes too (Mac); re-placed after reflow.
- [x] d. Create Note from Highlights: `# Title`, author, quotes with chapter and date, typed notes, handwritten notes as `<stem>-image-<timestamp>.png`; append-only and idempotent on repeat.
- [x] Gates: xcodegen, macOS + iOS Simulator builds with 0 warnings, unsigned Mac tests, ECPadPhoneUITests (iPhone 17 Pro Max + Duo), offscreen snapshots at 466×678 / 669×951 / 951×669 light + dark; DESIGN.md; Review.

### Review (branch `feat/epub-reader`, Opus; not merged, no build bump)
- Landed a–d: parser f7f21d2; books, reader, place, highlights 762cda0; reader fixes 819ac83; margin notes 6c8a5ca; Create Note from Highlights 63d456b; touch turns + per-marking highlight ids f2ff903; slow/lost page recovery + compact bar fadaf01.
- Storage: books are ordinary library files (`*.epub` or unzipped `*.epub` folders anywhere outside Projects; imports go to `Books/`), listed as `LibrarySnapshot.folderBooks`, never notes. Unpacked copies: this device's `Caches/Books/<book id>/<stamp>/` (never synced). Reading state: `<library>/.ecpad/books/<book id>.json` (`BookState` schema 1: place as spine + first character + quote, progress, highlights and margin notes as `BookTextAnchor`s, removed ids, the note it made; decoding tolerates any missing key). Highlights page: `.ecpad/highlights/book-<book id>.json`, an ordinary `HighlightFile` whose `Highlight`s gained optional `bookID`/`bookPath`/`chapter`/`bookAnchor` (synthesized decoder ignores unknown keys, so builds ≤ 130 decode it and list a book's passage as a PDF they can't find; tested with a struct of build 130's keys). Removing there (any build) is taken back into the book on its next save.
- Verified: xcodegen; macOS and iOS Simulator builds, 0 compiler warnings; full unsigned Mac suite 1525 tests, 0 failures (new: EPUBTests 19, BookAnchorTests 9, BookReaderTests 6 on a real WKWebView, BookMarginTests 3, BookNoteExportTests 2); ECPadPhoneUITests on iPhone 17 Pro Max (9E7FB995, the old 43FBC0B5 id no longer exists): hosted 19/19 (new PhoneBookReaderTests 3), UI 22 run, 5 skipped, 1 failure = the known floating-mic test; iPhone Duo Simulator: PhoneBookReaderTests 3/3 and PhoneBookUITests pass (the first cold run lost two tests to SIGTERM and a hung first script call, which led to fadaf01).
- Snapshots (`apple/build/snapshots/`): `book-reader-{outer,inner,inner-landscape}-{light,dark}`, `book-reader-outer-margin-light`, `book-reader-highlight-outer-light`, `book-reader-margin-ink-inner{,-landscape}-light`; Simulator walks under `ECPAD_SHOTS` (`book-01…06`).
- Not verified: a real Apple Pencil (the Pencil-only hit test of `BookInkOverlay`, the margin's pencil-only switch, palm rejection; the Simulator uses a finger stand-in `-ecpad.bookTestFingerInk`), the real Duo's fold (the hosted tests resize windows and change traits), stroke-to-word accuracy on real books with complex CSS, ruby, vertical or right-to-left text, fixed-layout EPUBs (laid out as reflowable), very large chapters (the script walks text nodes, untimed), the iOS edit menu's Highlight/Add Note items (`buildMenu`), the Mac reader beyond builds and WebKit unit tests (no Mac UI test), Open In from Files, iCloud sync of `.ecpad/books`.

## 2026-11-12 — Automatically save highlights as Markdown
Owner: "How can I save highlights from notes. Ideally when I highlight with Apple Pencil it saves it to a folder." Decided (Fable, not reopened): one note per source in a top-level `Highlights/` folder, written automatically when this device persists a highlight; a new synced record of what was written plus an exact-block check; removals only while the block is byte-identical; Save All on the Highlights page for existing highlights; a Settings toggle, on by default; highlights notes stay out of every AI consumer. Outside the guarantee: two devices both offline writing the same highlight before syncing.
Branch `feat/epub-reader`, worktree `~/Code/.worktrees/ec-pad-epub`, build folder `build-epub.noindex`.
- [x] Check the earlier investigation's leads against the code (`HighlightStore.write` sink, `LibraryStore.updateFile`, `BooksAppModel.appendToNote`, `remapConnection` / `NoteConnections.relocation`, `NoteProvenance` and its consumers); fold what holds into this plan and DESIGN.md, delete the report.
- [x] Pure, tested `HighlightNotes`: block (BookNoteExport's look; ¶ / p. / chapter), heading, append plan (consumed ids, exact stand-alone blocks by UTF-8 bytes), removal range, slug placement (`-2`, adopt by heading), `HighlightNoteRecord` (+ remap).
- [x] One sink: `HighlightStore.write` returns `HighlightWrite` (before/after); both controllers report it (`onWritten`, `onHighlightsWritten`).
- [x] App side: append through the note path (editor undo step + save, else coordinated `updateFile` + own write + history), note first then record, removals, moves (app: `remapConnection`; outside: `reconcileHighlightNotes` by name + heading), retries with a limit and counted logs.
- [x] Books: the note in `Highlights/` is the book's note; Create Note from Highlights writes typed notes and handwriting into it (union of `BookState.note.exported` and the record, both updated); an earlier Unfiled note keeps being used.
- [x] Settings › Writing › Highlights toggle; Highlights page “…” › Save All to Highlights Folder (+ notice).
- [x] Privacy: `isExcludedFromAI` / `aiExcludedPaths` (Claude's ledger ∪ `Highlights/` ∪ record ∪ book notes) at every consumer; the dating export's strict set (`neverExported`) wins over automatic sources; the Claude tab says why without Mark as Mine.
- [x] Tests: `HighlightNoteExportTests` (16), `HighlightPrivacyTests` (3), `PhoneHighlightNotesTests` (2, hosted); gates; DESIGN.md; Highlights.swift comment; lessons.

### Review (Opus, branch `feat/epub-reader`; not merged, no build bump)
- Built as planned; see DESIGN.md › Highlights folder for the whole contract. A written note looks like `# Highlights: Garden notes` / blank / `> The garden needs water before noon.` / `>` / `> — ¶2 · Nov 12, 2026`, a blank line between entries; a book's adds `*Ada Lane*` under the heading and ends quotes with `— Chapter 1 · date`.
- Investigation leads: all held except two. `BooksAppModel.appendToNote` had no history for closed notes and wrote through the editor even when it could refuse (read-only during Mark Up, no text view on a phone stack); replaced by `editHighlightNote` (refusal checked, closed notes get history and an immediate snapshot update via `noteWrittenOutsideEditor`). `NoteConnections.relocation` matches by file name only, which could have followed a deleted highlights note into an unrelated note of the same name: it is followed only when the candidate's first line is still the heading.
- Found while testing: Create Note from Highlights wrote the handwriting picture before the new `Highlights/` folder existed (NSFileCoordinator surfaced it as a CancellationError); the folder is made first.
- Consumers left as they were, deliberately: explicit actions on the open note (Ask/Analyze/Revise with Claude, Personal OS capture of a selection) and the project hand-offs (Export for Claude…, Open in Claude Code) still include a highlights note the owner chooses; they include Claude-written notes too.
- Verified: xcodegen; clean macOS and iOS Simulator builds, 0 compiler warnings; full unsigned Mac suite 1544 tests, 0 failures (an earlier run had one FSEvents timing failure in `OwnWriteTests`, which passed alone and in the final full run); ECPadPhoneUITests on iPhone 17 Pro Max (9E7FB995): hosted 21/21 (new `PhoneHighlightNotesTests` 2), UI 22 run, 5 skipped, 1 failure = the known floating-mic test; `PhoneHighlightNotesTests` 2/2 on the iPhone Duo (136A66CB). A first phone run lost six tests to "signal kill" while another worktree's run used the same Simulator (lessons). Mutation check: disabling the exact-block test fails 4 export tests.
- Follow-up (coordinator: a stale book state could delete a saved quote for good): removals are now tombstones only (`HighlightFile.removed`, `BookState.removed`), never "missing from this write". The reader tombstones what it used to drop silently: passages joined into a larger highlight and highlights Undo takes away (`BookReader.undone`). `BookStore.mirror` merges and drops only tombstoned passages, so a stale device no longer empties the Highlights page either. Documents and live-editor Mark Up had the same hole (`replacing: true` saves drop what the saving copy's ink lacks): the same rule applies there, so erasing a highlighter stroke no longer takes its quote out of the note (Remove Highlight does). Tests: `testAStaleBookStateNeverRemovesAQuoteAndAnExplicitRemovalDoes`, `testUndoRemovesWhatItTakesAway`, `testADocumentSavedWithoutAPassageKeepsItsQuoteUntilRemoveHighlight`; `BookReaderTests` now expects the joined passage among the removed. Verified: clean macOS and iOS Simulator builds, 0 warnings; full unsigned Mac suite 1547 tests, 0 failures; hosted `PhoneHighlightNotesTests` 2/2 and `PhoneBookReaderTests` 3/3 on 9E7FB995 (Simulator free when run).
- Not verified: a real Apple Pencil; iCloud sync of the record between real devices (the "second device" tests share one folder with fresh in-memory state); a dataless record or note (retries are unit-untested; the path is the same `SharedLibraryFile`/`notePresence` checks the app already uses); the Mac UI of the new menu and toggle (built, not driven).

### Build 133 (2026-11-12): EPUB books and the Highlights folder, merged

- Eddie: "merge it". `feat/epub-reader` (11 commits) merged onto build 132 as 74ee122. Three conflicts: `tasks/todo.md` (both sides kept), `DESIGN.md` (main's Claude's voice line with the iOS margin notes, the branch's Projects line with the highlights exclusion), `AppModel.swift` (main's iOS margin hooks kept; `margins.excluded` and `reading.excluded` use `isExcludedFromAI`, so margin requests on iOS skip highlights notes too).
- Fable's check on the merged tree: xcodegen; full unsigned Mac suite 1550 tests, 0 failures; hosted `ECPadPhoneTests` on the iPhone Duo Simulator 34/34; 0 compiler warnings in both logs. UI tests and snapshots not re-run on the merge.
- NOT installed: build 133 is on no device (Eddie asked for the merge; the install waits for his go). Not pushed. Staged: signed iOS Release 133 in the release worktree at 45deac4 (`apple/build-release-ios`, `CFBundleVersion` 133, signature verified, 0 compiler warnings); it replaces the iOS Release 132 staged there earlier today, which was never installed. The Duo is available to devicectl and reports 130; the Mac is on 130 too, and until it moves to 133 its Library AI reads notes in `Highlights/` like any other note (the exclusion ships in 133).
- Not verified: a real Apple Pencil, the real fold, iCloud sync of `.ecpad/books` and `.ecpad/highlight-notes.json` between devices, the Mac reader UI. The book reader's writing margin and Claude's margin column (build 132) were built in separate branches and have not been seen side by side on hardware.

### Build 133 installed (2026-11-12)

- Eddie: "build it on both". Duo: devicectl install, `device info apps` shows 1.0 (133), launched. Mac: staged `apple/build.noindex/releases/1.0-133`, build 130 backed up to `~/Applications/EC Pad Backups.noindex/`, rsync in place, signature verified, reopened; dataless count 0 before and for 3 minutes after.

## 2026-11-12 — Import a Google Doc from its link (Eddie: "link to this document and then it imports it into my notes so i can see it on my pad and edit it")

Default chosen: a one-way import. The Doc becomes an ordinary EC Pad note (Markdown), edited here; nothing is written back to Google. Link-shared Docs only, like Slides (no Google sign-in).

- [x] `GoogleDocs` beside `GoogleSlides`: recognise document links (`/document/d/<ID>/…`, with `?tab=` and `/edit`), export URL `https://docs.google.com/document/d/<ID>/export?format=md`, clear errors for a private Doc (sign-in page or 401/403/404).
- [x] The same "Link" field as Notion and Slides takes a Doc link on Mac and iOS; the note lands where the field's other imports land, titled from the Doc, and opens.
- [x] Clean the exported Markdown to EC Pad's conventions (title heading, no escaped punctuation noise, images dropped or kept as links); tests with canned exports, no network.

Review (branch `feat/google-docs-import`):
- `Model/GoogleDocs.swift` shares the link and Content-Disposition parsing that Slides already had, which is now `GoogleSlides.fileID(_:product:)`, `isFileID` and `fileName(contentDisposition:)`. `format=md` is Drive's documented `text/markdown` export. Checked once against Google's public Docs API sample Doc: a 307, then `text/x-markdown` with `filename*=….md`. A made-up id answered 404 HTML.
- In Import to Annotate's Link field, a Doc link becomes a note in Unfiled ending “From Google Docs: [Title](…/edit)”. It opens to read and edit, not Mark Up. The title is the opening heading, else the Doc's name, else “Google Doc”. Base64 images become `*Image*` / `*Image: alt*`, following the Notion-hosted image precedent, with none of the data kept. Escapes that change nothing are dropped. `* _ [ ] | <` and structural escapes at the start of a line stay.
- The field exists only on iPhone and iPad; the Mac has no Import to Annotate sheet. A note imported on the iPad reaches the Mac through the iCloud library.
- Gates: xcodegen; macOS and iOS Simulator builds with 0 warnings. `GoogleDocsTests` (9), `GoogleSlidesTests` and `NotionImportFlowTests` are green, and so is the full unsigned Mac suite (1559 tests, 0 failures).
- Not verified: what the export does with tabs, comments and suggestions. It has no tab parameter.

### Build 134 (2026-11-12): Google Docs link import, merged

- Fable's check: read `GoogleDocs.swift`; Docs + Slides + Notion import tests 17/17 on the unsigned host (the worker's full Mac suite: 1559, 0 failures).
- The Link field is iOS only (the Mac has no Import to Annotate sheet); a Doc imported on the Duo reaches the Mac through iCloud. Not verified: Eddie's own Doc, a private Doc's real response, multi-tab Docs, comments and suggestions.
- Installed on the Duo (devicectl, 1.0 (134)); the launch was refused because the Duo was locked. Mac stays on 133 (the Link field is iOS only).

## 2026-11-12 — Import a link on the Mac (Eddie: "I want to also be able to drop a Google Docs link and it makes a note that I can go annotate", then "Open it on my Mac")
Read as: build 134's link import exists only in the iPhone/iPad sheet; make it reachable on the Mac, where a Doc's link usually is. The note syncs to the Duo and iPad for Mark Up. Nothing is written back to Google.
Branch `feat/mac-link-import`, worktree `~/Code/.worktrees/ec-pad-mac-link`, build folder `build-maclink.noindex`. In flight from the EPUB session (Claude-Session …013mmz88Sz2N2vHWfDvyPZqb); other sessions: please don't build the same thing.
- [x] File › Import from Link… on the Mac: one sheet, one field, the shared `AnnotateImport` code and its errors; the note lands where the iOS import puts it and opens.
- [x] A Google Docs or Notion link dragged from a browser onto the note list or the sidebar imports the same way. A drop on a project keeps today's behaviour; text dropped or pasted into the editor is never taken.
- [x] Slides links on the Mac: decided and said in the sheet (the PDF flow is iOS only).
- [x] Tests without network; gates; DESIGN.md; review.

Review (Opus, branch `feat/mac-link-import`; not merged, no build bump):
- Built: File › Import from Link… (⌃⌘L, after Save; `Views/LinkImportSheet.swift`): title, one field focused on open, Cancel (Esc) and Import (Return, off while empty or downloading); “Downloading the Doc…” / “Reading the Notion page…” and errors under the field in the iOS sheet's words; success closes it onto the new note. A Google Docs or Notion link dragged from a browser onto the sidebar imports to Unfiled, onto a folder row into that folder (the row highlights), onto the note list into the folder it shows (else Unfiled; “Import to <folder>” over the list, the project drop treatment). One path: `AppModel.importLink(_:into:)` → `importGoogleDoc` / `importNotionPage`, which gained `into group:` (default Unfiled, so iOS is unchanged) and a cancellation check before the note is written.
- Decisions: Slides on the Mac says “Slides decks import on iPhone and iPad.” (sheet and drop). Found while deciding: a deck's import is a document package in the library's `.ecpad/markup` (`MarkupStore.importPDF`), listed in any device's Markup inbox while “waiting”, and `importGoogleSlides` is shared code, so a Mac import would probably reach the iPad's inbox with only a routing change; not built, per the brief, and not checked on a device. The Mac's unsupported-link line is “Paste a link to a Google Doc or a Notion page.” (the iOS line mentions Slides and choosing a PDF). A Notion page imported on the Mac just opens (no Mark Up copy into the Mac's inbox). A failed drop uses the app's usual alert (`report`, “Couldn't Import Link”); while a drop downloads, the sidebar footer says so like the iCloud line; any other dropped link is ignored silently; the same link dropped twice while downloading makes one note. ⌃⌘L was free in `AppShortcut` and its reserved list. Progress wording moved onto `AnnotateImportSheet.Work.progress` (same strings, the iOS sheet reads it).
- Verified: `MacLinkImportTests` 15 (classification, real-pasteboard providers, Docs and Notion imports, private Doc, Slides/other, cancel, folder/note/project drops, list folder, report, dedupe, snapshots); full unsigned Mac suite 1574 tests, 0 failures (main 1559); Mac and iOS Simulator builds 0 Swift warnings; mutation (dropping the whitespace rule in `droppedLink`) failed `testOnlyOneWebLinkCountsAsADroppedLink` and was restored. Snapshots: `apple/build/snapshots/link-import-sheet-{empty,working,error}-{light,dark}.png`, read: nothing clipped, monochrome. Phone gate (`ECPadPhoneTests` on the iPhone Duo Simulator): 33 of 34; `SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain` fails 11 assertions in the full run (twice) and passes alone (5/5 in its class), and the base commit 24bd011c fails it identically in the full run, so it predates this branch (order-dependent; not fixed here).
- Not verified: a real drag from Safari or Chrome (no synthetic input; hosted tests can't build SwiftUI's `DropInfo`), so which pasteboard types each browser sends, how SwiftUI routes a drag between the sidebar's own target and a row's (a link with no plain text over a project row could reach the sidebar and import to Unfiled), and the overlay/row highlight on screen; a real Google or Notion download from the Mac; the sheet in a real window (focus, Return, Esc).

### Build 135 (2026-11-12): link import on the Mac, merged

- `feat/mac-link-import` (4 commits) merged as 74973283, no conflicts. Fable's check: read the diff (`LinkImport.swift`, the drop delegates, the shared import's new target folder) and the six sheet snapshots; on the merged tree xcodegen, full unsigned Mac suite 1574 tests, 0 failures, hosted `ECPadPhoneTests` on the iPhone Duo Simulator 34/34, 0 compiler warnings in both logs.
- Use: File › Import from Link… (⌃⌘L), or drag a Google Docs or Notion link from a browser onto the sidebar (Unfiled), a folder row (that folder) or the note list (the folder it shows). Slides decks stay iPhone and iPad only.
- Not verified: a real drag from Safari or Chrome (which types each browser puts on the drag, the overlay and row highlight on screen, a link that carries a URL but no text dropped on a project row could reach the sidebar's target and import to Unfiled), the sheet in a real window (focus, Return, Esc), a real Google or Notion download from the Mac.
- NOT installed yet: 135 only changes the Mac. The Duo stays on 134 (no iOS behaviour changed). Staged: signed Mac Release 135 from the release worktree at d0ec79bc (`build-release`, `CFBundleVersion` 135, signature verified, 0 compiler warnings), copied to `apple/build.noindex/releases/1.0-135`. The swap into `~/Applications` quits the running app, so it waits for Eddie's go.

### Build 135 installed on the Mac (2026-11-12)

- Eddie: "go". Pre-checks: 111 GB free, staged `1.0-135` signature verified, library 1678 files, 0 dataless. EC Pad quit by Apple event, 133 copied to `~/Applications/EC Pad Backups.noindex/EC Pad-133-20261112-125632.app`, `rsync -a -X --delete` in place, `codesign --verify --deep --strict` clean, reopened (reports 135). Dataless count 0 at every check for 3 minutes after.
- The Duo stays on 134 (135 changes nothing on iOS).
- Seen in the log, not from this build: Granola `HTTP 400 on notes/uuid(36)` and "Meeting import stopped" have repeated since at least 09:14 today, under builds 130 and 133 as well (128 lines in 4 hours). Not looked into here.
- Still to try by hand: File › Import from Link… with a real Doc, and a link dragged from Safari or Chrome.

## 2026-11-12 — Granola backfill retries meetings it can never fetch (Eddie: "why does it always do that", about the HTTP 400 lines in the Mac's log)
Cause (Fable, from the log and the code): after every Granola sync pass `importPendingMeetings` asks `MeetingBackfill.due` for the first 5 project meetings that are not yet meeting notes. Ledger ids in the old 36-character form get HTTP 400 from Get Note ("Invalid path parameters"); nothing remembers the failure, so the same 5 are picked on every pass (140 failures in 26 passes over 4 hours today, under builds 130, 133 and 135) and any pending meeting behind them is never reached. The 2026-11-03 fix (`GranolaNoteID.isWellFormed`) covered the folder sync only.
Branch `fix/granola-backfill-unservable`, worktree `~/Code/.worktrees/ec-pad-granola-backfill`, build folder `build-granola.noindex`. In flight from the EPUB session (Claude-Session …013mmz88Sz2N2vHWfDvyPZqb).
- [x] The backfill never picks an id Granola can't serve, so such ids no longer fill its five places.
- [x] No Get Note or transcript request is made for such an id from any path (backfill, Try Again, the picker); its status says plainly that Granola can't serve it, not "Try Again".
- [x] A well-formed id that fails is not retried on every pass.
- [x] Can the folder sync's search match (`resolveFolderEntries`) give these meetings their `not_` id cheaply? Report; build only if small.
- [x] Tests, gates, DESIGN.md, review.

### Review (Opus, branch `fix/granola-backfill-unservable`; not merged, no build bump)
- Diagnosis held against the code: `importPendingMeetings` → `MeetingBackfill.due` (first 5 not-yet-meeting-note ids, oldest project first) → `materializeMeeting` → `performMeetingImport` → `MeetingNoteMaterializer.run` → `MeetingNoteSource.note` → GET `notes/<id>`; nothing remembered the failure, so the same ids came back every pass. One detail: the request is reached only for an entry that is pending or whose note has no `## Summary` (the materializer returns early, with no request, for an imported note that already has one).
- Changed: `MeetingBackfill.due` takes an `isDue` predicate; a refused id takes none of the `limit` places. `GranolaController.isMeetingBackfillDue` = `GranolaNoteID.isWellFormed` and not failed this launch (`failedMeetingImports`, memory only, cleared by a later success; nothing persisted). `MeetingNoteSource(client:)` throws the new `GranolaError.unservableID` before Get Note or transcript, so every path through `performMeetingImport` (backfill, Try Again, picker add, project +, opening) asks nothing; `performMeetingImport` then sets “Granola can't send this older meeting” (`GranolaNoteID.unservableStatus`; no “Try Again”, so the footer offers none) and logs `Meeting import skipped: Granola's API can't serve id uuid(36); no request made.` once per id per launch (`granola-sync`, shape only). After the five, the backfill runs each pending unservable id once per launch outside the limit (`claimUnservableBackfill`, memory only): an imported note that already has `## Summary` is adopted with no request and no status (the materializer's early return, which the first version of this fix skipped), any other gets the status from that catch, the only place that sets it. `openProjectItem` opens such a note as it is (before, a click on it opened nothing) and starts the same no-request run in the background. `pickGranolaMeeting` and `meetingEntry(forNoteID:)` refuse an unlisted unservable id with the same sentence and no request. Notes are never changed.
- Not changed (checked): `GranolaMeetingLinkResolver` still tries a link's own id first (bounded by `MeetingLinkAttempts`, 3 misses), `TranscriptBackfill` (own backoff), `GranolaSync` and `TherapyNotesSync` (ids from Granola's own listings).
- Matching ledger ids to `not_` ids (`resolveFolderEntries`): not built. Search needs a folder id the ledger doesn't keep (only `Granola/<name>` in the path, nothing for `Meetings/`); sessions adopted from the journal (`AppModel`, `TherapySeparation`) carry noon of the day as their date, not created_at, so `matchFolderEntries` falls back to title-only; and upgrading means re-keying the per-device ledger and `.ecpad/meetings.json` for a meeting the Therapy folder sync may already have imported under its `not_` id (a second note). It would need: folder id from `/folders` by name, a title-only match, a check of `SharedMeetingIndex` and the project's handled ids for the `not_` id, then a ledger re-key; a separate task with its own plan.
- Test fixtures: ids `pivot`, `m1`, `not_A`, `not_B` became well-formed `not_` + 14 (they now go through the guard). New `MeetingBackfillUnservableTests` (6): `due` skips 6 unservable ids ahead of 2 servable (and limit 1), the app's pass makes 0 requests for them and reaches both servable ones, a second pass asks nothing; Try Again path / picker / opening make 0 requests and set the status, the old note opens unchanged and then gets the status; a complete old note (with `## Summary`) is adopted by one pass with 0 requests and no status; an incomplete one gets the status with 0 requests, beside two servable imports in the same pass, and is not run again in the launch (statuses cleared, second pass leaves it nil); a servable id answering 500 is asked once over two passes and again at once by `materializeMeeting` (what Try Again calls).
- Verification: `xcodegen generate` ok. Mac unsigned full suite: 1578 tests, 4 failures, all timing (`PerformanceTests` testTextPreferenceChange/testTypingBigNote/testTypingSmallNote, `TypewriterTests` caret position) at load average ~600 from other sessions' builds; `PerformanceTests` + `TypewriterTests` re-run on the branch: 27/27 pass (second of two runs; the first again failed at load ~665); the same classes on the base commit at similar load: 27/27. Mutation (dropped `isDue:` at the caller): 2 of the 4 new tests fail (10 assertions), restored. iOS (iPhone Duo Simulator): build ok, `ECPadPhoneTests` 34 run, 1 failure `SplitSidebarButtonTests.testMarkUpHidesTheColumnsAndEndingItBringsTheSidebarBack`; that class alone 5/5. Zero `.swift:<l>:<c>: warning:` lines in every Mac and iOS build log.
- Follow-up verification (after the coordinator's review: complete old notes must still be adopted): focused Granola/meeting suites 85/85. Mutation (unservable loop disabled): 3 of the 6 new tests fail (9 assertions), restored. Clean Mac build (`Build/Intermediates.noindex` deleted first, 758 compile steps) + full unsigned suite: 1580 tests, 2 tests failing (5 assertions): `OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot` (known FSEvents flake) and `JournalNoteTests.testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster` (a 2 s scan wait at line 187, no Granola); re-run alone: `JournalNoteTests` 17/17 and the `OwnWriteTests` test pass; `PerformanceTests`/`TypewriterTests` passed in this run. Load average 400 to 700 throughout from other sessions. iOS: first run's host was killed before connecting (another session then took the same Simulator; waited for it, never killed it); second run: build ok, 34 tests, 1 failing `PhoneMarkupOverlayTests.testInkStaysOnItsWordsWhenTheDuoFoldsAndUnfolds` (4 assertions, layout at load ~718; passed in the first gate); that class alone 5/5. Zero `.swift:<l>:<c>: warning:` lines in the clean Mac build and the iOS build.
- Not verified: the real Mac (its log, the real ledger) and the iPhone/iPad devices; whether the five ids in the log are pending entries or journal-adopted therapy sessions (the real ledger was not read). A whole-suite Mac or phone pass with zero failures was not achieved under this load; an unservable id whose backfill run ends without an outcome (cancelled, or `SharedMeetingIndex` naming a note still downloading) still counts as tried and waits for the next launch or for the note to be opened.

## 2026-11-12 — A Google Doc added to a project becomes a note (Eddie, with a screenshot of build 135: "re google doc")
What he did: added a Google Docs link to the project "Walden Go Forward" (Add Link… or a drop). What he got: a Link item whose page reads "JavaScript isn't enabled in your browser, so this file can't be opened…" and Open in Browser; twice. Build 135's import only runs from File › Import from Link… and drops on the sidebar or note list; the brief said "a drop on a project keeps today's behaviour", which was the wrong call for how he works.
Branch `feat/project-google-doc`, worktree `~/Code/.worktrees/ec-pad-project-doc`, build folder `build-projdoc.noindex`. In flight from the EPUB session (Claude-Session …013mmz88Sz2N2vHWfDvyPZqb).
- [x] `addWebLink` (project + › Add Link…, the box, iOS too): a Google Docs document link is imported as a note, listed in that project and shown; a Doc that can't be imported stays a link item that says why.
- [x] A link dropped on a project (Mac: row, items, drop zone) goes through the same path.
- [x] A Google Docs link item already in a project: Import as Note in its detail, replacing the link item; never Google's "JavaScript isn't enabled" text as its page.
- [x] Tests without network; gates; DESIGN.md; lessons; review.

### Review (Opus, branch `feat/project-google-doc`; not merged, no build bump)
- Built: `addWebLink` sends a Google Docs document link (also a published `/d/e/` one) to `addGoogleDocLink` (`Model/ProjectGoogleDoc.swift`), which covers the project's + › Add Link…, the box's “Add link” and iPhone/iPad. It downloads through `writeGoogleDocNote` (split out of `importGoogleDoc`, which still opens its note as before), writes the note in `projectNoteFolder` and lists it in one `project.md` write (default section/kind). It then shows the note like a new project note: the project stays the scope, the note is selected, and the iPhone pushes the detail. While the download runs, the status line says “Downloading the Doc…” (`showProjectFileStatus(untilReplaced:)`); when it finishes it says “Added <title>” for 8 s. `projectDocImports` (keyed by project + Doc id) makes one note per Doc while a download is running. If the import fails, the link is listed as `- [docs.google.com/document/d/<id>/edit](<link>)` with the reason as its description line (only `AnnotateImportError.projectDocReasons`: not shared, published, failed, empty, offline). The status line shows the reason too; there is no alert and no summary.
- Import as Note (`LinkPreviewCard`, primary beside Open in Browser): one write lists the note and removes that link item, then the note opens. If it fails, `project.md` is untouched and the reason shows on the card and the status line. While it downloads, the card shows the spinner and “Downloading the Doc…”.
- `GoogleWorkspaceLink` recognises a Docs, Sheets or Slides link by host and path. These links are never fetched: no title lookup or summary in `addWebLink`, `projectPages` skips them (the card, the box and drafts), and the card has no page text. `ProjectItems` drops the “ - Google Docs/Sheets/Slides” title ending. It also hides a Google link's description unless it is a Doc's import reason, so his two existing items lose any summary of Google's notice. Sheets and Slides cards show title, host and Open in Browser only.
- Mac drops: `ProjectDropHandler` takes `.url`. If a drop has no note and no file and `LinkDropProvider` finds exactly one web link, it goes to `addWebLink` on that project (row, items area, drop zone). Notes, Finder files, Option-copy and `dropUpdated` are unchanged.
- Decisions: adding the same Doc again later makes a fresh copy (no dedupe), so re-adding refreshes it. If an exact link item for that address is already listed, it is replaced on success; on failure it is left as is. Sheets and Slides keep the host/path label because their page title is no longer fetched. Hand-written descriptions on Google link items are hidden in the app but stay in `project.md`. Project link drops are Mac only, as the folder drops are. `.failed(…)` errors go to the status line only, because they can't be recognised again on reload.
- Verified: `ProjectGoogleDocTests` 13/13 (Add Link, box, one download, Unfiled fallback, private/offline/published, Import as Note success and failure with exact `project.md`, Sheets/Slides with no fetch and no summary, other links unchanged, drops, snapshots); `PhoneProjectDocTests` 1/1. Mutation check: with the Docs branch removed from `addWebLink`, 8 tests fail (7 in ProjectGoogleDocTests, 1 in MacLinkImportTests); restored. Full Mac suite: 1587 tests. Both full runs had 9 failures, all in `LibraryLaunchTests`, `PerformanceTests`, `HighlightsTests` and the known `OwnWriteTests` flake. Other workers were running ECPadTests at the same time with the same bundle id (shared UserDefaults bookmark) at load average 400–640. Each of those classes passes alone (15/15 and 23/23). iOS Simulator (iPhone 17 Pro Max 9E7FB995): `ECPadPhoneTests` 35/35. No Swift compiler warnings in either build.
- Snapshots: `apple/build/snapshots/project-doc-link-card-{idle,working,failed}-{light,dark}.png`, checked by eye.
- Not verified: no real Google download, no run of the installed app, no iPad or iPhone Duo run, no real browser drag onto a project (pasteboard-backed providers only). The status line only appears in `ProjectOverview`, so on the iPhone the progress is not visible on the project's list page; the note is pushed when it is ready.

## 2026-11-12 — Claude Code saves notes into a project (Eddie: "feels confusing… propose a solution that is simple", about Link Claude Code Session…; then "ok yes - would be good if the claude code session made different md files as well")
What he does: in Claude Code, in any folder, he asks for research ("why Olto should go from 3495 to 3995: margin, wrap attach rate…") and says "put the context in this project". He wants the findings in the EC Pad project, as separate Markdown files, with nothing to do in EC Pad. Link Claude Code Session… linked the chat instead, afterwards, through a picker and a folder permission.
Design (Fable): the folder `<project>/Claude Code/` is the drop box. Any `.md` there is a project item written by Claude; EC Pad lists it by itself on the Mac and the iPhone. A global Claude Code skill (`~/.claude/skills/pad`) finds the project by name and writes one file per finding there. Link Claude Code Session… and everything behind it goes.
Branch `feat/claude-code-notes`, worktree `~/Code/.worktrees/ec-pad-claude-notes`, build folder `build-ccnotes.noindex`.
- [x] Every `.md` in `<project>/Claude Code/` shows as a project item (title from its `# ` heading, "Claude Code" as its source, first line as excerpt, mtime as date) without a line in `project.md`, on Mac and iOS; opens and reads like the old session copy did.
- [x] It is Claude's, not the owner's: read by the AI Doc as project material, never as the owner's position or by anything that reads the owner's notes.
- [x] Removing the item moves the file to the Trash; an item listed in `project.md` and present in the folder shows once.
- [x] Link Claude Code Session…, the picker, suggestions, the `~/.claude/projects` bookmark and Settings row, the session ledger, the 5-minute refresh and Resume are removed with their tests.
- [x] The project's generated `CLAUDE.md` tells Claude to save findings as separate notes in `Claude Code/`.
- [x] `~/.claude/skills/pad/SKILL.md` (outside the repo, Fable wrote it; charts included).
- [x] Charts (added scope): `![Title](charts/name.png)` in a note draws from `Claude Code/charts/`; pictures are never items.
- [x] Tests, gates, DESIGN.md, review.

Review (Opus, branch `feat/claude-code-notes`; not merged, no build bump):
- Derived, not adopted: the scan lists `<project>/Claude Code/*.md` per project (`Project.claudeNotes`, `LibraryStore.claudeCodeNotes`; direct children only, visible `.md`, iCloud's `.<name>.md.icloud` placeholder as downloading) and `ProjectItems.items` adds a `.claudeCode` item for each one `project.md` doesn't list, so the project page, counts (`countLine`: “N Claude Code notes”), the AI Doc, kinds, tags, people and Export for Claude all get it from the one list; nothing is written to `project.md`. A file listed there too shows once. Card (`ClaudeCodeNotes.card`): first `# ` heading else the file name, “Claude Code”, the first non-empty, non-heading body line flattened, the file's date. Default kind Research (was Conversations for session copies; `## Claude Code` no longer forces a kind). Opens read-only in `ClaudeCodeNoteView` (was `ClaudeCodeSessionView`), whose editor's `imageFolder` is the note's folder, so `![Title](charts/name.png)` draws like a note's picture (dataless pictures go through the editor's usual pending path). The synthesis reads it as type “Claude Code note”, framed “Written by Claude in Claude Code (research, not the writer's own words)”, pictures as `[image]` (`claudeCodeNoteText`, the note path's `NoteImages.promptText`); it isn't in the Claude ledger, so it is not a Draft and `isClaudeWritten` stays false; Read All, Draft, the box and Library AI never see it (project folders are skipped by the note scan). Delete (card menu, swipe) is `trashProjectFile`: only the `.md` goes to `.trash/`, Undo restores; charts stay. The new `CLAUDE.md` bullet reaches a project's file at its next `project.md`/AI Doc write.
- Removed: Link Claude Code Session… (menu), the picker, suggestions, the `~/.claude/projects` bookmark and the Settings › Claude Code pane, `ClaudeCodeSessionLedger`, `ClaudeCodeSessionSync`, the 5-minute refresh, Resume and the JSONL parser, with `ClaudeCodeSessionsTests` and the resume test. An old ledger JSON in Application Support is no longer read (not deleted).
- Verified: `ClaudeCodeNotesTests` 7 (card, names, items once each/pending/missing/count, scan keeps the folder out of the library and ignores `sub/`, `.csv`, hidden files, a file written from outside is listed after a refresh (the FSEvents watcher does not ignore it) and reaches synthesis and Export, Delete to Trash and Undo, a chart resolves under `Claude Code/charts/`, is never an item, reads `[image]`, and survives the note's Delete; snapshot `apple/build/snapshots/claude-code-note-chart-{light,dark}.png`, read: the chart drawn in the column). Clean macOS and iOS Simulator builds, 0 warnings. Full unsigned Mac suite: 1575 tests, 0 failures (a first run under load average ~340 from other sessions' builds failed 4 timing tests in `LibraryLaunchTests` and `OwnWriteTests`; they pass alone, 15/15, and in the second full run). Hosted `ECPadPhoneTests` on the iPhone Duo Simulator: 29 of 29 passed before the known order-dependent `SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain` (see build 135's entry) stopped the run; `SplitSidebarButtonTests` alone 5/5.
- Not verified: a real Claude Code run writing into the real library, iCloud placeholder and dataless-chart behaviour on a device, the read-only view in a real window.

## 2026-11-12 — Claude pane: one screen, no tabs (Eddie: "way too confusing"; "use ai to enhance my thinking"; "great i like ur suggestions. use fable to make it")
Branch `feat/claude-one-screen`, worktree `~/Code/.worktrees/ec-pad-claude-one`, build folder `build-claudeone.noindex`. Built in Fable at his request. Not merged, no build bump, not installed.
- [x] The pane's home replaces the five tabs: Claude's read, Go Deeper, Questions for you, From your other notes, the answer block, one field, Write It Up, Note Options.
- [x] A question is answered in the pane and lands in the note: `**question**` and his answer appended at the end, one undo step; dictation works in the answer field.
- [x] In a project the reading weighs the project's other notes first (newest 6, start of each); “Reading with …” switches to this note only.
- [x] Write It Up = the Draft workflow under “‹ Claude”: one field (empty = a clean version of the note), “Write from” only in a project, no sentence, no empty editor.
- [x] The Mac note panel is Contents alone; View › Reading became View › Claude (⌃⌘A) and opens the pane's home; a margin note's Discuss opens it too.
- [x] Tests, snapshots, DESIGN.md, lesson.
- [x] Glass on the pane (same surface as the sidebar, solid fallback) and the readable disabled primary button: built by an Opus worker on `feat/claude-pane-menu` (667dd99b, aed8a55a), cherry-picked here; `GlassTests` + `ClaudePaneGlassTests` green on this branch. Its third commit (no empty Draft editor, c96735fb) is done here directly. Glass on a real window is not verified (offscreen renders leave glass empty).

Review:
- Decisions: answers go to the END of the note (predictable; the caret may be mid-paragraph). Polish's interview and the Margin Notes list lost their entry in the pane (code, saved Polish sessions and `openClaudePane(.polish/.margins)` remain; margin notes still show beside the text with ⌃⌘M). Live Version stays in the View menu and renders under “‹ Claude”. ✦ Claude always opens the home; an existing draft comes back through Write It Up.
- Verified (unsigned test host, EC Pad left running): `ClaudeReadingTests` 10, `DraftTests` 26, `NoteDrawersTests`, `PolishTests`, `NoteAnalysisTests`, `ReadingTests`, `NoteInspectorSnapshotTests`, `ProjectPageTests`, `LibraryLaunchTests`, `OwnWriteTests` green; Mac and generic iOS Simulator builds, 0 compiler warnings. Snapshots in `apple/build/snapshots/`: `claude-home-*`, `claude-home-answering-*`, `claude-reading-*`, `claude-write-it-up-*`.
- Not verified: the full Mac suite in one clean run. The one full run (load average over 700 from other sessions' builds) failed 11 tests, performance and launch-timing ones plus `DraftTests`/`ProjectPageTests`/`LibraryLaunchTests`/`OwnWriteTests`, and those four classes passed when run alone; the performance classes (`PerformanceTests`, `TranscriptPerformanceTests`, `RelatedNotesTests.testRankingFiveHundredNotesIsFast`) were not re-run. Also not verified: a live reading with a real key on a project note, dictation into the answer field on the real app, the scope menu and the pane in a real window, the iPhone UI tests (no iOS view changed; the shared `NoteInspector` keeps its iOS branch).

### Build 136 (2026-11-12): the one-screen Claude pane, merged and installed on the Mac

- Eddie: "merge it and build it on my mac", then "just install it now". `feat/claude-one-screen` merged as b8407c89 (one conflict, `tasks/todo.md`, both sides kept); build bumped to 136 (324600f2).
- Signed Mac Release 136 built in the release worktree at 324600f2 (`build-release`, `CFBundleVersion` 136, signature verified, 0 compiler warnings), staged at `apple/build.noindex/releases/1.0-136`.
- Installed before the full suite on the merged tree had reported (his call): EC Pad quit by Apple event, 135 copied to `~/Applications/EC Pad Backups.noindex/`, `rsync -a -X --delete` in place, `codesign --verify --deep --strict` clean, reopened and alive after 12 s; library 1732 files, 0 dataless before and after; 100 GB free.
- Not verified: the pane in the real window (glass, a live reading on a project note, dictation into an answer, the scope menu). The Duo stays on 134 (no iOS behaviour changed; the iOS build was not re-run after the glass commits).
- `pgrep -x "EC Pad"` also matches the Simulator's EC Pad from other sessions; match the Mac app by its path (`pgrep -f "$HOME/Applications/EC Pad.app/Contents/MacOS"`).

### Build 137 on the Duo (2026-11-12, from the Claude-pane session)

- Eddie: "build it on the duo too" (after 136 on the Mac). By then another session had merged `feat/claude-code-notes` and bumped main and the release worktree to 137 (00a25b14), so the signed iOS Release built there was 137 = 136 + Claude Code notes in projects, not 136. Installed that (devicectl; `device info apps` shows 1.0 (137)); launched. 0 compiler warnings, signature verified.
- The one-screen Claude pane is Mac only; the Duo gains nothing visible from it (the iOS Claude sheet is unchanged). Not verified on the Duo: anything by hand; the iPhone UI tests were not run on 137.
- The Mac is still on 136.

### Build 137 installed on the Mac (2026-11-12, from the Claude-pane session)

- Eddie: "put 137 on my mac too". Signed Mac Release 137 from the release worktree at 00a25b14 (0 compiler warnings, signature verified), staged at `apple/build.noindex/releases/1.0-137`; 136 copied to `~/Applications/EC Pad Backups.noindex/`, rsync in place, verified, reopened and alive after 12 s; 0 dataless before and after, 98 GB free. Mac and Duo are both on 137.
- Open (Eddie: "why doesnt the duo have the claude features"): the reading, questions, the ask field, Write It Up and Analysis are Mac-only code (`#if os(macOS)`); the iPhone has margin notes and Live only. Porting the one screen to the iPhone's Claude sheet is the next candidate.

## 2026-11-12 — Two documents at once on the Duo and the Mac (Eddie: "allow me to open two documetns at once on duo and mac")
Found (Fable): the Mac already has Open Beside (a note's right-click menu, Option-click, ⌥⌘O; a second editable note with Swap and ×; project PDFs too), but it is Mac-only (`BesidePane` is `#if os(macOS)`, the note menu descriptor is `.macOS`), and a Claude Code note cannot go beside. The unfolded Duo and the iPad have nothing.
Branch `feat/open-beside-wide`, worktree `~/Code/.worktrees/ec-pad-beside`, build folder `build-beside.noindex`. Off main 00a25b14 (build 137). `feat/claude-notes-editable` (another session) is changing Claude Code notes at the same time; the Claude Code part here is one last separate commit.
- [x] Regular width on iOS (the Duo unfolded, iPad): Open Beside in the same places as the Mac (a note's context menu, the note's “…”, a project PDF), showing a second editable note to the right of the first with its title, Swap and ×, its own editor, undo and save; the sidebar and list step aside when it opens.
- [x] Compact width (the Duo folded, iPhone): Open Beside is not offered; folding with two open shows the first note and unfolding brings the second back.
- [x] One model path for both platforms (`openBeside`, `besideEditor`), no second implementation.
- [x] Last, separate commit: a Claude Code note opens beside on the Mac and wide iOS (card menu Open Beside, first; Option-click on the Mac), read-only as it shows on the left, charts resolving in its folder; never the note already in the detail. Two research notes side by side: open one, Open Beside the other.
- [x] Tests (hosted fold test with trait overrides), snapshots, gates, DESIGN.md, review.
- [x] Added mid-task (Eddie, first try on the Mac: he could not find Open Beside in a project, where the My Doc row's "…" had only Choose My Doc… / Use a New My Doc and most items are Claude Code notes): Open Beside first in the My Doc row's menu (beside whatever is open; nothing open: it opens as usual); the AI Doc row gets a menu with Open Beside, read-only; Option-click on both rows on the Mac.

Review:
- Decisions: one `BesidePane` (its header split out as `BesideHeader`) for the Mac and wide iOS; iOS buttons are labeled Swap and Close (`.secondaryAction()`), the Mac keeps its quiet Swap and ×. On iOS the split's detail is two equal columns (`IPadDetailColumn`): the left note gets a matching title row (only when the detail is the note), the right is the pane. Opening it hides the sidebar and list (`setDrawer(open: false)`); the sidebar button brings them back (over the notes on the Duo's 669 pt, as before). Live and Open Beside take turns as on the Mac (opening one puts the other away, sessions kept; on iOS the Note | Live page goes too). A markup review that fits beside the note takes the right column's place without closing Open Beside; as a sheet it leaves it alone. Toolbar: Edit, Mark Up, Claude and “…” act on the left note; Done ends editing in whichever note has the keyboard (trivial and unambiguous). The beside editor has its own `UndoManager` on iOS too (`EditorTextView.undoManager` override on iOS, as on the Mac). Compact width: no menu item (`besideAvailable` = `!phoneLayout`), `openBeside` refuses (`canOpenBeside` = `!usesPhoneStack`), a fold flushes the beside save in `layoutBecameCompact` and keeps it open off screen for the unfold. ⌥⌘O left `macOnly`, so an iPad hardware keyboard has it. The open note's “…” does not offer Open Beside on either platform (it would be the note itself, `rowExtras: false`); the plan's mention of it is not built. Read-only documents beside (`besideDocument`: the AI Doc) follow their file and never show on both sides (`projectPreview` didSet).
- Menus at regular width: a note row's menu goes from 9 to 10 items on iOS (Open Beside, Pin, Add to Project, Move, Rename, Duplicate, Split, Share, History, Trash), the same 10 the Mac row has had since October; over the 9-item rule, flagged, nothing cut. Project note cards: Open Beside, Live Version, Use as My Doc, Tags ▸, Add to Project ▸, Move to Folder ▸, Remove (7). My Doc row: Open Beside, Choose My Doc ▸, Use a New My Doc (3). AI Doc row: Open Beside (1). PDF cards: Open Beside first.
- Gates (load average 500–990 from other sessions throughout): xcodegen; macOS and generic iOS Simulator builds, 0 compiler warnings. Full unsigned Mac suite (`PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests CODE_SIGNING_ALLOWED=NO`, `build-beside-mac.noindex`): 1581 tests, 9 failures in 5 tests: `AppShortcutTests.testMoveToTrashUndoRestores`, `LibraryLaunchTests.testUnreadableLibraryKeepsLastSnapshotAndSaysSo`, `ProjectPageTests.testProjectsAreHiddenFromFoldersListsSearchAndTheIndex`, `PerformanceTests.testColdScan`, `PerformanceTests.testTextPreferenceChange`; the first three classes pass alone (10/10, 5/5, 24/24; the ProjectPage test also passes alone and in its class at the base commit 80800b75), the two performance thresholds were not re-run quiet. `OpenBesideTests` 8/8 (the run included the final Claude Code commit's test), `NoteSplitTests`, `ProjectMasterDocsTests` green. Hosted `ECPadPhoneTests` on the iPhone Duo 41: 40 passed, `PhoneMarkupOverlayTests.testInkStaysOnItsWordsWhenTheDuoFoldsAndUnfolds` failed in the full run and passed alone (class 5/5). New `PhoneOpenBesideTests` 7/7 on the Duo, the iPad Pro 11 and the 17 Pro Max. Whole phone scheme on the iPhone 17 Pro Max: hosted 41 (39 passed; `PhoneFoldEditorTests.testFoldingKeepsTheNoteCaretAndKeyboard` failed in the run, its class 3/3 alone), UI 28 (10 skipped; `testTheFloatingMicOpensTheRecordingScreen` the known failure; `testImportToAnnotateFromTheLibraryDrawer` fails here and at the base commit too). iPad Pro 11: `SplitSidebarUITests` 4/4, `SplitSidebarButtonTests` 5/5 (landscape two-column failed in the batch, passed alone).
- Snapshots (`apple/build/snapshots/`): `open-beside-duo-{portrait,landscape}-{light,dark}.png` at 669 × 951 and 951 × 669: two equal titled columns (292 / 433 pt each), Swap and Close on the right. In these images the system's vertical toolbar sits at x ≈ 399 pt over the right column in every size: the Simulator's scene is the outer display (466 pt) and the test only resizes its window; on the unfolded device it sits in the 84 pt right safe area. In landscape the left note's first line sits about 20 pt lower than the right's (its view keeps its scroll place when it narrows).
- Not verified: anything by hand on the Duo or an iPad (no install, per the brief); the real fold on hardware (hosted trait overrides only); ⌥⌘O on a real iPad keyboard; the Mac pane in a real window after the header split (unchanged code path, Mac snapshot test green); context-menu taps in UI tests (the menus are covered by policy tests and the model, not by XCUITest).

## 2026-11-12 — Claude's one screen on iPhone and iPad (Eddie: "why doesnt the duo have the claude features", "yes build it for the iphone and duo")
Branch `feat/claude-phone`, worktree `~/Code/.worktrees/ec-pad-claude-phone`, build folders `build-claudephone*.noindex`. Built in Fable.
- [x] The reading, the exchange and Ask are no longer Mac-only (`ReadingController`, `askClaude`); on iOS the reading is asked only while the Claude tab shows.
- [x] The note's sheet: Contents · Claude · Margin Notes; the ✦ button opens it on Claude (Reply on a margin note still opens Margin Notes).
- [x] Questions answered into the note, From your other notes, the answer block with Add to Note, the field with dictation.
- [x] Write It Up as a full-screen page (`PhoneWriteUpView`): brief (empty = a clean version), “Write from” in a project, the streaming document, Revise, Finish › Keep as Note · Add to Note · Discard.
- [x] Hosted Simulator test with stub transports and screenshots; DESIGN.md.
- Left for a second pass: Go Deeper (the long analysis), Note Options and Open AI Doc Beside on iOS; the sheet opening at the large detent on the Claude tab.

Review:
- Verified: hosted `PhoneClaudeReadingTests` on the iPhone 17 Pro Max Simulator (466 × 678, the Duo's outer size): nothing read before the tab shows, one reading when it does, the quote verified, an answer appended to the note, one answer block, Write It Up to a kept Claude-written note; screenshots read (tab, answering, answer, write-up first, write-up draft). `PhoneMarginNotesTests` 8/8. Whole `ECPadPhoneUITests` scheme: 28 run, 10 skipped, 2 failures, both in `PhoneSmokeTests` (`testTheFloatingMicOpensTheRecordingScreen`: "no microphone"; `testImportToAnnotateFromTheLibraryDrawer`: the unsupported-link message) — the recorder and the import sheet, which this branch does not touch; not re-run on main to prove they fail there too. Mac (unsigned host): `ClaudeReadingTests`, `ReadingTests`, `DraftTests`, `NoteInspectorSnapshotTests`, `NoteDrawersTests`, `ClaudePaneGlassTests` green; iOS Simulator build 0 compiler warnings.
- Not verified: a live reading with the real key on the device, dictation into an answer, the keyboard over the field at the medium detent, the unfolded Duo and iPad layouts (only the outer size was rendered), dark mode on iOS, the full Mac suite.

### Build 138 (2026-11-12): Claude's one screen on iPhone and iPad, merged; installed on the Duo

- `feat/claude-phone` merged as 307f6b19 (one conflict, `tasks/todo.md`, both sides kept); build 138 (f38274e0). Signed iOS Release 138 from the release worktree at f38274e0 (0 compiler warnings, signature verified), installed on the Duo with devicectl (`device info apps`: 1.0 (138)); the launch was refused because the Duo was locked.
- The Mac stays on 137: 138 changes nothing visible there (the reading code lost its Mac-only fences; affected Mac tests green). No iPhone other than the Duo is paired here; a second iPhone needs its own install or TestFlight.
- Open: the two `PhoneSmokeTests` failures (recorder "no microphone", the import sheet's unsupported-link message) to check on main; Go Deeper and Note Options on iOS; by-hand checks on the device (live reading, dictation, keyboard over the field, the unfolded layout, dark mode).

### Build 139 (2026-11-12): the Granola backfill fix and Google Docs in projects, merged

- `fix/granola-backfill-unservable` (6 commits) and `feat/project-google-doc` (5 commits) merged as bbfdd819. Main moved three times while they were tested (builds 136, 137, 138 from other sessions); conflicts: `tasks/todo.md`, `tasks/lessons.md`, `DESIGN.md` (both sides kept) and `AppModel.swift` (build 137 removed the Claude Code session properties beside the new `projectDocImports`). `main` was moved by ref (fast-forward) because the main checkout was on `fix/hold-note-crash` with another session's uncommitted edits; that checkout was not touched.
- Fable's review: sent the Granola fix back once (its first backfill filter kept complete old notes from being adopted and stamped them "Granola can't send this older meeting"; now only a refused request sets that status, and each pending old id runs once per launch outside the five places, asking nothing). Replaced Eddie's real project name in the new test fixtures.
- Tests. On the build-137 base: full unsigned Mac suite 1597 tests, 0 failures in one run; other runs had 5 and 2 timing or shared-state failures (LibraryLaunchTests, PerformanceTests, ProjectPageTests, AppShortcutTests) that passed alone 3 times each, with load averages of 300 to 860 from other sessions' builds; hosted phone tests 35/35. On the build-138 base (this tree): xcodegen, both platforms build with 0 compiler warnings, the affected Mac suites 100 tests, 0 failures, hosted phone tests 32 run, 0 failures plus `PhoneBookReaderTests.testSnapshotsAtTheDuosSizes` lost to a host restart while another session used the same Simulator (the class alone: 6 runs, 0 failures on the iPhone 17 Pro Max Simulator). The full Mac suite on this exact tree runs after the merge; its result is recorded below.
- Not verified: a real Google download, a real browser drag onto a project, the real Mac's Granola log after the fix (check that `HTTP 400 on notes/uuid(36)` stops and one `Meeting import skipped` line per old id appears).

## 2026-11-12 — Project rail: the project's items in the detail's margin while the sidebar is closed (Eddie, on a project's Claude Code note with the sidebar closed: "would be cool to see a list of other notes so i can quickly navigate while the sidebar is closed")
Design (Fable): a quiet list in the empty left margin of the detail, under the item's header line: the project's name, then its items as the project's own list orders them, one muted title per line, the open one highlighted; a click opens that item as its card does and the sidebar stays closed. Only with the columns hidden, only where the margin holds it (never moves or covers the text), Mac and regular-width iOS, never iPhone width. Branch `feat/project-item-rail`, worktree `~/Code/.worktrees/ec-pad-item-rail`, build folder `build-rail.noindex`.
- [x] `ProjectRail` (Model, pure): when it shows, its rows (My Doc, AI Doc once written, then `projectListedItems`), the open row, the text column's left edge per page kind, the fit rule; `AppModel.projectRail(compact:)` / `projectRailPage`.
- [x] One listing for the project column, its overview and the rail (`ProjectItems.listed`, `AppModel.projectListedItems`).
- [x] `ProjectRailView` as an overlay on `DetailColumn`: heading (Show Sidebar on click), rows on `DrawerRowStyle`, scrolls only when longer than the room, the open row scrolled into view; VoiceOver “Project items”, rows are buttons, the open one selected. Theme tokens `projectRail*`.
- [x] Tests (`ProjectRailTests`: rules, fit widths, model + clicks, offscreen windows), iPad UI test (`ProjectRailUITests`, fixture library), DESIGN.md, review.

Review (Opus, branch `feat/project-item-rail`; not merged, no build bump):
- Rule: shows when `columnVisibility == .detailOnly` and `listColumnVisible` and not Focus, Mark Up or compact width; the list the columns hold is a project's (`listContent == .project`); the detail shows one of its rows (a note in the editor, a link/file/meeting/Claude Code preview, My Doc, AI Doc; a journal passage matches its journal); and the text column's left edge is ≥ 256 pt (`projectRailWidth` 208 + 2 × `projectRailGutter` 24). Column edge by page: the writer's editor `editorColumnLeft` (margin notes move it left), AI Doc / Claude Code `editorColumnInset`, link card / meeting status the centred `insightsMeasure` column, PDF / Quick Look / missing / My Doc beside AI Doc none. So with the default 520 pt line: a ≥ 1032 pt detail (Mac 1180 / 1280 windows with the sidebar closed; iPad 11"/13" landscape, 13" portrait), not with the Mac note panel open in a 1280 window (detail 1000), not Wide below 1152 or Full ever.
- Clicks: `openProjectItem` (plus the browser for a link, as the card), `openProjectMyDoc`, `openProjectSynthesis`; the heading calls `setDrawer(open: true)`. AI Doc is listed only once Claude has written it (its project-column row starts an update when empty; a margin click should not start a request).
- Not done / limits: a file or PDF opened from the rail fills the detail, so the rail goes away there (no margin to sit in); the sidebar (⌃⌘S) is the way on from there. No keyboard ↑/↓ in the rail.
- Verified: `xcodegen generate`; macOS build (unsigned, `build-rail.noindex`) and iOS Simulator build (iPhone 17 Pro Max), 0 compiler warnings. Full unsigned Mac suite (EC Pad left running): 1585 tests, 7 failures, all timing (`PerformanceTests` ×4, `LibraryLaunchTests.testLaunchFillsSnapshotAndDrawer`) at load average ~700 from other sessions' builds; those two classes alone 15/15. `ProjectRailTests` 6/6. Offscreen windows (read): `apple/build/snapshots/window-project-rail-{light,dark}.png` (rail left of a note, 1280 pt), `-claude-code-light` (under the Claude Code header line), `-narrow-light` (1000 pt: no rail), `-panel-light` (note panel open: no rail). iPad Pro 13" Simulator, fixture library, landscape: `ProjectRailUITests` passed (rail shown with the open row selected; Pricing tapped opens it, sidebar stays away, its row selected).
- Phone UI suite: not run to completion on this branch, by the owner's waiver for this build ("waive the phone ui tests for this build"). One run had already finished on a dedicated iPhone 17 Pro Max Simulator before the waiver (fixture seeded): failures in `SplitSidebarButtonTests` (the known order-dependent landscape pair), `PhoneHomeUITests.testHomeCaptureDrawerProjectAndFolder`, `PhoneSmokeTests` (`testTheFloatingMicOpensTheRecordingScreen` known; `testImportToAnnotateFromTheLibraryDrawer`, `testSaveForLaterThenReopenFromTheInbox`), not compared against main; the re-run alone was stopped at the coordinator's request.

### Build 139 installed on the Duo and the Mac (2026-11-12)

- Eddie: "install it on both when it's done". Release builds from the release worktree at 8f08c85b, both `CFBundleVersion` 139, signatures verified, 0 compiler warnings.
- Full unsigned Mac suite on this exact tree: 1598 tests, 4 tests failing, all timing tests (`NoteCardListTests.testFiveHundredNoteListBuildsQuickly` 2.5 s against 0.15, `PerformanceTests.testTypingSmallNote` and `testTextPreferenceChange`, the known `OwnWriteTests` FSEvents test) while the load average was over 1000 (this session's two Release builds plus about ten other `xcodebuild` processes). Those three classes alone right after: 21 tests, 0 failures. No functional test failed.
- Duo: `devicectl device install app`, reports 1.0 (139); not launched from here.
- Mac: 78 GB free, library 1736 files, 0 dataless before; EC Pad quit by Apple event, 138 copied to `~/Applications/EC Pad Backups.noindex/EC Pad-138-20261112-151906.app`, `rsync -a -X --delete` from `apple/build.noindex/releases/1.0-139`, `codesign --verify --deep --strict` clean, reopened (reports 139); 0 dataless at every check for 3 minutes after.
- Granola on the real Mac: in the first 3 minutes of this launch the app wrote no Granola lines at all (no sync had run yet), so the fix is not yet confirmed there. To confirm: after a sync, no `HTTP 400 on notes/uuid(36)` and one `Meeting import skipped` line per old id that still needs Granola.
- Still to try by hand: Add Link… with a Google Docs link in a project, a link dragged from a browser onto a project, Import as Note on the two Docs link items already in the project.

### Build 138 installed on the Mac (2026-11-12)

- Eddie: "put 138 on my mac too". Signed Mac Release 138 from the release worktree at f38274e0 (0 compiler warnings, signature verified), staged at `apple/build.noindex/releases/1.0-138`; 137 copied to `~/Applications/EC Pad Backups.noindex/`, rsync in place, verified, reopened and alive after 12 s; 0 dataless before and after. Mac and Duo are both on 138.

### Build 140 (2026-11-12): holding a note crashed (Eddie: "holding a note crashes the app")

- Cause, from the Duo's two crash logs (build 138, 14:58): the hold lifts the row for a drag (`_UICollectionViewDragSourceController`), UIKit asks SwiftUI for the drag preview outside the row's environment, and `NoteDragPreview` read `@Environment(AppModel.self)` there (an assertion in the key-path read). iPhone-width lists don't lift rows, which is why the phone UI tests never saw it.
- Fix: the preview takes the model and theme as arguments (three callers). `HoldNoteUITests` (iPad Pro 11 simulator) holds the note's rows: "com.eddie.ecpad crashed" before, passes after. iOS Simulator and unsigned macOS builds clean. The full suites were not re-run for this four-file change.

## 2026-11-12 — Claude Code notes become editable and work with Mark Up (Eddie: "make them editable. also make sure that they work with the markup feature. i want to be able to mark up a document with the pencil and then it makes the edits. for example, i want to cross something out.")
Design (Fable's brief, built by Opus): one editor. A Claude Code note opens in the note editor with its `Projects/<p>/Claude Code/<name>.md` path as the open sheet, so typing, undo, autosave, history, the outside-change rule and the whole Mark Up pipeline are the notes' own; the read-only `claudeCodeEditor` goes. It stays Claude's material: metadata only in `projectDocuments`, no library entry (`openSheetMeta` nil, so Rename/Move/Pin/Add to Project/Duplicate stay off), never renamed, excluded from what reads the owner's thinking (the AI Doc keeps reading it). Branch `feat/claude-notes-editable`, worktree `~/Code/.worktrees/ec-pad-claude-edit`, build folders `build-ccedit*.noindex`.
- [x] Open a Claude Code item in the note editor (`openProjectItem`), header “Claude Code” without “read-only”; remove `ClaudeCodeNoteView`'s read-only editor and its loader.
- [x] Save: same file, coordinated, own write, history; never renamed (`writeSheet` skips the untitled rename); metadata into `projectDocuments` (`upsertProjectDocument`), never `sheets`; the card retitles from the heading.
- [x] Outside changes: reload when nothing is unsaved (scan lookups include the note); with unsaved typing, the version on disk goes into history before the typing is saved (`keepVersionWrittenElsewhere`, all notes).
- [x] Out of the owner's material: `NoteProvenance.isExcludedFromAI` covers the path (margin notes, Claude's reading with its own message, related notes, project suggestions); the AI Doc keeps it (`projectSynthesisItems`).
- [x] Mark Up: every library-note assumption in the pipeline found and fixed (reopen from the inbox, PDF title, highlights' title/exists/open; Note menu's Mark Up/Print for Markup… and History enabled); cross-outs named in the revision prompt; a `cut` with a `revised` replaces the paragraph instead of deleting it whole.
- [x] Highlights: strokes on a Claude Code note are its highlights and go to `Highlights/` like a note's (the Trash/`Projects/` rule is about the destination and still holds).
- [x] Generated `CLAUDE.md`: re-read a note before changing it. Deleting the open note from its card saves, closes it and shows the project.
- [x] Tests, gates, DESIGN.md, review.
- [ ] Orchestrator (outside the repo): `~/.claude/skills/pad/SKILL.md` should also tell Claude Code to re-read a note just before overwriting it, because the owner may have edited or marked it up in EC Pad.

Review (Opus, branch `feat/claude-notes-editable`; not merged, no build bump):
- One editor, as briefed: `openProjectItem(.claudeCode)` sets the open sheet to the note's path; `open`, `reconcileOpenSheet`, `markupPDFTitle` and the rest look notes up through `scannedNote` (sheets, Trash, then a Claude Code note's `projectDocuments` entry); `flushSave` writes through `writeSheet` (no untitled rename for these paths) and `upsertProjectDocument`. `ClaudeCodeNoteView`'s read-only editor, `claudeCodeEditor` and `showClaudeCodeNoteInEditor` are removed (file renamed `ClaudeCodeNoteHeader.swift`).
- Mark Up places that assumed a library note: `reopenMarkUp` (sheets check + `openFromDrawer` → `liveNote` / `openNote`), `markupPDFTitle` (sheets+Trash → `scannedNote`), `highlightTitle` / `highlightSourceExists` / `openHighlight` (sheets → the note too), the Note menu's Mark Up with Pencil / Print for Markup… and History (gated on `openSheetMeta` → also on for the open Claude Code note). Path-agnostic already: `canMarkUpCurrentNote`, `beginMarkUp`, `MarkupPackage.notePath`, `markup.imageFolder(for:)` (charts resolve), `MarkupOverlayRender`, the review, `acceptMarkupEdit` / `acceptAllMarkup` (`selectedSheet = notePath` now opens it), highlight extraction and the Highlights-folder note. Not changed: the on-device → iCloud library transfer maps packages by the notes it copies, as before.
- Found while tracing: the revision rules mentioned “deletions” but not strike-throughs, and `MarkupEdit.action` mapped every `cut` to deleting the whole paragraph (`original` is always the whole paragraph), so a cross-out of a few words accepted as `cut` would have removed the paragraph. Now named in the prompt; a `cut` with a non-empty `revised` replaces.
- Outside changes: the note rule is unchanged (reload when clean; unsaved typing is saved over the file). New for every note: before that save, a version written elsewhere since the editor's last read/write (file date moved, text differs) is recorded in the note's history first, so Claude Code's rewrite is never lost silently. It is still not a merge: the file holds the typing until the owner restores the other version from History.
- Verified: xcodegen; macOS build and iOS Simulator build (generic), 0 compiler warnings. Focused unsigned Mac tests (new `ClaudeCodeNoteEditingTests` 7, `MarkupTests` incl. `testACrossOutIsACutOfJustThoseWords`, `ClaudeCodeNotesTests`, `ProjectFileTests`, Highlights classes, `MarkupSavePDFTests`, `OwnWriteTests`, `NoteModelTests`): 121 tests, 0 failures. Full unsigned Mac suite, two runs at load averages 500–930 from other sessions: 1587 tests, 6 failures (`LibraryAIControllerTests` timing, `ProjectPageTests` My Doc timing) and then 10 failures (`LibraryLaunchTests` ×3, `OwnWriteTests` ×1, timing); every failing class passes alone (47 tests, 0 failures). No single clean full run.
- Phone UI suite NOT run on this branch, by the owner's waiver for this build (“waive the phone ui tests for this build”, the Mac overloaded); a partial run of the `ECPadPhoneUITests` scheme on a dedicated iPhone 17 Pro Max Simulator (E5D7FA8E) was stopped. What it showed: hosted `PhoneClaudeCodeMarkupTests` passed (Claude Code note in Mark Up, ink saved/reopened, Claude's pictures, highlight to `Highlights/`); failures `PhoneFoldEditorTests.testFoldingKeepsTheNoteCaretAndKeyboard` (top text offset 0 vs 3161), `SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain` (known order-dependent), `PhoneSmokeTests.testImportToAnnotateFromTheLibraryDrawer`, `PhoneSmokeTests.testTheFloatingMicOpensTheRecordingScreen` (known); none re-run alone. UI Mark Up tests on notes passed before the stop.
- Not verified: a real Apple Pencil cross-out read by Claude (the prompt and apply are tested with a canned reply), the header and editing in a real window, iCloud delivering an edit to an open Claude Code note on a device. The Simulator UI tests cover Mark Up only on notes they create, so no UI test opens a Claude Code note; the hosted test does.

- Merged with a `tasks/todo.md` conflict (another session had committed its build 138 Mac note onto this branch while the main checkout was on it); both sides kept. Installed on the Duo: 1.0 (140), launched. Lesson: branch in a worktree, never in the main checkout, while other sessions are committing there.
- Build 140 on the Mac (Eddie: "put 140 on my mac too"): Release from the release worktree at 224d05b4, signature verified, 139 backed up to `~/Applications/EC Pad Backups.noindex/`, rsync in place, reopened; 0 dataless before and for 3 minutes after.

## 2026-11-12 — Build 142: the project rail and editable Claude Code notes with Mark Up (Eddie: "ship the nav list and editable notes first", "install it on my mac when it's ready")
- Merged `integrate/rail-editable` (a95f1968): `feat/project-item-rail` (261c7682) + `feat/claude-notes-editable` (e0656363) on main at 141 (Open Beside). Conflicts: `tasks/todo.md` and one DESIGN.md paragraph (both sides kept), `NoteSettings.swift` (both new properties kept).
- Two integration fixes (Fable): the rail matched an open Claude Code note by the old preview, so it vanished for those notes once they open in the note editor (af57272d); Open Beside's same-document rule looked only at the preview, so an open Claude Code note could go beside itself (rule, menu item and `OpenBesideTests` updated).
- Gates on the merged tree: xcodegen; macOS build and iOS Simulator build, 0 compiler warnings; full unsigned Mac suite 1614 tests, one failing test in the last run (`JournalNoteTests.testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster`, load average > 100), which passed alone with `OpenBesideTests`, `ProjectRailTests` and `ClaudeCodeNoteEditingTests` (38 tests, 0 failures) and in the two earlier full runs (1612 tests, 0 failures on the 140 base).
- Phone UI suite NOT run: waived by Eddie for this build ("waive the phone ui tests for this build"). Partial runs on the two branches before the waiver showed failures not compared against main (see the two entries above).
- Not verified: a real Apple Pencil cross-out read by Claude; the rail and the editable note in a real window; Open Beside for a Claude Code note still shows a read-only copy that does not follow edits (follow-up with the Open Beside session).

- Granola fix confirmed on the Mac (2026-11-12, build 140, which contains 139): after the 15:49:46 sync the running app logged 11 `Meeting import skipped: Granola's API can't serve id uuid(36); no request made.` lines (15:51:05 to 15:51:08) and no `HTTP 400` or `Meeting import stopped` line. So 11 project meetings carry old ids and still lack what Granola would have sent; matching them to their `not_` ids is the separate job described in the fix's review.

### Builds 141 and 142 on the Duo (2026-11-12, from the Claude Code notes session)

- Eddie: "merge and install it when the worker is done" (Open Beside on wide iOS), then "put 142 on the duo too when its ready". `feat/open-beside-wide` merged as 4b06bc26 (conflicts in `tasks/todo.md` and `tasks/lessons.md` only, both sides kept), build bumped to 141 (8beca24a).
- 141: signed Mac and iOS Release built in the beside worktree (`build-rel141*.noindex`, not the release worktree, which another session was using), 0 compiler warnings, signatures verified. Full unsigned Mac suite on 8beca24a: 1600 tests, 1 failing test (`JournalNoteTests.testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster`, load average ~100; its class passes alone, 17/17). Installed on the Duo by devicectl. Not installed on the Mac: 142 followed within minutes from the other session.
- 142: signed iOS Release at 4130a32f from the same folder, 0 warnings, installed on the Duo (reports 1.0 (142)). No tests were run by this session on 142; the phone UI suite was not run on 141 or 142.
- Not verified: anything by hand on the Duo (Open Beside menus, a real fold with two notes open).
- Open: Open Beside for a Claude Code note still shows the read-only copy although 142 opens these notes in the main editor; it is not disabled for the note that is open and does not follow edits (360f546a's rule checks `projectPreview`).
- Build 142 on the Mac: signed Release from the release worktree at 4130a32f (0 compiler warnings, signature verified), staged at `apple/build.noindex/releases/1.0-142`; 79 GB free, library 1737 files, 0 dataless before; EC Pad quit by Apple event, 140 copied to `~/Applications/EC Pad Backups.noindex/EC Pad-140-20261112-155443.app`, `rsync -a -X --delete` in place, `codesign --verify --deep --strict` clean, reopened and alive after 12 s (reports 142); 0 dataless after. The Duo was not touched (it has 141 from the Open Beside session, or 140).

## 2026-11-12 — Open Beside: a Claude Code note goes beside as the same editable note (follow-up to builds 141 + 142; branch `fix/claude-code-note-beside`, not merged, no build bump)
- What changed: Open Beside for a project's Claude Code note (card menu, Option-click, ⌥⌘O, `openBeside`) now opens it through `openBeside` / `besidePath` / `flushBesideSave` as an editable note, with the lifecycle the note editor gives these notes in 142: its own editor and undo, autosave in place (`writeSheet` never renames these paths; `upsertProjectDocument`, never `sheets`), pictures from its folder, own-write recording. Outside changes to the note beside follow the left note's rule for any beside note (new `reconcileBesideNote` after a rescan, guarded like `reconcileOpenSheet`; `keepVersionWrittenElsewhere` now takes the side's synced text). The same note is never on both sides (no-op for the left note, card item disabled; opening the beside note on the left closes the copy, as for notes). Deleting the note beside from its card saves and closes it first. The read-only Claude Code copy, `besideDocumentTypes` and “Claude Code · read-only” are gone; the AI Doc stays a read-only `besideDocument`. Mark Up and the toolbar still act on the left note only.
- Verified: xcodegen; macOS and generic iOS Simulator builds, 0 compiler warnings. New tests in `ClaudeCodeNoteEditingTests` (5: edit beside saved in place and not renamed, never on both sides, swap with a Claude Code note on either side and with a library note, outside rewrite clean/dirty, delete beside) + `OpenBesideTests` Claude Code case updated: 20/20. Mutation check (beside save back to `upsert`, no beside reconcile, no close on delete): the 3 matching tests fail, restored. Full unsigned Mac suite: 1619 tests, 1 failing test (`ClaudePaneGlassTests.testTheClaudePaneIsOnTheSidebarsGlass`, window-server glass pixels, at load average 100–190), which passes alone (1/1). Hosted `ECPadPhoneTests` on the iPhone Duo Simulator (136A66CB): 45/45, including the new `PhoneOpenBesideTests.testFoldingFlushesAClaudeCodeNoteBesideAndUnfoldingBringsItBack`.
- Not verified: the card menu item's disabled state in a real menu (the model refuses either way); a real window or the Duo by hand; the phone UI suite was not run.
- Found, not changed: the left editor's "keep the version written elsewhere" rule misses that version when a rescan lands between Claude Code's write and the save (the scan updates the known date, so `keepVersionWrittenElsewhere` sees nothing new). The watcher usually rescans within 250 ms, before the 600 ms save, so in practice the outside version often goes unrecorded while typing; both sides share the gap. Fix would track the date last read/written per editor instead of the scan's.

### Build 143 (2026-11-12): a Claude Code note beside is editable; installed on the Mac and the Duo

- Eddie: "ship it and fix the history gap". `fix/claude-code-note-beside` merged as 52f101a8 (no conflicts), build bumped to 143 (0e75479c).
- Signed Mac and iOS Release 143 from the release worktree at 0e75479c, 0 compiler warnings, signatures verified. Full unsigned Mac suite on 0e75479c: 1619 tests, 1 failing test (`ClaudePaneGlassTests.testTheClaudePaneIsOnTheSidebarsGlass`, pixels sampled from the window server; the worker saw the same on the branch and it passes alone; not from this change). Phone UI suite not run.
- Mac: 66 GB free, library 1739 files, 0 dataless before and after; EC Pad quit by Apple event, 142 copied to `~/Applications/EC Pad Backups.noindex/`, `rsync -a -X --delete` in place, `codesign --verify --deep --strict` clean, reopened and running. Duo: devicectl, reports 1.0 (143). Staged releases pruned to `1.0-143`.
- Not verified: anything by hand (two Claude Code notes side by side in the real window, the Duo).
- In flight: `fix/outside-version-history` (worktree `~/Code/.worktrees/ec-pad-history-gap`), the outside version lost from History when a rescan lands before the save.

## 2026-11-12 — A version written elsewhere is kept even when a rescan saw it first (follow-up to the Open Beside entry's "Found, not changed"; branch `fix/outside-version-history`, not merged, no build bump)
- Cause, confirmed: `keepVersionWrittenElsewhere` read the file only when its date differed from the library scan's date for the note. The watcher rescans ~250 ms after an outside write (FSEvents, no defer) and the 600 ms autosave comes later, so the scan had usually taken the new date and the save saw nothing: the typing overwrote the outside version and History never got it. Every note (library notes too, any outside writer), both editors. Real-timing measurement on the base (library note, real watcher and autosave, outside write 0–500 ms after the last keystroke, 3 runs each): lost at 0/100/200/300 ms, kept at 400/500 ms (6/18 kept); after the fix 18/18. While the owner keeps typing, autosave keeps moving later, so an outside write during typing was lost almost always.
- Fix (a40fb947): each editor keeps what it last read from or wrote to its file, text and file date together (`AppModel.SyncedFile`; `lastSynced` left, `besideSynced` beside; set at open, reload, own save, transcript summary), and the one shared `keepVersionWrittenElsewhere` compares the file against that: one stat per save, a read only when the date is not the one the editor saw (or unknown), a version only when the text differs. No snapshot lookup in the save any more (it was a linear search of the notes). Own writes, a title rename, a dataless file and a second autosave make no version.
- Reverse race, found and not changed: an outside write landing between that stat and `writeSheet`'s coordinated write is still overwritten unseen. For Claude Code's plain writes no coordination can exclude it; the window is the synchronous stat → write span. For coordinated writers (iCloud delivering another device's version) the write can wait on coordination inside that span; a check inside `writeSheet`'s write coordination would close it (`updateFile` does not fit: no untitled rename, a read every save). Also unchanged: an outside write between our write and its stat is taken for ours (as in `ownWrites`); the metadata stat now follows the write directly.
- Verified: `OutsideVersionHistoryTests` (new, 9): race on both editors × Claude Code note / library note, real watcher + autosave timing, own saves + rescans make no version, kept once across autosaves, title rename, evicted file. On the base 7 of 9 fail (the two no-false-version tests pass there, as they should); mutation (own saves not recorded in `SyncedFile`): 3 fail; restored. xcodegen; macOS and generic iOS Simulator builds, 0 compiler warnings. Full unsigned Mac suite: 1628 tests, 1 failure (`TypewriterTests.testTypingKeepsCaretLineAtTheTypewriterPosition`, a known order-dependent one), class alone 17/17; load average 100–250. Hosted `ECPadPhoneTests` on the Duo (136A66CB): 45 tests, 1 failing (`PhoneMarginNotesTests.testShowingTheSidebarHidesTheColumnAndKeepsTheCaretScrollAndKeyboard`, scroll offset), class alone 8/8; keystroke median 0.24 ms. Autosave cost (`PerformanceTests.testAutosave`, Mac, alternating runs): save-650k 34.4/34.8 ms vs base 34.6/35.0, save-5k 7.4/7.6 vs 7.1/8.3 (34.5 / 7.1 in the full run): unchanged.
- Not verified: iCloud delivering an edit to an open note on a device; a real Claude Code rewrite while typing in the app; the phone UI suite was not run; the failing phone test was not run at the base.

### Build 144 (2026-11-12): the outside-version History fix, installed on the Mac and the Duo

- Eddie: "ship it and fix the history gap". `fix/outside-version-history` merged as fbc77245 (one conflict, `tasks/todo.md`, both sides kept), build bumped to 144 (9c213d43).
- Signed Mac and iOS Release 144 from the release worktree at 9c213d43, 0 compiler warnings, signatures verified. Full unsigned Mac suite on 9c213d43: 1628 tests, 0 failures. Phone UI suite not run.
- Mac: 70 GB free, library 1739 files, 0 dataless before and after; quit by Apple event, 143 copied to `~/Applications/EC Pad Backups.noindex/`, rsync in place, verified, reopened and running. Duo: devicectl, reports 1.0 (144). Staged releases pruned to `1.0-144`.
- Not verified: a real Claude Code rewrite while typing in the running app; iCloud delivering an edit to an open note on a device.
- Open: the reverse race (an outside write between the save's stat and `writeSheet`'s coordinated write) needs the compare inside `LibraryStore`'s write coordination.

## 2026-11-12 — Highlight a selection in any note; a project's Highlights page; the AI Doc weighs them (Eddie, a paragraph selected in a project's Claude Code note on the Mac: "from here i should eb able to highlight and a project should have a highlihgts page that links to the page"; "yes have the ai doc weigh my highlights"; then "have the page be editable as well. also make sure that i am able to actually highlight a chart or table"; and, with a screenshot of a selection showing only a strip of a wide table, "i should be able to highlight the whole chart and move it to a highlights doc or another doc that i am working on")
Design (Fable's brief and three additions, built by Opus): one highlight model and store. A selection's Highlight is an ordinary `Highlight` in `.ecpad/highlights/note-<id>.json` (one package per note, found by path), anchored like a book passage (`BookTextAnchor` under the `bookAnchor` key builds 133+ keep), one per piece of the selection (prose, a table, a picture); the note file is never touched; drawn by the layout manager behind the words (`mdHighlightBg`). The project's Highlights page is an editable file kept by EC Pad, `Projects/<name>/Highlights.md`, written with the Highlights folder's rules. The AI Doc request is the one AI consumer of highlights. Add to… copies a selection as proper Markdown into another document. Branch `feat/selection-highlights`, worktree `~/Code/.worktrees/ec-pad-highlights`, build folders `build-hl.noindex`, `build-hl-ios.noindex`.
- [x] Model: `NoteHighlights` (mark per piece, join, resolve, re-anchor on save, orphans), `SelectionPieces` (prose / table rows / picture, Markdown out), `HighlightContent`, `PictureLinks`; `HighlightStore.add(_:joining:)` / `update`; `BookAnchors.resolve` context-bracket step.
- [x] Editor: ranges on `MarkdownTextStorage`, drawn in `MarkdownLayoutManager` (tables' rows in the grid pass, a picture's tint); Mac context menu + Edit › Highlight ⇧⌘H / Remove Highlight / Add to…; iOS edit menu; Open Link (menus, ⌘-click).
- [x] Wide tables: the selection's rows across the grid on the Mac (`fillBackgroundRectArray` + `drawTableTints`) and iOS (`selectionRects(for:)`); whole-table Highlight from a caret.
- [x] Project page: `ProjectHighlightsPage` (blocks, headings, plan, owner's text), `.ecpad/project-highlights.json`, backfill once, Docs row + rail row, scan / provenance / reserved name.
- [x] AI Doc: `<highlights>` (newest first, at most 40, clipped, tables as rows, pictures as `[image: …]`) + `<highlight-notes>` (what he typed on the page); stale without a request.
- [x] Add to… (`AddToSheet`): Highlights page, My Doc, beside, last, any note; Copy / Paste of tables and pictures as Markdown with the picture path rewritten.
- [x] Tests (`NoteHighlightTests`, `ProjectHighlightsTests`, `HighlightBlocksTests`, hosted `PhoneSelectionHighlightTests`), snapshots, DESIGN.md.
- [x] Gates and review (below).

Review (Opus, branch `feat/selection-highlights`; not merged, no build bump):
- Built as designed; DESIGN.md (the Highlights store, Highlights folder, project rail and AI privacy sentences) has the whole contract. Two commits: the selection Highlight with a generated project page and the AI Doc (34d47158), then the owner's additions on top (the page became the editable `Projects/<name>/Highlights.md`; tables, charts, wide-table selection, Add to…, Copy/Paste, Open Link).
- Where the brief did not fit the code: (1) the editor holds a table as one block (its source is a hidden `.table` run and a selection snaps to its edges), so from the editor a table is highlighted, added and copied whole; row pieces exist in the model (pure tests) but no editor gesture reaches part of a table, and cells are never cut. (2) Links in notes were never live; Open Link (menus, ⌘-click on the Mac, iOS edit menu) is new, and the page's links use the web's text fragment (`#:~:text=`), which other Markdown apps ignore. (3) The selection bar's existing Highlight button still wraps `==…==` in the text (unchanged; two different “Highlight”s now exist: a decision for Eddie). (4) Pencil highlights are not drawn in the editor (they stay ink in Mark Up). (5) An Annotate copy of a project PDF reaches the project's page only once saved into the project (the store has no other link).
- Lines touched in `flushSave` (asked to avoid): one, `noteHighlightsSaved(path: newPath, text: content)` after `placeMarginThreads()`. None in `flushBesideSave`, `keepVersionWrittenElsewhere`, `openBeside` or the beside reconcile; Add to… the note open beside calls `besideEditor.replaceQuietly` then `flushBesideSave()`. Highlights are drawn in the main editor only (not the beside pane).
- Gates: `xcodegen generate` ok; clean macOS build (unsigned, `build-hl.noindex`) and clean iOS Simulator build (generic, `build-hl-ios.noindex`), 0 compiler warnings each. Full unsigned Mac suite, first run: 1642 tests, 2 tests failed: `EnhanceTests.testEnhanceNeedsAWritableNoteAndLibraryAI` (it pinned the old Edit-menu shortcut list and right-click items; updated for Highlight and Add to…) and `NoteCardListTests.testFiveHundredNoteListBuildsQuickly` (0.62 s against 0.15, load average ~130); both classes alone: 13 tests, 0 failures. Second full run after the test update: 1642 tests, 0 failures.
- Phone UI suite (`ECPadPhoneUITests`) NOT run, by the owner's waiver for this build (“waive the phone ui tests for this build too”). A run on a dedicated Simulator had started and was stopped at the waiver; before the stop the hosted part had run 46 tests: the new `PhoneSelectionHighlightTests` 2/2 passed, `SplitSidebarButtonTests` landscape pair failed (the known order-dependent pair, not compared against main); the Simulator was deleted.
- Snapshots (read): `apple/build/snapshots/wide-table-selected-{light,dark}.png` (a selection from a paragraph through a wide table to the next paragraph: every row filled across the grid, prose in the column), `wide-table-highlighted-{light,dark}.png`, `highlighted-chart-and-row-{light,dark}.png` (a prose passage, one table row, a picture's tint).
- Not verified: anything in a real window or on a device; on iOS the edit menu's Highlight / Add to…, the table selection fill and Add to…'s sheet are covered only by hosted tests (menu actions, `selectionRects(for:)` geometry) or not at all (the sheet, the drawn fill); iCloud sync of `.ecpad/project-highlights.json`; two devices writing one page offline (outside the guarantee, as for the Highlights folder).

## 2026-11-12 — Build 145: selection highlights, the project Highlights page, Add to… (Eddie: "yes lets do that i want it sooner", shipping what is committed ahead of the excerpt box)
- Merged `integrate/highlights` = main 9c7b9eab (144) + `feat/selection-highlights` at 8f82b4cc; only `tasks/todo.md` conflicted (both sides kept).
- Gates on the merged tree: xcodegen; macOS build and iOS Simulator build, 0 compiler warnings; full unsigned Mac suite 1656 tests, 0 failures in one run.
- Phone UI suite NOT run: waived by Eddie for this build ("waive the phone ui tests for this build too"). On iOS the selection menu's Highlight / Add to… and the table selection fill are covered only by hosted and unit tests; the Add to… sheet on iOS has no test.
- Known in 145: the selection toolbar's old "Highlight" still wraps lines in `==…==` and breaks a table or heading in the selection (it did so in a Claude Code note on 144; the note's file was repaired by hand). The fix (toolbar uses the store highlight), the excerpt box for Add to… and "New Note" in its picker are in progress on `feat/selection-highlights` for the next build.
- Not verified: a real window or device; iCloud sync of `.ecpad/project-highlights.json`.
- Build 145 on the Mac: signed Release from the release worktree at 0121898b (0 compiler warnings, signature verified), staged at `apple/build.noindex/releases/1.0-145` (1.0-144 pruned); 53 GB free, library 1745 files, 0 dataless before; EC Pad quit by Apple event, 144 copied to `~/Applications/EC Pad Backups.noindex/EC Pad-144-20261112-173118.app`, `rsync -a -X --delete` in place, `codesign --verify --deep --strict` clean, reopened and alive after 12 s (reports 145); 0 dataless after. The Duo stays on 144.

### Follow-up (2026-11-12): one Highlight; Add to… makes an excerpt box; Highlight and Add to… on the table's own menu (Eddie, after build 144's toolbar Highlight wrapped a heading, a paragraph and a table in `==…==`: "the highlight fucked up the formatting. i still want on right clikc the ability to add it to a note and then it shows up on a new note in like a block box to show that it is a copy from another doucmetn"; on build 145, right-clicking a selected table: "how do i add it to a note?")
- [x] F. The selection bar's Highlight is the stored Highlight (Remove Highlight inside one, the button pressed); `MarkdownFormat` writes `**`, `*`, `` ` ``, `~~` only (`pairs`; `toggleInline("==")` changes nothing); typed `==text==` still renders. Regression test with his case (heading + paragraph + table, toolbar action): bytes identical, the table parses, two highlights stored.
- [x] G. `ExcerptBox`: `> [!excerpt] From [Source · ¶N · date](link)` then `> `-prefixed paragraphs (headings bold), a table's rows, a picture (path rewritten); drawn as one `excerptBg` panel with the source line small and muted, tables (`MarkdownTable.quotePrefix`) and pictures (`NoteImages.parse`) inside blockquotes rendered and editable; no box in a box; the project Highlights page's blocks are boxes; `ownersText` drops boxes; Highlights-folder notes keep the quote look (a picture's path rewritten for `Highlights/`).
- [x] Add to… › New Note (`# From <source>`, project new-note folder + listed, else Unfiled; Open Beside where available, else “Added to …”); the Mac table menu and the iOS table menu put Highlight / Remove Highlight and Add to… first, on the selection when it takes in the table, else the whole table; a right-click on a picture acts on the picture; Edit › Add to… (no shortcut: none free and sensible).
- [x] Tests (`ExcerptBoxTests`, `BlockMenuTests`, updated `HighlightBlocksTests` and `SelectionBarTests`), snapshots `excerpt-box-{light,dark}`, DESIGN.md.
- [x] H. Highlights in yellow (Eddie, on build 145 dark mode: "i also domnt like how this looks … make it yellow and make the highlight cover the bullet"): `mdHighlightBg` #FFE680 / #6B5600 (was #E3E3E3 / #3A3A3A; Insights' passage match keeps the gray as `passageMatchBg`); `==text==` is `.mdHighlight`, drawn with stored highlights by `highlightRects` (bullet included from the first word, one left edge per item, each line to its last highlighted character, whole points, headings hugged). `HighlightLookTests` (token contrast, rects, `==` = stored), snapshots `highlight-look-{stored,marked}-{light,dark}`.
- [x] G, the callout look (Eddie, on the build 145 Highlights page: "o want it ot be like this … without the … emojis", a Notion callout): `> [!excerpt]` first (hidden, the top padding), the content, `> From [Source · ¶N · date](link)` last (small, muted, a working link); one filled rounded panel, 20 pt inset both sides, content in the note's ink, lists inside drawn as lists, a heading as a bold line; a wide table grows the whole box. `==` markers are cleaned from quotes, boxes and the AI Doc's text (`ExcerptBox.withoutHighlightMarkers`, a stray half too), the source untouched. Snapshots `highlights-page-boxes-{light,dark}`, `excerpt-box-{light,dark}`.
- Review (follow-up, 2026-11-12): `xcodegen generate` ok; clean macOS build 0 warnings; clean iOS Simulator build (compile only) 0 warnings; full unsigned Mac suite 1655 tests, 0 failures (`PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests CODE_SIGNING_ALLOWED=NO`). Phone UI suite waived for this build (coordinator). iOS covered only by shared/hosted tests: the edit menu's Highlight/Add to…, wide selection rects; not tested at all on iOS: the table menu's new items, the Add to sheet, the New Note notice, the box drawing on a phone. Not touched: `flushSave` beyond 34d47158's one line, `flushBesideSave`, `keepVersionWrittenElsewhere`, `openBeside`, beside reconcile.

## 2026-11-12 — Build 146: the highlights follow-up (one Highlight, excerpt boxes, yellow, table menus)
- Merged `integrate/highlights` = main 6403d7a8 (145) + `feat/selection-highlights` at dc838ea2; only `tasks/todo.md` conflicted (both sides kept).
- Gates on the merged tree: xcodegen; macOS build and iOS Simulator build, 0 compiler warnings; full unsigned Mac suite 1669 tests, 0 failures in one run.
- Phone UI suite NOT run: Eddie's waiver for the highlights build ("waive the phone ui tests for this build too"). Untested on iOS: the table menu's new items, the Add to… sheet, the New Note notice, excerpt-box drawing on a phone.
- Seen in the offscreen renders (Fable): the Highlights page boxes match his callout reference; dark-mode highlight is a deep amber (#6B5600), which may read as gold rather than yellow (flagged to him); a thin stray rule above a wide-table box (to fix); a picture in a box is not inset by the padding.
- Two of his Claude Code notes had tables broken by the old `==` toolbar Highlight on 144/145 (margin note, funnel note); the table rows were repaired by hand, copies kept in the session scratchpad.
- Build 146 on the Mac: signed Release from the release worktree at f0e45e13 (0 compiler warnings, signature verified), staged at `apple/build.noindex/releases/1.0-146` (1.0-145 pruned); EC Pad quit by Apple event, 145 backed up to `~/Applications/EC Pad Backups.noindex/`, `rsync -a -X --delete` in place, `codesign --verify --deep --strict` clean, reopened and alive after 12 s (reports 146); 0 dataless before and after. The Duo stays on 144.

## 2026-11-12 — Highlights code cleanups (branch `chore/simplify-highlights`, not merged, no build bump)
Behavior-preserving quality pass over the selection highlights / Highlights page / excerpt box / Add to… code (9c7b9eab..main). No UI, on-disk format or menu change.
- [x] Reuse: table row tints use `SelectionPieces.lineRanges`; `excerptPanel` uses `tableLineSpan`; `fillRounded` uses `path(roundedRect:radius:)`; `NoteLinks.resolve` folds paths with `DraftEngine.resolve`; the paste rewrite uses `GranolaSync.relativeLink(fromFolder:to:)` (`PictureLinks.relative` gone); Open Link uses `externalURLOpener`; `NoteHighlights.trimmed` calls `BookReader.trimmed` (NSString overload); `SelectionPieces.markdown(picture:destination:)`.
- [x] Shape: `ProjectHighlightsPage.Plan.edits` are (range, replacement) pairs; Copy cuts pieces once (`touchesBlocks` gone); `Piece.wholeParagraphs` gone; `backfilling: folder` replaces folder + Bool; `.highlights` destination is payload-free; `selectionTarget` / `selectionHoldsContent` / `isHighlightsDocument` shared by Highlight and Add to…; `highlightMenuActions(includeOpenLink:)` replaces a title filter.
- [x] Efficiency: scoped `tableRanges(in:)` skips the whole-note pipe search; the page plan reads the page's bytes once and keeps planned blocks in a `Set<Data>`; `ProjectHighlights.groups` reads each journal once (`JournalPassages.Days`) and normalises a day once (`ProjectHighlights.Words`); Highlight numbers paragraphs once per operation; the backfill hands its loaded record to the first pass.
- Skipped: `PictureLinks.rewrite` keeps its own `..` fold (it clamps at the library root where `DraftEngine.resolve` returns nil); C1 (one excerpt-box detection) — see the review.
- Skipped C1 (one excerpt-box detection): the highlighter restyles a box's lines outside the edited range from their current, already padded style, so an absolute "base + pad" needs a base it doesn't recompute there (the `.mdExcerptInset` guard is what tells them apart), and a box attribute left on lines by an edit outside the restyled range (a deleted `[!excerpt]` line) would keep drawing a panel the scan drops. Doing it right means restyling whole boxes in the highlight pass: not a behavior-preserving cleanup.
- Review: xcodegen; clean macOS and iOS Simulator builds, 0 compiler warnings; full unsigned Mac suite 1669 tests (see the branch report for the per-run failures: timing/FSEvents/window-glass tests under load, each passing alone).

## 2026-11-12 — Excerpt boxes past a long page's first chunk drew as plain quotes (branch `fix/excerpt-box-render`, not merged, no build bump)
- Symptom (build 146, his 35 KB project Highlights page, 69 boxes): boxes showed a grey quote rule and no panel (marker hidden, lines inset); a four-column table in a box sat left of the column with the rule through it.
- Root cause, reproduced offscreen with an exact copy of the page: a note over 24,000 characters is styled in background chunks after its first draw (`MarkdownTextStorage.load`). `MarkdownLayoutManager.excerptBoxes()` cached its list on (`characterEditCount`, length) but only counted a box whose first line was already quote-styled. The first draw filled the cache with the first chunk's 49 boxes; the background chunks are attribute-only, so the cache never refreshed and the other 20 boxes (everything past character 24,474) never became boxes: rule drawn, no panel, their tables placed as unboxed wide tables (grid x = -200 in container coordinates). An external reload (`reloadKeepingSelection`) repeats it.
- Fix: the cache holds only what the characters say (`boxSources`); a box in a fenced code block is excluded by a live attribute check, never cached. A quote run draws a panel for every box it touches and the rule only for its other lines. A table in a box is laid out inside the box's padding (`EditorTables.block(for:theme:inExcerptBox:)`, width = column − 2 × `excerptPad`; `EditorTables.columnWidth` set with the column) and, wider than that, scrolls inside its grid like any wide table. The grown box (`widePanel`, `drawWideBoxes`) is gone: a design change from build 145's "a wide table grows the whole box".
- Tests: `ExcerptBoxLongPageTests` (all 69 boxes found at once after a load and after an external reload; pixels: a box far down is a filled panel with no rule, light and dark, drawn in the app's order; a table in a box stays inside the panel at 1100 and 640 pt). All three fail on build 146's code and pass with the fix.
- Gates: xcodegen; macOS build and iOS Simulator build, 0 compiler warnings; full unsigned Mac suite 1672 tests, 0 failures.
- 2026-11-12: build 147 (b16fff25) installed on the Mac (signed Release from the release worktree, CFBundleVersion 147, codesign verified, alive after 12 s). Phone UI suite not run for this build; Mac only. Duo still on 144.

## 2026-11-12 — A project's sort; highlights of project items stay on the project's page; build-145 blocks boxed; All Notes without `Highlights/` (branch `feat/project-sort`)
Eddie on the rail of “Olto 2027 Price”: “why does this order keep changing?” (items were listed newest edit first, so every edit, Mark Up apply or Claude Code rewrite moved one to the top), then “ok build the option so i can change the sort”. On build 146: “why are they all separate notes here” (about sixteen `Highlights: <source>` notes from Claude Code notes he highlighted in) and “i dont want to see that in all notes tho”.

Design: one menu beside “Items” (`ProjectSortMenu`, Mac and iOS) with Date Added, Date Edited, Title. **Default Date Added for every project that has not chosen: this reorders every existing project once, on purpose** (the stable order is the point). Date Added is recorded, not derived: a note listed from elsewhere joined the project long after it was made, and a file's creation date resets when a tool replaces it (temp file + rename; EC Pad's own saves keep it, `replaceKeepingCreationDate`). The record and the choice live in `.ecpad/project-order.json` (`ProjectOrderRecord`), not in `project.md`: the current parser shows any unknown preamble line as the project's description (on the page, in Claude's project description, in `CLAUDE.md`), so a `Sort:` line would surface on every older build. A project's first sight seeds Date Added from its files' creation dates (links and missing items under them, in file order); after that nothing about a file moves its item. Manual (drag) order: not in this pass (below).
- [x] `ProjectItemSort` + `ProjectOrderRecord` / `ProjectOrderStore` (`Model/ProjectOrder.swift`): sort per project (default stored as none), Date Added by target, `remap` for notes, folders, passages and the project folder; a reserved `order` key carried through writes; a newer schema refused, an unreadable file never read as empty.
- [x] One ordering (`ProjectItems.items` → `addedDates` / `seeds` / `ordered`); `AppModel.projectItems` passes the project's sort and record, so the page, the rail and new headings on the Highlights page follow; Read All keeps its written-day order and the AI Doc its oldest-edit-first reading (neither followed the list before).
- [x] Recording (`ProjectOrderAppModel.swift`): after each scan (not for a project whose `project.md` has not arrived, not while the record downloads) and on every `project.md` write (`updateProjectFile`), so an item added now is dated now; `remapConnection` moves keys before `project.md` follows.
- [x] I. A highlight on any project's item goes on that project's page only (`projectHighlightKeys` filter in `runHighlightNotes`; Save All too); existing folder notes untouched; removals still take untouched blocks out.
- [x] II. Build-145 blocks on a project's Highlights page become boxes once, on open or append (`ProjectHighlightsPage.boxed(legacy:)`, `migration`, `boxLegacyBlocks`; record blocks updated, `boxed` records the project; edited blocks left; a page already in boxes is a no-op).
- [x] III. All Notes (`scopedSheets` `.all`, Mac and iOS) leaves `Highlights/` out; the folder and search keep it.
- [x] Tests: `ProjectOrderTests`, `HighlightDestinationsTests`; snapshots `project-sort-{light,dark}`, `phone-project-sort-light`; DESIGN.md (Projects, Highlights folder, Highlights page).
- Manual order, not built: it needs a reorder gesture that does not fight the cards' existing note drag (Mac grid `onDrag` moves notes between projects; the iOS `List` rows swipe and drag the same way), a drop indicator between cards in the two-column grid, and a stored order (the record's reserved `order` key, keyed by target so Claude Code notes need no `project.md` line; new items on top; switching away and back restores it).
- Review (Opus, `feat/project-sort`, main merged at 026c7e26 = build 147; this is build 148, not bumped here): commit 96751c1c (all four pieces), merge 403a40c7, review in a docs commit. Gates on the merged tree: `xcodegen generate` ok; clean macOS build (unsigned, `build-sort.noindex`) and clean iOS Simulator build (generic, `build-sort-ios.noindex`), 0 compiler warnings each; full unsigned Mac suite 1685 tests, 1 failure: `DraftTests.testADraftReadsEverythingTheProjectLists` (scope checked right after the new project appears, but `perform` opens it only after `refresh()`'s later awaits; passed alone 3 of 3). Before the merge: 1682 tests, 1 failing test `ClaudePaneGlassTests` (window-server pixels, the known flake of 143; passed alone).
- Phone UI scheme (`ECPadPhoneUITests`, dedicated iPhone 17 Pro Max Simulator 9AAE0DA4, deleted after): hosted 47 run, UI 30 run with 12 skipped (fixture not seeded). Failures: `PhoneClaudeCodeMarkupTests` (it expected a `Highlights/` note for a Claude Code note: rule I; updated to expect the project's page and no folder note, passes), `SplitSidebarButtonTests` landscape pair (alone on the base 862da6c4 and on this branch: `testLandscapeThreeColumnsHideAndShowAgain` fails on both, the other passes), `PhoneSmokeTests.testImportToAnnotateFromTheLibraryDrawer` and `testTheFloatingMicOpensTheRecordingScreen` (both fail the same way on the base: an older error text, the known mic test).
- Snapshots read: `apple/build/snapshots/project-sort-{light,dark}.png`, `phone-project-sort-light.png` (“Items  Date Added ⌄ … Read All”; Title on the phone).
- Not verified: a real window or device; the menu's popup itself (offscreen renders show only its label); iCloud sync of `.ecpad/project-order.json` between two devices (a simultaneous write from two devices can lose the newer dates, which are then recorded again as new); his real Highlights page and record (not read: the owner's note contents) — the migration only converts blocks in build 145's form, so his hand-converted page is skipped whatever its exact bytes. Under Date Added a row still shows its edit date.
- Known gaps: an item replaced in `project.md` by a note split or a meeting link resolving to its note gets a new Date Added (top); a Claude Code note renamed outside EC Pad counts as new; Read All and the AI Doc keep their own chronological orders.
- 2026-11-12: build 148 installed on the Mac (signed Release from the release worktree, CFBundleVersion 148, codesign verified, alive after 12 s). Duo still on 144.

## 2026-11-13 — A Notion page added to a project becomes a note (branch `feat/project-notion-import`)
Eddie: "how do i add a notion link to a project so i can mark it up?", then "ok do it for me". Add Link… treated a Notion link as a web page (a link card reading Notion's app shell); only Google Docs were imported. Notion pages now take the Google Doc path everywhere a link enters a project (lesson 2026-11-12: every way in).
- [x] `ProjectImportLink` (Google Doc | Notion page) and `Model/ProjectLinkImport.swift` (was `ProjectGoogleDoc.swift`): Add Link…, the box's “Add link”, a drop on a project; the note goes to `projectNoteFolder`, listed, shown; a failure stays a link item saying why (Notion's reasons: no token, bad token, not shared, empty page, offline); one import per page id at a time.
- [x] `writeNotionNote` split out of `importNotionPage` (as `writeGoogleDocNote` is).
- [x] Import as Note on a Notion link item already in a project; its card says “This Notion page can be imported as a note.”, never reads the page.
- [x] Notion links are never read as web pages (`projectPages`) and an old summary of Notion's shell is not shown.
- [x] Tests (Mac + phone), DESIGN.md, gates (unsigned test host while EC Pad is open).
- Review (Opus, `feat/project-notion-import`): gates on the branch: `xcodegen generate` ok; macOS build (`build.noindex`) and iOS Simulator build (generic, `build-ios.noindex`), 0 compiler warnings; full unsigned Mac suite (EC Pad was open: `PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests`, unsigned host) 1689 tests, 0 failures; `ECPadPhoneTests/PhoneProjectDocTests` on the iPhone 17 Pro Max Simulator 9E7FB995, 2 of 2. Snapshots read: `apple/build/snapshots/project-notion-link-card-{idle,failed}-light.png`. Phone UI scheme not run (the only view change is the shared link card's Notion branch).
- Not verified: a real Notion workspace. The import needs Settings › Notion's token to be an integration in the page's own workspace, and the page connected to it (••• › Connections); a page in a workspace the token can't see says “Share this page with your EC Pad integration…” on its card. Not installed (EC Pad was open on the Mac).

## 2026-11-13 — Apple Pencil handwriting on any note (branch `feat/pencil-handwriting`, not merged, no build bump)
Eddie: "build the ability to write a note like I can in the iOS notes app using the Apple Pencil". He chose: handwriting stays ink only (no conversion, no Claude, never read by Claude); the Pencil on any note starts it (new, empty or existing; no note type, no mode button); typed text and ink share a note.

Design: one always-present, Pencil-only PencilKit layer over the note's own text view (the Mark Up canvas's viewport-pinned approach), ink anchored with Mark Up's `MarkupInkGroup` / `MarkupInkAnchoring`, kept live through typing (anchors shift with every edit like `noteHighlights`), stored in a sidecar per note (`.ecpad/handwriting/<sha256(NFC path)[0..<32]>.json`, schema 1), drawn read-only on the Mac.
- [x] A. Anchoring: the empty-note fix in `MarkupInkAnchoring.anchor` (no paragraphs → ink kept at its place, not dropped); key-based matching shared with Mark Up (`matchKeys`); handwriting's live model (`HandwritingInk`: anchors per group, shifted by edits, a deleted paragraph's ink to the text that took its place; ink below the last line follows the note's end); freeze/thaw to path-free paragraph keys with neighbours (an edited paragraph is found between its neighbours).
- [x] B. Store: `HandwritingStore` (versioned file, coordinated writes, dataless never read on the main thread, unreadable or newer files never overwritten, empty ink removes the file, move/remove for remap and Empty Trash); `HandwritingController` (one write at a time off the main actor, debounced, stamps so only another device's change reloads, the set of notes with ink for lists).
- [x] C. iOS editor: Pencil-only canvas over the text (fingers fall through: scroll, caret, selection, typing), Scribble off on the editor, palm guard, tool picker on Pencil use (Done dismisses, never over the toolbar's actions), own stroke undo, live re-placement on edits, layout, rotation, fold, text size; Mark Up keeps the Pencil while the ink stays visible.
- [x] D. App: load on open, autosave, follow rename/move/trash/restore/untitled rename, removed on Empty Trash, a note with only ink lists as "Handwritten", an untouched-looking My Doc with ink is not trashed; nothing reaches Claude.
- [x] E. Mac: the ink drawn read-only over the note (same anchoring), never written.
- [x] F. Tests (anchoring incl. empty note, live re-anchor, store, remap, lists; hosted phone tests; Mac snapshots light/dark; phone snapshot), DESIGN.md, gates, review.
- [x] G. Open Beside (coordinator, if cheap): the beside note's ink shown read-only.
- Review (Opus, `feat/pencil-handwriting`, from main 19ff0008; not merged, no build bump). Commits 903c872c (model and file; empty-note fix; built alone, 0 warnings), da7fd140 (editor, app, Mac, Open Beside, lists), 80e0d3c9 (tests), and this docs commit.
- Gates on the final tree: `xcodegen generate` ok. macOS build (unsigned, `build-tests.noindex`) and iOS Simulator build (`build-ios.noindex`, iPhone 17 Pro Max 9E7FB995): 0 compile warnings, 0 errors. Full unsigned Mac suite: 1696 tests, 1 failure, `ProjectPageTests.testProjectsAreHiddenFromFoldersListsSearchAndTheIndex` (My Doc not yet written when checked; it passed in the run before on this branch, 1695/1695, and alone 3 of 3: a timing flake under load). `ECPadPhoneUITests` scheme: hosted `ECPadPhoneTests` 53 run, 0 failures (`PhoneHandwritingTests` 6/6); UI tests 30 run, 12 skipped (fixture not seeded), 2 failures, `PhoneSmokeTests.testImportToAnnotateFromTheLibraryDrawer` (line 557) and `testTheFloatingMicOpensTheRecordingScreen` (line 453), both failing identically on main 19ff0008 in the same session (and listed as known on 2026-11-12). The runtime notices in that run ("Modifying state during view update" in the fold tests, "Adding 'UIKitToolbar' as a subview" in two Mark Up tests) appear on main too; on main `PhoneFoldEditorTests.testFoldingKeepsTheNoteCaretAndKeyboard` also failed once (passes on this branch).
- Found by the tests and fixed before committing: placing ink in place while layout called back (`layoutCompleted`) was a Swift exclusivity violation (a crash); a scan's directory listing could finish after a save and wipe the fresh "has ink" state; a save queued before a rename recorded its result under the old path; typing at the top of a 10,000-word note with ink near its end cost 12.6 ms a keystroke (the whole note laid out for the ink) and now costs what it costs with no ink (6.9 vs 7.1 ms in the offscreen Mac editor).
- Snapshots read: `apple/build/snapshots/handwriting-mac-{light,dark}.png` (ring on its word, underline, a trailing-margin mark, ink below the last line; black ink white in dark), `phone-handwriting-{light,dark}.png` (the whole app on the iPhone 17 Pro Max Simulator: bar, note, ink on and around the first paragraph and below the text), `phone-handwriting-markup.png` (Mark Up's ink over the handwriting, both shown). A bare harness window does not show PencilKit ink in `drawHierarchy` (empty captures, discarded); the full app window does.
- Not verified (no test can use a Pencil; device only): a real Apple Pencil drawing (strokes went in through `replaceInk`, anchored the same way); palm rejection (`hitTest` swallowing fingers while writing, the palm guard); Scribble staying off; the tool picker coming up on a stroke's end, Done, its undo, and the note's actions moving to the bottom bar when a floating picker covers the top (`pickerCoversTop` is never true in the Simulator); the Duo fold and rotation with handwriting (re-placement is the same code as width changes, untested on hardware); iCloud sync of `.ecpad/handwriting` between two devices and the reload of another device's change; a dataless file arriving while its note is open.
- Known gaps: a note moved outside EC Pad (Finder, another app) leaves its ink file behind under the old path (only moves inside the app are followed); the note open beside shows its ink but does not take the Pencil; after deleting a paragraph with ink and undoing, the ink stays with the paragraph that took its place; text typed after ink drawn on an empty note's title line runs under that ink (it is kept where it was written; ink below the text follows the end).

## 2026-11-13 — Build 149: a Notion page in a project becomes a note; Apple Pencil handwriting on any note
- Merged `feat/project-notion-import` (db2fc153) and `feat/pencil-handwriting` (d1543eaa; only `tasks/todo.md` conflicted). Full unsigned Mac suite on the merge: 1700 tests, 2 failing tests: `ProjectPageTests.testProjectsAreHiddenFromFoldersListsSearchAndTheIndex` (the known load flake; its class passed alone 3 of 3) and `TranscriptPerformanceTests.testTherapyNoteWithFoldedTranscripts` (typing 31 ms against 24).
- The typing number is this checkout's build only: the same commit d1543eaa in a clean worktree measured 13.1 / 13.3 ms (HandwritingTests 11/11 in the same run), as did 903c872c, da7fd140 and db2fc153; the main checkout stayed at 31 ms after a clean rebuild of `build-tests.noindex`. A sample of the slow run shows the time in `MarkdownHighlighter.highlight` line 452 (the whole-note search for `ExcerptBox.marker` on every edit, from 8d723647), not in handwriting. Open: why that search is slow only in this checkout's build, and it should be bounded to the styled range either way.
- 2026-11-13: build 149 (b5863b72) installed on the Mac (signed Release from the release worktree, in-place rsync, codesign verified, alive after 12 s, dataless 4 before / 0 after, 38 GB free) and on the iPhone Duo EC PRO 00008160 (devicectl reports bundle version 149). Phone UI suite not rerun on the merge. Not verified on hardware: a real Pencil, palm rejection, Scribble staying off, the tool picker, handwriting sync between devices; the Notion import against a real workspace.

## 2026-11-13 — Highlights notes out of Home and Last 7 Days (branch `fix/highlights-out-of-recents`)
Eddie, on build 149's Home with seven `Highlights: <source>` cards under Yesterday and six rows in the sidebar's Last 7 Days: “highlights should be in the highlights folder but not as separate notes like they are in home and all … when highlights are here it gets in the way to my notes. i just want to see the highlights from the project”. Build 148 took them out of All Notes only.
- [x] Home's Recent (`PhoneHomeRecents.make`, Mac and iOS: both draw `PhoneHomeView`) and the sidebar's Last 7 Days (`SidebarProjectNotes.make`) leave out the top-level `Highlights/` folder's notes, the rule All Notes has (`HighlightNotes.isInFolder`). A pinned one stays under Pinned; the folder (Folders tab), search, the Highlights page and a project's Highlights page are unchanged. No file is moved or deleted.
- [x] Tests: `PhoneHomeTests.testRecentsLeaveOutTheHighlightsFolder`, `ThreeColumnTests.testProjectsSidebarRecentLeavesOutTheHighlightsFolderButKeepsItsPins`; DESIGN.md.

- Review (Fable, `fix/highlights-out-of-recents`, from main b5863b72; not merged, no build bump): `xcodegen generate` ok; iOS Simulator build (generic, `build-ios.noindex`) 0 warnings; full unsigned Mac suite (EC Pad open: `com.eddie.ecpad.tests`) 1702 tests, 1 failure: `EditorTableTests.testTenLargeTablesHighlightWithinBudget` (369 ms against 250 ms while the iOS build ran beside it; alone it passed in 0.18 s), 0 compiler warnings. Not verified: a real window or device. Not done: a highlights note the owner moved out of `Highlights/` (or a book's earlier note in Unfiled) still lists as a note, as in All Notes.

## 2026-11-13 — Build 150: Highlights folder notes out of Home and Last 7 Days
- Merged `fix/highlights-out-of-recents` (c7922e2d). Full unsigned Mac suite on the merge with the bump: 1702 tests, 2 failing tests: `LibraryLaunchTests.testLaunchFillsSnapshotAndDrawer` (0 notes after its 5 s wait while an iOS Simulator build ran beside it; the class alone passed 5 of 5, three runs out of three, that test in 1.4–1.5 s) and `TranscriptPerformanceTests.testTherapyNoteWithFoldedTranscripts` (31 ms against 24, the main-checkout-only number recorded under build 149).
- 2026-11-13: build 150 (5305006a) installed on the Mac (signed Release from the release worktree, TeamIdentifier 3564WUFN5X, in-place rsync, codesign verified, alive after 12 s, dataless 0 before / 0 after of 1900 files, 26 GB free; first rescan 574 notes, Granola sync clean; 149 kept as `EC Pad-old.app`, 148 archived as `EC Pad-148-<stamp>.app`) and on the iPhone Duo EC PRO 00008160 (devicectl reports bundle version 150). iOS Simulator build and Phone UI suite not rerun on the merge. Not verified in a real window or on the device: Home's Recent and Last 7 Days without the `Highlights:` notes.

## 2026-11-13 — A day-named note sorts by its edit time within its day (branch `fix/journal-entry-recents`)
Eddie: his 7:29 PM voice memo of 2026-11-12 into the Journal "disappeared". It was written to `Inbox/2026-11-12.md`, but `NoteDates.date(for:)` gave a day-named note midnight, so today's entry ranked below every note edited since midnight and fell off Home's 20 cards (about 45 notes had been touched that day).
- [x] `NoteDates.date(for:)`: a day-named note keeps its day and takes its edit time within it (before the day → its start; after the day → its last second, in the calendar's time zone).
- [x] Check every caller (`NoteLists` Home recents and `NoteRowText.secondLine`, `DrawerModel` `Recents.sections`, `SessionAnalysis.libraryNotes`, `ProjectMaterialList` trashed items).
- [x] Tests: the four cases (fixed zone, a 25-hour DST day); Home with 25 notes edited today plus tonight's entry; a rewritten yesterday entry between today and yesterday morning; the drawer's sections.
- [x] Gates, lesson, commit.

Review: callers. Home recents and the drawer's sections (`Recents.sections`) are the fix: a day-named note now sits at its edit time within its day, so tonight's entry is Home's newest card and an old day rewritten today stays in its own day's section. `SessionAnalysis.libraryNotes` (Claude's All-notes material) orders and dates the same way, which is right. `ProjectMaterialList` uses it only for a trashed item's date; the day is unchanged. `NoteRowText.secondLine(_ sheet:)` has no callers in the app; it would show the real edit time for a note named for today instead of "12:00 AM". Cards keep showing the day (`NoteDates.card(_ sheet:)`, unchanged and tested). No existing test pinned the midnight order; none changed. Card labels are unchanged.

## 2026-11-13 — A new journal day joins the project that lists the previous day (branch `fix/journal-entry-recents`)
Eddie: the same memo never showed in his "2026 Journal" project. That project lists the days the split made; nothing listed a day made after it. The rule he agreed, in one sentence: a new journal day is listed in whichever project lists the previous day. (A first draft with a "half the entries" threshold and a legacy-source clause was rejected as convoluted before any of it was built.)
- [x] One seam: `AppModel.ensureDailyJournalPath`, which every entry maker goes through (Today's Journal Entry from the sidebar, menu and phone row; the voice memo; Granola sync and pasted-transcript imports into the daily journal). It lists the day only when the day map did not already hold that path (created or adopted), never on reopening. The split writes its days through `makeDaily` and already rewrites project rows itself.
- [x] `listNewJournalDay`: the previous day is the latest earlier daily entry (`isDailyJournalEntry` over the day map and the scanned notes); each project with a row for it gets the new note in that row's section under the new note's title (`listInProject`, idempotent through `ProjectFile.adding`; `background: true` so a Granola sync on the locked Mac still lists it). Trashed projects are not in `snapshot.projects`. The title comes from the note's fresh metadata, not the snapshot: `snapshot.upsert` only replaces a sheet it already has, so a note made a moment ago is not in it until the next scan (the first test run caught this).
- [x] Tests: the project listing the previous day gets one row, in its Thinking section; one listing only an older day or the legacy source gets nothing; reopening adds nothing; a day taken off stays off; no previous day writes nothing and reports nothing; a voice memo into the journal lists its new day.
- [x] Gates, lesson, commit.

## 2026-11-13 — Build 151: a new journal entry shows on Home and in its project
- Merged `fix/journal-entry-recents` (f0c3d5f8; only `tasks/todo.md` conflicted, both sides kept; `NoteLists.swift` auto-merged with build 150's Highlights filter). `xcodegen generate` ok; clean macOS build (unsigned, `build-tests.noindex`) and iOS Simulator build (id 9E7FB995, `build-ios.noindex`) 0 compiler warnings. Full unsigned Mac suite on the merge: 1707 tests, 1 failing test: `TranscriptPerformanceTests.testTherapyNoteWithFoldedTranscripts` (31.2 ms against 24; alone 30.9 ms, the main-checkout-only number recorded under build 149). `OwnWriteTests` passed in the full run.
- 2026-11-13: build 151 (9286f2de) installed on the Mac (signed Release from the release worktree, 0 compiler warnings, TeamIdentifier 3564WUFN5X, in-place rsync, codesign verified, running at 151 since 16:03:49 and still alive minutes later, dataless 0 before / 0 after of 1900 files, 18 GB free during the install and 31 GB after; first rescan 574 notes; 150 kept as `EC Pad-old.app`, 149 archived as `EC Pad-149-20261113-160347.app`; the install script's shell was killed (exit 137) after the swap while it waited its 12 s, and the app had already opened) and on the iPhone Duo EC PRO 00008160 (signed Release, 0 warnings; devicectl reports bundle version 151). Phone UI suite not rerun on the merge. Not verified in a real window or on the device: tonight's journal entry as Home's newest card, and a new day joining the project that lists the previous one.

## 2026-11-13 — Keep as Note from a project's own document lands in the Inbox, listed in the project (branch `fix/kept-note-and-highlight-tables`, not merged, no build bump)
Eddie kept a Claude write-up from a document inside `Projects/Olto 2027 Price/`. The draft carried no project, so `DraftController` aimed it beside the source, in `Projects/Olto 2027 Price/`: the scan skips project folders and nothing listed it in `project.md`, so once he left the note it was in no list. The live version and the analysis had the same "beside the source" hole.
- [x] One rule at one seam: `KeptNote.place` (pure) and `AppModel.keepClaudeNote` (create, mark Claude-written, list). A kept note goes beside its source, except when the source lives inside a project's folder (any `snapshot.projects` folder, at any depth): then the Inbox (`GroupID.inbox`, the root, as project drafts already did), listed in that project. A project the work was for (a project draft, an analysis read against a project) wins the listing; an ordinary note's analysis read against a project stays beside the note, listed, as before.
- [x] Callers: `keepDraftAsNote` (and `keepPhoneWriteUp`, which calls it), `keepAnalysisAsNote`, `keepLiveVersionAsNote` (which never listed), `saveProjectAnswerAsNote` (already Inbox + listed; same result through the seam).
- [x] Tests: `KeptNoteTests` (the rule; a draft from a project's AI Doc, an analysis of its My Doc, a live version of its Highlights.md: each in the Inbox, listed in the project, in the snapshot, Claude-written, nothing left in the project folder; an ordinary note's live version stays beside it). The three integration tests fail on the old code (24 assertion failures).
- [x] DESIGN.md.

## 2026-11-13 — A table in a highlight is as wide as the table needs, up to the window (branch `fix/kept-note-and-highlight-tables`, not merged, no build bump)
Eddie: "tables in highlights should be wider than the text boxes. have it just stretch to the size of the table unless it is bigger than the max window". Since 8d723647 a table in an excerpt box (a project's Highlights page, Add to…) was held to the box's inner width (column − 2 × `excerptPad`) and scrolled inside it.
- [x] Width: a box's table is laid out like any table (`EditorTables.block`: its content's width up to `availableWidth`, the pane between its gutters; wider content scrolls in its grid). `inExcerptBox` and `EditorTables.columnWidth` (added only for the box cap) are gone; tables outside boxes are unchanged (same code path as before for them).
- [x] Place (`MarkdownLayoutManager.tableRect`): a table that fits the box's padding keeps the box's inner left (unchanged); a wider one is centered on the box and, past the column, on the pane like any wide table (the design already centers wide tables), so it grows evenly past both edges. Its box grows round it with its padding (`widePanel`, `drawWideBoxes`: build 145's grown box, reinstated; the column's part is clipped from the same rounded panel so the corners match); prose boxes keep the column. iPhone: the cap is the screen less its margins, so a wide table's box reaches the screen's edges.
- [x] Tests: `ExcerptBoxTableWidthTests` (narrow, wider than the column, wider than the window; a boxed table matches the same table outside a box), `ExcerptBoxLongPageTests` updated to the new rule (and its pixel check samples above a grown box's grid), `PhoneHighlightTableTests` on the iPhone 17 Pro Max Simulator.
- [x] Snapshots (read): `apple/build/snapshots/highlight-table-{narrow,medium,wide}-{light,dark}.png`, `phone-highlight-tables.png`, `excerpt-long-page-table-{1100,640}.png`. A 1-device-pixel, 2/255 tone difference remains on a grown box's top edge where the column's part meets the side parts (two drawing passes); not visible at normal size.
- [x] DESIGN.md.
- Review (gates on this tree): `xcodegen generate` ok; macOS build (unsigned, incremental and a clean `build-clean`) and generic iOS Simulator build, 0 compiler warnings. Full unsigned Mac suite run twice at load averages 50–217 (other sessions' builds): 1716 tests, 12 and 14 failures, all timing or wait-bound (`AppShortcutTests.testMoveToTrashUndoRestores`, `ProjectPageTests` two, `OwnWriteTests`, `PerformanceTests`, `HandwritingTests`, `RelatedNotesTests`, `TranscriptPerformanceTests`, `TypewriterTests.testTypingKeepsCaretLineAtTheTypewriterPosition`, `DraftTests.testADraftReadsEverythingTheProjectLists`). Those classes alone pass; the typewriter test also failed once on the item-1 tree at the same load and passed on its next run. Focused: the box/table/typewriter/project/shortcut classes 85 tests, 0 failures. Hosted `PhoneHighlightTableTests` + `PhoneSelectionHighlightTests` on the iPhone 17 Pro Max Simulator (9E7FB995): 3/3. Not verified: a real window, the iPad, a box in Focus mode (the grown parts take the chrome's dim alpha).
## 2026-11-13 — No Inbox; "Not in a project"; notes made in a project join it; Claude files new notes (branch `feat/no-inbox-auto-file`, not merged, no build bump)
Eddie: "why do we even have an inbox. shouldnt that just be all and then we using other tagging to get it into projects and then have ai sort it", then "auto file - but if i create a note from within a project, it should be added to that project. u can leave folders thats fine - but claude should be the one sorting the files".
- [x] 1. No Inbox as a place: no Unfiled row, no Inbox folder row (its subfolders shown at the top), no "Unfiled"/"Inbox" label anywhere he looks; Move to Folder › No Folder; nothing moves on disk; new notes made where they are made today.
- [x] 2. "Not in a project" on All: one labeled filter, hidden when every note is in a project.
- [x] 3. A note made while a project is the context joins it at creation (one seam), and is never auto-filed elsewhere.
- [x] 4. Claude files new notes: the existing suggestion request (plus the section) lists the note when Claude names exactly one project; "Filed in <Project> · Undo"; the suggestion line removed.
- [x] 5. "Sort with Claude" in "Not in a project": the same filing over the notes shown, batched, cancellable, Undo per note or for the run.
- [x] Tests, offscreen snapshots (sidebar, All with the filter, the Filed line; Mac and phone), DESIGN.md, gates per commit.
- The rule for "confident", one sentence: when Claude names exactly one project for a new note, the note is listed there; when it names none or two, nothing happens. (Same request and trigger as the old suggestion; the schema gained `kind`, which picks the section; the prompt now says to name one only when sure.)
- Creation paths in a project (step 3): already listed before: the project's + New Note and ⌘N/compose (`newSheet`, but it used the remembered scope even while Home showed: fixed), a voice memo to a project, Add to… › New Note, the box's Save as Note, a Google Doc / Notion link dropped or added on a project, the Granola picker, Keep as Note of a project draft or analysis (other worker's functions; they list through `listInProject`, so they settle too). Newly: a voice memo started on a project's list with no note open, Duplicate and Open Version as Note of a note the project lists, File › Import from Link… (Mac) and Import to Annotate (iOS). Not changed: Keep Live Version as Note (beside its source, not listed; the other worker's seam), journal days (their own rule), Start Note from For You (Insights, no project), a link dropped on the sidebar background (its target is the root).
- Review (Fable, `feat/no-inbox-auto-file` from main 941645fd; not merged, no build bump): commits f7a18e11 (no Inbox), cc9f5d6a (filter), 9f20fdcb (join), a9da07e5 (filing), 5ffd97d3 (Sort), and this docs commit. Gates: `xcodegen generate` ok; clean macOS build 0 warnings; iOS Simulator build and `ECPadPhoneUITests` build-for-testing 0 warnings. Full unsigned Mac suite (EC Pad was open: `com.eddie.ecpad.tests.noinbox`, another worker's suite running beside it): 1726 tests, 2 failing tests, both passing alone twice (`ProjectPageTests.testProjectsAreHiddenFromFoldersListsSearchAndTheIndex`, the known My Doc timing flake; `TranscriptPerformanceTests.testTherapyNoteWithFoldedTranscripts` 24.7 ms against 24 under load). Phone (iPhone 17 Pro Max 9E7FB995): `testSavePDFToAFolderFromMarkUp` (now via All), `testTheStackGoesSidebarListNote` pass; `testTheFloatingMicOpensTheRecordingScreen` fails at its line 453 on main too (before the edited lines); `testColdLaunchThroughEveryScreen` skips without the fixture. Hosted `ECPadPhoneTests`: 54 tests, 1 failing (`SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain`, the 951 × 669 split column; the landscape pair was recorded failing on the base before; not re-run on main this time). Per device: `project-suggestions.json` (and so `autoFileSince`, `settled`) lives beside the Library AI index, so an Undo on one device does not stop the other from filing that note if it is edited there.
- Snapshots read: `apple/build/snapshots/no-inbox-sidebar-{mac,phone}-{light,dark}.png`, `not-in-project-{mac,phone}-{on,off}-*.png`, `auto-filed-mac-{light,dark}.png`, `auto-filed-phone-light.png`, `sort-{button,done}-{mac-light,mac-dark,phone-light}.png`.
- Owner decisions open: (1) PDFs and books saved at the root (Save PDF to… › No Folder) were listed only in Unfiled; they now follow All's notes (hidden while "Not in a project" filters). Keep, or drop the root as a Save PDF destination? (2) Dragging a note onto Unfiled took it out of a folder; now only Move to Folder › No Folder does. (3) An old note he edits is not filed (only notes made after this build's first launch on each device); the backlog waits for Sort with Claude.
- Not verified: a real Claude answer (fake in tests), a real window or device, iCloud sync of `project-suggestions.json` (per device, so each device has its own `autoFileSince`).

## 2026-11-13 — Merge check: `integrate/no-inbox-and-kept-note` (not on main, no build bump, not installed)
- Merged `fix/kept-note-and-highlight-tables` and `feat/no-inbox-auto-file` (4fb21609); only `DESIGN.md` and `tasks/todo.md` conflicted (both sides kept; the Keep as Note sentence now reads "at the root").
- Gates on the merge, machine quiet (load about 10): `xcodegen generate` ok; full unsigned Mac suite 1735 tests, 1 failing test, `ProjectPageTests.testProjectsAreHiddenFromFoldersListsSearchAndTheIndex` (the known flake; its class passed alone 3 of 3); generic iOS Simulator build succeeded, 0 compiler warnings. Phone test suites not re-run on the merge.
- Open for Eddie: root-saved PDFs follow All; no drag target for "No Folder"; only notes made after first run are auto-filed; whether Claude should also move notes between folders.

## 2026-11-13 — Claude files old notes he edits, an Undo holds on every device, Claude sorts notes into folders (branch `feat/claude-sorts-folders` from `integrate/no-inbox-and-kept-note` f346d2bb; not merged, no build bump, not installed)
Eddie reviewed the integration build: "File old notes"; an Undo on one device must hold on the others; "claude should be the one sorting the files", and yes, Claude should move notes between his folders too (folders stay his: Claude never makes, renames or deletes one).
- [x] 1. Old notes are filed too: an edit he makes to any note no project lists asks Claude (same request, pause, line, exclusions); `autoFileSince` and the `sorting:` flag go. Opening, a rescan, another device's change and the app's own writes ask nothing; a new note a sync brings in (a meeting) is still asked, as today.
- [x] 2. The settled list (and the old dismissals) live in the library, `.ecpad/`, read on every scan, written read-modify-write with coordination; conflict copies merged as a union; the per-device file migrated once; paths follow moves and Empty Trash; nothing is filed until the shared list has been read.
- [x] 3. Claude sorts notes into folders: one rule ("when Claude files a note that has no folder, it also moves it into the one existing folder it is sure about; a note already in a folder is never moved"), the same request (folders added to the schema and prompt), the existing move, the open note re-pointed in place, Undo reverses both and settles, Sort with Claude does both.
- [x] Tests per step, offscreen snapshots of the three lines (Mac and phone), DESIGN.md, gates per commit.
- Decisions: (1) app-written and other-device changes ask nothing: only a save carrying his own (non-quiet) editor edit, here or beside, or his voice memo into the journal; a sync's rewrite of or append to a note the library had when the sync began (a meeting's update, a transcript backfill, a meeting added to a connected note or an existing day) is the app's; a note a sync makes (a new meeting, a new journal day) is asked about as before; another device's edit is filed by that device and only reloaded here. (2) `.ecpad/claude-filing.json`, union-merged across conflict versions and `claude-filing 2.json` copies; Claude's answers stay per device in `project-answers.json`; the old `project-suggestions.json` is read once and never written. (3) A Claude move alone does not settle; a move he makes himself stops Claude moving that note (follow-up below).
- Review (Opus worker; branch `feat/claude-sorts-folders`, not merged, no build bump, not installed): commits ee0fd084 (old notes), 9d0c30a6 (shared settled list), and the folders commit. Gates per commit, EC Pad open so the unsigned host (`PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.sortfolders`): `xcodegen generate` ok; generic iOS Simulator build and macOS build-for-testing, 0 compiler warnings each time; full Mac suite 1736 / 1743 / 1753 tests, 0 failures each (the `ProjectPageTests` flake did not show). New: `AutoFileTests.testAnOldNoteHeEditsIsFiledAndOneHeOnlyTouchesIsNot`, `SharedFilingTests` (7; the two-device test fails with the pre-filing reads removed), `ClaudeSortsFoldersTests` (10). Snapshots read: `apple/build/snapshots/claude-line-{filed-moved,moved,filed}-{mac,phone}-light.png`, `claude-line-filed-moved-mac-dark.png`. Not verified: a real Claude answer, real iCloud conflict versions (faked through the injected reader), the iPhone Simulator (phone layout rendered offscreen only), a note still downloading or a Granola-ledger / mark-up exclusion end to end (code paths only).
- [x] Follow-up (coordinator's decision): a move he makes himself (Move to Folder, a drag on a folder, the phone's dialog, No Folder: all through `move(_:to:)`) marks the note in `claude-filing.json`'s `ownerMoved`, so Claude never moves it again; it may still be filed in a project. Shared, union-merged, following moves, renames and Trash like `settled`; older files without the field read as none. Claude's moves, its Undo, syncs and the journal split go through other paths and never mark. Test: `ClaudeSortsFoldersTests.testAMoveHeMakesHimselfStopsClaudeMovingIt` (move back to no folder, edit: filed in Deal, not moved; rename keeps the mark; Undo of Claude's move does not mark; a second model on the library holds it) and the record's encode/merge/remap checks in `SharedFilingTests`. Gates: `xcodegen` ok, iOS Simulator and macOS builds 0 warnings, full unsigned Mac suite 1754 tests, 0 failures.
- 2026-11-13: build 152 (3c994030; merge fc8baf8b of `integrate/no-inbox-and-kept-note` with `feat/claude-sorts-folders`) installed on the Mac (signed Release from the release worktree, 0 compiler warnings, TeamIdentifier 3564WUFN5X, in-place rsync, codesign verified, running at 152 since 19:40, first rescan 575 notes; 151 kept as `EC Pad-old.app`, 150 archived as `EC Pad-150-20261113-194010.app`). Gates on the merged tree before the bump: full unsigned Mac suite 1754 tests, 0 failures; hosted `ECPadPhoneTests` 55 tests, 0 failures on Simulator 9E7FB995. Before the install 1152 of 1903 library files were dataless (26 GB free; 0 at the 151 install four hours earlier, the day's test builds had taken the disk to about 13 GB): `brctl download <folder>` changed nothing in two minutes, `brctl download` on each dataless file brought all of them back in about a minute; 0 dataless before the swap and after. NOT installed on the iPhone Duo: devicectl listed 00008160 as unavailable and the install failed; signed iOS Release 152 is staged in the release worktree (`apple/build-release-ios`, CFBundleVersion 152, signature verified). Phone UI suite not rerun on the merge. Not verified in a real window or on a device: a real Claude answer filing or moving a note, iCloud carrying `.ecpad/claude-filing.json` between devices.
- 2026-11-14: build 152 installed on the iPhone Duo (00008160, `devicectl device install app` from the staged signed Release; `devicectl device info apps` reports bundle version 152). The phone UI suite is still not rerun on the merge.

## 2026-11-14 — "make it feel more snappy and better" (whole-app pass, from build 152)

Eddie: "Deploy agents to go thru the entire app and make it feel more snappy and better. For example the claude analysis page still doesn't feel and work great. Come up with a plan and then propose it and then execute." Five read-only audits (Claude pane, editor, library/launch, iPhone, background work) plus the Mac's own `library` log. Baseline on main d5d11e46: PerformanceTests/TranscriptPerformanceTests/NoteCardCatalogPerformanceTests/NoteCardListTests 25/25.

Measured on his Mac (app log, 2026-11-13 night): rescans of 575 notes pile up, 4 to 15 at once, 22 to 43 s each (1 to 3 s alone); every iCloud metadata update starts another full scan and none is cancelled.

Wave 1 (three branches in parallel, each its own worktree and test bundle id):
- [ ] `perf/claude-pane`: a streaming analysis / Write It Up / Live Version no longer reloads the whole text and snaps to the top per chunk (append or keep viewport, coalesce); analysis editor laid out like the draft editor (no 96 pt gap, no margin column); a way back to a running or finished analysis; honest states (other note's analysis, no key, Esc, ⌘↩); scope said once; cleaned text shown; old result kept until the new one starts; the home answer stops dragging the scroll; input built off the main thread with the spinner first; prompt caching and a time-to-first-token log line; the reading is not re-dimmed at every typing pause.
- [x] `perf/scan`: one scan at a time (single-flight), metadata updates that are our own writes or history files do not rescan, one refresh per activation (iPhone: only after a real background), Granola not re-synced on every ⌘-Tab, a scan reuses unchanged notes (stat only), nothing is published when nothing changed, an open PDF keeps its page.
- [ ] `perf/editor`: no whole-note `[!excerpt]` search per keystroke or per draw, no whole-note string copies on caret/bullet/quote draws, no whole-note table scan per scroll event, the Split banner stops blinking while typing, word count/outline/history snapshot off the main thread, open paints before counting words.

Wave 2 (after wave 1 is merged):
- [ ] `perf/lists-search`: project items and the card catalog memoized (not rebuilt on every autosave), Home cards cached, search without lowercasing the library per key (debounced, off main), rename/move/duplicate show at once, the "Filed in X · Undo" line no longer changes the editor's height.
- [ ] `perf/phone`: card order right before the pop back, the drawer and Home not re-run under an open note, Home's left 24 pt strip takes taps and scrolls, no empty state before the first scan, a spinner on a downloading note, haptics on record and task tick, the markup exclusivity crash of 11-11.
- [ ] `perf/background`: project synthesis/kinds/tags only for projects a save touched, Library AI index written off main and coalesced, no margin sweep after a no-op pass, dating export only when something changed, backoff for the failing Personal OS run, Keychain reads cached, the last note opens before the first scan, AI state loaded off main.

Then: merge, full Mac suite + hosted phone tests on a quiet machine, bump to 153, install on the Mac and the Duo, read the `rescan:` log lines again.

Not in this pass (flagged to Eddie): the note's own coordinated write off the main thread (largest risk; this pass adds the timing log to judge it), a launch cache of the library on disk (new stored data), an Analysis page on the iPhone (a feature), whether Keep as Note should close the Claude pane (his call), mic start off the main thread (needs the device to measure).

### 2026-11-14 — `perf/scan` review (Opus worker; branch `perf/scan` from 837f0b58, not merged, no build bump, not installed)
- Changed (one commit each): single-flight `refresh()` (a request while a scan runs asks for one more pass; an awaited `refresh()` returns after a scan that began after the call has published); iCloud metadata updates rescan only for an item that is not note history, an iCloud dotfile or our own write as we left it (`OwnWriteLedger`), the first gather does not rescan, a finished download still does, log line `metadata rescan: …` with counts; `LibraryStore.scan(reusing:)` reuses unchanged notes (device, inode, size, mtime, birthtime, still downloaded; stats in memory only); a scan equal to the snapshot publishes nothing (no didSet fan-out, no `libraryContentRevision` bump), the pass still re-reads other devices' records and hands changed Library AI / dating inputs on; `PDFPreview` reloads on file date or size only (revision only retries a PDF not shown yet), artifact cards keep their thumbnail; the Mac rescans once per activation, the iPhone only on the first activation and after a real background, `lock.onUnlock` tells Library AI and the exports on iOS; the return-to-app Granola sync is skipped when one finished in this run under 5 min; file-event and iCloud scans run at `.utility`.
- Verified: tests first for each item, proven to fail without the fix by mutation (single-flight storm 7 scans before, 2 after; awaited refresh after a write; own-echo metadata and first gather; quiet rescan; PDF page and retry; quiet rescan records to Library AI; scene activation; iOS unlock; Granola return sync). Benchmark library (465 notes, loaded machine): cold scan 153–235 ms, warm rescan 22–26 ms. Focused classes 191 tests green; full Mac suite 1,775 tests, 1 failure (`PerformanceTests.testColdScan` counted 468 notes in the shared `ec-bench-library-v1` temp folder, which other workers' runs write into; green alone); `PerformanceTests` alone under load average 145 failed two editor timings (new-note switch 72 ms > 30, typography-650k 2,351 ms > 1,500), both green re-run alone. Hosted phone tests 56: 1 failed (`SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain`, 11 layout assertions under load), its class green re-run alone (5/5). Clean macOS and iOS Simulator builds: 0 compiler warnings.
- Not verified: real iCloud behaviour (NSMetadataQuery contents per autosave, whether the own-write filter holds for upload-status updates). After installing, read `/usr/bin/log show --last 1h --predicate 'subsystem == "com.eddie.ecpad" AND category == "library"' | grep -E "rescan|metadata"`: no "superseded" bursts, at most one scan at a time, `rescan: N notes, X ms, R read` with R near 0 and X in tens of ms when nothing changed, and `metadata rescan:` lines only after another device's change (`--info` also shows `metadata update, no rescan:` for our own uploads).


### 2026-11-14 — `perf/claude-pane` review (Opus worker; branch not merged, no build bump, not installed)
- Done, one commit each: (1) streamed replies grow in place instead of reloading (StreamPacer batches ~14/s for Analysis, Write It Up, Live Version and the home's answer; `EditorController.appendStreamed`/`showStreamed` keep the reader's scroll and selection; the first draft turns editable where the reader is); (2) the analysis editor set up like the draft editor (20 pt top, no margin column, “Analysis”); (3) Go Deeper whenever a note is open, ✦ Claude reopens on the open note's running or finished analysis; (4) Stop/spinner only for the open note's own analysis, Analyze always analyzes the open note; (5) no-key state in the home's words with its Settings link, no Keychain read while rendering (`needsKey`); (6) one title “Analysis”, scope said once by the radio labels with counts, the result in its own view so pieces do not re-render the controls or recount All notes; (7) the finished analysis shows cleaned (what Add/Keep write), Analyze again keeps the earlier result muted until the first new piece, Stop before then keeps it; (8) ⌘↩ Analyze and Esc Stop wherever the focus is on the page, not in the note's text (`noteEditorFocused`); (9) the home follows the answer only while at the bottom; (10) the working state shows before the material is gathered, inputs built off the main thread, All-notes blocks stop at the budget; (11) the analysis request caches the system and material blocks, the focus closes it uncached (Gemini flattens), every Claude stream logs its time to first piece (`ai-request`); (12) the reading waits 20 s after the last save and stays at full ink while a newer one is fetched.
- Skipped: (13) the pane's slide-in (optional): the note column would reflow its text every animation frame, which I could not see or measure offscreen.
- Verified: tests per item (mutations proved the tests for items 1, 3, 4, 5, 6 and 8 fail without the fix); snapshots `analysis-pane-{project-light,project-dark,all-notes,no-key,streaming}`, `claude-home-no-reading-{pending,failed}`; full Mac suite 1,770 tests with 4 failures in 2 timing-sensitive tests (ClaudeSortsFoldersTests, OwnWriteTests; both classes pass alone); hosted phone tests 55 with 11 failures in SplitSidebarButtonTests (Duo landscape sidebar; the class passes alone, 5 of 5); 0 compiler warnings macOS and iOS.
- Not verified: real Claude timing (time to first piece, cache hits) on Eddie's Mac; the home's follow-the-bottom scroll in a hosted SwiftUI test; the project's items and a therapy session's earlier sessions are still gathered on the main thread (after the working state shows); the analysis on iPhone (none, a feature).

## 2026-11-14 — `perf/editor` review (Opus worker; branch `perf/editor` from 837f0b58, not merged, no build bump)
- Done: (0) drawn-typing and hot-path measures (`EditorHotPathPerformanceTests`, `typing-drawn-*`); (1) `ExcerptBoxIndex` kept by `MarkdownTextStorage` from the characters (no whole-note `[!excerpt]` search per keystroke, chunk or draw); (2) `tableRange(at:)`/`imageRange(at:)` answer from the one attribute first (`caretInBlock` cheap), editor reads via `uncopiedString`; (3) table hit tests ask only the tables at the point's height, literal pipe search; (4) the Split banner keeps its count while typing; (5a) allocation-free history word count, (5b) an autosave's history version on `NoteHistoryQueue` (serial, readers wait, atexit/background-task drain); (6) word count and outline counted off main at a pause (published every time, as before: publishing only on change broke `SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain`, bisected to it; `SplitColumnsBridge` applies its plan once on the next turn and needed that re-render — a fragility to fix on its own); (7) a note over 50,000 characters paints before its count and outline; (8) `save note:` log line (numbers only). Skipped: (9) margin-note measuring cache (time; not started).
- Numbers (ms; base 837f0b58 → this branch; each class run alone, alternating, load 17–53): typing-650k 5.58/5.64 → 2.74/2.79; typing-drawn-650k 6.47/6.56 → 3.32/3.45; processEditing-650k 2.81/2.84 → 0.09/0.09; therapy-typing-top-3mb 12.97/15.19 → 1.34/2.61; therapy-typing-drawn-10-tables-3mb 29.08/29.49 → 5.90/8.49; therapy-highlight-rest-3mb 524/741 → 72/203; open-650k 44.4/44.8 → 28.6/29.5; save-650k 33.2/34.4 → 4.9/4.8; per call: table(at:) 3mb 14.0 → 0.0003, tableRange(at:) 650k 1.41 → 0.0003, caretInBlock 650k 2.83 → 0.001. Unchanged (expected): `storage.string as NSString` measured ~80 ns per call (no copy in this build), caretSpan-3mb ~14 µs (walks hidden folded text), typing-drawn-boxes-650k (that note's first marker is early, so the old search was cheap there).
- Verified: `ExcerptBoxIndexTests` (index = whole-note scan after 32,400+ random edits), `TableHitTestTests` (hit tests = the old loop over a point grid), `NoteSplitTests` new case (fails on the old code), history order/visibility test, word-count equality, `OffMainCountTests`, `SaveLogTests`; `xcodegen generate` ok; clean macOS build-for-testing and iOS Simulator build (`ECPadPhoneUITests`) 0 compiler warnings. Full unsigned Mac suite (`com.eddie.ecpad.tests.editor`): 1768 tests, 1 failure at load 145 (`OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot`, FSEvents timing; its class then passed alone 2 of 2), and on the final tree 1768 tests, 0 failures. Hosted `ECPadPhoneTests` on the iPhone Air Simulator 17C07899: 55 tests, 0 failures on the final tree (11 assertions in the split test before the fix above).
- Not verified: a real window or device; the atexit drain on a real quit and the iOS background task on a real suspend (code paths only); the save log line's numbers on iCloud (needs the installed app).

## 2026-11-14 — `perf/phone` review (Opus worker; branch `perf/phone` from `integrate/snappy` 1489cd87, not merged, no build bump, not installed)
- Changed (one commit each): (1) the regular-width split (the Duo unfolded, iPad) keeps the model's drawer: a split made to replace the other (a sidebar note opening beside the sidebar) reported “secondary only” from its first layout and SwiftUI wrote that into `columnVisibility`, closing the drawer; the split's binding no longer writes back (a self-made change bumps a revision that puts the plan back), its own swipe is off, and `SplitColumnsBridge` applies its plan on every new split, plan change and drift (also from layout); then ff308f82's always-publish of the word count and outline reverted; (2) Back from a note with unsaved changes saves as `.detail` leaves (`phonePath` didSet); (3) Home's cards memoized (`homeCards`), Home under a pushed screen shows its last cards without observing the library, the drawer mounted only on Home (or while it slides away) and `Equatable`, the pushed list its own closure-free view; DEBUG `RenderCounter` counts Home and drawer bodies per model; (4) Home's 24 pt strip replaced by a real `UIScreenEdgePanGestureRecognizer` (`LeftEdgePan`, on the view of the controller holding the shell; `drawerEdgeSwipe` token gone); (5) `hasScannedLibrary` (set by a library's first publish, reset when `libraryURL` is set): no “Your writing will appear here” before the first scan, capture tiles disabled (muted) while the model can't act, their haptic only when they act; (6) `BusySpinner` on a downloading note; (7) Claude's filing line takes the word count's place in the footer's row, fading (`statusbarNoticeFade`), `AutoFiledBar` gone; (8) `.start`/`.stop` haptics on the recorder's stage, a selection haptic on a task tick; (9) the 2026-11-11 crash: build 129 predates 789a4fdd, which landed `saveMarkUpPDF` already saving before assigning; a Debug hosted test now runs Save PDF to… and Share (the old one-line form traps with the crash report's exact stack).
- Verified: tests first; proven to fail on the unfixed code (fixes reverted, tests kept): split test 5 of 12 runs alone on 1489cd87, then 16 of 16 alone plus the full hosted run; `PhoneBackOrderTests` (c.md first, not saved); `PhoneEdgePanTests` (no pan) and `PhoneHomeEdgeUITests` (a tap 4 pt in from the left did not open the card); `PhoneFilingLineTests` and `AutoFileTests.testTheFiledLineNeverMovesTheEditor` (editor 26 pt shorter, Mac and phone); the markup test (exclusivity trap). Final tree: `xcodegen generate` ok; clean macOS build-for-testing and iOS Simulator build-for-testing, 0 compiler warnings; hosted `ECPadPhoneTests` 62 tests, 0 failures; `PhoneFoldEditorTests` + `SplitSidebarButtonTests` + `PhoneMarkupOverlayTests` 3 runs, 0 failures; UI: `PhoneBackOrderUITests`, `PhoneHomeEdgeUITests`, `PhoneTaskCheckUITests` pass, `PhoneNavigationUITests`/`PhoneHomeUITests` skipped (need `ECPAD_FIXTURE`); full Mac suite (`com.eddie.ecpad.tests.phone`) 1808 tests, 1 failure under load (`TranscriptPerformanceTests.testTherapyNoteWithFoldedTranscripts`, 803 ms vs 600), its class alone 3 of 3. Snapshots: Home before / after the first scan / empty library after it; filed line Mac light and dark, phone (offscreen and hosted).
- Not verified (needs the device): on the Duo unfolded, open a project note from the sidebar in landscape and portrait, the sidebar must stay as it was, and Hide/Show must still work; on the iPhone, swipe from the screen's left edge on Home (the drawer follows the finger), tap the leftmost part of a card and start a scroll there, and check a swipe right on a card away from the edge still shows its leading actions; type in a note then Back at once (no re-sort); feel Record start/stop and a task tick; cold launch with the lock off (no “empty” hint before the cards); a note removed from the device (Files › Remove Download) shows the spinner; leave a new note open 10 s after typing (the filing line appears in the footer without moving the text).

### 2026-11-14 — `perf/background` review (Opus worker; branch `perf/background` from `integrate/snappy` 1489cd87, not merged, no build bump, not installed)
- Changed (one commit each): (1) project AI Docs, kinds and tags look only at the projects a snapshot change touched (`ProjectMaterialChange`: `project.md`/folder changed, or a listed note), fingerprints hashed off main in one pass, notes-by-path built once per snapshot, SHA-256 hex from a table; (2) Library AI writes `index.json` off main at most every 5 s plus at a run's end, shows progress ≤ 2/s, assigns `chunks` only when they differ, reads the saved index off main at open (decoded once; `openLibrary` waits for it); (3) a margin sweep of every note only once per library open / after settings change / after a stopped sweep, otherwise only notes changed since the last sweep, saved states preloaded in one background read; (4) dating export passes only when a selected note's path/date/availability, completeness or the connection changed since the last acknowledged pass, plus one hourly; no state.json write per unchanged note; (5) Personal OS activities back off on identical failures (15 → 30 → 60 → 120 min), Granola ledger written only when changed, 60 s timer tolerance, synthesis failure line carries item count and input size; (6) Keychain values kept in memory 5 min (not the lock password; save, activation, another device's preference change forget), Granola key read off main at launch; (7) the last note opens before the first scan publishes (read off main; dataless → In iCloud; gone → the scan's newest-note fallback); (8) `launch:` timing lines; (9) the iCloud library opens at once from the Documents folder iCloud last answered (new UserDefaults key `ecpad.iCloudDocumentsPath`) when signed in, confirmed in the background. Two follow-up fixes: a restored project scope survives the AI index arriving before the first scan (`validateScope` waits for the first scan), and the early-opened note stays through the scan's restore.
- Counts (tests): project material builds per autosave of a note in no project 3 per project before (6 with two projects), 0 after; a 40-note Library AI run (12 publishes): 12 `index.json` writes and 12 state sets before, 2 writes and 1 throttled publish after; margin sweep visits (12 notes) after a no-op pass 12 → 0, after one changed note 12 → 1; dating passes per unchanged save 1 → 0, state.json writes per unchanged pass of N notes N+2 → 2; Keychain queries per request 1 (2 on a synchronizable miss) → 0 within 5 min.
- Project synthesis retries (from the code): a failed project is NOT re-asked on later checks with the same material on the Mac (its material stays "seen" after a failure; the Mac's background work ignores the lock, so only a library change or relaunch resets it). Repeats in the log are new material, another project, a relaunch or Update; each failure is two requests by design (an unusable reply is retried once). No failure memory was added.
- Verified: tests first; proven to fail without the fix by mutation for items 1, 3, 4 and 7. `xcodegen generate` ok; clean macOS build-for-testing 0 compiler warnings; iOS Simulator build 0 warnings. Full unsigned Mac suite (`com.eddie.ecpad.tests.background`): first run 1821 tests, 8 failures (OwnWriteTests echo test, known noise, passes alone; DrawerTests scope test and the two new launch tests: real, fixed by the two follow-up commits); final tree 1821 tests, 0 failures. Hosted `ECPadPhoneTests` (Simulator 17C07899): 56 tests, 11 assertion failures all in `SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain` (known noise; the class passed alone 5 of 5); final-tree run in the report.
- Not verified: the installed app, real iCloud (`ubiquityIdentityToken`, container answers), real Keychain sync between devices, real Personal OS failures overnight. After installing, read `/usr/bin/log show --last 1h --predicate 'subsystem == "com.eddie.ecpad" AND category == "library"' | grep "launch:"` (iCloud resolve ms, open-library synchronous ms, first note shown and first scan published ms after process start); `... category == "personal-os-activities"'` for "runs in a row failed the same way; next in N min"; `... category == "project-synthesis"'` for "Project synthesis stopped: <code> (N items, M input characters)"; `granola-ledger.json`'s mtime should stop moving every 15 min when nothing is added.

## Review: lists and search snappiness (perf/lists-search, 2026-11-14)
- Changed: (0) `AutosaveCascadeTests` times one autosave plus the model calls the views make after it (list cards, sidebar note rows ×3, each project row's count, an open project page) on `BenchmarkProjectLibrary` (the benchmark library + 9 projects × 40 notes of 20–40 KB, built in its own temp folder); `PerformanceTests.testAutosaveReevaluations` types past the 600 ms autosave in a hosted window and counts what each save re-evaluates; build counters `projectItemsBuilds`, `noteCardListBuilds`, `sidebarNotesBuilds`, `noteCardMetadataPatches`. (1) `SheetMeta.hasAIDisclosure` (in memory, worked out per text behind a `strcasestr` byte check) — closes “cache the source-tag disclosure flag”. (2) `projectItems` memoized per project under a key of every value the build reads; `sheetIndex` (notes by path, live paths) once per note change for items, My Doc, mentions and the project page; sidebar rows count the memoized list. (3) the card catalog keyed on `CardNotes` (which notes exist, the notes projects list) + Claude's notes; a listed note's save patches its facts (`NoteCardCatalog.patch`); `NoteCardItemCache` remakes only changed cards; `NoteDates.named` byte-checks `dddd-dd-dd` before its regex. (4) ⌘K searches ~60 ms after typing in a detached cancellable task, previous hits stay until the new ones land (Return searches at once); an ASCII query byte-checks each note so only possible matches are lowercased; offsets mapped back past an `İ` (fixes the old drifted snippet / image-line check there).
- Not done: the sidebar's `projectSidebarNotes` memo (once per pass) was built and dropped: it made the hosted `SplitSidebarButtonTests.testLandscapeSidebarAndNoteHideAndShowAgain` fail 11 assertions every run, also alone at load 10 (bisected to that commit; base and the commit before pass). Same fragility as perf/editor's note: `SplitColumnsBridge` relies on an incidental re-render. Worth ~0.5 ms per sidebar pass in Debug. Not done either: Home's cards (perf/phone's), a no-copy search for queries with non-ASCII characters (`NSString` case-insensitive search folds ß/ss, ſ/s, ς/σ, ①/1, misses some Å forms and returned an out-of-range match on random text, so it was not used).
- Numbers (Debug, ms; base 9030b97b = 1489cd87 + counters → this branch; alternating base/head/base/head, each class alone, load 2–83): one autosave + cascade, project note 495.4/494.7 → 28.5/26.9, loose note 491.1/490.3 → 21.6/20.9; redraw with nothing changed 141.4/138.3 → 2.2/2.0; save itself 5.5 → 5.0–5.7 (unchanged). Builds per autosave (cascade): catalog 1 → 0 (a listed note: 1 patch), projectItems 19 → 1 (listed) / 0 (loose). Hosted window per autosave: project-item builds 31.67 → 1.00 (listed) and 24.67 → 0 (loose), catalog builds 1 → 0, card lists 1 → 1 (cheap now: only changed cards made), list bodies 1.67/1.33 unchanged, sidebar note builds 5/4 unchanged. Disclosure on 465 × 20 KB notes 101–115 → 17–20; `NoteDates.named` on 1,000 undated names 41 → 0.4 (dated: same). Search, a query with no hits: ASCII 9.2–9.6 → 1.6–1.7 (benchmark), 46.4–47.7 → 8.0–8.3 (5× copy); with an accent unchanged (9.2–9.4, 46.6–47.3), but off the main thread now.
- Verified: equivalence tests against the old code (`AIDisclosureFlagTests` 20,000 random texts; `NoteDatesNamedTests`; `SearchEquivalenceTests` fixed corpus + random text incl. ß/ẞ/ſ/ﬁ/ς/Kelvin/Ångström/NUL/emoji, drift fuzz with `İ`); memo-vs-fresh tests (`ProjectItemsMemoTests`, `ListPatchTests`), three proven by mutation (key without the note's sheet, without Claude's mark, catalog without the listed notes: each fails). `xcodegen generate`; clean macOS build and iOS Simulator build 0 compiler warnings; 18 focused classes 123 tests 0 failures; full Mac suite (`com.eddie.ecpad.tests.lists`) 1828 tests 1 failure (`OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot`, passed alone) with the sidebar memo, and on the final tree 1827 tests 0 failures; hosted `ECPadPhoneTests` 56 tests 0 failures on the final tree.
- Not verified: the installed app or a device (no real-library numbers; Release timings); ⌘K's debounce and stale-hits display were not driven by typing in a test (snapshot tests cover the first frame; model tests cover the background search and its cancellation).

### Review of the snappiness pass (Fable, 2026-11-14; build 153)
- Six branches merged through `integrate/snappy` into main (47efe638), bump 071982c3: `perf/scan`, `perf/claude-pane` (plus its follow-up 96e6233d), `perf/editor`, `perf/phone`, `perf/background`, `perf/lists-search`. Each worker's own review is above; I read the diffs of the risky parts (single-flight `refresh`, the metadata filter and `OwnWriteLedger`, `scan(reusing:)` and its stamps, `StreamPacer`/`appendStreamed`, `NoteHistoryQueue`, the split binding, the remembered iCloud folder) and looked at the analysis-pane renders. One code conflict (the scan publish: `hasScannedLibrary` and the launch clock, both kept); DESIGN.md merged word by word; todo entries all kept.
- Gates on the merged tree, machine otherwise idle: `xcodegen generate`; full unsigned Mac suite 1847 tests, 0 failures (1754 before the pass), 0 compiler warnings; hosted `ECPadPhoneTests` 63 tests, 0 failures on Simulator 9E7FB995. Signed Release builds for macOS and iOS at 153: 0 compiler warnings, signatures verified, TeamIdentifier 3564WUFN5X.
- Installed on the Mac at 14:45 (graceful quit, 152 kept as `EC Pad-old.app`, 151 archived, in-place rsync, codesign verified, reopened). Before the swap 1164 of 1912 library files were dataless (free disk fell to 15 GB during the six workers' builds); per-file `brctl download` brought all of them back before the install, 0 dataless after. First launch of 153, from its own log: iCloud container resolved in 12 ms, open-library synchronous part 26 ms, first note shown 1138 ms after process start (before the scan), first scan published at 1582 ms (576 notes, 445 ms, 637 read).
- NOT installed on the iPhone Duo yet: devicectl lists 00008160 as unavailable again; the signed iOS Release 153 is staged in the release worktree (`apple/build-release-ios`).
- Not verified: everything that needs him using the installed app (no rescan bursts and `N read` near 0 in the `library` log, the `save note:` line's write time on iCloud, time to first piece in `ai-request`, the feel of streaming at 70 ms batches), the phone on the device (the list in the perf/phone review), the phone UI tap-through suite on the merged tree.
- Left out on purpose, for his decision: the note's own coordinated write off the main thread, a launch cache of the library on disk, an Analysis page on the iPhone, whether Keep as Note closes the Claude pane, mic start off the main thread, optimistic rename/move (rescans are now cheap; measure first), the margin-note re-measure per keystroke (perf/editor item 9, not started), the Claude pane's slide-in transition (skipped: it would re-lay out the note per frame).
- Next (Eddie, 2026-11-14): "run an agent to improve the UI in the UX across the board. Do some research to find out what the latest design principles are and best practices in software design". Research brief written to the session scratchpad (`design-research.md`); the review and plan follow.

## 2026-11-14 — UI/UX pass across the app (from build 153)

Eddie: "run an agent to improve the UI in the UX across the board. Do some research to find out what the latest design principles are and best practices in software design". Research: `tasks/design-research-2026-11-14.md` (86 rules tagged by source strength, 27 unverified claims). Five read-only reviews against it and his standing preferences, from today's 453 renders and the code: `tasks/ux-review-2026-11-14/` (mac-shell, editor, claude, phone, accessibility).

Doing now (objective fixes; nothing here adds a feature, mode or menu):
- [ ] `ux/claude-surfaces`: disabled primary buttons readable everywhere (glass and solid; Write, Unlock), large solid primary monochrome; pane results share the controls' gutter; one name per action (Write It Up, Keep as Note, Configure Claude in Settings…, Note Settings, Show History…); errors in plain words with Try Again; Settings says what Claude really does (it files notes); Go Deeper reads as a button; waiting text says what Claude is reading; Live header says the model once and stops ticking; Enhance and Ask hide Markdown; Insights sent/off states; alignment sweep in the pane; no double dimming.
- [ ] `ux/mac-shell`: the Projects | Folders switcher and filter chips show which is selected; Home marks the open note and shares the 16 pt gutter; no empty "…" on hover; sidebar footer and counts aligned; one title style and one section-header style in the list column; Docs rows aligned, status capitalised; "Not in a project" said once; cards, search results and link cards stop repeating themselves; mic and compose keep their order; File menu regrouped, one menu per note, one name for History; Settings panes stop repeating their tab name, monochrome link, one case.
- [ ] `ux/editor-type`: Read All and History use the editor's line height, headings and link colour; one inner edge inside excerpt boxes; the stray rule above wide-table boxes; the wide-table box keeps the gutter on iPhone; Make Text Bigger reaches 200%; the footer and filing line sit on the text column; the outline does not cut titles; find out whether a short note really opens with its first line far down the window, and fix it if so.
- [ ] `ux/phone`: phone and iPad renders drawn by iOS (UIKit host) so phone changes can be seen, with large-text renders; labeled note bar on iPad and the unfolded Duo, Edit no longer shares New Note's glyph; Mark Up once on the phone; 44 pt targets for the Mark Up review actions and the selection bar; the annotator bar fits the Duo's outer display; no disabled Done while recording; drawer rows grow with large text.
- [ ] `ux/accessibility` (after the four above): 44 pt hit areas on iOS and 20 pt on the Mac for the remaining small controls; VoiceOver hears Claude's answer, a filing and a failed save, and whether a task is checked; Dynamic Type for the fixed pieces; Bold Text; Increase Contrast covers the footer, quotes, bullets, selection and highlights; nothing below the platform's minimum text size; concentric corners.

His to decide (not done; my recommendation in brackets): darker muted grey so it holds on see-through panes [yes, after checking on a dark and a bright wallpaper]; margin notes at rest with full-strength words on a quiet box [yes]; Mac Home without the New Note / Record tiles and See All Notes [yes]; Insights' chat replaced by the pane's one field and answer block [yes]; iOS type sizes on the iPhone instead of the Mac's compact ones [yes]; more space above headings and a larger h3 [preview on a real journal first]; Write It Up as a secondary button on the Claude home [yes]; "voice note" or "voice memo" [voice note]; drop EC Pad's own Light/Dark switch [only if he never forces a mode]; drop the sidebar's version line [yes]; solid fills for controls that sit on the glass columns [try it]; the filing line saying Claude did it [swap the glyph for ✦]; Make Text Bigger also scaling lists and the sidebar [yes, capped at 150%]; the card menu at 9 items by dropping Duplicate [yes]; the project drop box hidden on the iPhone [yes].
- 2026-11-14 16:40: build 153 installed on the iPhone Duo (00008160, `devicectl device install app` from the staged signed Release; `devicectl device info apps` reports 153). The library on the Mac was evicted again during the UI workers' builds (1,168 of 1,912 files dataless at 19 GB free); about 8 GB of rebuildable build output deleted and the per-file download restarted.


### Review: ux/mac-shell (Opus worker, 2026-11-14, from 237b9493)
- Done, one commit each (findings from `ux-review-2026-11-14/ux-review-mac-shell.md` unless named): the switcher's selected half is `mainBg` in an `mdHr` hairline, semibold, the other label muted (255 vs 236 light, 0 vs 47 dark), a selected filter chip gets a 1 pt `iconFg` outline (1); Home marks the open note on the Mac and iPad (3); no hover "…" on rows without a menu (4); Mac Home is a lazy stack on the 16 pt gutter (a Mac `List` adds 8 pt inside its rows that `contentMargins` does not remove, measured; card edge 472 px like a folder list) (5); Settings and the footer lines on the rows' geometry, folder counts in one column (6); the list column's title 17.5 semibold, "Items" in the "Docs" style, "Written by Claude" in the day-header style, two unused tokens gone (7, phone 7); Docs times at one x (505 px both rows), "Docs" uninset on the overview, status shown Idea/Active/On Hold/Done with the file unchanged (8); "Not in a project" chip drops its count while on, 4 pt before a count (9); cards under Today/Yesterday show a time, search previews drop the title, meaning hits show their day as the date, a bare link card says its address once (10 a, b, c preview); chips right after the date on every card (phone 8); mic and compose keep their order (11); File regrouped, Copy Version, Show History… in the note menus, a sidebar note row has the card's menu (12); Settings panes drop the header naming the tab, sentence-case row labels, ink links (13); resting project rows dimmed once (accessibility 2); card press at `pressedOpacity`, filter chips 22 pt tall (accessibility 14, 4).
- Differs: the shortcuts sheet keeps "Show History" without "…", as every entry there drops its ellipsis. "Sort with Claude" got the chips' 4 pt padding too (it sits beside them). The Notion pane's "Create an integration" link is ink as well.
- Gates: `xcodegen generate`; full unsigned Mac suite 1851 tests, 0 failures (one focused run earlier hit the known `ProjectPageTests.testProjectsAreHiddenFromFoldersListsSearchAndTheIndex` noise; it passed in four later runs and the full suite); 0 Swift warnings in this branch's Mac builds; iOS Simulator build (fresh) 0 Swift warnings, hosted `ECPadPhoneTests` 63 tests, 0 failures (Simulator 17C07899).
- Not verified: real glass (snapshots draw it flat: the switcher's mainBg half over translucent glass was reasoned, not seen), hover states (the "…" rule and My Doc's "…" in the chevron's slot), the menu bar itself (no test builds it; `AppCommands` reads no environment), iOS's own type sizes for the Claude header (offscreen phone renders use the Mac's). Offscreen renders draw a capsule's outline with a stray straight segment at its ends (a probe showed it for every capsule stroke variant): a render artifact, not the app.

## Review: `ux/claude-surfaces` (2026-11-14, from build 153)
- Fifteen commits, one per finding (`tasks/ux-review-2026-11-14/ux-review-claude.md` 1–6, 8–11, 13, 14; `ux-review-mac-shell.md` 2; `ux-review-accessibility.md` 2, 4, 10 for the Claude pane and Insights).
- Finding 1 was half right: the pane's "Write" in `window-claude-pane-glass-*` is enabled (asserted in `ClaudePaneGlassTests`); offscreen rendering cannot draw an enabled `.glassProminent` button, so its label lands on nothing. The real bug was the solid path: a large primary fell through to `.borderedProminent` (system accent, disabled label 1.9:1). Now every disabled primary and every solid one is `PrimaryCapsule` (`ThemeGlass.swift`); `GlassTests.testPrimaryActionContrastOnTheRender` measures 4.51 light / 4.82 dark disabled and 19.44 / 17.78 enabled solid on the render. `PrimaryButtonStyle` is gone.
- Pane results (Analysis, Write It Up, Live; Mac and iPhone) share the controls' 16 pt gutter through `EditorController.sidePadding`; measured left edges equal within 0.5 pt in `analysis-pane-project-*` and `live-split-*`; note editors keep their column (asserted).
- Strings: one name per action (Write It Up, Keep as Note, Configure Claude in Settings…, Note Settings), errors in plain words with Try Again, Settings' "what is sent" sentence, specific waiting lines, Live's "Updated just now / N min ago" every 30 s. `ClaudeVocabularyTests` checks the source's literals.
- Differs from the review on purpose: the Google model in Live links "Configure Google AI in Settings…" and its errors say Gemini; the thinking-model row leaves out Live (it has its own picker); the project box waits with "Answering from this project…"; the analysis waiting line counts the project's other notes. Only one animated scroll exists in `InsightsPage.swift`; `ProjectReadAllView`'s is the editor pass's.
- Not verified: an enabled glass primary (offscreen cannot draw it; judged from `window-glass-solid-*` and code), hover fills, the 22 pt hit areas by real clicks (layout asserted, not hit-testing), the answer block's "Answering from this note…" in a render (code and logic only), the installed app.
- Gates (unsigned host, other workers building at the same time): `xcodegen generate`; clean macOS build 0 compiler warnings; full Mac suite 1861 tests, 1 failure, `AppShortcutTests.testMoveToTrashUndoRestores` (reopened note not yet open right after Undo; passes alone, 10/10; not in the brief's noise list, untouched code); focused 21 classes 155 tests, 0 failures; iOS Simulator build 0 compiler warnings; hosted phone tests 63/63 (the first launch was refused "Busy" by the Simulator; passed after booting it).

## Review: editor and reading surfaces (ux/editor-type, 2026-11-14)
- Item 1 (editor.md finding 6) was a real bug, not the harness. A hosted test that lays ContentView out in a titled full-size-content window (`NoteOpensAtStartTests`) showed a short note opening with its first line 387 pt down the window (designed 34 beside the list) whenever SwiftUI made the editor's view after the note had loaded (launch, Focus re-making the view: 397 pt, designed 96); opening into an existing view was right. Causes: the scroll view's automatic title-bar inset (32 pt) arrives on a later pass and AppKit shifted the clip; AppKit moves the clip during sizing before the room above is updated; the frame could be too short for the place. Fixed in `EditorScrollView.contentInsets`, `EditorTextView.setFrameSize` (a note resting at its start stays there; a scrolled note is left alone) and `updateInset` (`fitFrame`). Once the clip rested, a heading note sat 25.5 pt higher than a plain one: TextKit lays no space above a text's first paragraph, so the aligned top no longer takes the heading's space out (`leadingSpaceBefore` removed). iPhone was already right (24 pt, `PhoneNoteOpensAtStartTests`).
- Done: Read All and History in the editor's typography (`Theme.lineSpacing`, `headingScale`; links in ink; month jump through `Motion`); one inner edge in excerpt boxes (prose, From line, grid, picture all 20 pt in; was 39/39/20/0); whole-point box edges (the 46-vs-24 rule over a wide-table box); boxes keep the gutters on an iPhone-width pane (`Theme.boxKeepsGutters`); size range 13–34 (34 pt: Narrow 29.9, Medium 33.1, Wide 41.6 characters per line); footer and filing line on the text column with a legacy scroller (`AppModel.editorScrollerWidth`); outline rows up to two lines; VoiceOver speaks a task's state on the Mac.
- Not done: VoiceOver task state on iOS (the UITextView reads its own text and never calls `EditorAccessibility`; no hidden-markup filtering on iOS at all; that is a larger change); History pane not rendered (no harness; the formula is unit-tested and shared with Read All).
- Typing budgets alone, before → after the box change → final tree: typing-650k 3.95 → 2.71 → 2.71, therapy-typing-top-3mb 2.52 → 1.33 → 1.32, typing-drawn-boxes-650k 7.20 → 7.15 → 7.21 ms (all three classes pass).
- Gates: `xcodegen generate`; clean macOS build and fresh iOS Simulator build, 0 compiler warnings; 23 focused classes 176 tests 0 failures; full Mac suite 1856 tests 0 failures; hosted `ECPadPhoneTests` 64 tests, 2 assertions failed in `PhoneFoldEditorTests.testFoldingKeepsTheNoteCaretAndKeyboard` (the split view started at the note's top), which passed alone and as a class twice; it failed only in multi-class runs (also on the first cold run of three classes). Not attributed to this branch's code (no iOS editor change) but not proven pre-existing either.

## Review: ux/phone (iPhone, the Duo, iPad; 2026-11-14, from 237b9493)
- iOS-drawn renders (new): `PhoneScreenSnapshotTests` (real `ContentView` in a `UIWindow`, `PhoneScreenShell`) writes `apple/build/snapshots/ios/ios-<screen>-<iphone|duo-outer|duo-inner|duo-inner-landscape>-<light|dark>.png` for Home, drawer, list, note, project, Claude sheet, recording, plus `ios-{home,drawer,list}-{iphone,duo-outer}-ax3-light`; `PadScreenSnapshotTests` (iPad Simulator only) `ios-ipad-note-*` and `ios-ipad-project-*`; `NoteBarLabelTests` `ios-note-bar-*`; `PhoneTapTargetTests` `ios-markup-review-*` and `ios-selection-bar-*`. The Mac's `phone-*` renders are documented as AppKit approximations.
- Fixed: the split's note bar names Edit, Mark Up and Claude where it is horizontal (iPad; Duo unfolded portrait: items 37–40 pt → 74 / 112 / 100 pt, all inside 669 pt with the sidebar open or closed; the bar ignores any `Label`'s style, so `NoteBarLabel` draws a symbol-and-title row; landscape keeps `Label`s for the vertical bar); Edit is `pencil`; no "Mark Up with Pencil" under Share on iOS; Mark Up review Accept/Edit/Reject 44 pt bordered, 12 pt apart (iOS); selection bar 34 → 44 pt tall, 28 → 32 pt buttons, 350 → 380 pt wide (iOS; content 376.7 pt, no scrolling at 402 and 466); the PDF annotator's Share and Save PDF to… in one "…" menu (title "Reading" in full at 466 pt); no greyed Done while recording.
- Not changed: drawer rows at large text (finding 15 was already fixed: `rowFrame` is `minHeight` on iOS; the AX3 render shows whole rows). Open Beside's 26 pt portrait step (219 vs 193 pt) is the app's: `EditorTextView.layoutSubviews` sets the offset before the new `textContainerInset`, and UIKit's content resize restores its own position; offset-after-inset levels both at 193 pt (tried, not shipped: `Editor/` is ux/editor-type's). `PhoneOpenBesideTests` records it as an expected failure.
- Pre-existing: `PhoneFoldEditorTests.testFoldingKeepsTheNoteCaretAndKeyboard` passes alone but fails when any test runs before it in the same process (also with 237b9493's app code after `PhoneEdgePanTests`).
- Needs the real device: the iPad bar's titles at 1024 pt with the sidebar shown and nothing in overflow; the Duo's vertical bar in landscape (every item a symbol); the selection bar against the system edit menu; glass legibility of the drawer and Claude sheet over cards (the hosted renders show the content behind them strongly).
- Gates: `xcodegen generate`; 0 compiler warnings (macOS and iOS builds from scratch and every later compile); full Mac suite 1847 tests, 6 assertion failures in 2 tests under load (`ClaudePaneGlassTests`, `JournalNoteTests`), both pass alone; hosted `ECPadPhoneTests` 71 tests, 1 skipped (iPad-only), 1 failure, the pre-existing fold-order one above; `ECPadPhoneUITests` 32 tests, 12 skipped, 2 failures: the known floating-mic one and `testImportToAnnotateFromTheLibraryDrawer` (expects older error copy; the copy in `AnnotateImport.swift` is unchanged since 237b9493). `PhoneSmokeTests` alone: those two plus `testSavePDFToAFolderFromMarkUp` at its cleanup step (the deleted PDF card still listed after 10 s; it passed in the full run).

## Review: ux/accessibility (Opus worker, 2026-11-14, from integrate/ux 65b751af)
- Follow-ups: the fold test's order dependence was a real defect: the remembered sidebar state (`ecpad.drawerOpen`) leaked between hosted tests, and with the sidebar open the unfolded split resized the note after its new view had taken its place; UITextView answers a frame change by restoring an offset it recorded earlier, so the reader went from character 5357 to the top. `EditorTextView` now keeps its place across any size change (frame/bounds), and the fold test runs with the sidebar open and closed, setting the state itself. Open Beside's 26 pt portrait step fixed (offset after inset: both 193 pt). The annotate UI test expects the app's wording. iOS drawer switcher: the selected half was #FFFFFF on #FAFAFA glass (1.04:1), now ink `accent` with an `accentFg` label on iOS (the Mac keeps mainBg). iPhone project page: the 52 pt band was an empty large title (inline bar now); the grey square is the system Paste control (PasteButton) in its default fill, grey with nothing pasteable: a real control, now circular like the "+".
- Accessibility review: 44 pt iOS / 20 pt Mac hit areas through `.touchTarget()` (padding taken back from layout, faces and rows unchanged) on the sites listed in finding 3/4 not done earlier; announcements (`Announcer`: Claude answered / its error, the filing line, Save failed once per failure, ≤ 1 per 0.3 s); Dynamic Type for `uiPlatformFont` and 33 glyphs beside text (`Theme.glyph`), icon columns and the Note/Live capsule and book bars as minimums; Bold Text (`Theme.boldText`, `LegibilityWeightTheme`, `applyBoldText`); Increase Contrast for the four muted look-alikes (now `textMuted`), the selection and light highlights; text floors 10 pt Mac / 11 pt iOS; the conversation field's corner concentric; a contrast test over every text token and surface with the named exceptions.
- Skipped / already done: Note Settings' "…" on iOS is a toolbar item (system-sized); muted project rows, pane text buttons, filter chips, skipped questions, `previousResultOpacity`, the two scrolls, Mac VoiceOver task state and the text-size range were done by the earlier branches. Leave-alone items untouched.
- Only the real device can confirm: VoiceOver actually speaking the announcements (and their timing against other speech); Bold Text on the chrome (SwiftUI weight steps on Helvetica Neue) and the editor's bold face; the largest Dynamic Type sizes beyond accessibility3 (AX5) and the margin notes' boxes at those sizes; the spilled hit areas under a real finger (asserted in layout, not by synthesized touches); the Paste control's look with a file on the pasteboard; the drawer switcher over real glass.
- Gates: `xcodegen generate`; clean macOS build and fresh iOS Simulator build, 0 compiler warnings; full Mac suite 1881 tests, 0 failures; hosted `ECPadPhoneTests` twice in a row, 80 tests each, 1 skipped (iPad-only), 0 failures; `ECPadPhoneUITests` 32 tests, 12 skipped, 1 failure: the known `testTheFloatingMicOpensTheRecordingScreen` (no microphone in the Simulator); `testImportToAnnotateFromTheLibraryDrawer` passes again.
- Follow-up after the merge (2026-11-14): the iPhone project box's Paste control still drew a grey disc beside Send whenever there was nothing to paste. It now shows only while the pasteboard holds a file or a PDF (`ProjectBoxView.holdsFiles`, checked by type, which never raises the paste prompt; re-checked when the page appears, on an in-app copy and when the app turns active). `PhonePasteControlTests`; the `ios-project-iphone-*` renders show the box without it. Merged tree before this: full Mac suite 1881 / 0, hosted phone 80 / 0 (1 skipped), 0 compiler warnings.

### Review: the UI/UX pass, build 154 (2026-11-14)
- What it was: one research brief (`tasks/design-research-2026-11-14.md`), five reviews (`tasks/ux-review-2026-11-14/`), then five branches by Opus workers, each reviewed and merged into `integrate/ux`: ux/mac-shell, ux/claude-surfaces, ux/editor-type, ux/phone, ux/accessibility (their own review entries are above). Merged to main as 000016ed; build bumped to 154 (9503e119).
- Verified on the merged tree: `xcodegen generate`; full Mac suite 1881 tests, 0 failures; hosted `ECPadPhoneTests` 80 tests, 1 skipped (iPad-only), 0 failures; 0 compiler warnings on both; signed Release builds for the Mac and iOS. I looked at the renders myself (Mac sidebar and margin conversation; the iOS-drawn drawer, lists, project page and note bar in light, dark and accessibility3).
- One fix of mine after the last merge: the iPhone project box shows the system Paste control only while the pasteboard holds a file or a PDF (1a7af6fd); before, it drew a grey disc beside Send.
- Installed: Mac at 18:27 (in-place rsync of the signed Release, 153 kept as `EC Pad-old.app`, 152 moved to `EC Pad-152-…`). After relaunch: 0 dataless library files, first note shown 937 ms and first scan published 1398 ms after process start, no errors logged. iPhone Duo NOT installed yet: `devicectl` reported the phone unavailable (CoreDeviceError 4016); the signed build is staged at `~/Code/.worktrees/ec-pad-release/apple/build-release-ios/Build/Products/Release-iphoneos/EC Pad.app`.
- Not provable without the devices: VoiceOver speaking the new announcements; Bold Text and the largest text sizes; the 44 pt hit areas under a finger (asserted in layout only); the iPhone drawer over real glass (in the test render Home's text shows through it); the Paste control's look with a file copied.
- Still his to decide (unchanged from the plan above, nothing done): darker muted grey on glass; margin notes at rest; Mac Home without the New Note / Record tiles; Insights chat as one field and an answer; iOS type sizes on iPhone; heading spacing; "Write It Up" as secondary; "voice note" vs "voice memo"; the app's own Light/Dark switch; the sidebar version line; solid control fills on glass; the filing line's Claude mark; Make Text Bigger for lists; Duplicate in the card menu; the project drop box on iPhone; and new: a frosted backing for the iPhone drawer, and whether the iOS switcher's ink pill is the look he wants.
- 2026-11-15: main pushed to origin (941645fd..fe084496) and build 154 installed and launched on the iPhone Duo (`devicectl device info apps` shows 1.0 (154)).

## Fix: the Duo's sidebar over the list (2026-11-15, fix/duo-landscape-columns)
- Wrong (build 154, the Duo unfolded in landscape, dark): the floating sidebar covered the list column, which started at x = 0 and showed only a clipped strip, over a dimmed note; and a half row showed as a stray mark above the sidebar's footer.
- Why, measured in hosted tests (iPhone 17 Pro Max Simulator, `ContentView` in a window, an 84 pt right safe-area inset standing in for the Duo's bar): the plan was right (over the note at 669 and at 867 usable pt; `splitWidth` is measured inside the safe area), but `.navigationSplitViewStyle(.balanced)` writes `preferredSplitBehavior = .tile` on every SwiftUI update of the split, which also turns the preferred `twoOverSecondary` into `twoBesideSecondary`. UIKit then falls back to "over" with the tile geometry: list `(0, 0, 240 or 300)` with no inset, the sidebar `(10, 62, 220)` on top, the note beside it from x = 240/300, dimmed. Laid out as an overlay from the start, UIKit gives the list `(0, 0, 530)` with its content inset 230 pt past the sidebar (300 pt visible) and the note the whole width under them. Separately, UIKit tiles three columns only while the note keeps about 464 pt (it fell back between the rule's 880 pt and 933 pt; `minimumSecondaryColumnWidth` doesn't lower that).
- Changed: `SplitColumnsStyle` makes the split's own behavior follow the plan (`.prominentDetail` over, `.balanced` beside; both resolve to one view type, so the split survives a flip); the bridge re-shows columns UIKit put away on a size change, reports a split that could not tile (`tileRefused`, checked once the split has settled, from its geometry) so the plan goes over the note there, and a tap on the note dismisses whenever the split actually shows the columns over it. The sidebar's rows fade into its footer (`sidebarFooterFade` mask, Mac too) instead of stopping at a hard edge.
- Not done: letting the list shrink to `listMinWidth` before going over the note. On the Duo in landscape it would not tile anyway: UIKit wants about 464 pt for the note and 867 − 230 − 240 leaves 397.
- Verified: `SplitSidebarButtonTests` (sidebar then list, no overlap, list ≥ 240 pt, a tap on the note closes, in portrait, landscape with the bar, tiled, after hide/show, turning, and 880–933 pt; the split instance survives the flips; the sidebar's last point above the footer has a luminance spread of about 0.06, 0.72–0.94 before), failing on main where they should; `ThreeColumnTests` for the fit rule; renders `apple/build/snapshots/ios/ios-split-duo-inner-{three,landscape-three,sidebar-bottom}-{light,dark}.png` looked at. Needs the real Duo: the 84 pt bar is simulated with `additionalSafeAreaInsets`.
- Shipped as build 155 (2026-11-15): merged to main (9e2e8083); merged tree hosted phone tests 89 (1 skipped), 0 failures, 0 warnings (the worker's full Mac suite on the same tree: 1882, 0 failures). Installed on the iPhone Duo (`devicectl` shows 1.0 (155), launched) and on the Mac at 14:36 (154 kept as `EC Pad-old.app`): 0 dataless library files, first scan published 1744 ms after process start, no errors. Not seen on the device yet: the real bar's safe area and live turning or unfolding.
- The same morning the disk filled in minutes (18 GB to 160 MB) and iCloud evicted 1,634 of 1,912 library files: 55 GB of swap behind the root-owned `PerfPowerServicesSignpostReader` (31 GB), not build output. Eddie killed it (119 GB free again); per-file `brctl download` brought every file back in about two minutes.

## 2026-11-16: no alert when the Therapy project is still downloading (build 156)
- [x] Eddie's screenshot: "Couldn't Update Therapy Project: the shared library setting is still downloading from iCloud" while the footer read "Downloading 1921 from iCloud…". `linkTherapyImportsToProject()` runs on every scan and reported `SharedLibraryFileError.downloading` as a modal alert; it now logs and waits for the scan that follows the download (811763ce, merge f9da2f9a). Real failures still alert.
- Gates (worker, unsigned host): Mac build and iOS Simulator build 0 compiler warnings; full Mac suite 1884 tests, 0 failures; the new test fails with the alert text when the fix is reverted. Not run: iOS Simulator test schemes, a real-iCloud check.
- Installed on the Mac at 11:02 as build 156 (signed Release from the release worktree, 0 warnings, in-place rsync, codesign verified, 155 kept as `EC Pad-old.app`): alive after 12 s, 0 dataless library files, no errors logged, 137 GB free. The Duo stays on 155 (Mac-only symptom; the code is shared but was not installed there).
- [ ] Open: other one-shot background steps can still show the same downloading alert and are never retried ("Couldn't Save Journal Style" once per library open, a new journal day joining its project, meeting-note project entries after a Granola import, the project people refresh, background folder remaps). Each needs a retry before its alert can be dropped; waiting for Eddie's go.

## 2026-11-16: Claude-made cards in Claude's orange (feat/claude-card-color)
- [x] Eddie, on a project's Items: "claude generated documents should be a different color from human generated". One check, `NoteProvenance.isClaudeMade(type, writtenByClaude:)`: a project's Claude Code note, the AI Doc, a ledger note. `NoteCard` takes `claude:`; `ProjectArtifactCard` (project Items, Mac grid and iPhone/iPad rows) and `NoteCardRow` (folder lists, All, Home, search) pass the check; `artifactCard` reads its state's fill, hairline and glyph from `Theme.cardFill` / `cardStroke` / `cardGlyph`.
- [x] Tokens beside `marginNote*`, from the same orange (now `Theme.claudeOrange*` / `claudeInk*`): `claudeCardBg` 8 % / 14 % dark, `claudeCardHover` 12 / 20 %, `claudeCardSelected` 16 / 26 %, `claudeCardBorder` 50 / 45 % (Claude's ink with Increase Contrast), `claudeCardIcon` = `marginNoteFg` (also `ClaudeCodeNoteHeader`'s terminal glyph). Text colors unchanged; muted text ≥ 4.55 : 1 on every wash over mainBg and drawerBg.
- [x] Left out on purpose: highlights notes (other people's words the writer kept), meetings and Granola summaries, and the writer's notes with an AI-disclosure line (tagged "AI recap" but his).
- Gates: `xcodegen generate` ok; macOS build and iOS Simulator build (iPhone 17 Pro Max 9E7FB995) 0 compiler warnings (incremental on `apple/build`); new `ClaudeCardTests` 5/5 (predicate, state tokens, wash steps, AA contrast incl. Increase Contrast, snapshots) and hosted `PhoneClaudeCardSnapshotTests` 1/1. Full Mac suite: 1889 tests, 7 assertion failures in 3 file-watcher/timing tests (`AppShortcutTests.testMoveToTrashUndoRestores`, `LibraryLaunchTests.testAGoneLastNoteWaitsForTheScanAndADatalessOneShowsInICloud`, `OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot`) while two other ECPad builds ran; all three pass alone. Snapshots looked at: `apple/build/snapshots/claude-{cards,cards-iphone,card-states,list-cards}-{light,dark}.png`, `apple/build/snapshots/ios/ios-claude-cards-iphone-{light,dark}.png`.

## 2026-11-16: tables pasted from Numbers and Google Sheets (fix/spreadsheet-table-paste)
Eddie: "I should be able to copy a table from Numbers or Google Sheets and it should format it appropriately." Audited the claim "HTML/TSV/CSV paste becomes GFM" with synthetic fixtures of what those apps put on the pasteboard (`ECPadTests/SpreadsheetPasteFixtures.swift`).
- [x] Paste path: Mac `EditorTextView.paste` (⌘V, Edit › Paste) and iOS `EditorTextView.paste` (Paste, ⌘V) both call `EditorController.pasteTable` with `public.html` and the plain string, before pictures and before the text view's own plain paste (the editor is plain text, so RTF never wins). Not converted: Paste and Match Style, drag and drop, a paste into a cell editor.
- [x] Gaps found and fixed (`MarkdownTablePaste`): a quoted cell with a line break (Numbers and Sheets TSV) split the row, so nothing became a table; a `>` inside a Sheets formula attribute ended the tag and put the formula into the cell; merged cells (colspan/rowspan) shifted the cells after them, and a full-width merged row stopped the whole conversion; empty edge columns/rows from an over-wide selection stayed; prose became tables ("Hi Eddie,\nThanks, …", addresses, "Milk, eggs, bread", tab-indented lines, a column of 1,234-style amounts); a web selection with prose around a table pasted only the table, dropping the prose; the table was glued to the text around the caret (no blank lines, so the next line read as a table row in GFM) with the caret in its last row.
- [x] Now: first row the header, empty edge rows/columns dropped, ragged rows padded, a column whose filled body cells are all numbers is `---:`, its own block, caret on the line after it, one “Paste Table” undo; one row, column or cell, prose with tabs or commas, and HTML with text outside its table paste as text. In-cell line breaks become spaces (the table model has no `<br>`).
- Not verifiable here: the real Numbers / Sheets pasteboards (the fixtures assume `public.utf8-plain-text` TSV from both, `public.html` with `<google-sheets-html-origin>` from Sheets in Chrome and Safari, and no HTML from Numbers, whose RTF is ignored); whether Numbers quotes a lone multi-line cell; the Sheets iOS app's pasteboard.
- Gates (worker, worktree derived data): `xcodegen generate`; macOS build and iOS Simulator build (iPhone 17 Pro Max 9E7FB995), 0 compiler warnings; `SpreadsheetTablePasteTests` 20 (offscreen render `apple/build/snapshots/editor-table-pasted-sheets-light.png`, inspected: grid, Cost and Share right-aligned, prose above and below); hosted `PhonePasteTableTests` 2, 0 failures; full Mac suite 1904 tests, 7 assertion failures in 2 unrelated tests running beside other workers' suites (`JournalNoteTests.testDailyJournalCommand…`, `ProjectPageTests.testProjectsAreHidden…`), both classes 43/43 green when rerun alone.

## Feat: Insert Table on the iPhone (2026-11-16, feat/iphone-insert-table)
- Asked: "allow me to make a table in a note". Before: Mac and iPad had Format › Insert Table ⌥⌘T (iPad with a keyboard), the iPad its shortcut bar's “Table” (`installTableAssistant`), both had HTML/TSV/CSV paste and typed pipe syntax; the iPhone had no visible way (UIKit shows `inputAssistantItem` only on the iPad). The note “…” menu was not used: it is at 9 items on the iPhone with Library AI on, and it holds note-level commands, not inserts at the caret.
- [x] The iPhone's edit menu at a caret offers “Insert Table” first (`insertTableMenuActions`, pure `InsertTableEntry`): phone idiom, editable note, no selection, not inside a table; it calls `insertTable()` (caret in the first cell, one “Insert Table” undo). Not on the iPad (its shortcut bar has it) nor the Mac (unchanged; its right-click menu has no Insert Table).
- [x] Tests: `EditorTableTests` (insertTable caret + undo + read-only; the policy), `PhoneInsertTableTests` (hosted, real `UITextView`), `PhoneInsertTableUITests` (the real edit menu; renders `apple/build/snapshots/insert-table/*.png` looked at).
- Gates: `xcodegen generate`; clean macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite (EC Pad open: `com.eddie.ecpad.tests.inserttable`) 1884 tests, 3 assertion failures all in the known `OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot` noise (`OwnWriteTests` alone: 5 of 5); hosted `ECPadPhoneTests` 91 tests, 1 skipped (iPad-only), 0 failures; `PhoneInsertTableUITests` 1 of 1. Not seen on a real iPhone yet.

## 2026-11-16: Claude's work in the pane survives a quit, a crash or a force quit (fix/claude-work-survives-quit)
- Eddie: "if the app stalls or quits, i have to rewrite the claude analysis to see the previous work" (screenshot: project "Olto 2027 Price", its Highlights page open, the ✦ Claude pane showing only the highlights notice, Go Deeper, the field, Write It Up and Note Settings).
- Diagnosis: Go Deeper's analysis (`NoteAnalysisController`), the pane's “Ask or tell Claude” answers and the project box's answers (`ReadingExchange` ×2) were memory only by design (DESIGN: "Memory only", "in memory only, cleared by another note"); nothing reached disk at any point, so a quit, a crash, a force quit after a stall, or simply opening another note lost them. The Highlights page never has a reading (excluded from Claude's reading of the owner's notes, by design), so with the answers and the analysis gone the pane showed only the notice. Readings, margin notes, margin conversations, Write It Up drafts (finished ones), session analyses (written into the note) and the Insights chat were already on disk.
- [x] Records in the existing `ConversationStore` folder (`Intelligence/<key>/conversations/`, device-local Application Support, not iCloud): new `ConversationScope` kinds `noteAnswers` / `projectAnswers` / `noteAnalysis` under fixed ids (`recordID`), `ChatMessage.interrupted` (omitted when nil). Builds before this skip the new files; the Insights list shows `.library` only.
- [x] Answers: written when asked, at the first words and at most once a second while streaming (marked interrupted), and when finished; restored when the note opens / the project's answer view shows; an answer cut off comes back as the question, the words that had arrived and "Claude's answer stopped before it finished." with Try Again; records follow moves and renames (`remapConnection`); a margin note keeps the note's earlier answers as history.
- [x] Analysis: the first piece and at most once a second (interrupted, after the earlier finished analysis, which stays until the new one finishes), then the finished text; restored when the note opens (never over a run in flight); cut off with an earlier analysis: that one, usable, with "A newer analysis of this note stopped before it finished."; with none: what had arrived with "The analysis stopped before it finished. Analyze again for the whole analysis." and no Add to Note / Keep as Note. Keep as Note removes the record.
- [x] Project box: Ask Again after a relaunch gathers the project's material again (it was empty before).
- Decided by Eddie (2026-11-16): keeping Claude's pane work on the device is fine, so the 2026-10-15 "nothing stored outside the notes" rule is reversed for it (device-local Application Support only; no iCloud sync approved). Losing a first Write It Up draft that dies mid-stream is fine: no work wanted (finished drafts and the draft behind a revision already survive).
- [ ] Not done: records of notes inside a moved or renamed folder stay under the old paths (single-note moves and renames, Trash and Put Back, and a renamed project's box answers are followed); records are never pruned.
- Gates (unsigned host, separate bundle id; the live EC Pad untouched): `xcodegen generate`; clean macOS build 0 compiler warnings; fresh iOS Simulator build 0 compiler warnings; full Mac suite 1893 tests, 4 assertion failures all in `ClaudePaneGlassTests.testTheClaudePaneIsOnTheSidebarsGlass` (the known window-server pixel sampling under load, also on builds 143 and 2026-11-14; it passed alone, with the 64 tests of the touched classes). Hosted `ECPadPhoneTests` 89 tests, 1 skipped, 0 failures. Fail without the fix: with the store switched off (memory only, as before) the 9 loss tests (`ClaudeWorkSurvivesTests` ×8, `ProjectBoxTests.testAProjectAnswerComesBackAfterTheAppDies`) and the updated `ClaudeReadingTests` one fail (50 assertion failures); the older-files test fails only with the Insights filter removed. `ClaudeReadingTests`' "nothing is stored" test now asserts the note's one record and its return. Render: `apple/build/snapshots/claude-answer-stopped-{light,dark}.png`.
- Correction (coordinator review): the `claude-answer-stopped-*` renders in `apple/build/snapshots` showed an EMPTY pane. They had been overwritten at 12:23 by my last "fix switched off" run (store returning nil), which still rendered after its failed assertions; the 11:52 render I had looked at showed the block. The product shows the work; the picture on disk did not. Fixed: renders are now the whole window (`ContentView`, `DraftTests.renderWindow`) and are written only when the restored work is presented, so a failing run writes none (checked: a store-off run left them untouched). New renders, looked at light and dark: `claude-relaunch-answer-*`, `claude-relaunch-answer-stopped-*`, `claude-relaunch-analysis-*`.
- [x] Found while checking: with the pane already open on its home, opening a note with a saved analysis left it behind Go Deeper. Now a pane open on its home switches to the note's analysis when the note opens (as ✦ Claude does). The views' gates moved to the model (`showsClaudeAnswerBlock`, `showsAnalysisResult`); `testThePaneShowsTheRestoredWorkWhenTheNoteOpens` asserts both entry paths and fails at the switch without it.

## Table speed and bugs audit (2026-11-16)

Eddie: "the table functionality is very slow and buggy". Branch `fix/table-speed-and-bugs` (rebased on main d351c95b).

- [x] Measure first: `TablePerformanceTests` (Mac, offscreen 1000 x 800): a ~3,000-line note with no table, one 3 x 4, one 8 x 60, ten 5 x 12.
- [x] Text loss: an open cell's words were never saved (note switch, outside reload, quit); editing a formatted cell stripped bold/italic/code/links (link addresses lost).
- [x] Crash: a cell starting or ending with an emoji (a surrogate pair next to its pipe) crashed the parser, so the app on opening the note.
- [x] iOS data bug: programmatic edits off first responder went through `UITextView.replace`, which turns every `---` into an em dash (tables stop rendering).
- [x] Rendering: typing on the line right above/below a table split it; a lone backtick ended a table early; a small table kept its old font after a font/size change; horizontal scroll reset on every commit.
- [x] Speed: arrow keys and every cell move parsed the whole note; every table edit re-shaped every cell; every redraw typeset every cell.
- [x] Rough edges: Insert Table caret before "Header 1"; iPhone toolbar read Edit while a cell had the keyboard; Down on a wrapped line above a table jumped into it.

### Performance (Mac, Debug test build, ms, medians; main vs branch run back to back, load average 100-120 from other sessions)

| Measure | none | 3 x 4 | 8 x 60 | ten 5 x 12 |
| --- | --- | --- | --- | --- |
| Down arrow in prose | 6.3 → 0.05 | 8.3 → 0.05 | 12.7 → 0.06 | 32.6 → 0.05 |
| Open a cell | | 7.2 → 0.7 | 11.7 → 0.7 | 12.7 → 0.6 |
| Commit a cell (+ frame) | | 10.0 → 3.2 | 64.8 → 25.7 | 19.9 → 6.5 |
| Tab after an edit (+ frame) | | 29.8 → 3.7 | 98.1 → 25.1 | 57.3 → 7.0 |
| Return adds a row | | 29.2 → 2.9 | 96.7 → 24.6 | 56.7 → 6.7 |
| Insert row / delete column / align | | 9.4 / 9.2 / 9.4 → 2.7 / 2.4 / 2.8 | 64.2 / 49.7 / 58.2 → 23.0 / 21.4 / 23.6 | 20.1 / 18.3 / 19.1 → 6.2 / 5.0 / 6.3 |
| Frame with the table on screen | | 1.9 → 1.4 | 8.2 → 3.3 | 2.9 → 2.9 |
| One-row band of the 8 x 60 grid | | | 2.8 → 0.19 | |
| Scroll frame, worst | 2.2 → 1.6 | 3.9 → 2.3 | 8.5 → 4.2 | 8.2 → 3.9 |
| Style the rest on open | 10.0 → 9.9 | 11.9 → 11.6 | 88.8 → 57.4 | 56.4 → 44.6 |
| Prose keystroke far / right above a table | 0.69 / – | 0.70 / 0.88 → 0.73 / 0.79 | 0.73 / 3.5 → 0.74 / 1.1 | 0.73 / 1.1 → 0.74 / 1.0 |

Unchanged (fine): open (load 130-180, layout-all 53-59), a keystroke in a cell (0.1). Left: an 8 x 60 table edit still costs ~22-25 ms, mostly the prose line styler restyling its 62 source lines before the table overwrites them (styling only lines outside a parsed table would need the highlighter to parse first; not done).

### Review
- See the branch's commits; each fix has a test that failed before it (`TableBugTests`, `TablePerformanceTests`, `PhoneTableEditTests`), except the glyph-run lookup (behavior unchanged, existing fold tests).
- Gates on the rebased branch: `xcodegen generate`; clean unsigned macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings (one iOS warning from the cell editor's `becomeFirstResponder` override fixed before commit); full unsigned Mac suite 1928 tests, 4 assertion failures all in `ClaudePaneGlassTests.testTheClaudePaneIsOnTheSidebarsGlass` (a pixel read of the Claude pane's glass, not table code), which passes alone; hosted `PhoneTableEditTests` 5/5, `PhoneInsertTableTests` 2/2, `PhonePasteTableTests` 2/2 on the Simulator. Snapshot `apple/build/snapshots/editor-table-editing-light.png` looked at.
- Not done: the line styler's cost on large table edits (above); GFM delimiter cells shorter than `---` (`|-|-|`) still read as text; a cell's `_em_`/`__x__` is written back as `*em*` when the cell is edited.

## 2026-11-16: Open in Claude Code no longer says Claude Code isn't installed (fix/open-in-claude-code)
- Wrong: the project menu's Open in Claude Code (Mac) always showed "Claude Code Isn't Installed — Claude Code isn't installed; the command is on the clipboard." although `claude` is installed at `~/.local/bin/claude` (a symlink into `~/.local/share/claude/versions/`).
- Root cause: `openInClaudeCode` first asked `SystemClaudeCodeLauncher.isInstalled()`, which ran `FileManager.isExecutableFile(atPath:)` on paths in the real home folder. The Mac app is sandboxed (`com.apple.security.app-sandbox`), the sandbox denies those checks, so the answer was always false. From inside the sandbox the app can never know whether `claude` exists.
- Fix: the app stops checking. It always writes the `.command` file and asks Terminal to open it; the script (Terminal, the person's own login shell, outside the sandbox) takes `command -v claude`, else the first executable of `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.npm-global/bin`, `~/.bun/bin`, `~/.volta/bin` (`~/.local/bin` is often on the PATH only in `.zshrc`, which a non-interactive login shell does not read), and `exec`s it with `--add-dir <library>`; with none it prints the "isn't installed" line and leaves a shell open in the project. Gone: `isInstalled()`, the alert, `claudeCodeMissing`, the clipboard copy and `ClaudeCodeHandoff.command`.
- Verified: `ProjectHandoffTests` run the generated script under `/bin/zsh` with a temporary HOME holding a fake `.local/bin/claude` and PATH `/usr/bin:/bin` (it ran in the project folder with `--add-dir <library>`; paths with a space and an apostrophe), and with no `claude` anywhere (`SHELL=/usr/bin/true`: prints the line, exits). No Terminal, no real `claude`; with the old `command -v`-only script the same setup prints "isn't installed". `ProjectHandoffTests` 5/5. XcodeGen; unsigned macOS and iPhone 17 Pro Max (iOS 26.5, by id: the name alone now resolves to the latest OS, which has none) Simulator builds with 0 compiler warnings; full unsigned Mac suite 1886 tests, 3 failures all in `LibraryLaunchTests.testLaunchFillsSnapshotAndDrawer` (load average ~70 during the run), which passes alone (class 8/8). A dry run of the script in a real login shell (exec replaced by echo) resolves `~/.local/bin/claude`. Not run: the real menu item in the installed app.
- Shipped as build 157, with the work merged on main since 156 (Claude-made cards in Claude's orange, tables pasted from Numbers and Google Sheets, iPhone Insert Table, Claude's pane work surviving a quit, `fix/table-speed-and-bugs`). Gates on the merged tree (`40695eff`; conflicts only in `DESIGN.md` and this file, both sides kept): `xcodegen generate`; clean unsigned macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite (`com.eddie.ecpad.tests.ship157`, EC Pad open) 1940 tests, 0 failures.
- Installed on the Mac at 15:47 as build 157 (signed Release from the release worktree, 0 warnings, in-place rsync, codesign verified, 156 kept as `EC Pad-old.app`; 2 dataless `.ecpad/history` files downloaded with `brctl download` before the swap): alive after 10 s, 0 dataless library files, no app errors logged, 102 GB free. The Duo was not installed.
- [ ] Not verified yet: Eddie clicking Open in Claude Code on a project in the installed build (Terminal should open with Claude Code in the project folder).

## 2026-11-17 — Read Later from Personal OS (branch feat/read-later)
Articles Eddie saves to Read Later in Personal OS arrive as Markdown notes in `Read Later/` to highlight and mark up. Needs Personal OS branch `feat/reader-api-for-ec-pad` deployed (token-authorized list, item with `markdown`, paging).
- [x] `ReadLaterClient` (`PersonalOS/`): list pages (`limit`, `cursor` → `nextCursor`) and one article, on the capture client (bearer token, ephemeral session, no redirects); malformed ids never requested.
- [x] `ReadLaterSync`: every unarchived item once into `Read Later/<Title>[ n].md` (`# Title`, byline · site · [Original](url) · Saved date, then the article; a first heading repeating the title dropped); shared ledger `.ecpad/read-later.json` (id → path, saved date, hash, url); another device's note adopted by its Original link; never written twice; deleted/trashed tombstoned once the disk and the last scan agree; a unique same-named note of ours followed; no-text items wait (15 min doubling to a day, 8 tries, logged).
- [x] `ReadLaterController` + `ReadLaterAppModel`: Mac only, after the library's first scan, every 15 min, on coming back (5 min quiet), Sync Now; failed runs wait 30/60/120 min (6 h on a 404); `read-later-sync` logs counts and error kinds; moves/trash on any device remap the shared ledger (`remapConnection`).
- [x] Settings › Personal OS › Read Later: Sync Now and one status line (last sync · N articles, the error, or "Save a capture token above…"); nothing before the first run.
- [x] Articles stay out of Library AI's index/Insights, note activities and the dating export (`readLaterPaths`); Claude's per-note help, Highlight, comments and Mark Up work on them.
- [x] Tests: `ReadLaterTests` (client paging/decoding, note rendering, two devices + adoption, edits kept, tombstones, moves, empty-body retry, back-off, test host never reads the token, highlights anchor and survive a sync, offscreen render `read-later-note.png`).

### Review
- Remote pictures draw once fetched (≤ 10 MB) and tables as the grid, so the converter keeps both; images are their own paragraphs so the editor draws them.
- Not verified: a live run against production (the Personal OS change is not deployed). After deploy: Sync Now on the Mac, then `/usr/bin/log show --predicate 'subsystem == "com.eddie.ecpad" && category == "read-later-sync"'`.
- Not in this version: write-back (read/archived) to Personal OS.

## 2026-11-17: Analyze and Synthesize, two items in the Claude pane (feat/analyze-synthesize)
Eddie: "I miss the Claude analyze feature. I think it should be Analyze and Synthesize as separate items."
- [x] Analyze's prompt takes the note apart (what it says, patterns, assumptions, tensions, gaps); the cross-note "Against the rest" section moves out.
- [x] Synthesize: the same page and controller with a mode (`NoteAnalysisMode`), its own prompt, scope (project · related notes · all notes), saved record (`noteSynthesis`), `## Synthesis (Claude)` section, quotes checked against their cited notes.
- [x] Mac pane home: Analyze and Synthesize buttons replace "Go Deeper ›"; the page says Analysis or Synthesis.
- [x] iPhone and iPad: the same two buttons on the Claude tab, opening the page full screen.
- [x] Tests (routing, prompts, default scopes, persistence and migration, waiting lines), snapshots light/dark, DESIGN.md, Review.

### Review
- Before: the Analysis tab of the pane's segmented picker (2026-11-02, 55b807bb etc.) was put behind a muted “Go Deeper ›” button by 6e27e32f (2026-11-12, “one screen, not five tabs”), Mac only; iPhone/iPad (6b1b3391) had none. No Synthesize entry ever existed; the project AI Doc (`ProjectSynthesisEngine`, a652b83e) is an automatic project-wide file, not per note.
- Commits: 1685c129 (Analyze's prompt takes the note apart), e0f4f6e8 (Analyze and Synthesize on the Mac: `NoteAnalysisMode`, `noteSynthesis` controller and record, `SynthesisQuotes`, related-notes scope, `## Synthesis (Claude)`), 4f26ef54 (iPhone and iPad: the same items, `PhoneAnalysisView`), then these docs.
- Synthesize reuses the analysis page, controller class, streaming, persistence, Add to Note / Keep as Note and the AI Doc's material (`projectSynthesisItems`, My Doc, AI Doc) and citation style; not the AI Doc's output path (project-wide, automatic, one file per project, so it can't hold a per-note result over related notes or the library).
- No menu lists the analysis (File's “Analyze Session with Claude” is the automatic therapy analysis), so no menu changed.
- Fixed on the way: `SessionAnalysisEngine.removing` crashed (range out of bounds) on two analysis sections that touch with the later one at the end of the note; touching sections are now cut together.
- Gates: `xcodegen generate`; macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full Mac suite 1949 tests, 0 failures; `ECPadPhoneUITests` scheme: hosted 100 (new `PhoneAnalysisTests`), 1 skipped, 0 failures; UI 33, 12 skipped, 1 failure = the known `testTheFloatingMicOpensTheRecordingScreen` (no microphone in the Simulator).
- Renders: `apple/build/snapshots/analyze-synthesize-{home,analysis,synthesis}-{light,dark}.png`, `analyze-synthesize-synthesis-empty-light.png`; iOS `phone-analysis-tab`, `phone-analyze-page`, `phone-analyze-result`, `phone-synthesize-result-{light,dark}` (Simulator tmp).
- Not verified: a live Claude run in the installed app (the prompts' real output, quote marking against real replies). Seen in renders, already in `main`: a long result loaded into a freshly built pane (relaunch onto a saved result) sits ~240 pt low, in Analyze too (`EditorController` stays-at-start). Left alone; it belongs to Editor/.

## 2026-11-17: build 158 (Read Later, Analyze and Synthesize, on top of 157)
- 157 was already on the Mac (branch `ship/157`, Open in Claude Code; never merged to main), so this release is 158, built on `ship/157` (cbffbccd) + `feat/read-later` (merge d797c92c) + `feat/analyze-synthesize` (merge b94fb8a7); bump 5de02ced. Conflicts only in this file (both sides kept); `AppModel.swift` auto-merged and the two features touch separate parts of it. Branch `ship/158` holds the release.
- Gates on the merged tree (before the bump): `xcodegen generate`; clean unsigned macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite 1970 tests, 0 failures; `ECPadPhoneUITests` scheme: `ECPadPhoneTests` 100 tests (1 skipped), 0 failures; `ECPadPhoneUITests` 33 tests (12 skipped), 1 failure, the known `testTheFloatingMicOpensTheRecordingScreen` (no microphone in the Simulator).
- Shipped as build 158: Open in Claude Code always opens Terminal (from 157), Read Later articles from Personal OS as notes in `Read Later/`, Analyze and Synthesize as two items in the Claude pane.
- Installed on the Mac at 10:13 as build 158 (signed Release, 0 warnings, in-place rsync, codesign verified, 157 kept as `EC Pad-old.app`, 156 archived as `EC Pad-156-20261117-101314.app`; 0 dataless library files before and after, 83 GB free): alive after 12 s, first note shown 1139 ms after process start.
- Installed on the iPhone Duo (EC PRO, 00008160-001544692270000A) at 10:18 as build 158 (signed Release-iphoneos, 0 warnings; devicectl reports 1.0 (158); the first `devicectl install` hit a transient NWError 54 connection reset, the second succeeded). Not launched on the phone.
- [ ] Read Later's first live sync at launch (10:13:18) failed: `Read Later sync failed (1 in a row, next automatic run in 30 min): PersonalOSCaptureError.token.` (Personal OS answered 401/403 to the capture token). The activities upload has failed the same way since at least 03:34 (12 runs in a row on 157), so the saved capture token looks rejected everywhere, not just by the new reader route. `Read Later/` holds 0 files. Next: re-save the capture token in Settings › Personal OS, then Read Later › Sync Now.
- Seen after launch, not from this release (`ProjectSynthesisController` unchanged): Project synthesis on a 34-item project (76,081 input characters) hit "output token limit reached" twice and stopped (`invalidResponse`).
- [ ] Not verified by hand yet: Open in Claude Code on a project; Analyze and Synthesize in the Claude pane with a live Claude reply.

## Project “+” records a voice memo; Link Granola Folder in “…” (2026-11-17, Eddie)
- [x] The project's “+” › Record Voice Memo: the Mac's sheet with the project as destination, already recording on iPhone/iPad (`AppModel.recordProjectVoiceMemo`); the rows are `ProjectAddButton.Item` (New Note, Record Voice Memo…, Add Granola Meeting…, Add Link…, Add Files…).
- [x] The project's “…” offers Link Granola Folder… until a folder is linked (`ProjectGranolaFolderMenu.offersLink`), then the Granola Folder submenu as before. It left the “+” (a setting, not an item; “+” showed it twice once linked).
### Review
- Commit 2aaa3a91. Tests: `VoiceDestinationTests.testTheProjectAddMenuRecordsAVoiceMemoIntoThatProject`, `ProjectGranolaFolderViewTests.testTheMoreMenuOffersTheLinkUntilAFolderIsLinked`.
- Gates: `xcodegen generate`; unsigned macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite 1940 tests, 0 failures.
- Not verified on screen: the menus themselves were not opened in a running app (no desktop driving); the rows are checked through their model (`Item`, `offersLink`).

## 2026-11-17: a Read Later project (feat/read-later-project)
Eddie: "there should be a read later project." Read Later (build 158) showed only under Folders; a project collects its articles, which stay in `Read Later/`.
- [x] Project: after each finished Read Later run (Mac) `Projects/Read Later` is made once through `LibraryStore.createProject` (as New Project), or a project of that name adopted; the shared ledger records it (`project`: folder, created, `removed`).
- [x] Listing: every imported article not listed yet goes into it through `updateProjectFile` + `ProjectFile.adding` (only its own lines), oldest saved first: the articles imported before (one-time backfill) and each run's new ones; the ledger marks each `listed`, so one he takes off stays off and two Macs never list one twice.
- [x] Deleted project: never made again (the ledger's `removed`, logged once); articles keep arriving in `Read Later/`; Put Back makes it active again. A rename is followed (`remap`).
- [x] Claude's filing: the Read Later project is never offered, an answer naming it files nothing, an article is never filed (`isReadLaterArticle`), and `Read Later/` is never a folder destination.
- [x] Automatic project AI: the AI Doc's watch list, kinds and tags leave the project out (no Claude request, its material never built). Explicit Update, Ask, Analyze and Synthesize still read its articles (`projectSynthesisItems` filters only `isExcludedFromAI`, which never held Read Later).
- [x] Tests `ReadLaterProjectTests` (made once, backfill, new import, removed stays off, deleted not remade, two Macs, filing both ways, no automatic AI Doc request, explicit Synthesize reads the articles, build 158's ledger read and a rename followed); DESIGN.md.
### Review
- Commits 609adc59 (feature + `ReadLaterProjectTests`), b59cc006 (docs), merge 64ec0cf5, bump 31a28a1e.
- Gates on the branch: `xcodegen generate`; macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite 1992 tests, 1 failure, in the new explicit-Synthesize test (it assumed the AI Doc's item order; now compares titles as a set), then `ReadLaterProjectTests`, `ReadLaterTests`, `AutoFileTests`, `SortWithClaudeTests` × 3 iterations: 132 tests, 0 failures. No iOS views touched, so no `ECPadPhoneUITests`.
- Gates on the merged tree (main fd640c68 + branch): macOS and iOS Simulator builds 0 warnings; full Mac suite 2002 tests, 1 failure, `HandwritingTests.testTypingAboveInkInALongNoteStaysCheap` (a timing bound, 14.08 vs 13.51, load about 60), passing 11/11 when the class ran alone.
- Shipped as build 161 (signed Release, 0 warnings, macOS and iOS). Mac at 12:05: graceful quit, 160 kept as `EC Pad-160-20261117-120525.app` in the backups folder, in-place rsync, codesign verified, reopened; alive after 12 s; 2 dataless library files before, 0 after, 78 GB free; no errors in the app's log. The launch run's `read-later-sync` lines: 16 listed, 0 written, 2 waiting for text, 14 imported in all; "Read Later project created."; "Read Later project: 14 articles listed, 0 already there." `Projects/Read Later/` holds `project.md` and `CLAUDE.md`. iPhone Duo (00008160-001544692270000A): installed first try, `devicectl` reports 1.0 (161), not launched.
- Known gap: a device still on build 160 or earlier (the iPad, if it has not been updated) that moves or trashes a Read Later note rewrites the ledger with its older format and drops `project` and `listed`; the Mac then adopts the existing project by name (no duplicate) but would list again an article he had taken off, and would make the project again if he had deleted it. Update every device to 161.
- [ ] By hand: the Read Later project on the iPhone and iPad (Projects); its AI Doc row says “Claude has not written this yet.” and writes only on a click.

## 2026-11-13 — Mark Up saves to its note; Claude types out handwriting (branch `feat/markup-autosave`)
Eddie (iPad Mark Up screen: Cancel · Mark Up · “…” Save for Later / Save PDF to… / Share · Revise with Claude, “1 markup copy waiting”): “when i mark up a note, claude should take my notes and type them out. i should also be able to save a markup of notes. right now i just see save for later, save as a pdf, etc. it should just be saved automatically to that note”.

Design: a note's markup is the newest waiting `.overlay` package whose `notePath` is the note (`MarkupStore.noteMarkups`; same `markup.json`, one optional `modified` key). No file is rewritten to migrate: every existing Save for Later copy is read by that rule, so the newest becomes its note's markup and any older ones stay in the inbox (Open, Apply with Claude, Save PDF to…, Discard) until opened (then they are newest) or discarded.
- [x] 1a. Store/controller: `modified` stamp; `noteMarkups` (newest wins, by `modified ?? created`, then id); `inboxPackages` (iOS leaves note markups out: the note's Mark Up opens them; the Mac, which has no Mark Up mode, keeps listing them); sidebar count from the inbox; debounced autosave (600 ms, as handwriting); `remap` (rename, move, Trash, restore) and removal on Empty Trash.
- [x] 1b. Mode: Mark Up opens the note's markup with its ink; strokes save 600 ms after the pause, with the note's save (`flushSave`: background, leaving) and on Done; highlights recorded at Done / leaving / Revise / Share / Save PDF to… (as before, never on each pause); erasing every mark removes the package. Cancel → Done (nothing is discarded by leaving); “…” = Save PDF to…, Share, Delete Markup (asks first). Save for Later and the note's “N markup copy waiting” banner go.
- [x] 1c. Lifecycle: a note's markup is never marked applied after Revise with Claude (so never hidden or cleaned up); the 30-day cleanup stays for applied Mac/paper copies and discarded ones.
- [x] 1d. A note with marks: the Mark Up button shows the filled symbol and says “Has marks”.
- [x] 1e. Tests (Mac: store rule, inbox, cleanup survival, remap, Empty Trash, autosave debounce; phone hosted: autosave + restore per note, Done, Delete Markup), DESIGN.md, gates, commit.
- [x] 1f. (2026-11-16, Eddie: “mark up not being saved on duo — i thought we fixed that with the checkmark that saves markups”; this branch was never committed, so shipped builds still keep ink only in memory until Save for Later.) Finished on current main: Mark Up tapped before the library's first markup list is read finds the note's markup on disk (`MarkupController.storedNoteMarkup`), a pause's save during an in-flight list read re-reads so the stale list cannot drop it (`saveOverlay`), and the note closing while marking up (moved, trashed elsewhere) goes through `endMarkUpBeforeLeavingNote`. Hosted Duo test: ink drawn and unfolded mid-pause, drawn and folded mid-pause, drawn and sent to the background mid-pause, then a fresh launch on the library: every mark back, nothing named Save or Done tapped.
- [x] 2. (Not started: deferred, see the review) Revise with Claude types out handwriting: a `transcribe` kind in the same revision prompt/schema (handwritten prose → typed exactly, placed after the paragraph it was written under, never replacing text; editing marks stay edits/cuts/moves); applied as an insertion at that paragraph's end; review card “Typed Out” showing only the new text; tests (mocked stream), DESIGN.md, gates, commit.
Review (2026-11-17). Rebased by fast-forward onto main 9874c94b (stash popped; conflicts in EditToolbarButton, PhoneSmokeTests, DESIGN.md, todo.md resolved keeping main's behaviour; backup of the uncommitted work and the part-2 test in `~/Code/.worktrees/ec-pad-markup-autosave-backup-2026-11-16/`). Part 1 was already written in the uncommitted work; added here: `storedNoteMarkup` (launch race), the in-flight-reload re-read in `saveOverlay`, `closeSheet` ending Mark Up through the save, main's newer test moved from `discardMarkUp` to `deleteMarkUp`, two Mac race tests and the hosted Duo test above. Root cause on shipped builds: Mark Up's ink lived only in the canvas until Save for Later / Save PDF to… / Share / Revise / another note opening; `flushSave` (scene inactive, background) never wrote it, and Mark Up on the note always began a new, blank package, so even saved ink came back only through the inbox.
- Gates that finished: `xcodegen generate` ok; clean macOS build 0 warnings; clean iOS Simulator build (iPhone Duo 136A66CB) 0 warnings; build-for-testing both platforms 0 compiler warnings (one `appintentsmetadataprocessor` notice, not a compiler warning). Full unsigned Mac suite (`com.eddie.ecpad.tests.markupautosave`): 1922 tests, 0 failures. Mac markup/handwriting/highlights classes: 198 tests, 0 failures. Each new test was seen failing with its fix reverted (Mac: both race tests; hosted: without the autosave the fold, leave and relaunch checks fail; without `flushMarkUp` in `flushSave` the leave check fails).
- Hosted `PhoneMarkupOverlayTests` alone on the Duo: 9/9, two runs. Full hosted `ECPadPhoneTests` on the Duo: 95 tests, 1 skipped, 14 assertion failures in 7 tests: `NoteBarLabelTests.testTheSplitsNoteBarNamesItsActions`, `PhoneInsertTableTests.testTheCaretsEditMenu…`, `PhonePasteTableTests.testPasteMakesItsOwnBlock…`, `SplitSidebarButtonTests` landscape ×3 (all six also fail in the same full run on main 92d524ae: 97 tests, 9 failures; InsertTable and PasteTable pass alone), and `PhoneMarkupOverlayTests.testInkStaysOnItsWordsWhenTheDuoFoldsAndUnfolds` plus the new `testDuoInkIsKept…` at its “on the inner display's note” check: after an unfold in full-suite order the canvas is on a text view not in the window (the editor's `textView` points at a view SwiftUI made and never showed). Both pass in their class alone; the old test passed in main 92d524ae's full run and was recorded failing in a full run before (above, 2026-11-12). The ink itself was saved in every run (the new test's storage checks passed). Not settled: whether that is a regression of this branch or a full-run order effect; the clean comparison (the full run on base 9874c94b) was stopped unfinished. Flushing the pending save at the size-class change did not change it and was reverted.
- Not run: the remaining Simulator runs and `PhoneSmokeTests` (one assertion edited) were waived by the owner on 2026-11-17 (“just install it skip the sim”). Part 2 (`transcribe`) had no app code, only a test file: left out, kept in the backup.
- 2026-11-17: build 159 (9818ed69 on `integrate/markup-autosave-159` = release line 158 + main 794a6180 + `feat/markup-autosave`) installed on the iPhone Duo (`devicectl` reports 1.0 (159)). Merged tree: macOS and iOS builds 0 warnings; full Mac suite 1983 tests, 8 assertion failures in 5 tests under load 200–315, each class passing alone; markup/handwriting/highlights/Read Later/Analyze classes 204 tests, 0 failures. Simulator runs waived by Eddie ("just install it skip the sim"): no hosted phone or UI tests on the merged tree. Open: after an unfold mid-Mark Up in the full hosted run on the branch, the canvas sat on a text view not on screen (ink saved; both fold tests pass alone); to check on the device. Not on `main` yet (main checkout had another session's uncommitted todo edits); the Mac is still on 158. Part 2 (Claude types out handwriting) not started.

## 2026-11-17 — Send to EC Pad from Chrome (branch `feat/chrome-send-to-ec-pad`)
Eddie, with a private Google Slides deck and a private Claude artifact deck: “i want to be able to quickly add this … and this … to my ec pad. maybe there is a chrome extension that turns it into a pdf and sends it to a project on ec pad?”

Found first: both pages answer only to his signed-in Chrome (Google's PDF export redirects to sign-in without his session; the Claude deck is private and lives in a cross-origin frame), so Add Link… in the app cannot fetch either. The app already takes a PDF through Open With and asks which project (`receiveIncomingFile`). So no app change: a Chrome extension makes the PDF and a small helper hands it to EC Pad.

- [x] `chrome-extension/extension`: toolbar button (⌥⇧E). Google Slides, Docs, Sheets: Google's own PDF export through `chrome.downloads` (his cookies). Claude deck: the deck's own Download › PDF (.pdf), clicked for him when the button is found, else he chooses it and the next PDF from Claude is sent. A PDF open in the tab: downloaded as is. Files land in `~/Downloads/EC Pad/`.
- [x] `chrome-extension/host`: native-messaging helper `com.eddie.ecpad.send`; checks the path (inside home, a real PDF, ≤ 200 MB) and runs `open -b com.eddie.ecpad <file>`; log in `~/Library/Logs/ECPadSend.log`.
- [x] `install.sh`: installs a copy to `~/Library/Application Support/EC Pad Send/` and registers the helper with Chrome; fixed extension id `plilljcbamjcbbhlijceggehmgfbkolp`.
- [x] Tests (node for the link rules, python for the helper, bash for the installer), DESIGN.md line, commit.
- [ ] By hand with Eddie: Load unpacked once (Chrome gives no other way to load an unpacked extension), then one click on the Slides deck and one on the Claude deck.
### Review
- Built by the Opus worker, read and re-run here. No app code changed, so no Xcode gates. `node --test` 15/15 (link rules, file names, download checks), `host_test.py` 17/17 (the helper as a subprocess with a stub opener: a real PDF is opened; a relative path, a missing file, a wrong name, wrong first bytes, a path outside home, a symlink out of home, a failing opener, bad JSON and an oversized message are refused), `install_test.sh` passes (into temp folders).
- Checked in Eddie's Chrome before building: the Slides deck opens signed in, its export answers with a redirect (to Google's file host, which a page script cannot follow, hence `chrome.downloads`); the Claude deck's Download menu lists PDF (.pdf) first and sits in a `frame.claudeusercontent.com` frame.
- Not verified, needs the extension loaded: the Google export arriving as a PDF through `chrome.downloads`; pressing the deck's Download › PDF from a script (the button's name is a guess, and Chrome may want a real click; then he chooses it himself and the next PDF from Claude within 90 s is sent); `open -b com.eddie.ecpad <pdf>` raising the project sheet from Chrome's helper; ⌥⇧E being free.
- Not done: other web pages (printing a page to PDF needs Chrome's debugger permission and its warning bar); iPhone (Share › EC Pad already takes a PDF there).

## 2026-11-17: Open in Claude Code opens in Knife Terminal, else Claude Code's own link (fix/claude-code-link, ship/160)
- Wrong: in the installed build (157 and 158) the project menu's Open in Claude Code (Mac) showed “<Project>.command” is damaged and can't be opened. You should move it to the Trash. Cause, confirmed on the machine: the app is sandboxed, so every file it makes gets `com.apple.quarantine` with flag `0086`; its `removexattr(…, "com.apple.quarantine", 0)` is denied by the sandbox; Gatekeeper refuses a quarantined shell script made by a sandboxed app (log: `LSRiskCategoryUnsafeExecutable`, `XProtectMalwareType = 8`). No script the app writes can ever run. The tests missed it because the unit-test host is unsigned and therefore not sandboxed.
- First fix (Claude Code's link, still the way without Knife Terminal): no file and no Terminal. The app opens Claude Code's own link, `claude-cli://open?cwd=<project folder>` (`ClaudeCodeHandoff.link`), which `~/Applications/Claude Code URL Handler.app` answers with a terminal window running Claude Code in that folder; the path is percent-encoded so only ASCII letters, digits and `-._~/` stay literal (`+` is `%2B`: the handler, JavaScript, reads a bare `+` as a space; non-ASCII as UTF-8). Proven beforehand with a throwaway binary signed with `com.apple.security.app-sandbox`: `urlForApplication(toOpen:)` finds the handler and `open` starts Claude Code in the folder. The link carries only `cwd`, so the library stays readable through Claude Code's own per-folder settings: the project's `.claude/settings.local.json` gets the library root in `permissions.additionalDirectories` (`ClaudeCodeHandoff.settings(adding:to:)`: merged, other keys and entries kept, never twice; a file that is not that JSON object, or a `permissions` / `additionalDirectories` of another type, is left alone; a copy still downloading is not overwritten; a failure is logged and the link opens anyway). `SystemClaudeCodeLauncher` returns false when nothing handles the link; then `cd '<project>' && claude --add-dir '<library>'` (`ClaudeCodeHandoff.command`, back from before d3028739) goes on the clipboard through `copyToClipboard` (a fake in tests) and “Claude Code Isn't Ready” says to run `claude` once. Gone: `script`, `fileName`, `handoffDirectory`, the Terminal lookup and `removexattr`. The scan already skips dot-names, so `.claude` never shows as a project file, note or folder (no `LibraryStore` change; a test checks it after a rescan).
- Verified: `ProjectHandoffTests` 8/8 (the link's exact string for a path with a space, `'`, `+`, `&`, `#`, `~`, `%`, an em dash and 日記, its `cwd` round trip through `URLComponents`; the clipboard command; the merge: new, kept keys, already listed, invalid JSON, an array, a string, wrong-typed `permissions` / `additionalDirectories`; the model with a fake launcher: link opened, `cwd` the Deal folder, the settings file lists the library once after two clicks, Claude Code's own keys survive, the project's files unchanged after a rescan, no alert; a launcher that answers false: the alert and the command on the fake clipboard). No test opens a real link or touches the real clipboard. `xcodegen generate`; unsigned macOS and generic iOS Simulator builds, 0 compiler warnings each; full unsigned Mac suite (`com.eddie.ecpad.tests.link`, load average ~170–190 from other sessions' builds) 1975 tests, 5 failures, all in `AppShortcutTests.testMoveToTrashUndoRestores`, `FooterColumnTests.testTheFooterStartsOnTheTextColumnWithEitherScroller` and `OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot`, none touching this change; rerun alone, the three classes pass (10/10, 1/1, 5/5).
- Then (Eddie, the same day): it must open in Knife Terminal (`com.zelig.knifeterminal`, his own terminal), not Terminal.app. The link alone can't: Claude Code's `claude-cli://` handler only knows iTerm, Ghostty, kitty, Alacritty, WezTerm and Terminal.app, so on his Mac it opened Terminal.app, and Knife has no URL scheme for this. What works (proven by the coordinator from a probe app signed with `com.apple.security.app-sandbox`): when Launch Services opens a file with Knife, Knife opens a tab in the file's folder and runs its path as a command, and a script that ships inside the signed bundle is not quarantined (only files the app writes are). So with Knife installed, `openInClaudeCode` writes `<project>\n<library>\n` (`ClaudeCodeHandoff.request`; nil for a path with a newline) atomically to `<temporary directory>/EC Pad/claude-code-request` (`handoffDirectory`, back; the script computes the same path from the bundle id, so it must not move) and hands `Contents/Resources/Open in Claude Code.command` (`claudeCodeScript`, `Bundle.main` in the app, injected in tests, which have no host app) to Knife through `runInKnifeTerminal` (`NSWorkspace.open([script], withApplicationAt:)`; an error from its completion is logged); no `.claude/settings.local.json` then (`--add-dir` covers the library). The script (the probe's, kept, with one line changed: its read sits in an outer `{ … } 2>/dev/null` group, because zsh printed its own “no such file or directory” for a missing request before the plain line) reads and deletes the request (`$ECPAD_CLAUDE_REQUEST` in tests), `cd`s into the project, finds `claude` (PATH, then its usual install folders) and `exec`s `claude --add-dir <library>`; a missing request, project folder or `claude` prints one plain line and leaves a login shell open. Without Knife, the script or a writable request: the link route above, unchanged. `project.yml` excludes the script from the shared `ECPad` source path and adds it back with `buildPhase: resources` and `destinationFilters: [macOS]` (the build file gets `platformFilters = (macos, )`; without the filter XcodeGen put it in both apps' Copy Bundle Resources); Xcode's resource copy keeps mode 755 and git records 100755.
- Known limit: Knife types the command into the new tab 0.4 s after the shell starts, so a key pressed in that instant can corrupt it (seen once in the probe: a stray `a`). That is Knife's behaviour for all its command tabs.
- Verified on `ship/160` (main 4469c880 + this branch + the lesson; conflicts only in `DESIGN.md` and this file, both sides kept): `ProjectHandoffTests` 15/15 (the request format and a newline refused; the script inside the built Mac app, executable; the built script run under `/bin/zsh` with a temporary HOME, PATH `/usr/bin:/bin`, `SHELL=/usr/bin/true` and a fake `.local/bin/claude`: it ran in the project folder (a space and `'` in the path) with `--add-dir <library>` and the request was gone; with no `claude` the “isn't installed” line; with a missing or empty request the “no project to open” line and nothing else; the model with Knife installed: the script handed to the fake, the request holds the Deal folder and the library root, no settings file, no link, no alert; Knife installed but no script: the link route; no Knife: the link tests as before). Knife is never launched, no link opened, the clipboard a fake. `xcodegen generate`; unsigned macOS and generic iOS Simulator builds, 0 compiler warnings each, the Mac product holding the script as `-rwxr-xr-x` and the iOS product no `.command` file; full unsigned Mac suite (`com.eddie.ecpad.tests.link`) 1993 tests, 0 failures, 0 compiler warnings.
- Shipped as build 160 (bump a1557199; signed Release from this worktree, 0 warnings). Installed on the Mac at 11:41 (graceful quit, 159 kept as `EC Pad-159-20261117-114123.app` in the backups folder, in-place rsync, codesign verified, reopened): the bundled script is `-rwxr-xr-x` with no quarantine attribute in `~/Applications/EC Pad.app/Contents/Resources`; run by hand against a dummy request in the app's container it found the request through the bundle id, read it and deleted it. 0 dataless library files before and after, 83 GB free. The first launch logged one `FSEventStreamStart: register_with_server` error (machine load about 200), so the app was relaunched once at 11:42 and started clean. Mac only: the iPhone Duo stays on 159.
- [ ] Not verified yet: Eddie clicking Open in Claude Code in the installed build.
- 2026-11-17, “do it for me”: both decks sent without the extension, through his Chrome: the Slides export URL opened in a tab downloaded `W46 Functional Leads Meeting.pdf` (a real PDF, so the export works with his session), and the Claude deck's Download › PDF (.pdf) gave `Olto 2027 Price.pdf` (8.3 MB). Both moved to `~/Downloads/EC Pad/` and handed over with `open -b com.eddie.ecpad` (exit 0; the project sheet itself was not seen, no desktop screenshots).
- Learned there, and built in (`fix/chrome-send-deck-dialogs`): the Claude deck needs two more clicks after PDF (.pdf): Download in the deck's “Download as PDF” quality dialog (the extension now presses it), then Save file in Claude's own “Let this artifact download a file?” question, which is a trust question and stays his click. The wait for the deck's PDF is 3 minutes, not 90 s.

## 2026-11-17 — Project AI Doc stopped at the output token limit (branch `fix/project-synthesis-limit`)
Eddie: “yes fix the project synthesis limit too”. Build 158's log: the 34-item project (76,081 input characters) failed twice, `Claude response rejected: output token limit reached` → `Project synthesis stopped: invalidResponse`; an 8-item (42k) and 23/24-item (107–113k) project failed the same way.
Root cause:
- The AI Doc went through the shared non-streamed `AIClient.generate` (`AIClient.swift:79–88`: `max_tokens` 8,192, 120 s timeout) on the thinking model, `claude-opus-5-5`, whose adaptive thinking is always on and spends that same 8,192. No structured output (schema nil, free Markdown), so no truncated JSON: the reply stopped at `stop_reason == "max_tokens"` and `AIClient.swift:137` turned it into `invalidResponse`.
- The prompt grew the reply with the project: `synthesisRules` asked for `## Sources` with every item, none missing, and set no length.
- `invalidResponse` counts as an unusable reply, so the controller retried at once (`ProjectSynthesisController` synthesize: two paid requests per attempt), then kept the old doc; every material change or relaunch asked again, two requests each time.
- [x] Fixed length: `ProjectSynthesisEngine.maxWords` 1,500 words in `synthesisRules` and the request's closing line; Claude writes no Sources, `finished` replaces any it writes with EC Pad's list of every item.
- [x] Streamed with a 64,000-token budget (`ProjectSynthesisEngine.maxTokens`, `LibraryAIController.longformClient` → `AIRouter.longform`).
- [x] A `max_tokens`/`refusal` stop is not retried, the AI Doc stays, one log line (items, input characters, wait), and the next automatic try is held back 30 min, doubled per failure, ≤ 1 day; Update is never held back.
- [x] Tests (`ProjectSynthesisTests`): fixed request for a 34-item ~76k and a 200-item fixture; a long streamed reply collected and finished (Sources replaced, complete); a stopped stream throws and returns nothing partial; a max_tokens stop keeps the doc, backs off and never loops; the back-off curve.
### Review
- Commits: f3d08095 (fix), merge f86a4b2f, bump 1f9999a0 (build 162).
- Gates on the branch: `xcodegen generate`; macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; focused `ProjectSynthesisTests` + `AIModelRoutingTests` green; full unsigned Mac suite 1988 tests, 4 failures in 2 tests (`DragLayoutStormTests.testDraggingANoteOverTheSidebar…`, `JournalNoteTests.testDailyJournalCommand…`), both green alone. Merged tree (with Read Later project): 2007 tests, failures in `DraftTests.testADraftReadsEverythingTheProjectLists` and the known `OwnWriteTests` FSEvents test, both green alone; 162 tree: 2007 tests, 1 failure (`ClaudeWorkSurvivesTests.testAnAnswerThatWasStreamingComesBackMarkedAsStopped`), green alone. A different timing test each run, none in synthesis.
- Shipped as build 162 (signed Release, 0 warnings, macOS and iOS). Mac at 12:24: graceful quit, 161 kept as `EC Pad-161-20261117-122446.app`, in-place rsync, codesign verified, reopened, alive after 15 s, 0 dataless library files before and after, 82 GB free, no errors logged. iPhone Duo: installed first try, `devicectl` reports 1.0 (162), not launched. Build 163 (another branch, contains this fix) replaced it on the Mac at 12:32.
- Live (the app's own log, streamed): 12:29:08 `Project synthesis: 26 items, 14907 characters, 56683 ms` (133,788 input characters, `stop:end_turn`); 12:30:41 the 8-item project that failed this morning, 13,598 characters, 87 s; 12:36:52 `Project synthesis: 34 items, 13728 characters, 59102 ms` (76,169 input characters, `stop:end_turn`; on 163, after 163's install quit the 12:31 run mid-stream, nothing written).
- The 26-item run (133,788 characters) is most likely the project that failed this morning at 23/24 items (107–113k); the log carries counts only, so that is inferred, not confirmed.
- Not changed: Synthesize (`SessionAnalysisController`) also uses the shared non-streamed 8,192 request on the thinking model; same risk on large material.

## 2026-11-17 — A note's markup stays on the note after Done; Pencil highlights always reach Highlights (branch `fix/markup-shown-after-done`)
Eddie, on the iPhone Duo with build 159: “when i press done the markups disappear and only show up when i go back into mark up mode”. Then: “i want to make sure that highlights with apple pencil get saved to the highlights area.”

Design: no third drawing path. The note's markup is drawn by a second, read-only `HandwritingLayer` (`EditorController.markupInk`): handwriting's canvas pinned to the text view's viewport (iOS) and its `draw(in:)` (Mac) already follow typing, width, insets, text size, the Duo's new text view, Open Beside and dark appearance. `HandwritingInk.markup` turns the package's groups into character anchors exactly where Mark Up places them (after Mark Up's own `rebase`). The layer is hidden by alpha while Mark Up's canvas shows the same ink.
- [x] 1. `rebase` takes the paragraph's new id (a renamed note's Mark Up ink sat at its stored points; found while writing the shown-ink test).
- [x] 2. Read-only markup layer: editor hooks (edits, layout, scroll, view swap, reload, Mac draw), app side (`showNoteMarkupInk` on open, on any markup-list change next turn, at `endMarkUp`, beside), hand-over both ways (Done: same turn; entering Mark Up: only once its canvas is visible). Mac tests: placement = Mark Up's (unchanged, edited elsewhere, renamed at another width), typing moves it, the Mac app path (open, another note none, beside, another device, move, discard), typing cost, light/dark snapshots.
- [x] 3. Hosted tests: Done keeps it in place in the same turn, typing, Mark Up again once, erase, Delete Markup, another note, another device, Duo unfold/fold/relaunch; phone snapshots light/dark.
- [x] 4. Mark Up highlights: the app leaving mid-mode (`flushMarkUp` → `commitMarkUp`) records them; saved ink never read (killed before Done, another device's) is read from the stored text on the next list read (`highlightedInk` fingerprint, `reconcileMarkupHighlights`), stamped only once the highlights are written.
- [x] 5. Handwriting: the tool picker's highlighter strokes are recorded as highlights when the ink is saved (`recordHandwritingHighlights`, package `handwriting-<key>`).
- [x] 6. Books: unchanged (their own tests run below).
- [x] 7. (Review of c3873fc3) each saved ink is read for highlights at most once a launch (`highlightsTried`), so an unstampable package is not re-rendered at every list change; applied copies are never listed.
- [x] 8. (Eddie, the Duo unfolded in landscape: “the done button should be in side bar under the three dots”) the vertical bar draws only symbol items, so the text Done had no place there: on both Mark Up screens Done is the checkmark right under “…” where the bar is vertical (`MarkupDonePlacement`); portrait keeps the text Done.
- [x] 9. (Eddie, build 161: “on my duo i dont see the markups saving on a pdf”) a PDF's ink saves itself (pause, app leaving, leaving the document, Done; no Cancel) and a project PDF's Annotate opens its one markup (`sourceFile`) instead of a new blank copy.
- [x] 10. DESIGN.md, gates, review.
Review (2026-11-17).
- Design: a second read-only `HandwritingLayer` for the note's markup (no third drawing path; the Mac and Open Beside for free). `HandwritingInk.markup` = Mark Up's own `rebase` + `origin`, so the read-only ink sits exactly where Mark Up draws it; after that it follows typing like handwriting. On reopening Mark Up after edits the canvas re-anchors from the stored package by words (as before), which can differ slightly from the live-shifted read-only ink for a paragraph whose words changed.
- Pencil highlights, path: before / after (test). Mark Up, Done: yes / yes (`PhoneMarkupOverlayTests.testMarksSaveAsTheyAreDrawnAndReopenOnTheirNote`). Mark Up, app to the background then killed: no / yes (`PhoneMarkupHighlightsTests.testHighlightsAreRecordedWhenTheAppLeavesMidMarkUp`). Mark Up, killed or crashed before Done, or another device's such ink: no / yes on the next list read (`testInkSavedButNeverDoneHasItsHighlightsAfterARelaunch`, Mac `NoteMarkupInkTests.testSavedInkWhoseHighlightsWereNeverReadIsReadOnce`). Erased later: removed at Done / the same, also when read from saved ink (same Mac test). Fold/unfold: still in the mode, highlights at Done or the background. Handwriting layer's highlighter (its picker offers one): no / yes (`testHandwritingHighlighterStrokesAreHighlights`). PDF annotator: at Done only / Done, leaving, the background, not each pause (`PhoneDocumentAutosaveTests` for the ink; the capture is the existing one). Books: unchanged (`BookReaderTests`, `BookNoteExportTests`, `PhoneBookReaderTests`).
- Ink in dark appearance is as PencilKit shows it (black ink white), the marker over the text, as in Mark Up.
- Snapshots looked at: `apple/build/snapshots/markup-shown-mac-{light,dark}.png`, `phone-markup-shown-{light,dark}.png` (the whole app window: a bare harness window shows no PencilKit ink in `drawHierarchy`), `ios/ios-markup-done-duo-inner-landscape.png`, `ios/ios-annotator-done-duo-inner-landscape.png` (the checkmark under “…”), `ios/ios-annotator-done-duo-inner.png` (portrait unchanged).
- Gates (final tree 3acfba52 + docs): `xcodegen generate` ok. Clean macOS build: 0 compiler warnings. Clean iOS Simulator build (iPhone Duo 136A66CB): 0 compiler warnings (only the `appintentsmetadataprocessor` notice). Full unsigned Mac suite (`com.eddie.ecpad.tests.markupshown`): 1991 tests, 5 assertion failures in 2 tests, `JournalNoteTests.testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster` and `OwnWriteTests.testWatcherEchoOfOwnSaveIsExplainedButOutsideEditIsNot`, both classes 24/24 alone (an earlier full run on this branch: 1989 tests, 1 failure, `NotePinsTests`, passing alone). Mac markup/handwriting/highlights/books classes: 204 tests, 0 failures (plus `NoteMarkupInkTests` 7/7 and `DocumentMarkupTests` 1/1 since).
- Hosted on the Duo Simulator, 14 classes in one run (overlay, handwriting, shown, highlights, document autosave, annotate, Done bar, Claude Code markup, fold, beside, highlight notes, selection highlights, book reader, note bar): 46 tests, 10 assertion failures in 5 tests: the three Duo fold tests (`PhoneMarkupOverlayTests` ×2, `PhoneMarkupShownTests.testDuoMarkupStaysOnItsWordsThroughFoldsAndARelaunch`) after an unfold in multi-class order (the canvas / layer on a text view SwiftUI made and never showed: the open issue from the markup-autosave review, not fixed here), `PhoneOpenBesideTests.testSnapshotsAtTheDuosUnfoldedSize`, and `NoteBarLabelTests.testTheSplitsNoteBarNamesItsActions`. Alone: `PhoneMarkupOverlayTests` 9/9, `PhoneMarkupShownTests` 3/3, `PhoneOpenBesideTests` 8/8; `NoteBarLabelTests` fails alone too (it finds no `PlatterItemView` on this Simulator runtime, then indexes an empty list; this branch does not touch the note bar; recorded failing on main before).
- Each new test was seen failing with its fix turned off (shown ink, the three highlight gaps, once-a-launch, Done placement before the change, the three PDF autosave tests); the rename/rebase fix is covered by `testTheShownMarkupSitsWhereMarkUpPutsIt`.
- Not verified: a real Pencil on hardware; the real Duo's landscape bar (the hosted bar sits at the outer display's edge; judged by item order); the PDF ink surviving a real kill or crash between pauses (only the 600 ms pause and the background flush cover it); iCloud sync of a markup or highlight between two devices. Not done: Revise with Claude in the Duo's landscape bar is also a text item the vertical bar cannot draw (only Done was asked for); a PDF picked again from Files or a Slides link imported again still makes a new copy (only a project's PDF has its one markup).
- 2026-11-17: build 163 (39c49188 = main 1f9999a0 + `fix/markup-shown-after-done` 88999df2) installed on the iPhone Duo (`devicectl` reports 1.0 (163)) and on the Mac (in-place rsync of the signed Release, codesign verified, 0 dataless library files before and after, 162 kept as `EC Pad-old.app`). Both Release builds 0 compiler warnings. No tests were run on the merged tree (the worker's gates on the branch are in the section above; todo.md was the only conflict). Earlier the same day this session put the first six commits on the Duo as "161" from `ship/161` without merging to main; another session then shipped main's own 161 and 162 to both devices, which removed those fixes from the phone until 163. Open: the Duo fold tests failing in multi-class hosted runs; Revise with Claude is a text item the Duo's vertical bar cannot show; re-importing the same PDF or Slides link makes a new copy; a real Pencil and the real landscape bar unchecked.

## 2026-11-17 — Send a file to Notion (branch feat/notion-send-file)
Eddie: “build a feature to send a document to notion”. Then, mid-task: “im not able to send this note from notion” (a project's Claude Code note).
- [x] `NotionDraft` is Markdown (a note, the AI Doc) or a whole file (a library URL and its file name); `AppModel.sendProjectFileToNotion(_:)`: path = the file's library path (the ledger key), title = its name without the extension; same `NotionSendSheet`.
- [x] File › Send to Notion… (⇧⌘N) sends what the detail shows (`AppModel.notionSendTarget`): the open note, a project file or folder PDF being viewed, the AI Doc being viewed; off for a link, a meeting or nothing.
- [x] “Send to Notion…” on a live file card's menu (Mac context menu, iOS long-press; next to Open Beside) and its VoiceOver actions (`ProjectArtifact.sendsToNotion`), and on a folder's PDF card.
- [x] Blocks for an upload by `UTType`: `pdf`, `image`, `video`, `audio`, else `file` with its `name`; the page's children are that one block.
- [x] Uploads: single part (≤ 20,000,000 bytes) is never completed (the old code completed every upload); larger files go `multi_part` in 10 MiB parts read with `FileHandle`, `part_number` 1…N, one part at a time with the 429 Retry-After retry, then one `/complete`; a file still in iCloud is asked for and refused (“still downloading”); MIME from `UTType` (`application/octet-stream` fallback) replaces the sheet's own `mime(_:)`.
- [x] Workspace limit from `GET /v1/users/me` (`bot.workspace_limits.max_file_upload_size_in_bytes`): a larger file is never uploaded, “This file is 5.7 MB. Your Notion workspace takes files up to 5 MB.”; unreadable: send anyway. A 400/413 on an upload: “Notion wouldn't take this file.” (status code logged only).
- [x] `NotionSender.send(draft:destination:title:update:client:ledger:progress:)` holds the send (no SwiftUI); the sheet shows “Uploading 30 of 84 MB” for a multi-part file.
- [x] A project's Claude Code note (no library `SheetMeta`) can be sent: `AppModel.notionNote(sheet:claudeCode:)`; File › Send to Notion… and the note's Share › Send to Notion… are on for it; a note in the Trash never.
- [x] The sheet always says why Send is off (`NotionSender.blocker`): no token (“Add a Notion integration token in Settings.”, before anything loads), no title, pages loading or failed to load, no page shared (“No Notion pages are shared with your integration yet. In Notion, open a page, then ••• › Connections, and add your integration.”), no page chosen.
- [x] `Logger` (`com.eddie.ecpad` / `notion`): page list loaded (count, ms) or failed (code); each send finished or failed (note/file, block count, byte count, update, `http-<status>`/`token`/`access`/`file-refused`/`too-large`/`downloading`/`url-<n>`, ms). Never titles, names, tokens or content.
- [x] Tests: `NotionFileSendTests` (12), `NotionSendTargetTests` (2). Docs: DESIGN.md (179 lines kept).
- Review (Opus, `feat/notion-send-file`, not merged, not installed, build number untouched): a project's file (or a folder's PDF) goes to Notion as a new page under the chosen page holding the file itself, or replaces the page sent before from the same path. Entry points: File › Send to Notion… ⇧⌘N (whatever the detail shows: note, Claude Code note, file, AI Doc; `AppModel.notionSendTarget`), a live file card's menu (Mac right-click, iOS long-press) and VoiceOver actions, a folder PDF card's menu and actions, the note's Share › Send to Notion… (now also for a Claude Code note), the project “…” › Send AI Doc to Notion… (unchanged). Not added: the iOS swipe (swipes stay list management: Delete/Remove/Move/Pin), the file preview (Mac has no bar; the iOS PDF bar keeps Annotate only), links. Largest touched menu: a PDF card's, 4 items (Open Beside, Send to Notion…, Tags, Delete).
- Gates: `xcodegen generate` ok. Clean unsigned macOS build and clean generic iOS Simulator build, 0 compiler warnings each. Touched classes (unsigned host `com.eddie.ecpad.tests.notionfile`): Notion, NotionImportFlow, NotionFileSend, NotionSendTarget, MarkupSavePDF, OpenBeside, ProjectArtifact, NoteSplit, AppShortcut, ClaudeCodeNoteEditing, NoteRemoval, ClaudeCodeNotes, ProjectPage: 142 tests, 0 failures. Full Mac suite: 2029 tests, 2 failures, both timing tests under a load average of ~186 from other sessions (`NoteMarkupInkTests.testTypingAboveShownMarkupInALongNoteStaysCheap`, `TypewriterTests.testTypingKeepsCaretLineAtTheTypewriterPosition`); both classes alone right after: 24/24. The new tests were seen failing with their code undone (completing a single part, no multi-part complete, no 429 retry on parts, no plain file error, no limit check, pdf → file, the command always sending the note, the Claude Code note rule returning nil).
- Not verified: this app has still never called the live Notion API. These request shapes rest on developers.notion.com alone: a single-part upload with no `/complete`; `multi_part` creation with `number_of_parts` and `/send` parts carrying `part_number` then `/complete` with an empty JSON body; `pdf`, `file` (with `name`), `video` and `audio` blocks of `file_upload` type as page children (and `image` from an upload, which the note path also only assumed); `GET /v1/users/me` → `bot.workspace_limits.max_file_upload_size_in_bytes`. Also unchecked: Notion accepting every file type (`.pages`, `.key`, `.heic`; a refusal reads “Notion wouldn't take this file.”), a real 25 MB+ upload's timing, the sheet on device.

## 2026-11-17 — A Claude note he edits is marked and turns blue (branch feat/claude-note-edited)
Eddie: “if i edit a claude written note, it should mark that and be a different color”.
Rule: once he changes a Claude-written note in the editor, the note is marked “Edited by you” and its card turns from Claude's orange to a third color (a soft blue). His own notes stay plain; Claude's untouched notes stay orange.
- [x] 1. A second shared ledger `<library>/.ecpad/claude-notes-edited.json` (`NotePathLedger`, shared, no per-device mirror); loaded, refreshed, remapped and trashed wherever Claude's ledger is; cleared with “Written by Claude” off.
- [x] 2. One hook for editor saves (main editor and Open Beside): a save whose text differs from the editor's last read/write, on a note that is Claude's at that moment (ledger or Claude Code note; never the AI Doc), marks it.
- [x] 3. Cards: `CardProvenance` (writer / claude / edited) from `NoteProvenance.card`; blue `claudeEditedCard*` tokens; chip “Claude · edited”; VoiceOver “, written by Claude, edited by you”; footer and Note Settings “Written by Claude, edited by you”; the Claude Code header; card caches keyed on the new fact.
- [x] 4. Tests (ledger, cards, theme AA, snapshots), each seen failing without its code where practical.
- [x] 5. DESIGN.md folded in (179 lines), review.
### Review
- Commits: 5ce724ab (ledger + save hook), 5ec7a0ba (cards, theme, labels, card tests and snapshots), fa20761c (Escape, below), then this docs commit.
- The rule (one sentence): once he changes a Claude-written note in the editor, it is marked “edited by you” and its card turns from Claude's orange to a soft blue; his own notes stay gray, Claude's untouched ones stay orange.
- Decisions (from the brief, not reopened): an edit is an editor save (the note's editor or Open Beside's; typed text, Pencil to text, any editor command he runs) whose text differs from what that editor last read or wrote, on a note that is Claude's at that moment (ledger-marked or a Claude Code note). Claude's own writes never count (Keep as Note, a saved answer, the AI Doc being regenerated, Claude Code or another device writing the file: those write files directly or reach the editor as a reload, never as a save). A Claude suggestion he accepts in the editor (Enhance, Insert at Caret, a revision's Accept All) is saved by the same editor save, so it counts as his edit: he accepted it. The mark lives in `<library>/.ecpad/claude-notes-edited.json` (`{"paths":[…]}`, `NotePathLedger(sharedURL:)`, coordinated shared write, no per-device mirror, nothing written until the first mark); never in the note. It goes away only when the note stops being Claude's (“Written by Claude” off, or Mark as Mine in the Claude tab, which is the same call) and with Empty Trash; no toggle, no menu item. Library AI unchanged (`isExcludedFromAI` still reads the note as Claude's). The AI Doc is never marked (read-only, regenerated; explicitly excluded in the hook and in `NoteProvenance.card`).
- The hook: `AppModel.noteSavedFromEditor(path:before:after:)`, called from `flushSave` and `flushBesideSave` right after the write (after a first-save rename is remapped), with `before` = that editor's `SyncedFile.text`. Two call sites because there are two editors; the decision is in one function.
- Mirrored Claude-ledger call sites: loading at library open (`openLibrary`), `waitForLoad` at open and in `scanAndPublish`, `refreshSharedIfAvailable` after each scan (its read taken in the same detached task as Claude's), `remap` in `remapConnection` (rename, first-save rename, move, folder rename/move/trash/restore, project rename/move), `clearTrash` in `emptyTrash`. Added where Claude's ledger has no counterpart: a Claude Code note's own Trash/Undo (`trashProjectFile` / `restoreProjectFile` remap the mark to `.trash/…` and back, so Empty Trash drops it), a duplicate of an edited Claude note is edited too (as Duplicate keeps it Claude's), and “Written by Claude” off clears it.
- Surfaces: list cards (the dated sections in project scope, the Written by Claude section elsewhere) and ⌘K search cards: blue, chip “Claude · edited”, VoiceOver “<title>, written by Claude, edited by you”. Project Items cards (Mac grid, iPhone/iPad rows, ledger notes and Claude Code notes): blue; VoiceOver now says who wrote the card on every project card (“Note: <title>, written by Claude[, edited by you], …”; before, an orange project card said nothing of it); no chip there, as before (Claude Code's own “Claude Code” tag stays). Footer and Note Settings date line: “Written by Claude, edited by you · Created … · Edited …”. Claude Code header: “Claude Code, edited by you”, terminal glyph in the blue ink, VoiceOver “Claude Code note, <title>, edited by you”. Unchanged on purpose: Home (it leaves Claude's notes out, edited or not), sidebar note rows (no Claude tag there today; `DrawerRow.claude` is unused), meaning hits (Claude's notes are not in the index), the AI Doc card (always orange), the “Written by Claude” toggle and list section (the note stays there).
- Colors (`Theme.editedBlue*` / `editedInk*`, `claudeEditedCard*`): light wash #5A9BE8 at 6 / 9 / 12 % (rest / hover / selected), dark #3D7FD0 at 14 / 20 / 26 %, border the wash at 50 / 45 % (ink with Increase Contrast), glyph and chosen outline #1F4E8C / #9CC4F2. The brief's start, #4A90E2 at the orange's 8 / 12 / 16 %, put muted text at 4.30 : 1 on a chosen card over the sidebar; the lighter wash at lower alphas darkens the surface by the orange's own steps (ΔL 0.055 / 0.074 / 0.100 vs 0.051 / 0.074 / 0.101), so it is exactly as quiet. Minimum contrast over the note and sidebar surfaces, every state: primary text 16.6 light / 13.75 dark, muted 4.55 light (5.62 IC) / 5.84 dark (7.83 IC), glyph 7.1 / 8.97 (the orange's minimums: muted 4.55 / 5.26). Hues differ by more than 150° in every role and state.
- Snapshots (synthetic titles and text): `apple/build/snapshots/claude-card-states-{light,dark}.png` (writer, Claude, edited at rest, hover, selected), `claude-list-cards-{light,dark}.png` (a folder: his note, then Written by Claude with an orange and a blue card), `claude-cards-{light,dark}.png` and `claude-cards-iphone-{light,dark}.png` (a project: his note, an orange and a blue Claude Code note).
- Tests: `ClaudeNoteEditedTests` (7: ledger file and truth across devices, undownloaded never overwritten, an editor save marks / unchanged text and his notes do not / nothing written into the note, Keep as Note and Claude Code's outside rewrite do not mark while his typing and Open Beside do, rename / move / folder / project rename / Trash / restore / Claude Code Trash+Undo / duplicate / Empty Trash / Written by Claude off, second device, the card turns blue without a rescan and when another device's mark arrives), `ClaudeCardTests` (9: predicate, items, chip and labels, per-card cache, date line, surface, steps, AA, blue vs orange, snapshots). Seen failing with their code taken out: no text check, no remap, no clearTrash, no shared file (per-device), no “Written by Claude” clear, no Claude Code Trash remap, no Open Beside hook, no `edited` in the list's cache key.
- Not verified: the cards on a real Mac window and the iPhone/iPad (offscreen snapshots only); iCloud carrying the edited file between two real devices (tested as two models on one folder); VoiceOver speaking the labels.
- Known simplification: Claude Code rewriting a note he edited leaves it marked (the mark says he edited it once, not that his words are still there).
- Gates: `df -g /` 78 GB free at start; `xcodegen generate`; clean unsigned macOS build (`build.noindex`) 0 compiler warnings; clean generic iOS Simulator build (`build-ios.noindex`, `CODE_SIGNING_ALLOWED=NO`) 0 compiler warnings; full unsigned Mac suite (`PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.claudeedited CODE_SIGNING_ALLOWED=NO`, EC Pad open, load average 55–90 from other sessions) 2028 tests, 1 failure: `NotePinsTests.testAppPinsExcludeDuplicatesFollowMovesAndSwitchLibraries` (a known load-flaky class), which passes alone (5/5). Touched classes green: `ClaudeNoteEditedTests` 7/7, `ClaudeCardTests` 9/9, `EditorEscapeTests` 2/2, `ClaudeNotesTests`, `ClaudeCodeNoteEditingTests`, `OwnWriteTests`, `KeptNoteTests`, `OpenBesideTests`, `NoteDatesTests`, `MeaningSearchTests`.

## 2026-11-17 — Escape in the Mac editor raised an exception (branch feat/claude-note-edited, fa20761c)
- The installed app logged `NSInvalidArgumentException` (unrecognized selector) under `EditorTextView.cancelOperation(_:)` when Escape was pressed with nothing to dismiss. Cause: NSTextView and NSResponder only declare `cancelOperation:` (`NSTextView.instancesRespond(to:)` and `NSResponder.instancesRespond(to:)` are both false on this macOS), so the override's `super.cancelOperation(sender)` had nothing to call.
- [x] Confirmed first: `EditorEscapeTests` failed on the old code with “-[EditorTextView cancelOperation:]: unrecognized selector sent to instance (NSInvalidArgumentException)” at `EditorController.swift:2109`.
- [x] Fix: never `super`; the selection bar, then `onEscape` (Focus), otherwise `nextResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with:)`, which reaches only something that handles Escape. Test: no exception with nothing to dismiss (direct and through `doCommand(by:)`), a responder up the chain gets each Escape, `onEscape` stops it there.
- [x] Checked: the table cell editor's override (`EditorTableInteraction.swift`) and the iOS Escape key command never call super; unchanged.
- Not verified: Escape pressed in the real app window (the hosted test drives the same method AppKit calls).

## 2026-11-17 — Build 164: files and Claude Code notes go to Notion; an edited Claude note turns blue; Escape fix
- Merged `feat/notion-send-file` (dc696375) and `feat/claude-note-edited` (2323bc37; only this file conflicted, both sides kept), bump dae6f003. Eddie: “install it when its ready”.
- Merged tree: the Notion, Claude-note, card, Escape, shortcut and project-artifact classes on an unsigned host (`com.eddie.ecpad.tests.ship164`), 89 tests, 0 failures. The full Mac suite ran on each branch alone (2029 tests with 2 timing failures, 2028 with 1 `NotePinsTests` failure; each class passed alone), not on the merge.
- Signed Release 164, macOS and iOS, 0 compiler warnings each, TeamIdentifier 3564WUFN5X, sandbox entitlement present.
- Mac at 16:49: graceful quit, 163 kept as `EC Pad-163-20261117-1649….app` in the backups folder, in-place rsync, codesign verified, reopened, alive, 0 of 2,121 library files dataless before and after, 65 GB free, no errors or exceptions logged in the first two minutes. iPhone Duo: `devicectl` reports 1.0 (164), not launched.
- Not verified by anyone: a send to the real Notion API (this Mac's sent ledger is still empty; the upload, block and `users/me` shapes rest on Notion's docs), which state Eddie hit when “this note” would not send (the Claude Code note case is a confirmed defect, now fixed; the sheet now states every reason Send is off and logs to category `notion`), the blue card in the real window, Escape in the real window.
## 2026-11-17 — Done in Mark Up hands the marks to Claude (branch `feat/markup-done-carries-out`)
Eddie: “when i markup a note in markdown, claude should implement my changes, for example if i cross something out or leave a note.” (2026-11-13: “when i mark up a note, claude should take my notes and type them out.”)

Rule he can predict: Done hands your pen marks to Claude, who carries them out in the note; highlights stay highlights; Undo puts it back.
- [x] 1. Kinds and prompt: `transcribe` (handwritten content typed out word for word after the paragraph it was written beside, `insertAfter`, review card “Typed Out” with only the new words); rules: highlighter strokes are highlights (ignore), a mark that can't be read with confidence is a `comment` saying so; the strike-through rule kept. An insertion after a paragraph is a zero-length change at its end, so a cut and a typed-out passage on one paragraph never conflict.
- [x] 2. Apply keeps the caret, selection and the text on screen (`MarkupApply.applyAll` → `replaceQuietly`, one undo step “Apply Markup”), for Accept All too; Accept All no longer re-plans cards already accepted.
- [x] 3. Package: optional `readInk` (fingerprint of the pen ink Claude read; older builds decode it and drop it on rewrite, which only means one more read); pen-ink fingerprint (highlighter strokes left out, translation-free); “needs reading”; which pen strokes go for which applied changes (highlighter kept, other paragraphs kept, `noteEnd` = last paragraph).
- [x] 4. Done (iPhone/iPad only): reads pen ink not yet read; footer line (reading, made N changes · Undo · Review, found nothing, couldn't read · Try Again, add a key · Settings); result applied as one undo step against the current text (conflicts skipped), history version before it, flushSave; pen marks of changed paragraphs cleared in the same turn; Undo restores text and ink and un-stamps; Review opens the existing review showing what was done. Re-entering Mark Up cancels; a result for a note not open waits for it in this launch.
- [x] 5. Revise with Claude leaves the Mark Up bar (Done does it; the Duo's vertical bar could not draw it). Hint and Settings copy.
- [x] 6. Tests (Mac pure parts; hosted phone flow; footer snapshots light/dark), DESIGN.md, gates, review.
Review (2026-11-17).
- Design as asked, with three choices the brief left open: (a) a change whose paragraph changed meanwhile is skipped and then the marks are NOT stamped as read (the next Done reads them again against the text as it is), and the line says “· N not applied” / “Claude couldn't apply N changes · Review”; (b) “· N answer(s)” is added to “found nothing to change” too, and that line without answers or suggestions goes after 6 s; (c) the pen-ink fingerprint counts strokes by ink and shape, not place, so a pen mark only moved with the lasso is not read again. Found while testing: a revision change found its paragraph as a substring, so a paragraph that had grown took the change inside its new words; it must now match a whole paragraph (paper-scan edits, which name a span, are unchanged).
- History: the existing `snapshotBeforeClaudeEdit` (“Before Claude edit”) is taken before the changes go in (made internal; no new mechanism).
- File format: `MarkupPackage.readInk` (optional, omitted when nil). An older build decodes the package; one that rewrites it drops the key, which means one more read at the next Done.
- Gates (final tree): `xcodegen generate` ok; clean macOS build and clean iOS Simulator build (iPhone 17 Pro Max 9E7FB995): 0 warnings. Full unsigned Mac suite (`com.eddie.ecpad.tests.markupcarry`): 2027 tests, 0 failures. Hosted on the Duo Simulator (136A66CB), one run of 8 classes (carry, Done bar, Claude Code markup, markup highlights, document autosave, annotate, handwriting, filing line): 24 tests, 0 failures; `PhoneMarkupOverlayTests` 9/9 and `PhoneMarkupShownTests` 3/3 alone. In a multi-class run with the Done bar test, the three known Duo fold tests failed as before (canvas on a text view never shown after an unfold), passing alone.
- Seen failing with their change off (one build each side with every toggle at once, distinct assertions): Mac: rules, transcribe grounding, insertion at the end, whole-paragraph match, caret-keeping apply, Accept All skipping accepted, pen-only fingerprint, `noteEnd` clearing, `needsReading` stamp. Hosted: needs-reading guard, failure line, cancel on Mark Up again, landed answer applied on return, review marks applied, pen strokes cleared; the Done bar test fails with a Revise item put back (3 items, not 2). Not toggled: the parser test (the kind can't be removed without a compile error), the line-text and `readInk` coding tests, the Claude Code variant and the snapshot test (frame assertions only).
- Snapshots looked at: `apple/build/snapshots/markup-carry-line-{reading,made,failed}-{light,dark}.png` (the real `NotePane` at iPhone width; the editor's frame equal with and without the line).
- Not verified: a real Claude read of real handwriting (only stand-in streams; the prompt's new rules are untested against Opus), a real Pencil, the device. `PhoneSmokeTests` (UI tests) were edited (the bar no longer has Revise; UI-test ink is never sent to Claude) and compiled, not run.
## 2026-11-17 — Print… for a note (branch `feat/print-note`)
Eddie: “build a mode that allows me to print”. Reading (decided by the orchestrator): print a note on paper. Today iPhone and iPad have no Print at all, and the Mac only has Print for Markup… (a numbered “¶N” copy with a QR for the paper round trip).
Behaviour: **Print…** prints the open note as the editor shows it: the writer's typography, Markdown hidden, always light, no labels/QR/footer/margin notes, its Mark Up ink and handwriting where they sit; the print system's paper (Letter or A4), the column at the measure, centred, cut between lines; built off the main actor; the system print UI.
- [x] 1. Renderer: `MarkupOverlayRender` draws any note at a page size (no package), handwriting + markup ink, tables on the Mac, pictures decoded inline at print resolution; print pagination (between lines, never through a table, picture or ink where avoidable, no heading alone at a page's foot).
- [x] 2. `NotePrint` job + PDF (pure, off the main actor) and the presenting seam (`NSPrintOperation` / `UIPrintInteractionController`).
- [x] 3. Ways in: File › Print… ⌘P (`AppShortcut.print`), “Print…” in the note's “…” › Share (Mac, iPhone, iPad; list rows' menus share it); disabled for an empty or downloading note, absent while marking up.
- [x] 4. Sandbox: `com.apple.security.print` in the Mac entitlements, proven from a sandboxed probe.
- [x] 5. Tests (Mac + hosted phone), snapshots looked at, DESIGN.md, gates, review.
Review (2026-11-17).
- Design: no third drawing path. `MarkupOverlayRender` (Share / Save PDF to…) gained `pdf(stack:pages:ink:frame:…)`; `NotePrint` feeds it the open note's text, the writer's typography and the editor's own ink (`HandwritingLayer` sources: handwriting, then markup) re-placed on a column at min(measure, printable width) centred on the print system's paper (Mac: `NSPrintInfo.shared` paper and imageable area; iOS: Letter in US/CA/MX/…, else A4; the print UI fits pages to the paper chosen), ¾ in margins at least. Vector text; ink and pictures are images at 300 dpi (ink cropped to its part of the page). Always light. Pages cut between lines only (a table or picture is one line), preferring a cut that fills half the page, leaves no heading at the foot and cuts no stroke; empty lines at a cut are on neither page.
- Fixed on the way (also Share / Save PDF to…): offscreen pages drew pictures as grey placeholder boxes (thumbnails decode async) and the Mac drew no tables offscreen.
- Folded sections: like Share / Save PDF to…, the note is laid out afresh, so “Supporting excerpts” / “Full transcript” quotes print folded as on opening (label only), whatever the editor shows (`testFoldedExcerptsPrintFoldedAsOnOpening`).
- Ways in: File › Print… ⌘P (replaces the system print group; ⌘P on iPhone/iPad keyboards), Print… in the “…” › Share group on every platform (list rows share the menu). Counts: Share submenu Mac 5 (Send to Notion…, Send to Personal OS, Print…, Print for Markup…, Export…), iOS 4; “…” top level unchanged (8; row menu on the Mac 10, unchanged).
- Sandbox: `com.apple.security.print` added (it was missing). Probe (ad hoc signed, embedded Info.plist, the app's NSPrintOperation, no panel, saved to PDF in its container): sandbox + print saw 10 printers and saved the page; sandbox alone saw 0 printers (saving to PDF still worked). The built app's signature carries the entitlement.
- Tests: `NotePrintTests` 11, `NotePrintAppTests` 2 (Mac), `PhoneNotePrintTests` 3 (hosted, iPhone 17 Pro Max 9E7FB995). Each was seen failing with its change mutated off (paper, measure, pagination, Markdown hiding, light page, ink, pictures, off-main build, one job, empty note, menus), except the folded-excerpts test, which records existing behaviour. Snapshots looked at: `apple/build/snapshots/print-typical.png`, `print-ink.png`, `print-long-page2.png`.
- Gates: `xcodegen generate` ok; clean macOS and iOS Simulator builds, 0 compiler warnings. Full Mac suite (`com.eddie.ecpad.tests.printnote`): 2027 tests, 21 failures in 5 tests: `JournalNoteTests` (24/24 alone), `ClaudePaneGlassTests` (passes alone), and `EditorTableTests.testLiveTilingAndDisplayPaintWideTableOutsideProseColumn`, `FooterColumnTests.testTheFooterStartsOnTheTextColumnWithEitherScroller`, `GlassTests.testPrimaryActionContrastOnTheRender`, which fail alone too and fail the same way on the base commit 534eb44d (a temporary worktree, same 15 failures).
- Not verified: a real print on paper or the real print panel/popover (no test may show one), the iPad / unfolded Duo popover anchor, ⌘P from a hardware keyboard on iOS, File › Print… in the running Mac app's menu bar. On iOS the PDF's text layer still carries the hidden Markdown characters as invisible text (paper unaffected; the Mac's does not).


## 2026-11-17 — Build 165: Done in Mark Up hands the marks to Claude; Print… for a note
- Merged `feat/markup-done-carries-out` (a725f8a8) and `feat/print-note` (690b11fc) onto main 001f5ff4 (conflicts only in DESIGN.md and this file; both sides kept, the one DESIGN.md line both edited merged word by word), bump c20371a9. Eddie chose "Both now" for the install.
- Gates on the merged tree before the bump: `xcodegen generate`; macOS and iOS Simulator builds 0 compiler warnings; full unsigned Mac suite (`com.eddie.ecpad.tests.merge165`) 2067 tests, 16 assertion failures in 4 tests: `EditorTableTests.testLiveTilingAndDisplayPaintWideTableOutsideProseColumn`, `FooterColumnTests.testTheFooterStartsOnTheTextColumnWithEitherScroller`, `GlassTests.testPrimaryActionContrastOnTheRender` (the print worker saw the same three fail alone on base 534eb44d) and `ClaudeSortsFoldersTests.testAMoveHeMakesHimselfStopsClaudeMovingIt` (passes alone, 11/11). Markup, transcribe, carry-out and print classes alone: 91 tests, 0 failures. Hosted on the Duo Simulator (136A66CB): `PhoneMarkupCarryTests`, `MarkupDoneBarTests`, `PhoneNotePrintTests`, `PhoneFilingLineTests`, `PhoneMarkupHighlightsTests`, `PhoneClaudeCodeMarkupTests`, 17 tests, 0 failures.
- Signed Release 165, macOS and iOS, 0 compiler warnings each, TeamIdentifier 3564WUFN5X; the Mac bundle carries `com.apple.security.app-sandbox` and the new `com.apple.security.print`.
- Mac at 17:30: graceful quit, 164 kept as `EC Pad-164-20261117-173058.app` in the backups folder, in-place rsync, codesign verified, reopened, running at 165, 0 of 2,125 library files dataless before and after, 66 GB free, no errors logged by the new process in its first minutes. iPhone Duo: `devicectl` reports 1.0 (165), not launched.
- Not verified by anyone: a real Claude read of real handwriting (the new prompt rules, `transcribe` included, ran only against stand-in streams), a real Pencil, the Done → footer line → Undo / Review flow on the device, a real page from a printer, the Mac's print panel, the print popover's place on the iPad and the unfolded Duo, ⌘P on an iOS hardware keyboard.
- Open: the three Mac tests above fail on main without this work; on iOS the printed PDF's text layer keeps the hidden Markdown characters (paper is unaffected); Print… stays enabled on a note of only blank lines (it does nothing); a pen mark only moved, not redrawn, is not read again.


## 2026-11-17 — A wide table no longer covers the project rail (branch fix/table-over-project-rail)
Eddie: "fix this", with a screenshot of the Mac (dark, build 164, text size 27): a note with a wide table open with the columns hidden, the table's grid and bold row labels drawn over the project rail's rows.
- [x] Cause confirmed in a failing test first: `MarkdownLayoutManager.tableRect` centres a table wider than the text column on the whole pane (`(pane − width) / 2`, room `pane − 2 · editorPadX`), and nothing told the table about the rail, a SwiftUI overlay at x 24…232. At 1280 × 800 and 27 pt the table started at x 40 (1183 wide, legacy scroller pane 1263); on a 1376 pt iPad at x 45.
- [x] One decision: `AppModel.projectRailShown(width:compact:theme:)` (`projectRail(compact:)` plus `ProjectRail.fits`). `DetailColumn` asks it once, draws that rail (`ProjectRailHost` now only lays it out) and sets `AppModel.detailTableReserve` (`ProjectRail.reserve`, 256 pt, or 0) with `.onChange(initial:)`; the model hands it to `editor` and `synthesisEditor` (`EditorController.tableLeadingReserve` → `EditorTables.leadingReserve`), which re-run the view's inset pass and redraw the tables, no edit needed.
- [x] The rule: while the rail shows, a wide table starts at `max(centred on the pane, 256)` and its room is `EditorTables.room` (pane − reserve − right gutter, never narrower than the column), so it ends at the right gutter and scrolls in its grid. Reserve 0: the same formulas as before. Tables that fit the column keep the text's left edge. iOS (`tableRect` centres on the column) clamps the same way, using the container's x kept by the view (`MarkdownLayoutManager.containerLeft`).
- [x] Views: the note editor (notes, Claude Code notes, the Highlights page: `editor`) and the AI Doc (`.readOnlyNote`, `synthesisEditor`) follow the reserve. Open Beside's editor sits right of the detail, never beside the rail (reserve stays 0); My Doc beside AI Doc and file/PDF previews are `.fullBleed` (no rail); link and meeting cards draw no Markdown tables; Write It Up / Analysis / History panes and `MarkupOverlayRender` keep 0.
- [x] Tests, docs (DESIGN.md Tables paragraph, still 179 lines), this review.
### Review
- Numbers (Mac, 1280 × 800 window, columns hidden, 27 pt): before x 40, width 1183, right 1223 of a 1263 pane; after x 256, width 967, right 1223 (the gutter), scrolling. Columns shown, or Focus at the same width: x 40, 1183 wide, exactly the centred formula. iPad Pro 13-inch landscape (1376 × 1032, column at 428): before x 45 (1286 wide), after x 256, 1080 wide, right 1336; columns shown: centred on the column as before.
- Tests: `ProjectRailTests` +4 (`testAWideTableStartsRightOfTheRailAndCentresWithoutIt`: the rect, a narrow table unchanged, `tableCell(at:)` row/column 0 at the new first column and nil over the rail, columns shown → centred, hidden → clamped, Focus → centred, no edit between; `testTheAIDocsWideTableStartsRightOfTheRail`; `testAWideTablesRoomStartsPastTheRail`; `testWideTableBesideTheRailSnapshots`). Hosted `ECPadPhoneTests/PadTableRailTests` (iPad Simulator only). The Mac and iPad geometry tests were seen failing with the reserve held at 0.
- Snapshots: `apple/build/snapshots/window-table-rail-{light,dark}.png` (after), `window-table-rail-{light,dark}-before.png`; `apple/build/snapshots/ios/ios-ipad-table-rail-landscape-light.png` (after) and `-before.png`.
- Gates: `df -g /` 68 GB free; `xcodegen generate`; clean unsigned macOS build and clean generic iOS Simulator build, 0 compiler warnings each; full unsigned Mac suite (`com.eddie.ecpad.tests.tablerail`, load ~85–95) 2046 tests, 0 failures. iPhone 17 Pro Max Simulator (9E7FB995): the table, paste, insert, margin-note and Open Beside phone classes plus the new test, 27 tests, 0 failures, 1 skipped (the iPad-only test). iPad Pro 13-inch (89F37B71): `PadTableRailTests` 1/1; on the iPad, `PadScreenSnapshotTests` and 7 iPhone-sized table tests fail identically on main's code (checked by stashing), so they are not this change.
- Seen once: `EditorTableTests.testLiveTilingAndDisplayPaintWideTableOutsideProseColumn` failed in a 5-class run with the same numbers on main's code (paint starting mid-pane), and passed in the full suite.
- Not verified: the real Mac window and a real iPad (offscreen and hosted renders only); a wide table with margin notes on beside the rail (the clamp applies; its right end still runs under the margin column, as on main).

## 2026-11-17 — Build 166: a wide table starts right of the project rail
- Merged `fix/table-over-project-rail` (a670a0d0, on main 4f715293 = build 165; only this file conflicted, both sides kept), bump cb364299. Eddie sent a screenshot of a table drawn over the rail: “fix this”.
- Merged tree, unsigned host (`com.eddie.ecpad.tests.ship166`): `ProjectRailTests`, `TableHitTestTests`, `ExcerptBoxTableWidthTests`, `WindowSnapshotTests`, `NotionFileSendTests`, `ClaudeNoteEditedTests`, `EditorEscapeTests`: 46 tests, 0 failures. The full Mac suite ran on the branch (2046 tests, 0 failures), not on the merge.
- Signed Release 166, macOS and iOS, 0 compiler warnings each. Mac at 17:51: graceful quit, 165 kept in the backups folder, in-place rsync, codesign verified, reopened, alive, 0 dataless library files before and after, 67 GB free, no errors or exceptions logged in the first two minutes. iPhone Duo: `devicectl` reports 1.0 (166), not launched.
- Not verified: his own note in the real window (the snapshots use an invented table at his 27 pt size), a real iPad.


## 2026-11-17 — Share Project… (send a copy to another EC Pad user)
Eddie: “build a feature that allows me to share a project with another user of ec pad”. Decision (orchestrator): sharing sends a **copy**. Rule he can predict: *Share Project sends a copy of what the project shows; opening one always adds a new project and never changes anything already in the library.* No live sync, no account, no server, no CloudKit.
- [x] 1. `ZipWriter` (Release, stored + raw DEFLATE, streams to a file or builds in memory, refuses what `ZipArchive` would refuse: > 20,000 entries, an entry > 256 MB, > 1 GB in all, ZIP64); `EPUBFixture.zip` uses it; round-trip tests through `ZipArchive`.
- [x] 2. The package (`Model/ProjectShare.swift`): `<Name>.ecpadproject`, a plain ZIP: `project.md` (links relative to the package), `manifest.json` (format, app build, export date, Claude provenance), `notes/`, `files/`, `Claude Code/`, `My Doc.md`. Built off the main thread from what the project shows (live items + My Doc); a journal passage ships only its day; dataless files: downloads requested, one alert, nothing written; too large: one alert.
- [x] 3. Reading an incoming package as untrusted input: strict entry names, the reader's caps, manifest format check, `project.md` parsed then rebuilt with the `ProjectFile` editors (no hidden settings, http/https links only), every name through the library's safe-name functions.
- [x] 4. Import: a new project (unique-name rule), notes where project notes go (`projectNoteFolder`), pictures beside them (renamed and relinked when a name is taken), files and Claude Code notes into the project, `project.md` through `updateProjectFile`, Claude provenance into the recipient's ledger; a failure part-way removes what it made.
- [x] 5. Sending UI: “Share Project…” in `ProjectHandoffMenu` (the “…” menu and the sidebar/drawer row); a small sheet (name, what goes, what stays, Share… / Cancel) with `ShareLink` on both platforms.
- [x] 6. Receiving UI: `project.yml` exported UTI `com.eddie.ecpad.project` + document type (Owner); `receiveIncomingFile` branch by extension ahead of “Add <file> to…”; “Add “<name>”?” sheet; iOS inbox copy removed after Add and Cancel; every other way a file comes in decided on purpose.
- [x] 7. Tests (Mac `ProjectShareTests`, `ZipWriterTests`; hosted phone), snapshots of both sheets, DESIGN.md folded into the Projects line, gates, Review.
### Review (2026-11-17)
- Commits: f672e83b (ZipWriter), e61d40d3 (package model), ae2f7321 (menu, sheets, UTI, routing), 4384050f (tests), then this docs commit. Not merged, no build bump, not pushed.
- Design (the orchestrator's decision, not reopened): Share Project… sends a **copy**; one sentence: *Share Project sends a copy of what the project shows; opening one always adds a new project and never changes anything already in the library.* No sync, account, server or CloudKit.
- Package `<Name>.ecpadproject`, a plain ZIP (stored pictures and files, DEFLATE text): `project.md` (rebuilt with the `ProjectFile` editors at the package root: `# Name`, `Status:`, description, entries with their description lines and `Tags:`, `My Doc: notes/…` for a chosen My Doc, `## People`; links `notes/<name>.md`, `files/<name>`, `Claude Code/<name>.md`, web links as is), `manifest.json` (`{"app": "<CFBundleVersion>", "claudeMade": ["notes/…"], "exported": "<ISO 8601>", "format": 1}`), `My Doc.md` (the generated one), `notes/` (every live listed note, meeting and voice note under its file name, ` 2` on a clash; a journal passage as `notes/<yyyy-MM-dd>.md` holding only `JournalPassages.passage` of that day; the pictures they link by bare name, a second same-named picture renamed and its link rewritten), `files/` (every file beside `project.md`, listed or not), `Claude Code/` (its notes, and `charts/<picture>` they link). Built off the main actor after `flushSave`; the sheet opens at once with “Preparing a copy…”.
- Never sent: AI Doc and `.history/`, `CLAUDE.md`, `Highlights.md`, `.claude/`, the `granola-folder` setting (never in the rebuilt file), `.ecpad/` (Date Added and sort, handwriting, Mark Up, ledgers, filing), margin notes, threads, Claude conversations, note history, Trash and missing items (counted: “2 items in the Trash or missing stay behind.”), another journal day, the journal file itself. Not carried, on purpose: the voice-note mark and “edited by you” (the recipient didn't edit it); Claude Code notes are Claude's by their folder.
- Refusals while sending: any included file still in iCloud (notes, files, My Doc, then pictures) requests its download and fails the whole package: “N items are still downloading from iCloud. Try again in a moment.”; past the reader's caps (20,000 entries, 256 MB an entry, 1 GB in all, no ZIP64): “This project is too large to share as one file: over 1 GB in all, or a file over 256 MB.” Both as an alert over the sheet; no file is left.
- Receiving: an `.ecpadproject` is read from a copy in the app's temporary folder (made at once under the file's security scope), as untrusted input: names allowed only as `project.md`, `manifest.json`, `My Doc.md`, `notes/<.md or picture>`, `files/<name>`, `Claude Code/<.md>`, `Claude Code/charts/<picture>` (plus those folders), otherwise the whole package is refused (the reader itself refuses absolute, `..` and drive-letter names); the reader's caps; manifest missing, malformed or format < 1 → “This project couldn't be read. Ask for it to be shared again.”; format > 1 → “This project was shared from a newer EC Pad. Update EC Pad, then open it again.”; `project.md` parsed and rebuilt (only http/https links and paths that are entries of the package; description without `Status:`/`My Doc:` lines, HTML comments or headings; other prose kept). Nothing is written before Add Project. Add: `createProject` (Deal, Deal-2, …), notes via `createSheet` in `projectNoteFolder` (top-level Inbox, else the root; a meeting arrives as a note and keeps its kind under Conversations), pictures beside them via `writeNewFile` (never replacing; ` 2` and the link follows), files and Claude Code notes into the project through `safeProjectAttachmentName` (`project.md` arrives as `Attached project.md`), My Doc as `My Doc.md`, then `project.md` through `updateProjectFile`, Claude's notes into the recipient's ledger, the project opens (`openProject`; the iPhone shows its list). Any failure removes every file it made and the project folder; the sheet says “Nothing was added to your library…”. The iOS inbox copy goes after Add, after Cancel and after a read failure; a Mac source is never removed.
- Ways in, each decided: Open With / Share / AirDrop / Messages / Mail / double-click / the Chrome helper's `open -b` (Mac `AppDelegate.application(_:open:)` and `.onOpenURL`, iOS `.onOpenURL`) → `receiveIncomingFile` → the Add sheet, ahead of books and “Add <file> to…”. Add Files…, a drop on a project's sidebar row, list or drop zone, and a paste in the box all reach `addFilesToProjectReturningPaths` → the Add sheet, never attached (the other files of the same batch are added as before). A drop on a folder row → the Add sheet (before, files dropped on a folder did nothing). Unchanged: the editor's drops and pastes (pictures only, as for any other file); Import to Annotate (PDF and EPUB only); Save PDF to… (never a package).
- Menus (top-level items, after): project “…” Mac 8 (Add Files…, Granola, Open in Claude Code, Export for Claude…, Share Project…, Send AI Doc to Notion…, Status ▸, Update AI Doc), iOS 7; sidebar/drawer row Mac 8 (Add Files…, New Project…, Status ▸, Open in Claude Code, Export for Claude…, Share Project…, Rename…, Move to Trash), iOS 7. Each was one fewer. One edit (`ProjectHandoffMenu.actions(mac:)`).
- Tests: `ZipWriterTests` 5, `ProjectShareTests` 15 (Mac); `PhoneProjectShareTests` 3 (hosted, 9E7FB995). Each seen failing with its change mutated off (one build per side, every toggle at once, distinct assertions): passage leak, trashed items, dataless refusal, too-large mapping, provenance, picture relink, allowed names, newer format, size cap, description sanitizer, undo, the Add Files… interception, the menu item, the left-out sentence; ZipWriter name checks, caps, deflate, DOS date, never replacing a file; phone: inbox removal after Add and after Cancel, the list after Add. Not toggled: the two snapshot tests (frame assertions only) and the sender-side Granola strip (structural: the package's `project.md` is built from parsed fields, so no mutation short of copying the raw file exists; the receiving side's injected setting is covered by the sanitizer mutation).
- Snapshots looked at: `apple/build/snapshots/project-share-sheet-{light,dark}.png`, `project-share-sheet-preparing-{light,dark}.png`, `project-incoming-sheet-{light,dark}.png` (Mac, solid-glass fallback), `ios-project-share-sheet-{light,dark}.png`, `ios-project-incoming-sheet-{light,dark}.png` (iPhone width, real glass). Fixed from the first look: the disabled Share… drew as invisible glass (`.disabled` was inside `.primaryAction`).
- Gates: `df` 69 GB free at start, 62 GB at the end; `xcodegen generate`; clean macOS build (`build-gate`) and clean iOS Simulator build (`build-gate-ios`, 9E7FB995): 0 warnings each. Full unsigned Mac suite (`com.eddie.ecpad.tests.shareproject`, EC Pad open): 2087 tests, 1 failure, `DraftTests.testADraftReadsEverythingTheProjectLists` (scope “all” vs the project), which passes alone (13/13); the three known main failures passed in this run. Hosted `PhoneProjectShareTests` 3/3. `PhoneSmokeTests` (the project “…” and row menus changed): 12 tests, 1 skipped, 2 failures, both also failing without this work: `testTheFloatingMicOpensTheRecordingScreen` (known, no microphone) and `testSavePDFToAFolderFromMarkUp` (fails at the same line 334 with the base 4f715293 sources in this worktree).
- Incident: my first `PhoneSmokeTests` run started while another session's `TopCornerTests` run held 9E7FB995 (my check printed it and did not stop the command); I stopped mine after about 3 minutes, by which time it had installed and launched the app on that Simulator, so that session's run may have been disturbed. Later runs were gated by a script that refuses to start while another xcodebuild names the Simulator.
- Deviations from the brief: (1) the package is built when the sheet opens, not lazily inside the `Transferable`, so the iCloud and size alerts come before the share UI and the counts are what is sent; `ShareLink` then shares the built file through `ProjectSharePackageItem` (`FileRepresentation`, `.ecPadProject`) on both platforms; the iOS `ShareSheet` fallback was not needed. (2) An entry name outside the package's folders refuses the whole package rather than being skipped. (3) A drop on a folder row now raises the Add sheet. (4) Unreferenced notes in `notes/` are ignored on import.
- Not verified by anyone: a real AirDrop or Messages hand-off between two devices; double-clicking the file in Finder (and Open With) on a sandboxed signed build, including reading it under the security scope; that Finder and Files show the file as an EC Pad Project and never offer to unzip it; the share picker's anchor on iPad and on the unfolded Duo; the share sheet over the iOS sheet with real glass; a package larger than a few kilobytes (only the caps were tested, with small limits); VoiceOver on both sheets.


## 2026-11-17 — Import to Annotate, Settings and the pen at the top right (iOS) (branch `feat/top-right-settings`)
Eddie: “for import to annotate and settings can you have settings on right near the wifi on the duo and import to annotate can also be there”; asked where, he chose **Always there**; then “also add the pen annotate icon to that list” and “for example, there is a png and i want to draw on it”.
Rule (one sentence): on iPhone, iPad and the Duo the top-right corner always ends with Import to Annotate and Settings, and the pen is beside them whenever there is something on screen to draw on: a note, a PDF or a picture. The Mac is unchanged.
- [x] 1. One `ToolbarContent` for the corner (Import to Annotate `square.and.arrow.down`, Settings `gearshape`; glyphs with accessibility labels, `.help`, stable identifiers) as the trailing-most items of Home, a list, a project page and the detail (an open note after Edit, Mark Up, Claude and “…”, same placement as those); the split's detail bar on iPad / the Duo unfolded. Not while marking up, in Focus, recording or history.
- [x] 2. The two rows leave the iOS sidebar/drawer footer (Mac footer keeps Settings); dead code removed (the iOS rows, the close-the-drawer closure, `phoneSettingsRow`).
- [x] 3. Tests that used Settings as “the drawer is showing” re-anchored on the sidebar's version row; new UI and hosted tests for the placement; fit proven at the Duo's cover display, the Duo unfolded portrait and landscape, an iPad width.
- [x] 4. The pen on a picture or PDF preview (directly before Import to Annotate); no pen where nothing is drawable; the note keeps its Mark Up (no second pen); the iOS “Annotate” bar above a project PDF goes (the pen replaces it).
- [x] 5. A picture becomes a single-page PDF package like a project PDF (`sourceFile`, reopen reuses its markup; original untouched; EXIF orientation; size cap; off the main actor; dataless handled). Import to Annotate's picker takes `.image` too.
- [x] 6. Every way a picture comes in decided on purpose (lesson 2026-11-12).
- [x] 7. Mac unit tests (conversion, pen rule), hosted + UI tests, snapshots read, DESIGN.md edited in place (stays 179 lines), gates, review.
Review (2026-11-17).
- Commits: 97db3cc7 (corner + sidebar cleanup), 4e7f58fb (corner tests, UI tests re-anchored), 45fad8a0 (unused `LibraryMenu` removed), 8b1a8ac3 (pen, picture → PDF, picker takes pictures), c71e2763 (pen and picture tests), 65053714 (iPad bar test), 844e2b39 (Duo-host pen check), then this docs commit.
- Design (decided): one `ToolbarContent`, `TopCornerItems` (`Views/TopCornerToolbar.swift`), ends every iOS bar: Home (after Search), a list (after New Note), a project page, the phone's pushed detail and the split's detail column (after Edit, Mark Up, Claude and “…” on a note, in the note's placement, so the group moves to the bottom bar with them under the Pencil's tool picker). Import to Annotate `square.and.arrow.down` (`top-bar-annotate-import`, disabled while the library isn't usable), Settings `gearshape` (`top-bar-settings`): `Label`s, drawn as glyphs, with names and `.help`. None while marking up or in Focus (`TopCorner.shows`), none on the recording and history screens (no corner there), none while the drawer covers Home (Home's bar leaves). The drawer and sidebar lost both rows (the Mac footer keeps Settings; iOS ends in the version line, `sidebar-version`, 12 pt below the rows' fade). The pen (`PenBarButton`, Mark Up's glyph and name, filled with “Has marks” when the file has a markup, `top-bar-mark-up`) is first in the corner when the detail shows a project's or folder's PDF or picture that is listed and downloaded (`AnnotatableFile.penFile`); never on a note (its Mark Up), Home, lists or project pages. The iOS “Annotate” bar above a project PDF is gone (the pen replaces it: no duplicate).
- Bar items, left to right (frames in pt, hosted, iPhone 17 Pro Max host unless said): Duo cover 466: Home Library 24–60 | Search 290–330, Import 346–384, Settings 400–441; All: Back | New Note 289–330, Import, Settings 400–442; project: Back | Import, Settings; note: Back 20–64 | Edit 126–163, Mark Up 179–219, Claude 235–274, “…” 290–330, Import 346–384, Settings 400–441; picture or PDF: Back | pen 290–330, Import, Settings. Duo unfolded portrait 669 (titled): note sidebar 23–68, compose 84–125 | Edit 158–232, Mark Up 248–361, Claude 377–477, “…” 493–533, Import 549–587, Settings 603–645; project overview: sidebar, compose | Import, Settings; picture/PDF: titled pen 420–533, Import, Settings. Duo unfolded landscape 951 (glyphs): note … Edit 611–648, Mark Up 664–704, Claude 720–758, “…” 775–815, Import 831–869, Settings 885–927; on the Duo Simulator's vertical bar the column reads sidebar, compose, Edit, Mark Up, Claude, “…”, Import (499–537), Settings (551–589) top to bottom (host artifact x 399, lessons 2026-11-12). iPad mini (A17 Pro) 744 portrait: Edit 243–317, Mark Up 333–446, Claude 462–562, “…” 578–618, Import 634–672, Settings 688–730; landscape 1133: Settings 1077–1119. Nothing folded into the system's More, nothing overlapping, at any of these.
- Found and not hidden: at 402 pt (iPhone 17 Pro) a note's bar folds Import to Annotate and Settings into the system's More (`ios-corner-note-402.png`: Back, Edit, Mark Up, Claude, “…”, then the system's ellipsis 344–382); Home, lists, projects and files fit there. At 440 pt (Pro Max) the note fits (Settings 374–415). Not changed: dropping titles or moving items is Eddie's call.
- A picture: the pen (or Import to Annotate's picker, now `.pdf`, `.image`, `.epub`) makes a document package in `<library>/.ecpad/markup/<id>/` exactly like a project PDF: `markup.pdf` is a one-page PDF of the picture (`PicturePDF`: page = the picture's pixels in points, EXIF orientation applied, longest side ≤ 4,096 px keeping the shape, an upright in-cap JPEG embedded byte for byte, everything else drawn once losslessly on white), `sourceFile` = the picture's library path, so the pen on the same picture reopens its one markup (as a project PDF's Annotate did; from Files each choice is a new copy, as for PDFs). The picture is only read, coordinated, off the main actor; never written, moved or deleted. A picture still in iCloud shows “In iCloud · Downloading…” and no pen until it is here. No AI step: the annotator's existing document flow (Done keeps ink, no Claude).
- Ways a picture comes in, each decided: a project's files (+, box, drops, Files picker) → listed as a file → its preview has the pen; Open In / Share from another app → the existing “which project” sheet → a project file → the pen; Import to Annotate's picker → a copy in the annotator (new); a picture pasted or dropped into a note, or linked in one → the note's Mark Up (ink over the note), unchanged; a picture loose in a folder (not listed anywhere today) → not drawable from the folder, reachable through Import to Annotate's picker; the Photos library is not a way in (no change).
- Tests: Mac `PictureAnnotateTests` 10 (kinds, the pen's rule, page size/turn/cap, a PNG's page, an EXIF-6 JPEG upright, an upright JPEG embedded as is, unreadable input, a project picture's one markup reopened with the picture untouched, the picker taking a picture): each seen failing with its change mutated off (two runs). Hosted `TopCornerTests` 6 (rule, every bar at the Duo's three sizes, the drawer/sidebar have neither, none while marking up or in Focus, 402/440 recorded, the pen on a picture and a PDF opening the annotator): the rule, Focus and list-corner checks seen failing with the corner mutated (list item removed, Focus ignored); the pen test with the pen removed (12 failures). With the corner forced on while marking up the hosted app crashed (mutation only). `PadScreenSnapshotTests` now reads the bar's buttons (the platter views it read are not drawn on iOS 26.5: it found none and failed) and checks the corner. UI `TopCornerUITests` 2 (Home, All, a note, a project: both last and reachable, nothing folded; none in the drawer; none while marking up; each opens its sheet), replacing `testImportToAnnotateFromTheLibraryDrawer`; eight UI tests re-anchored from Settings to `sidebar-version`; the smoke test finds the pen on a PDF.
- Gates: `xcodegen generate`; clean macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite (`com.eddie.ecpad.tests.topright`) 2077 tests, 0 failures; whole `ECPadPhoneUITests` scheme on 9E7FB995: hosted 130 run, 1 skipped, 1 failing test (`MarkupDoneBarTests.testDoneIsUnderTheMoreButtonInTheDuosVerticalBar`, which needs the Duo's vertical bar: it passes on the Duo Simulator on this branch), UI 34 run, 12 skipped (fixture), 1 failure, the known `testTheFloatingMicOpensTheRecordingScreen`. Duo Simulator: `TopCornerTests` 6/6, `MarkupDoneBarTests` 1/1. iPad mini Simulator: `PadScreenSnapshotTests` and the pen test pass.
- Snapshots read (`apple/build/snapshots/ios/`): `ios-corner-{home,list,project,note}-{duo-outer,duo-inner,duo-inner-landscape}.png` (+ `-duo-sim`), `ios-corner-drawer-{duo-outer,duo-inner}.png`, `ios-corner-note-{402,440}.png`, `ios-pen-{picture,pdf}-{duo-outer,duo-inner,duo-inner-landscape}.png`, `ios-pen-picture-annotator-*.png`, `ios-ipad-note-*-{portrait,landscape}-{light,dark}.png`.
- Not verified by anyone: the real unfolded Duo (hosted bars only), a real Pencil on a picture, the buttons beside the real status bar, a real camera HEIC or a 48 MP photo, a picture evicted between showing and the tap, a tap on the pen in the hosted bar (the synthesized tap reached it only on the landscape host; elsewhere the test called its action).


## 2026-11-18 — Build 167: Share Project…; Import to Annotate, Settings and the pen at the top right
- Merged on GitHub as PR #1 `feat/share-project` (417730eb) and PR #2 `feat/top-right-settings` (a5894b9a) onto main 5584f48f (build 166); conflicts only in DESIGN.md (adjacent lines, each side kept) and this file (both sections kept). Bump f7b6cbe0. Eddie: “Merge”, then “install it”.
- Gates on the merged tree before the merge (743bd0c8, the same tree as a5894b9a): full unsigned Mac suite (`com.eddie.ecpad.tests.mergegate`) 2101 tests, 0 failures, 0 compiler warnings; iOS Simulator build 0 warnings; hosted and UI on the iPhone 17 Pro Max (9E7FB995): `TopCornerTests`, `PhoneProjectShareTests`, `NoteBarLabelTests`, `TopCornerUITests`, 14 tests, 0 failures. The whole phone scheme ran on the top-right branch, not on the merge.
- Signed Release 167, macOS and iOS, 0 compiler warnings each, TeamIdentifier 3564WUFN5X; the Mac bundle carries `com.apple.security.app-sandbox`.
- Mac at 10:28: graceful quit, 166 kept as `EC Pad-166-20261118-102811.app` in the backups folder, in-place rsync, codesign verified, reopened, alive after 12 s, 0 of 2,135 library files dataless before and after, 56 GB free, no errors or exceptions logged by the new process in its first minutes. macOS opens a `.ecpadproject` with the installed EC Pad and names it “EC Pad Project” (`URLForApplicationToOpenURL`, `mdls`). iPhone Duo: `devicectl` reports 1.0 (167), not launched.
- Not verified by anyone: a real AirDrop or Messages hand-off between two devices, opening a real shared project in the installed app (the Add sheet, the read under the security scope), the share picker's anchor on iPad and the unfolded Duo, the top-right buttons on the real Duo beside the status bar, a real Pencil on a picture, a camera photo.
- Open: on a 402 pt iPhone (17 Pro) an open note's bar folds Import to Annotate and Settings into the system's own “…” beside the note's “…” (Eddie's call); after sharing, the Share sheet's button still reads Cancel; notes that arrive in a shared project and were not written by Claude read as the recipient's own.


## 2026-11-18 — Plan (shelved by Eddie the same day: “I think pass for now”): collaborative projects on an iCloud shared folder
- Shelved, nothing built. Three ways were on the table: this iCloud shared folder plan; a CloudKit sync engine; a server-backed shared project on Personal OS (accounts by magic link, invite by email, a membership table as its shared lists use; testable alone with two accounts, but shared notes would live in its database and it needs new tables). I leaned to the Personal OS way. Send-a-copy Share Project… stays in build 167 as shipped; his “Remove it” was for when collaboration replaces it. If this is picked up again, start from his choice between those three.
Eddie: “when i share a project, that means i want it to be collaborative to soembody else that has the ec pad app”. Decided by him: the send-a-copy Share Project… (build 167) is removed; he installs EC Pad on the other person's device himself. Not yet decided: the sync mechanism (my recommendation below; the alternative is a CloudKit sync engine).
Design in one sentence: a shared project is one iCloud-shared folder that holds everything the project shows, and both people's EC Pad read and write that same folder.
- [ ] 0. Proof with a second Apple ID, no code (needs Eddie; about ten minutes): share a throwaway project folder from Finder; the other account accepts; record where it lands, that edits travel both ways, and whether the folder can be moved into that account's `EC Pad/Projects` and keep syncing. Known so far: `NSSharingService` (CloudSharing) reports it can share a project folder in the container (asked without UI, no invite sent). The answer to the move question decides step 4.
- [ ] 1. A shared project keeps its notes in its own folder. Today the scan skips everything under `Projects/<name>/` as notes (`LibraryStore` 397, 487; `ProjectFile.Section.of` 69-93) and new project notes go to `projectNoteFolder`. Needs: `.md` in a shared project's folder scanned as notes (lists, search, AI, `sheets`); Share Project… moves the listed notes in through the one move seam (`relocateNote` → `remapConnection`) after showing what moves; meetings and journal days are decided per kind (a journal day is never moved).
- [ ] 2. Two writers. Today a save is last writer wins with the other version only in that device's history (`keepVersionWrittenElsewhere`), `name 2.md` copies are listed and never merged, and `project 2.md` is hidden as an own file (entries silently lost). Needs: `project.md` conflict versions union-merged (the `FilingRecord.read` pattern), a note's conflict version shown beside it with Keep Both / Use This One, no `CLAUDE.md` rewrite and no Granola sync inside a shared project.
- [ ] 3. Sharing UI: Share Project… opens the system's iCloud invite (Mac `NSSharingService(.cloudSharing)`, iOS the share sheet's Collaborate); a shared project is marked and names who it is shared with (`ubiquitousItemIsShared` / `ubiquitousSharedItem*` keys, unused today); Stop Sharing.
- [ ] 4. The other person's side. If step 0 shows the shared folder can live in their `EC Pad/Projects`: nothing new beyond 1–3. If not: a project outside the library root, which nothing supports today (`resolveSafe` single gate, root-relative paths in every ledger, one bookmark, one watcher, one `CloudLibraryDownloads`); that is the largest piece and gets its own plan.
- [ ] 5. Remove send-a-copy (`ProjectShare*`, the `.ecpadproject` type and its ways in); `ZipWriter` stays (EPUB fixtures).
- [ ] 6. Proven with the real second person on a signed build before it is called done.
Does not travel in a shared folder (stays per person or per device): handwriting and Mark Up ink, pins, note history, Claude chats, Claude's kinds and tags, Date Added and sort; each person's AI Doc is generated on their own device with their own key.


## 2026-11-18 — Build 168: the sidebar lists projects by date last edited (STAGED, NOT INSTALLED)
- Merged `feat/projects-sorted-by-edited` (4cfe1410, on main d4c09f0b = build 167 + docs; no conflicts) as 7ea03c08; bump 0a07a08f. Eddie: “Projects in the sidebar should be sorted by date last edited.”
- Gates on the merged tree (the same tree as 4cfe1410): `xcodegen generate`; clean macOS build and clean iOS Simulator build (iPhone 17 Pro Max 9E7FB995), 0 compiler warnings each; full unsigned Mac suite (`com.eddie.ecpad.tests.ship168`, load average 90–400 from other sessions' builds) 2104 tests, 7 assertion failures in 5 timing tests: `LibraryLaunchTests` (3), `NoteMarkupInkTests.testTypingAboveShownMarkupInALongNoteStaysCheap`, `TranscriptPerformanceTests.testTherapyNoteWithFoldedTranscripts`. The three classes rerun alone: 18 tests, all pass except the markup ink timing test (12.62 against a bound of 12.31), which then passed 3 of 3 runs alone. Phone hosted and UI tests not run (no iOS view changed; the sort is in `AppModel.sidebarProjects`).
- Signed Release 168, macOS and iOS, from the release worktree at 0a07a08f: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, `CFBundleVersion` 168, `codesign --verify --deep --strict` clean; the Mac bundle carries `com.apple.security.app-sandbox`. Mac staged at `apple/build.noindex/releases/1.0-168/EC Pad.app` (`1.0-167` kept until the swap); iOS at `~/Code/.worktrees/ec-pad-release/apple/build-release-ios/Build/Products/Release-iphoneos/EC Pad.app`.
- STAGED, NOT INSTALLED on either device: the Mac still runs 167 and the Duo has 167; the install waits for Eddie's go. At staging: 37 GB free, library 2,191 files, 2 dataless.
- The feature worktree's `apple/build` and `apple/build-tests` deleted after the merge (worktree and branch kept).

## 2026-11-18 — CleanShot-style markup tools on PDFs and pictures (branch feat/markup-tools)
Eddie: “for marking up documents, i want them to be like clean shot … super useful” (with CleanShot's annotation toolbar). Decided: Mac, iPhone and iPad, one engine, a mark made on one device stays editable on the others (the Mac gets a markup mode for the first time); PDFs and pictures only (project and folder files, Import to Annotate copies), a note's Mark Up and Pencil handwriting unchanged; exactly nine labeled tools (Select, Box, Circle, Line, Arrow, Text, Number, Pen, Highlighter) plus Colour and Size; red to start.
- [x] 0. Spike PaperKit (Xcode 27.2 SDK): iOS `PaperMarkupViewController` is in-process (zoom, live insertion, selection handles all work in the Duo Simulator, iOS 27.2); on macOS 27 it is an out-of-process remote view (`_EXHostView`/`NSRemoteView`) that offscreen tests can neither drive nor see (blank snapshots, synthetic events ignored, `contentView` never follows its zoom). `PaperMarkup` itself (insert, `subelements`, `draw`, data round trip) works on both, off the main actor too.
- [x] 1. Storage + model: `page-N.paper` beside `.drawing`/`.png`, schema 2 only while a document has shapes, old ink imported as strokes, shapes in the flattened page and every export, strokes still reach Highlights; tests.
- [x] 2. The bar (`MarkupToolBar`) + tool model (next number, sizes, remembered tool/colour/size); light/dark snapshots.
- [x] 3. iOS annotator on PaperKit with the bar, Undo/Redo, Delete; hosted tests; Simulator screenshots (iPhone, the Duo).
- [x] 4. Mac annotator (own canvas over the same `PaperMarkup`), Mark Up on a project's/folder's PDF or picture, Open in the Markup inbox; offscreen snapshots.
- [x] 5. DESIGN.md (the markup paragraph, edited in place; 179 lines), gates, Review.
Review (2026-11-18).
- Design as briefed with one deviation: the Mac's pages are EC Pad's own canvas (`MacMarkupCanvas`) over the same `PaperMarkup` marks, not `PaperMarkupViewController`, which on macOS 27 is an out-of-process remote view (offscreen it never followed its zoom, ignored in-process events and rendered blank), so the shape tools could not be placed on it nor anything tested. Marks made on either side are the same `.paper` data. Everything needs iOS/macOS 27 (`subelements`, `ShapeMarkup`, `selection`): before 27 the iPhone and iPad keep the Pencil pages and the Mac has no markup mode (nothing faked, no tool dropped on 27).
- Text asks for its words in a small alert (both platforms) rather than typing in place; editing: Select + Edit Text (bar) or a double click (Mac); on iOS PaperKit's own selection menu also appears (its fill, stroke, text, duplicate, delete). Starting tool: Pen. Colour and Size open small popovers (a menu can't show the swatch on the Mac).
- PaperKit reports a programmatic change back as its own (settled, not equal); taken as an edit it cleared Redo and brought back replaced marks. The page ignores a report while it sets marks, or within 0.6 s with the same element ids. PencilKit refuses a drawing of PaperKit's marker strokes as they come (`-[__NSSetM addObject:]: object cannot be nil`): `.drawing` strokes are rebuilt from ink, path, transform and mask.
- Gates: `xcodegen generate`; clean macOS build and clean iOS Simulator build (9E7FB995): 0 warnings. Full unsigned Mac suite (`com.eddie.ecpad.tests.markuptools`): 2122 tests, 2 failures, both `JournalNoteTests.testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster` (a 2 s scan wait) at a load average over 300; that class alone passed on this branch afterwards and on the base commit. Hosted, Duo Simulator (iOS 27.2): `PhonePaperAnnotatorTests` 5/5, `MarkupDoneBarTests`, `TopCornerTests`, `PhoneMarkupHighlightsTests`, `PhoneHandwritingTests` green; `PhoneMarkupOverlayTests` 9/9 alone (its two Duo fold tests fail only in a multi-class run, as recorded 2026-11-17); `PhoneAnnotateTests`/`PhoneDocumentAutosaveTests` skip on 27 and pass on the iPhone 17 Pro Max Simulator (iOS 26.5), which keeps the Pencil pages (there `PhonePaperAnnotatorTests` skips). SwiftUI's “Modifying state during view update” runtime warning shows in the Duo fold tests on both paths, the Pencil pages on iOS 26.5 included: it predates this branch.
- Snapshots read: `apple/build/snapshots/markup-toolbar-mac-{light,dark,selection}.png`, `markup-mac-annotator-{light,dark}.png`, `markup-mac-mark-up-button-{light,dark}.png`; `apple/build/snapshots/ios/ios-markup-annotator-{iphone,duo-outer,duo-inner,duo-inner-landscape,selection-duo-outer}.png` (hosted on the Duo Simulator; the system's vertical bar at x ≈ 399 pt is the known host artifact).
- Not verified: a real Pencil (latency, palm, Pencil-only on iPad), a real finger drag through the shape layer on a device, a real mouse and trackpad on the Mac app (only in-process events to an offscreen canvas), the Mac sheet inside the running app, Share's picker, the iPhone 17 Pro Max at 440 pt on iOS 27 (its Simulator here is iOS 26.5), PaperKit's own text editing on iOS.

## 2026-11-18 — Build 169: the markup bar on PDFs and pictures (never installed: superseded by build 170, which carries it)
- Merged `feat/markup-tools` (a0b1c6bb) onto main 2f084b6e as 951c882a (one conflict, `tasks/todo.md`: both entries kept); bump 7a380a98. Eddie: “merge it”, then “ok so make build 169?”. 169 carries 168's projects-by-date change.
- Added after the worker's five commits: a0b1c6bb, a system before 27 skips a schema-2 document (`MarkupPackage.supportedSchemas`); there this build has only the Pencil pages, which would save strokes over the shapes.
- Gates on the merged tree: `xcodegen generate`; full unsigned Mac suite (`com.eddie.ecpad.tests.markupmerge`, load average 60–150 from other sessions) 2125 tests, 1 failure, `DraftTests.testADraftReadsEverythingTheProjectLists` (“all” is not equal to “project("Projects/Launch")”), which passed 13 of 13 alone, twice; 0 compiler warnings; clean iOS Simulator build (9E7FB995), 0 warnings. On the branch before the merge the full suite ran 2122 tests, 0 failures. Phone hosted tests were run by the worker on the branch only, not on the merged tree.
- Signed Release 169, macOS and iOS, from the release worktree at 7a380a98: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, `CFBundleVersion` 169, `codesign --verify --deep --strict` clean, the Mac bundle sandboxed and linked to PaperKit. Mac staged at `apple/build.noindex/releases/1.0-169/EC Pad.app`; iOS at `~/Code/.worktrees/ec-pad-release/apple/build-release-ios/Build/Products/Release-iphoneos/EC Pad.app` (it replaced the iOS 168 product there).
- STAGED, NOT INSTALLED: the install waits for Eddie's go. At staging the Mac's installed app reads 168; 46 GB free.
- Not verified by anyone yet: a real mouse or trackpad on the Mac canvas, a real Pencil or finger drag for the shape tools, the Share pickers.

## 2026-11-18 — A PDF shows its saved marks (branch `fix/pdf-shows-its-marks`)
Eddie, on the iPhone Duo with build 167: “i just annotated a pdf olto price and when i saved it it disappeared”. Nothing was lost: the ink was in the file's markup (`.ecpad/markup/<id>/`), but after Done the annotator closed onto the project's PDF viewer, which showed the file's own bytes; only the filled pen said there were marks. The same gap as the day before (“on my duo i dont see the markups saving on a pdf”, answered with autosave).
Design: one small seam, `Model/MarkedPDF.swift`: what a library file's preview shows over it (its markup, the newest waiting document made from it, the one the pen opens, when it has saved ink) and its reload key (markup id, last save, ink files, and the files' stamps on disk). The marks are drawn by the existing Share / Save PDF to… composer (`MarkupExport.annotatedPDFData`) over the markup's own pages, in memory, off the main actor; the file is never written. `PDFPreview` takes the file's library path and stays thin.
- [x] 1. `MarkupStore.documentMarkup` (the pen's rule, pure), `MarkupController.marks(forFile:)` (in memory, no disk read in a body) and `documentStamps` (stat of each document markup's PDF and ink files, taken in `reload`'s detached pass, so ink that iCloud brings after its sidecar changes the key).
- [x] 2. `PDFPreview`: the file at once (as before), then the marked pages in its place; rebuilt only when the key changes (never per rescan or body evaluation); the shown marks stay until new ones are made (no bare file in between); a failed build shows the file alone and retries on the next library revision; a discarded markup shows the file at once. One preview per file (`.id(url)`).
- [x] 3. Under the annotator (its full-screen cover, `markup.selected` is the markup) a save is built after a 1 s pause at utility priority; a build no longer wanted stops between pages (`Task.checkCancellation` in `flattenedPDF`). Usually the marks are ready by Done.
- [x] 4. Keeping his place (`PDFView.swapDocument`): the Mac round-trips `currentDestination` (top-left both ways); iOS reports it at the bottom-left and goes to a top-left, and its `currentPage` is not always the top page (the hosted Duo test landed a page further down), so iOS keeps the scroll offset when the pages are laid out the same, else the same page; both lay the new document out first.
- [x] 5. Pictures (point 7): small on the same seam, done separately: a picture with saved ink is previewed as its markup's one-page PDF with the ink instead of Quick Look; without ink, or once discarded, Quick Look as before.
- [x] 6. How the Mac learns of marks from the Duo: the library is the iCloud container, so `CloudLibraryDownloads`' `NSMetadataQuery` reports changes under `.ecpad/markup` (`isNoise` keeps only history and dotfiles out) → rescan → `markup.reload()` (it runs on every refresh, published or not) → new packages / stamps → new key → the open preview rebuilds; a download finishing also rescans (`onRemoteChange`). Not changed: on a plain folder library the FSEvents watcher ignores files inside existing markup folders (`LibraryWatcher.ignores`), so only another writer to that folder (not EC Pad) would go unseen until the next rescan; no sync runs there.
- [x] 7. Tests, DESIGN.md, lesson, review.
Review (2026-11-18).
- Seen on the landing screen: `apple/build/snapshots/ios/ios-pdf-marks-duo-outer.png` and `ios-pdf-marks-duo-inner.png` (hosted, the real app shell: pen → annotator → a line drawn on slide 1's canvas → a pause → left as Done leaves it → the project's PDF viewer shows slide 1 with the line, where he was), `ios-picture-marks-duo-inner.png` (a picture's line after Done), `apple/build/snapshots/pdf-marks-mac.png` (the page the Mac preview is on, drawn by its document: PDFKit's tiled page layers are not drawn by `cacheDisplay`, so the window itself renders blank). Marks shown about 0.75 s after Done in the hosted runs (built during the pause under the annotator). The first iOS snapshots showed the marked deck a page lower than the file had been; that is item 4, found by the snapshot, fixed and then checked by position in the hosted tests.
- Real-shape timing: a 36-slide 16:9 deck of 8.1 MB with ink on 18 slides is marked in 0.93 s on this Mac, off the main actor (it ticked 144 times meanwhile); a cancelled build returns after 18 ms.
- Tests: Mac `MarkedPDFTests` 7 (ink on the marked page by bitmaps of the marked and plain page, the file alone without ink / another file's / discarded / applied / a note copy / ink still in iCloud / no package PDF, the key across saves, a newer markup and ink arriving after its sidecar, the 36-slide build and cancel, swap keeps page and spot and clamps, a picture's ink), `MarkedPDFPreviewTests` 2 (the real `PDFPreview` offscreen: file first, marks on the page he is on, the same document through a rescan and markup reload, a second save without reopening, discarded → the file, under the annotator a save waits for the pause). Hosted `PhonePDFMarksTests` 3 (after Done on the Duo cover and unfolded, a picture, swap keeps the place). Seen failing with the change turned off: the preview tests with the marks dropped from the preview (“never showed the marks”), the key test with the stamps not kept, the Mac spot/clamp assertions and the iOS swap test with a plain `document =` (iOS goes to page 1; the Mac's own assignment happened to keep the page index of same-size pages, not the spot).
- Gates (final tree ed5bf3d1 + docs): `df` 56 GB free at start, 48 GB before the last runs; `xcodegen generate`; clean macOS build and clean iOS Simulator build (iPhone Duo 136A66CB), 0 compiler warnings each. Full unsigned Mac suite (`com.eddie.ecpad.tests.pdfmarks`, EC Pad open): 2109 tests, 5 assertion failures in 3 tests: `DragLayoutStormTests.testDraggingANoteOverTheSidebarAndDroppingItNeverLaysTheOpenNoteOutAgain`, `JournalNoteTests.testDailyJournalCommandCreatesAndOpensTodaysNoteWithoutRecreatingMaster` (recorded flaky), `NotePinsTests.testAppPinsExcludeDuplicatesFollowMovesAndSwitchLibraries` (failed once before on another branch, passing alone); the three classes alone: 25 tests, 0 failures. Hosted on the Duo Simulator, `PhonePDFMarksTests`, `PhoneDocumentAutosaveTests`, `PhoneAnnotateTests`, `TopCornerTests`, `PhoneOpenBesideTests`: 21 tests, 0 failures (a first run of the same set was killed mid-`PhoneOpenBesideTests`, “signal kill”, when another session's test run started on the same Simulator 5 s after mine; rerun alone afterwards).
- Not verified by anyone: the real Duo and a real Pencil; Eddie's real “olto price” deck (the timing is from a generated deck of the same shape); marks made on the Duo arriving on the Mac through real iCloud (the path is read from the code and each piece is tested: the stamps, the reload, the key, the preview's rebuild; no two-device run); iPad; the Mac's PDF preview drawn on screen (the snapshot is the shown document's page).
- Open: the annotated document is held in memory beside the file's while a marked PDF is shown (about the deck's size again); a marked picture is shown as a PDF page (PDFView's gray surround) rather than Quick Look; on a plain folder library the watcher still ignores files inside existing markup folders (only matters for a writer other than EC Pad).

## 2026-11-18 — Uploads show in All; a cold launch opens a new page (branch `feat/uploads-in-all-launch-new-page`)
Eddie: “any note that I upload, including a PDF, should go to all, and when I open the app for the first time, it should just default to a new page”. Built on 4e50c141 (main at build 168 + “a PDF shows its saved marks”). Rule A: an uploaded file behaves like a new note: it is in All, by date, so one just uploaded is at the top. Rule B: every cold launch lands in a new, empty note with the caret in it.
- [x] A1. All lists files among its notes by date (`Model/ListedFiles.swift`, `ListedFilesAppModel.swift`, `NoteCardSection.rows`, `Recents.grouped`): the PDFs, books and pictures with no folder (the scan now lists no-folder pictures, `noFolderPictures`, never a `-image-<stamp>` paste; a picture a no-folder note shows stays that note's) and every project's PDFs, pictures and Markdown/plain-text files (not links, books, project.md, CLAUDE.md, AI Doc, Highlights, `.history/`, `Claude Code/`, My Doc). A project's file sorts by its recorded Date Added (a copy keeps its source's dates); any other by its file date. A folder's list puts its PDFs and books among its notes the same way (the trailing “PDFs”/“Books” sections are gone). File rows reuse the card (file glyph, title, “PDF · N pages” / “Picture” / “Text”, date, the project as a chip; a PDF's first page); they open as their project or folder shows them (`openProjectItem`: the same `ProjectItemPreview`, saved marks, pen), the iPhone pushes over the list and Back returns to All. Delete: a project's file as its project deletes it, any other to the Trash with Undo (pictures added to `trashFolderPDF`).
- [x] A1 decisions: files stay out of the header count (“N notes” counts notes; it is not wrong with files below it), search, tags (none while a tag filters), the AI index, Claude's filing and “Not in a project”. ↑/↓ steps notes only. Memoized per snapshot (`listedFiles`, a version the cards key on, so an autosave that leaves the files alone does not invalidate them); `AnnotatableFile.kind` asks ImageIO once.
- [x] A2. Open In / Share / Open With: the sheet's first choice is **All** for a file All can show (`AllUpload`): .md/.markdown/.txt → a note at the root (its text as it is, named from the file, `-2` when taken) that opens; PDF/picture → copied to the root (`LibraryStore.copyFileToRoot`, ` 2` when taken, dated now) and shown. EPUB → Books (unchanged); any other kind → projects only (no “All”). The project copy and the root copy share one coordinated copy (`copyIn`). iOS's Inbox copy is removed after success (as before) and now on Cancel too (separate commit; only a resolved `Documents/Inbox` copy, `isOwnedInboxCopy`).
- [x] A3. iOS Import to Annotate keeps its PDF or picture as a file: at the root, or the shown project's file (`newNoteProject`), and the package's `sourceFile` points at it (`MarkupController.recordSourceFile`). The package is made first (it reads and checks the file), so nothing unreadable is kept; a file that can't be copied (over 200 MB) is annotated as before without a copy. The annotator still opens right after. Existing packages untouched.
- [x] A4. Every other way a file comes in, decided:
  - project “+” / Add Files… (⌥⌘A), drops on a project row, its Items area or drop zone, file/PDF paste in the project box: unchanged, project files, now visible in All (A1);
  - Finder files dropped on the Mac's sidebar background or note list while All (or Home) is shown: was refused; now as Open In's “All” (a note, or a file at the root; a book to Books; a kind EC Pad can't show is named in one alert); the list shows “Add to All” while a file is over it;
  - the same while a folder is shown: still refused (a PDF could land in the folder, but a picture in a folder is not listed, so one rule: refused), and a drop on a folder row still only moves notes (“other files never land in a folder”);
  - images dropped or pasted into a note: unchanged, they belong to the note (never listed in All);
  - Import from Link (Mac ⌃⌘L, the iOS sheet's link field): unchanged, already notes in All; a Google Slides deck stays a document package (a link, not an uploaded file);
  - Save PDF to…: unchanged (a folder's PDF now sorts among that folder's notes; a project's is a project file, in All);
  - EPUB from Open In / Import to Annotate: unchanged, to `Books/` (not a no-folder book, so not in All, as before);
  - a shared project (`.ecpadproject`) anywhere: unchanged, a new project;
  - Chrome's Send to EC Pad (Mac): reaches the same Open In sheet, so “All” is offered.
- [x] B. Every cold launch opens a new page (`Model/LaunchPage.swift`): `bootstrap` sets `launchPagePending`; once the ledgers load and the lock is open (`startLaunchPageIfPending`, from `openLibrary` and the unlock), off the main actor: the newest untouched `untitled*.md` at the root (text `#` or nothing, downloaded; `LibraryStore.rootUntitledNotes`) else a new one there (`# `, no folder, no project); then `open(path, focus: true)` with the bytes read ahead (no main-actor read). Nothing is made when something else was opened first; nothing is ever deleted. iPhone: pushed straight over Home (`ContentView` sets `usesPhoneStack` from the first frame, so it holds behind the lock too), one Back shows Home. Mac/iPad: Home in the list, the page in detail. Returning from the background and re-locking are unchanged. iCloud answering with another folder at launch re-arms it for that library.
- [x] B removed: the last-note restore (`pendingRestore`, `openLastSheetBeforeScan`, `restoreLastSheet`, `restoredSheetPath`, `restoredBeforeScan`, `restoringLastSheet`, `pendingSheetWasRestored`) and the `ecpad.lastSheet` key (nothing else read it). A library opened later (Change Library Folder, tests) opens no note.
- [x] Tests, DESIGN.md (179 lines), this section.
Review (2026-11-18).
- Commits: 6b3a6daf (A1 All lists files by date), fcb2927b (A2 Open In/Share offer All), 1c8f5cb5 (Cancel removes iOS's Inbox copy), 220b942a (A3 Import to Annotate keeps its file), 846ec17b (A4 Finder drops on All), e5dd5327 (B launch page), 745c3fbb (hosted tests wait for the editor's view), then this docs commit.
- Snapshots read: `apple/build/snapshots/uploads-all-list-{light,dark}.png` and `uploads-all-phone-{light,dark}.png` (offscreen Mac: “Price list” PDF at the top of Today, then notes, the project's deck/photo/brief with the “Olto” chip, the no-folder whiteboard picture, all among the notes by date); `open-in-sheet-light.png` (All first, then Launch, Deal, one glyph column); hosted on the Duo Simulator (outer display): `apple/build/snapshots/ios/ios-launch-page-duo-outer-light.png` (an empty note, the editing bar with ✓, “0 words”: the launch page with the keyboard's first responder), `ios-launch-back-home-duo-outer-light.png`, `ios-all-with-pdf-duo-outer-light.png` (All Notes: Pinned, then Today with “Price list · PDF · 2 pages” and its first page above Morning walk), `ios-all-pdf-open-duo-outer-light.png` (the PDF in the viewer, the pen in the bar).
- Perf (1,500 notes, 40 projects, 420 files): first build of All's cards 64 ms, a redraw 0.02 ms, the files alone 1.6 ms, after one note changed 40 ms (bounds 1,000 / 2 / 50 / 100 ms in `UploadsInAllTests`).
- Gates on the final tree: `xcodegen generate`; clean macOS build and clean iOS Simulator build (iPhone Duo 136A66CB), 0 compiler warnings each; full Mac suite 2,124 tests, 0 failures (`com.eddie.ecpad.tests.uploads`). Hosted iPhone suite (ECPadPhoneTests, 139 tests) on the Duo: failures in NoteBarLabelTests, PhoneInsertTableTests, PhoneMarkupShownTests (fold), PhonePasteTableTests and SplitSidebarButtonTests fail the same way on the base 4e50c141 (run from a `git archive` export); the fold ink tests of PhoneMarkupOverlayTests failed once under load and pass alone; testMarksSaveAsTheyAreDrawnAndReopenOnTheirNote failed once alone in its class and passes alone; PhoneFilingLineTests and PhoneMarkupCarryTests' footer snapshots were mine (fixed in 745c3fbb, pass).
- Not verified: real devices (the Mac app, the Duo), real iCloud (a launch page made on one device while another types in the same untitled note; the dataless skip is tested only with a stubbed `isDataless`), a real Open In from another app and a real Finder drag (tested through the model and item providers), the XCUITest suite (not run; each test backs to Home before it starts, but a launch now lands on a note).
- Open: ↑/↓ in the list steps notes only (files are skipped); a picture in a folder is still not listed anywhere but its project; a file dropped while a folder's list shows is still refused.
Integration with the markup bar (build 169, main 13e3c4fc merged as 03312665).
- [x] Compile: `MarkupExport.annotatedPDFData` is async on main; `MarkedPDF.data()` and its tests await it (in the merge commit).
- [x] 95e21c1d: a saved-marks preview counts `.paper` files as marks (`MarkedPDF.markFiles`): a shapes-only page (no strokes; the bar writes a `.drawing` per changed page, but nothing depends on it) shows its shapes; the key, the on-disk stamp and `MarkupController.reload`'s stamped documents include `.paper`, so one changed or arriving from another device rebuilds the preview; a `.paper` still in iCloud shows the file alone until it arrives. Still a detached task: `MarkupPaper.image` is nonisolated and PaperKit's `draw` is `nonisolated(nonsending)`, so rendering runs on that task's executor, off the main actor; cancellation is also checked between PaperKit pages.
- [x] A schema-2 markup on a system before 27: the loader skips it, the preview shows the file alone and nothing retries in a loop (a failed build retries only on a library change). Not new here, but there the pen finds no markup for the file and imports a fresh blank copy (main's `annotateProjectFile`).
- [x] Files from All with the new annotators: the pen (iOS 27) and Mark Up (Mac) go through the same `penFile` / `annotateProjectFile`, so a no-folder PDF or picture and a project's file shown from All open the markup bar on their own markup (tested on the Mac and hosted on the Duo); Import to Annotate's kept file reopens that markup; after Done the preview shows its marks, a Line shape included (`PhonePDFMarksTests` now draws on the bar's page on 27).
- [x] Tests: `MarkedPaperTests` (3: shapes-only page drawn, by bitmap; stamp and key change when a `.paper` changes or arrives, pending shows the file alone; the reload stamps a shapes-only document), `UploadsInAllTests.testMarkUpOnAFileFromAllOpensTheMacsMarkupMode`, `PhoneLaunchPageTests.testThePenOnAFileFromAllOpensTheMarkupBar`.
- Gates on the merged tree: `xcodegen generate`; clean macOS and iOS Simulator (Duo 136A66CB) builds, 0 warnings; full Mac suite 2,149 tests, 0 failures; hosted on the Duo: PhonePDFMarksTests, PhoneLaunchPageTests, PhonePaperAnnotatorTests, TopCornerTests, MarkupDoneBarTests, 0 failures. `PhoneNavigationUITests` ran and skipped itself (it needs `ECPAD_FIXTURE=1` and the fixture library in the app's container). PhoneFoldEditorTests failed twice in a 12-class hosted run and passed alone.

## 2026-11-18 — Build 170: a PDF shows its saved marks; uploads show in All; a cold launch opens a new page (INSTALLED, Mac and Duo)
- Eddie: “i just annotated a pdf olto price and when i saved it it disappeared”, then “any note that I upload, including a PDF, should go to all, and when I open the app for the first time, it should just default to a new page”, then “install it when its ready”. Nothing had been lost: 19 pages of ink were saved in the markup package; the project's viewer showed the file without them.
- Merged `feat/uploads-in-all-launch-new-page` (16445105; it carries `fix/pdf-shows-its-marks` and main at build 169, the markup bar) as 71065850; bump ed12302c. 170 carries 168 (projects by date) and 169 (the markup bar), neither of which was installed on the Duo before.
- Integration with the markup bar: `MarkedPDF` awaits the now-async `MarkupExport.annotatedPDFData` and counts `.paper` files as marks (shapes-only pages show, key and stamps follow them), 95e21c1d.
- Gates on the merged tree (16445105, the tree of 71065850): `xcodegen generate`; clean macOS and iOS Simulator builds (Duo 136A66CB, iOS 27.2), 0 compiler warnings each; full unsigned Mac suite 2,149 tests, 0 failures; hosted on the Duo Simulator `PhonePDFMarksTests`, `PhoneLaunchPageTests`, `PhonePaperAnnotatorTests`, `TopCornerTests`, `MarkupDoneBarTests` 18 tests, 0 failures. `PhoneNavigationUITests` skips itself without `ECPAD_FIXTURE=1`; the rest of the XCUITest suite was not run (a real launch now lands on a note, not Home: those tests may need a Back first).
- Signed Release 170, macOS and iOS, from the release worktree at ed12302c: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, `CFBundleVersion` 170, `codesign --verify --deep --strict` clean, the Mac bundle sandboxed.
- Installed on the Mac at 17:55 (graceful quit, 168 archived as `EC Pad-168-20261118-175506.app`, in-place rsync, signature verified, reopened; the app was checked by its path, not `pgrep -x`). After relaunch: running at 170, 2,197 library files, 0 dataless before and after, 51 GB free, no app errors or crash report in the first minutes; the launch reused the untouched `untitled.md` already at the root (no new file). Installed on the iPhone Duo (00008160) with `devicectl` at 17:56.
- Staging pruned to `apple/build.noindex/releases/1.0-170` (167, 168 and the never-installed 169 removed; installing 169 now would be a downgrade).
- While merging, main's checkout had another session's uncommitted `tasks/lessons.md` entry (the build 168 install lesson). It was set aside, the merge made, and the same four lines put back uncommitted after this branch's lesson; a copy is not needed once that session commits it.
- Not verified by anyone yet: on the real Duo, his Olto PDF showing its 19 pages of ink in the project (the old Pencil ink through the new viewer path), the pen and the markup bar on a file opened from All, Share → “All”, the launch page with the keyboard up; on the Mac, a Finder drop onto All and Mark Up from All with a real mouse; marks made on the Duo reaching the Mac's open preview over iCloud.

## 2026-11-19 — A launch shows Home again; the iPhone returns to Home after 10 minutes away (branch `fix/launch-shows-home`)
Eddie, 11-19: “the main screen upon opening should be the home screen”. Asked, he chose “Home only” (opening creates nothing; the Mac and iPad show the last note in the detail as before build 170) and, on the iPhone, Home after more than 10 minutes in the background.
- [x] A cold launch shows Home and creates nothing (all platforms): build 170's launch page (e5dd5327) taken out by hand. `LaunchPage.swift`, `launchPagePending`, `startLaunchPageIfPending`, `openLaunchPage`, `launchPageIsFree`, `prefetchedNote` and `LibraryStore.rootUntitledNotes` are gone; the restore is back as before 170 (`ecpad.lastSheet` written on open, rename and move; `openLastSheetBeforeScan` before the first scan, the scan's newest-note fallback; on the iPhone loaded behind Home, not pushed). Nothing is deleted: an `untitled.md` 170 made stays. `ContentView` no longer sets `usesPhoneStack` on its first frame (it existed only to push the launch page before `PhoneShell` appeared; `PhoneShell` sets it as before 170). Uploads in All, Open In's “All”, Import to Annotate keeping the file, Finder drops, `MarkedPDF` and the markup bar stay.
- [x] Tests: the pre-170 restore assertions are back (`LibraryLaunchTests`, `ThreeColumnTests`, `PhoneNavigationTests`, `PhoneFoldTests`, `HighlightsTests`, `HighlightsSnapshotTests`, the hosted shells). `PhoneLaunchPageTests` lost its launch-page test and is `PhoneAllFilesTests` (All's file row, the markup bar on a file from All). New `LibraryLaunchTests.testAColdLaunchShowsHomeAndCreatesNoFile` (bootstrap as the iPhone's shell: the library's files unchanged, Home, `phonePath` empty, the last note loaded behind).
- [x] The iPhone returns to Home after more than `AppSettings.homeAfterAway` (10 min) in the background (`Model/HomeAfterAwayAppModel.swift`; pure `AppModel.showsHomeAfterAway` on an injectable `clock`; iPhone idiom only via `returnsHomeAfterAway`, the Duo folded or unfolded). The note is saved (`flushSave`), Mark Up ended as leaving a note ends it, a PDF or picture annotator closed after its ink is flushed, search, note settings and history closed, `phonePath` cleared; the Duo unfolded shows Home in the list and keeps the note in the detail. Held (nothing changes) during a recording or its transcription (`voice`, the recording screen or cover), dictation, Claude reading a markup, or a sheet asking a question (Open In's “Add … to…”, a shared project, Import to Annotate, the file importer, Add to…, a text prompt). Locked on return: applied once after the unlock (`lock.onUnlock`).
- [x] Tests: `HomeAfterAwayTests` (8, Mac, the model as an iPhone with its clock moved: the rule's edges, 9 min keeps the note, 11 min shows Home with typed text saved and only once, a recording and a sheet are not interrupted, the iPad/Mac never reset, the Duo unfolded keeps the detail, locked waits for the unlock); hosted `PhoneHomeAfterAwayTests` (Duo outer display, 9 then 11 minutes on the real `ContentView`; render `apple/build/snapshots/ios/ios-home-after-away-duo-outer-light.png` shows Home).
- Verified on the final code tree: xcodegen; clean macOS build and clean iOS Simulator build (iPhone Duo, iOS 27.2), 0 compiler warnings; full unsigned Mac suite 2,157 tests, 0 failures; hosted on the Duo Simulator `PhoneAllFilesTests`, `PhoneHomeAfterAwayTests`, `PhoneFoldEditorTests`, `PhoneHandwritingTests`, `PhoneMarginNotesTests`, `PhoneMarkupOverlayTests`, `PhoneMarkupShownTests`, `PhoneFilingLineTests`, `PhoneMarkupCarryTests`, `PhonePDFMarksTests`, `TopCornerTests` all pass, `SplitSidebarButtonTests` 10/13: the three landscape side-by-side tests fail with the same “beside the note” assertion, and the same tests fail on main 225810f1 run from a `git archive` export (pre-existing, recorded before).
- Not verified: on the real Duo or Mac (not installed, no build bump); a real 10-minute background on a device (tests move the clock); the lock + Face ID path on a device; `PhoneNavigationUITests` (skips without the fixture library).

## 2026-11-19 — Build 171: a launch shows Home again; the iPhone returns to Home after 10 minutes away (INSTALLED, Mac and Duo)
- Eddie on build 170: “the main screen upon opening should be the home screen”. Asked, he chose Home only (nothing created at launch; the Mac and iPad restore the last note in the detail as before 170) and, on the iPhone, Home after more than 10 minutes in the background.
- Merged `fix/launch-shows-home` (faf0e3e0) as d9f909ef; bump 61dedc98. Gates on that tree (main had not moved, so the branch's tree is the merged tree): `xcodegen generate`; clean macOS and iOS Simulator builds (Duo 136A66CB), 0 compiler warnings; full unsigned Mac suite 2,157 tests, 0 failures; hosted on the Duo Simulator 64 tests, all passing except three `SplitSidebarButtonTests` landscape tests that fail the same way on main (recorded before).
- Signed Release 171, macOS and iOS, from the release worktree at 61dedc98: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, `CFBundleVersion` 171, `codesign --verify --deep --strict` clean.
- Installed on the Mac (graceful quit, 170 archived in `EC Pad Backups.noindex`, in-place rsync, signature verified, reopened, running at 171; 2,215 library files, 0 dataless before and after, 74 GB free) and on the iPhone Duo (00008160) with `devicectl`. Staging pruned to `1.0-171`.
- Not verified on a device: a real 10-minute absence on the Duo (tests move the clock), the unlock path, the Mac restoring his last note after this relaunch.
- Open: “pad markup doesnt work after the first item on a pdf” (2026-11-19, build 170), in work on `fix/markup-after-first-mark`; not in 171.

## 2026-11-19 — The markup bar keeps working after the first mark (branch `fix/markup-after-first-mark`)
Eddie, build 170: “pad markup doesnt work after the first item on a pdf”. His package for the project PDF held exactly one shape on page 1 (`page-1.paper` 868 bytes, `page-1.drawing` 42 bytes, no strokes), saved about 40 s before he wrote.
- Cause (iPhone and iPad; not the Mac): `PaperPageHost.hitTest` (`Views/PaperAnnotatorView.swift`) let a touch through under `PencilInputPolicy.pencilOnly` only when `event.allTouches` already held a Pencil touch. UIKit hit-tests before it lists the touch on the event: with real touches in the Duo Simulator the event's touches were empty at every hit test (`[]`, logged). The page turns Pencil-only when the first Pencil stroke ends (`PencilTouchDetector` → `sawPencil`), and is always Pencil-only on iPad. So the first mark worked, then every later touch, the Pencil's included, fell through to the pages' scroll view: no shape, no ink, nothing saved. On iPad nothing could ever be drawn.
- Fix (d1b79710): the page takes every touch; the type is decided where it is known. The shape layer (`MarkupCaptureView.touchesBegan`) ignores a non-Pencil touch once the Pencil is seen, so a finger scrolls the pages as intended; Pen, Highlighter and Select are PaperKit's canvas, which tells a finger from the Pencil itself. The policy moved from the host to the shape layer. No new UI; storage untouched.
- Ruled out with tests, on both platforms (the Mac never had this gate): the 600 ms save, `selected` replaced by the save, `MarkupController.reload` and `documentStamps`, the marked preview rebuilding under the annotator (iOS cover, Mac sheet), the echo guard, the tool being reset, the session or canvas being rebuilt. Probes: the real model with the session across save and reload (Mac, 3 of 3 marks saved); the real `ContentView` window and sheet on the Mac (same canvas, same session, every mark saved); hosted on the Duo, the real shell with a project PDF opened through the pen, a capture-layer drag delivered where the window hit-tests (hits the shape layer, 3 of 3 saved, folded and unfolded); with real touches in the Simulator (an XCUITest against a probe project in the Simulator app's library, removed afterwards) a finger drew box after arrow after arrow across saves while the policy stayed any-input.
- Also seen with real touches in the Simulator, not fixed: (1) a finger drag that is more vertical than horizontal on a shape tool scrolls the pages instead of drawing (the pages' scroll view delays content touches and its pan wins); (2) the Pen and Highlighter with a finger drew nothing in PaperKit at all (the touch lands on PencilKit's `PKSelectionGestureView`, not its drawing view), with or without the controller as a child view controller, with the outer scroll and palm guard off, and with `directTouchAutomaticallyDraws` false. Both need a real device to judge (Simulator touches are mouse-made); neither is “after the first item”.
- Same pattern elsewhere, not changed here: `HandwritingCanvasView.hitTest` (`Editor/HandwritingLayer.swift`) and the book page's Pencil layer (`Views/BookPageView.swift`) also decide by `event.allTouches` in `hitTest`; if the Pencil handwriting or book ink ever fails to start on a device, this is the first suspect.
- Tests (ea38c198): hosted `PhoneMarkupAfterFirstMarkTests` 2 (after the first Pencil stroke every tool still reaches the page, hit-tested with an event that lists no touches, Duo folded and unfolded; a Pencil box, the pause's save, a reload, then a second box and an arrow, all three saved and kept after Done, while a finger draws nothing and leaves the scroll view's pan on). Both failed on the unfixed code (14 assertion failures: the hit fell to SwiftUI's `PlatformGroupContainer`, 1 of 3 marks) and pass with the fix. Mac `MarkupAfterFirstMarkTests` 1 (the real window and sheet: boxes, an arrow and a stroke before and after the save and a reload, 4 of 4 saved and kept); it passed before the fix too (coverage, the Mac had no bug).
- Rescan cost (his Mac took 13–21 s twice): measured on a temp library of 2,916 files (1,800 notes, 40 projects with 80 PDFs, 40 markup packages of 10 inked pages): a rescan 82–88 ms, `markup.reload` with 40 stamps 17 ms, All's file list under 1 ms, a markup save 122 ms and the rescan after it 84 ms. `rescan: … ms` logs only the scan itself, which never enters `.ecpad`. Nothing here explains 13–21 s; load from the other builds remains the likely cause. No change.
- Snapshot read: `apple/build/snapshots/ios/ios-markup-after-first-mark-duo-outer.png` (after Done, the project's PDF preview shows both boxes and the arrow).
- Gates: `xcodegen generate`; clean macOS build and clean iOS Simulator build (Duo 136A66CB), 0 compiler warnings each; full unsigned Mac suite (`com.eddie.ecpad.tests.markupfix`) 2,150 tests, 0 failures; hosted on the Duo: `PhoneMarkupAfterFirstMarkTests`, `PhonePaperAnnotatorTests`, `PhonePDFMarksTests`, `MarkupDoneBarTests`, `TopCornerTests`: 17 tests, 0 failures.
- Not verified: a real Pencil on the Duo or an iPad (the Simulator cannot make Pencil touches; that the event lists no touches at hit time was seen with finger touches, and UIKit hit-tests every touch the same way). On the Duo: open a project PDF, draw a box with the Pencil, wait a second, draw two more boxes and an arrow, a Pen stroke, Done: all should be in the preview. Then a finger drag on the page should scroll it, not draw a box.

## 2026-11-19 — Build 172: the markup bar keeps working after the first mark (INSTALLED on the Duo; the Mac stays on 171, 172 staged)
- Eddie on build 170: “pad markup doesnt work after the first item on a pdf”. Cause: `PaperPageHost.hitTest` decided Pencil-only by `event.allTouches`, which is empty while UIKit hit-tests, so once the Pencil was seen every touch was refused (iPhone and iPad; the Mac never had it). Fix d1b79710: the policy moved to `MarkupCaptureView.touchesBegan`.
- Merged `fix/markup-after-first-mark` (4bc893c1, with main at 171) as a02aa88b; bump 853c9b81.
- Gates on the merged tree: clean macOS and iOS Simulator builds, 0 compiler warnings; full unsigned Mac suite 2,158 tests, one test failing (`LibraryLaunchTests.testLaunchFillsSnapshotAndDrawer`, 3 assertions, load average about 40), the class alone 9 of 9; hosted on the Duo Simulator 19 tests, one failing (`PhoneMarkupAfterFirstMarkTests.testAfterThePencilEveryToolStillReachesThePage`, the Pen assertion 0.3 s after choosing the tool, right after the Mac suite), the class alone 2 of 2, twice.
- Signed Release 172, macOS and iOS, from the release worktree at 853c9b81: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, `CFBundleVersion` 172, `codesign --verify --deep --strict` clean.
- Installed on the iPhone Duo (00008160) with `devicectl`. NOT installed on the Mac on purpose: the change is iOS-only, so the Mac keeps running 171 (no restart for nothing); Mac 172 is staged at `apple/build.noindex/releases/1.0-172` and the next Mac install supersedes it.
- Not verified: a real Pencil on the Duo (the Simulator makes no Pencil touches). Seen with real finger touches in the Simulator and left open until Eddie says how he draws: a mostly vertical finger drag with a shape tool scrolls instead of drawing; Pen and Highlighter drew nothing with a finger (may be the Simulator). The same `allTouches`-in-`hitTest` pattern remains in `HandwritingCanvasView.hitTest` and `BookPageView`'s Pencil layer.

## 2026-11-20 — Home hides empty notes; the sidebar foot is one line (branch fix/home-tidy)
Eddie marked up the unfolded Duo's Home: four Today cards with no preview at 10:13 AM (“IM Marketing Ideas”, “untitled-3”, “Read Later”, “Table”), “Read Later” circled with “EMPTY?”; and the sidebar's two stacked lines “Downloading 17 from iCloud…” (cut to “iCloud..”) over “EC Pad 1.0 (172)”, marked “Improve UI?”. Three of the cards were projects' untouched `My Doc.md` (only `# <name>`, written the first time a project is opened), one a 2-byte blank note.
- [x] One pure predicate “this note has nothing to show” (`BlankNotes.isBlank`, `Model/NoteLists.swift`): text available and no visible character, or a project's `My Doc.md` still only its `# …` heading. A note still downloading is never blank; an ordinary heading-only note is not blank.
- [x] Applied to Home's cards (`PhoneHomeRecents.make`, the 20-card cap after the filter) and the sidebar's Recent (`SidebarProjectNotes.make`; pins exempt). All, search, folders and projects unchanged.
- [x] Tests: the predicate's cases, Home's screenshot case with the cap, the sidebar's Recent, Home's memo rebuilding when a hidden note gains text.
- [x] Sidebar foot: one line, the version leading (`sidebar-version` kept), “Syncing N” with the iCloud glyph trailing only while files are pending, glyph + number at the narrowest sidebar; never truncated.
- [x] Offscreen snapshots of the foot at the normal and minimum widths, light and dark, read.
- [x] Gates: xcodegen, macOS and iOS Simulator builds (0 warnings), unsigned Mac suite, hosted ECPadPhoneTests, ECPadPhoneUITests (results in the Review).
Added the same day, once Eddie decided his other marks:
- [x] Change 3: Home has no date line (every platform; banner, New Note and Record stay).
- [x] Change 4 (“Too much shit?” on a note's six unlabeled icons): the note bar is Mark Up, Claude, “…”, with Done only while editing; no Edit (a tap on the text edits, an empty note's page too); Settings at the foot of the sidebar and drawer on iOS; Import to Annotate a labeled button atop the Markup screen (the Markup row always shown on iOS, the count trailing); the corner keeps only the pen.
- [x] Change 5 (“CONFUSING?” on the Projects | Folders switcher; he chose Projects only, 2026-11-20): the sidebar lists Projects only; folders and Themes are a filter menu at the top of All.
  - Design: the filter reuses the scopes (`NoteScope.folder`, `.aiFolder`): the list, its title, search, `validateScope` and the restored scope work unchanged, and the only new rule is that the sidebar's All Notes row is selected for any non-project scope (`FolderFilter.selectsAllNotes`). The two filters of All are exclusive on purpose: “Not in a project” shows only with no folder chosen, and choosing a folder turns it off (`scope`'s didSet already did).
  - Removed: `SidebarSpaceSwitcher` and its hover-to-switch drop delegate, `SidebarSpace` (and `ecpad.sidebar.space`, deleted at launch), `selectSidebarSpace` / `sidebarSpaceHover`, View › Projects ⌥⌘1 and Folders ⌥⌘2, `SidebarFoldersSection`, `SidebarThemesSection`, `FolderSidebarRow`, `FolderDropDelegate` and `folderDropTarget`, the keyboard rows for folders and themes.
  - Capability inventory (what the Folders space offered → where it is now): folder rows with counts and nesting → the filter menu (counts in each title, nested folders as submenus); + New Folder → the menu's New Folder…; a folder's New Note, New Folder…, Rename…, Move to Trash → the “…” beside the filter while that folder is chosen; Themes (collapsible, counts) → the menu's Themes submenu with counts (the “Organizing” spinner beside the Themes header is gone: not carried over); no “No Folder” row existed (2026-11-13); drag a note onto a folder row → the note's Move menu (`MoveNoteMenu`, in every card's and note's menu on Mac, iPad and iPhone; there is no drop target for a folder any more); a Mac browser link dropped on a folder row → dropped on the list while that folder is chosen it imports there (`listLinkDropGroup`); a shared project package dropped on a folder row → Open In / the project's + still take it, a folder no longer does; ↑/↓ over folder rows → gone (the menu is the way in). `FolderDropHandler` and `AppModel.dropOnFolder` stay as tested model code with no UI caller (left for a follow-up delete if the drag is not coming back).
  - The iPhone: wherever the drawer's Folders led, All's filter does (the same list screen, its title the folder's name). A launch, the 10-minute return to Home and a restored folder scope show All Notes with that folder as the filter.
- [ ] Change 6 (“also make the sidebar nicer. use apple HIG to design it”): the sidebar redrawn by the HIG. NOT STARTED on this branch (see Review).
- Review (2026-11-20). Commits: 618898a7 (Home and the sidebar's Recent leave out blank notes), ac0f9b10 (the sidebar's foot is one line), 59f4fee2 (Home has no date line; it also carries the DESIGN.md lines for the first two), fd36d52f (the note bar holds only the note's tools), b0c13eef (Projects only; folders are All's filter), 1f742c9e (bar tests on the hosted Duo Simulator), then this record.
  - `SheetMeta.content` is the note's whole text (the scan decodes the full file), so `BlankNotes.isBlank` stops at the first visible character and, for a My Doc, at the first one after its heading line.
  - Gates: `xcodegen generate`; final macOS build and iOS Simulator build (9E7FB995), 0 compiler warnings; full unsigned Mac suite (`com.eddie.ecpad.tests.hometidy`) 2,169 tests, 0 failures on the Change 5 tree (2,168 on Changes 1–2 at ac0f9b10); later list and filter classes again 41/41. The iPhone 17 Pro Max Simulator (9E7FB995) runs iOS 26.5, where the hosted ECPadPhoneTests runner crashes before any test (`+[XCTestCase(RuntimeUtilities) _allSubclasses]`), on main 58a1daf1 too; the whole ECPadPhoneUITests scheme therefore ran on the iPhone 18 Pro Max Simulator (A8420CA7, iOS 27.2): 184 run, 156 passed, 18 skipped (fixture-only and iPad-only), 10 failed; after fixes the folder filter and book UI tests pass alone. Of the rest, `SplitSidebarButtonTests` ×4 and `PhonePDFMarksTests.testSwappingTheDocumentKeepsThePage` fail the same way on main on that Simulator; `MarkupDoneBarTests` needs the Duo (passes there); `PhoneInsertTableTests` passed alone; `testTheFloatingMicOpensTheRecordingScreen` is the known no-microphone failure. Duo Simulator (136A66CB): `PhoneFoldEditorTests`, `MarkupDoneBarTests`, `TopCornerTests` pass; after that the Duo Simulator stopped launching the app ("Simulator device failed to launch com.eddie.ecpad"), so the last NoteBarLabelTests change ran on the iPhone 18 Pro Max only.
  - Snapshots read: `sidebar-foot-{260,220}-{17,12345,0}-{light,dark}` (one line, the version never cut; 12,345 still fits as “Syncing 12345” at 220 pt on the Mac, so the glyph-and-number fallback was not reached); `home-cards-iphone-light`, `home-cards-ipad-dark`, `mac-home-dark` (no date line); `mac-all-filter-closed-*`, `mac-all-filter-work-*`, `folder-filter-{phone,column}-{all,work}-*`, `phone-drawer-light` (projects only, Settings in the foot).
  - Not done: Change 6 (the HIG sidebar pass) was not started on this branch; it needs its own session. Not verified: real devices; VoiceOver on the filter menu (on the iPhone the menu's accessibility element spans the list row, so UI tests tap the drawn chip; a VoiceOver double-tap on that element is unproven); the Duo's last test change.

## 2026-11-20 — The sidebar redrawn by the HIG (branch `feat/sidebar-hig`)
Eddie: “also make the sidebar nicer. use apple HIG to design it”. Product rules win where they differ from the HIG (monochrome icons, Helvetica Neue chrome, the glass, Settings at the foot, no customisation).
- [x] Before snapshots first (Mac at small / medium / large, long project, folder filter; iPhone drawer light / dark / AX; Duo split light / dark / folder filter), `sidebar-hig-before-*`.
- [x] Measured the system sidebar on macOS 27 (`SidebarMetricsTests`: a real `List { Label }.listStyle(.sidebar)` under each `sidebarRowSize`): rows 25 / 32 / 40 pt, titles 11 / 13 / 15 pt, symbols 14 / 16.5 / 19 pt, title x 26 / 30 / 32. Token sets `sidebarMetricsSmall/Medium/Large` (and `sidebarMetricsTouch`, 44 pt, for iOS) are those numbers; the test asserts it.
- [x] Groups: one untitled top group with no gaps (Home, Search, All Notes, Insights, Highlights, Markup), then Projects, Pinned, Last 7 Days; one gap between groups, one header-to-row gap.
- [x] “All” → “All Notes” (sidebar row, the Choose a Project sheet's first choice, the Mac's file-drop label “Add to All Notes”, phone UI tests).
- [x] Collapsible groups (`SidebarFolds`, `ecpad.sidebar.collapsed.<group>`); a folded group keeps its highlighted row; the header is a real button (“Expanded” / “Collapsed”), ←/→ fold from the keyboard, Reduce Motion respected; the Projects + is its own button.
- [x] One icon column (`SidebarIcon`, `SidebarScale`), outline symbols at the title's weight; Markup's symbol is now `pencil.tip.crop.circle` like every other Markup control.
- [x] Counts trailing, muted monospaced, none at zero (`SidebarCount`), never truncated; project and note names truncate in the middle; two lines at accessibility sizes on iOS.
- [x] Exactly one highlighted row (`SidebarHighlight`, pure, tested in every state; Pinned wins over Recent).
- [x] iOS rows 44 pt everywhere (iPad was 34), scaling with Dynamic Type.
- [x] Render cost: the sidebar body no longer reads the project and note lists (↑/↓ read them when a key arrives); folding a group re-runs only that group (`RenderCounter.sidebarGroup`, tested).
- [x] Tests: `SidebarHIGTests`, `SidebarMetricsTests`, `SidebarHIGSnapshotTests` (snapshots + the render-count test), `PhoneSidebarHIGSnapshotTests`, `SidebarFoldUITests`; “All” tests updated.
- Review (2026-11-20). Commits: 0b23edf8 (the redraw: groups, folds, highlight rule, icon column, measured sizes, 44 pt iOS rows, All Notes in the sidebar), 54271372 (the Choose a Project sheet and the Mac's file drop say All Notes), then this record with DESIGN.md.
  - Product rules over the HIG, on purpose: icons stay gray (no accent), Settings stays at the foot, no customisation. One deviation from "a group with no rows shows nothing": on iOS the Projects header stays with no project, because its + is the only way to start one there (the Mac hides it and has File › New Project…). The visible Recent title stays “Last 7 Days” (it says the rule); the empty-Projects hint line is gone.
  - Measured vs old Mac tokens: row 30 → 32 (medium; 25 small, 40 large), title 13 (11 / 15), symbol 15 → 16.5 (14 / 19), icon column min-width 19 → fixed 24 (20 / 26) + a 6 pt gap. The offscreen List honoured an overridden `sidebarRowSize`; whether the live window's custom sidebar receives the user's System Settings value through the environment is not verified on the desktop (no desktop driving).
  - Gates: xcodegen; macOS and iOS Simulator (9E7FB995) builds, 0 compiler warnings; full unsigned Mac suite 2,187 tests, 0 failures (2,169 before + 18 new). ECPadPhoneUITests scheme on the iPhone 18 Pro Max Simulator (A8420CA7): 190 run, 163 passed, 18 skipped, 9 failed: `SplitSidebarButtonTests` ×4, `PhonePDFMarksTests.testSwappingTheDocumentKeepsThePage`, `testTheFloatingMicOpensTheRecordingScreen` (the known list), `MarkupDoneBarTests` (needs the Duo, as before), `PhoneInsertTableTests` and `PhoneMarkupAfterFirstMarkTests` (both pass alone). The Duo Simulator (136A66CB) launched the app this time: `SidebarFoldUITests` 2/2 passed there; `SplitSidebarUITests` skips on it (its outer display is under the 700 pt split width).
  - Snapshots read (`apple/build/snapshots/sidebar-hig-{before,after}-mac-*`, `apple/build/snapshots/ios/sidebar-hig-{before,after}-*`). Fixed after the first look: iOS headers sat mid-way in their 44 pt targets, leaving a bigger gap under the header than above the next one; the title (and the +) now sit at the target's foot and the iOS group gap is the target itself.
  - Not verified: real devices; VoiceOver and Full Keyboard Access by hand; the Mac's live sidebar size setting.

- 2026-11-20: build 173 (24e9100e = main 58a1daf1 + `fix/home-tidy`, Changes 1–5) installed on the iPhone Duo (00008160; `devicectl` reports 1.0 (173), not launched). Signed iOS Release from the release worktree: 0 compiler warnings, TeamIdentifier 3564WUFN5X, `codesign --verify --deep --strict` clean. Reviewed before the merge: the diffs of the model, note bar, Markup screen and folder filter, and the drawer, Home, Mac-with-filter and phone-filter snapshots; no test run of the orchestrator's own on the merged tree (it equals the branch head the worker's gates ran on). NOT built or installed for the Mac: it keeps running 171, and the next build (174: the HIG sidebar on `feat/sidebar-hig`, the highlighter fix on `fix/highlighter-see-through`) supersedes it. Open: Change 6; the saved highlighter washing out PDF text (Eddie, same day).

## 2026-11-20 — A saved highlight lets the words under it show through (branch `fix/highlighter-see-through`)
Eddie, build 172 on the unfolded Duo: “mark up on a pdf worked great but when i saved it” (screenshot: the words under three Highlighter strokes washed out to pale yellow in the PDF shown after Done; fine while drawing).
- [x] Reproduce offscreen: a white page with black bars, one `.marker` stroke in `Theme.markupHighlighter` at 20 / 32 / 48 px, through every renderer, pixels measured.
- [x] Root cause: PencilKit and PaperKit draw a highlighter stroke as solid `#FFE680` (alpha 1.00 measured) and multiply it with what is already in the context. Drawn alone into a transparent picture (`MarkupExport.inkImage`, `MarkupPaper.image` without a page) there is nothing to multiply, and `flattenedPDF` laid that picture over the page with a plain draw: a black bar under the highlight measured rgb(254, 229, 128), L 0.890 (paper 0.894). The page `.png` (PaperKit drawing straight onto the page picture) was already right on a light page (bar rgb(0, 0, 0)) and wrong on a dark one (opaque rgb(128, 103, 1) over the light words).
- [x] Fix: `Model/MarkupInkLayers.swift`, one helper: marks as two pictures (highlighter strokes alone, everything else), highlights laid first with multiply on a light page and screen on a dark one, then pen ink, shapes, text and badges with a plain draw. Used by `MarkupExport.flattenedPDF` / `annotatedPDFData` (`.drawing` and `.paper` pages: the marked PDF a note or project shows, Share, Save PDF to…), `MarkupPaper.image` (the page `.png`), `MarkupOverlayRender` (a note's markup export and pictures), the iOS Pencil annotator's `flatten`, and `MacMarkupCanvas` (its drawn marks, and the drag outline of a highlight, which was alpha 0.5, now multiplied like the result).
- [x] Tests: `HighlighterBlendTests` (every renderer × light and dark × three widths; the whole save in a temp library for pure ink and with a shape: page `.png`, Share PDF, the note view's `MarkedPDF`; the Mac canvas; pen over a highlight stays on top; the split keeps every mark once) and `MarkupOverlayTests.testAHighlightLetsTheWordsUnderItShowThroughInTheExportedPDF` (fails before: 90 of 4,107 word pixels light, 132 of 4,091 dark; after 4,107 / 4,107 and 4,662 / 4,091).

### Review
- After, on every path: words under the highlight rgb(0, 0, 0) L 0.000; paper under it rgb(255, 230, 129) (the canvas's own multiply over white); dark page: light words rgb(247, 245, 239) L 0.961 (plain 0.937), dark paper under it rgb(148, 127, 41) (plain 41, 41, 41).
- Existing documents: the marked PDF in the note view, Share and Save PDF to… are made from the saved strokes each time, so a PDF highlighted in 172 shows right after the update with nothing to do. Baked files stay as written: a PDF already written into the library by Save PDF to… in 172, and the page `.png`s of a note copy highlighted with the Pencil annotator's marker (what Claude reads), until that copy is saved again. A markup-bar PDF's `.png`s were already right (light pages). No migration.
- Left alone, on purpose: `BooksAppModel.handwritingPNG` (a margin note's ink on plain white: nothing to hide; one PencilKit picture already multiplies a marker over earlier pen ink), `BookMargin` (ink in the margin). Same root cause, not in scope, reported: `HandwritingLayer.draw` on the Mac lays the editor's Pencil handwriting picture over the note's text with `.sourceOver`, so a marker stroke made with the tool picker on the iPad would cover the words on the Mac.
- Highlight z-order changed: highlights are now under every other mark (a box or pen stroke drawn before a highlight shows on top of it).
- Gates: `xcodegen generate`; macOS build and iOS Simulator build (`generic/platform=iOS Simulator`: the iPhone 17 Pro Max simulator here runs an older runtime), 0 compiler warnings; full unsigned Mac suite 2,164 tests, 0 failures, 0 skipped.
- Not verified: a real Pencil on a real device (the live canvas's own blend was inferred from PaperKit drawing over a page, not captured: an offscreen `PaperMarkupViewController` renders nothing); the dark-page look against the live PKCanvasView in dark (screen chosen so a highlight and light words both stay visible).
- Snapshots: `apple/build/snapshots/highlighter-*.png` (after), `apple/build/snapshots/before/highlighter-before-*.png`.
- 2026-11-20: build 174 (27189367 = build 173 + `fix/highlighter-see-through`; `DESIGN.md` and this file were the only conflicts, both sides kept) installed on the iPhone Duo (00008160; `devicectl` reports 1.0 (174), not launched). Signed iOS Release from the release worktree: 0 compiler warnings, TeamIdentifier 3564WUFN5X, `codesign --verify --deep --strict` clean. On the merged tree, unsigned Mac run (`com.eddie.ecpad.tests.release`) of HighlighterBlendTests, MarkupOverlayTests, MarkupTests, BlankNotesTests, FolderFilterTests, ThreeColumnTests, NoInboxTests: 93 tests, 0 failures. Not built for the Mac (still 171). Stays wrong until saved again: a PDF already written to the library by Save PDF to… in 172/173, and the page `.png`s of a note copy highlighted with the old Pencil annotator. Open: the same plain draw of marker ink over note text in `Editor/HandwritingLayer.swift` (~line 415, Mac); Change 6 on `feat/sidebar-hig`.
- 2026-11-20: build 175 (1e2344da = build 174 + `feat/sidebar-hig`; this file was the only conflict, both sides kept) installed on the iPhone Duo (00008160; `devicectl` reports 1.0 (175), not launched). Signed iOS Release from the release worktree: 0 compiler warnings, TeamIdentifier 3564WUFN5X, `codesign --verify --deep --strict` clean. Full unsigned Mac suite on the merged tree (`com.eddie.ecpad.tests.release`): 2,193 tests, 0 failures. The before/after sidebar captures (split, phone drawer, Mac) were read and sent to Eddie. Not built for the Mac (still 171; the next Mac install takes all of 172–175). Not verified: real devices; VoiceOver; whether the live Mac window's custom sidebar gets the System Settings sidebar size through `sidebarRowSize`.

## 2026-11-24 — A long voice memo loses its cleanup (branch `fix/voice-long-memo`)
Eddie's 48-minute memo (2026-11-23) became one 37,067-character line titled “Voice memo · Nov 23 at 5:58 PM”: `cleanedVoiceMemo` asked for the whole cleaned memo back in one structured request (8,192 output tokens, 120 s), the reply stopped on `max_tokens`, `try?` dropped the reason, and the raw words were kept.
- [x] `VoiceNoteEngine.parts` (pure): at most `maxPartWords` (1,500) words a part, cut at a sentence end, else at whitespace; short memos unchanged.
- [x] `cleanedVoiceMemo`: one request per part (at most 4 at once, in order), each checked against its own part; a failed part stays raw in place; parts joined by a blank line; title from the earliest part that gives one; “Part n of m” in the input when there are several.
- [x] Logging: “Voice: cleaned n of m parts.”; “Voice: kept the raw words.” when none; each failure's kind and code at error level.
- [x] Journal destination checked by reading (output cap).
- [x] Tests: splitter (`VoiceMemoPartsTests`) and the model through the fake (`VoiceDestinationTests`).
- [x] DESIGN.md Voice memos entry; gates; Review.
- Review (commit 1, the fix). `VoiceNoteEngine.parts` cuts after the sentence end nearest an even share of what is left (none in the first half of that share, so no sliver), at whitespace without one; a memo of at most 1,500 words is one part, the same request as before. `cleanedVoiceMemo` asks for every part (at most 4 at once), validates each against its own part (0.6 / 1.15), keeps a failed part raw in place, joins by a blank line, takes the earliest part's title; with several parts each input says “Part n of m … never complete or summarize”. Logs: “Voice: cleaned n of m parts.”; “Voice: kept the raw words.” when none; per failed part “Voice: part n of m failed: http(503), code 0.” / “… not trusted …” at error level. A blank transcript now makes no request (it never could be cleaned).
  - Journal destination (read only, not changed): `GranolaController.importVoiceMemo` → `GranolaImportContext.summarize` → `TranscriptSummaryEngine.summarize` already reads in 6,000-character passages, 8 per request, and asks for a summary-sized reply (2–8 entry paragraphs, ≤600 characters a point, ≤3 quotes of ≤240): a 37,000-character memo is one request whose reply is a few thousand tokens, not one as long as the memo. Same 8,192-token / 120 s client, not the same cause.
  - Gates: `xcodegen generate`; macOS build and iOS Simulator build (`generic/platform=iOS Simulator`), 0 compiler warnings; focused `VoiceMemoPartsTests` 4/4, `VoiceDestinationTests` 11/11, `VoiceMemoTests` 13/13; full unsigned Mac suite (`com.eddie.ecpad.tests.voicelong`, `build-tests.noindex`) 2,201 tests, 0 failures.
  - Not verified: a real Claude reply to a part (fake transport only); the owner's 2026-11-23 note stays as written (no rewrite here).

### Clean Up Voice Note (same branch, second commit; owner-approved scope addition)
The 2026-11-23 note is already saved raw; Eddie wants to re-run the cleanup on it from the app, on the Mac or the phone.
- [x] `VoiceNoteEngine.rawMemo(in:)` (pure): the words above a `**Me:**`-only transcript fold that still equal it (whole-note and appended forms), with the fallback-title range; by the note's text, not the per-device ledger.
- [x] `AppModel.cleanUpVoiceNote()` / `canCleanUpVoiceNote` on the open note: parts-based cleanup, the quiet notice while it runs and after, one “Clean Up Voice Note” undo step, writes only if the words are unchanged, fallback `# title` replaced by Claude's.
- [x] “Clean Up Voice Note” at the top of the note's “…” menu (Mac and iOS), only when offered; never in row menus.
- [x] Tests: detector, model (clean, undo, changed meanwhile, nothing cleaned, partial), menu policy.
- [x] DESIGN.md line 143; gates; Review.
- Review (commit 2, the action). `VoiceNoteEngine.rawMemo(in:)` reads `TranscriptFold.ranges` (no second parser): a fold holding only the marker and one `> **Me:**` turn, the nearest heading above it, and the words between, offered only while `TranscriptFold.normalized(words) == turn`; `fallbackTitle` is the range of a level-1 title starting “Voice memo · ”. The same detector covers the appended form (`### Voice memo · time`, words, fold): its heading is level 3, so no title is replaced. `cleanUpVoiceNote()` runs `cleanedVoiceMemo` on the fold's words (its tuple now also returns `cleaned` and `parts`), re-detects on the editor's current text and writes only over the same words (typing elsewhere in the note is fine; typing in the words writes nothing: “The note changed, so the voice note was not cleaned up.”), one `editor.replace(… undoName: "Clean Up Voice Note")` from the title to the end of the words, then `flushSave()` (the normal save path: the file keeps its name, the list's title follows the H1). Messages go through the existing quiet capsule (`addToNotice` / `showAddToNotice`, `AddToNotice` over `ContentView`, Mac and iOS): “Cleaning up the voice note with Claude…” while waiting, then “Cleaned up the voice note.”, “Cleaned up 4 of 5 parts.”, or “Couldn't clean up the voice note. Its words are unchanged.” (note untouched).
  - Menu: `NoteMenuPolicy.actions(…, voiceCleanUp:)` puts “Clean Up Voice Note” first, a divider under it, in the open note's “…” only (never a row's), disabled while it runs. With it the Mac's “…” has 10 entries (Show/Hide Note Panel + 9), iOS 9 (10 with margin notes on); no test caps the count, nothing else was removed.
  - Cost: `openRawVoiceMemo` is cached by (path, `characterEditCount`, length) and reads `stats`, so the menu asks again only when the word count updates (per keystroke under `liveStatsLimit`, after a typing pause above); a cache miss is one literal search of the backing `NSString` for `> **Full transcript**` with no copy, and only a note holding a fold pays the copy and the line scan.
  - Gates: `xcodegen generate`; macOS build and iOS Simulator build (`generic/platform=iOS Simulator`), 0 compiler warnings; focused `VoiceCleanUpTests` 4/4, `VoiceDestinationTests` 17/17, `VoiceMemoPartsTests`, `VoiceMemoTests`, `NoteSplitTests` (68 in all) green; full unsigned Mac suite 2,211 tests, 1 failure: `TablePerformanceTests.testABandOfALargeTableDrawsOnlyItsRows` (0.879 ms against a 0.864 ms bound, load average about 60), its class alone 3/3.
  - Not verified: the menu item on screen (no snapshot of the open menu; the policy and the model are tested); a real Claude reply; the owner's 2026-11-23 note itself (not read or touched, by rule); iOS beyond compiling (no Simulator run).
- 2026-11-24: build 176 (8c51ac31 = build 175 + `fix/voice-long-memo`, merge ebb1bb07, no conflicts) installed on the iPhone Duo (00008160; `devicectl` reports 1.0 (176), not launched) and on the Mac (was 171, so it also takes 172–175; 171 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-171-20261124-121802.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-176`, `codesign --verify --deep --strict` clean, reopened in the background, alive, locked, no errors of its own logged). Signed Release from the release worktree, macOS and iOS: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed. Reviewed before the merge: the whole diff; the orchestrator's own unsigned Mac run of `VoiceMemoPartsTests`, `VoiceCleanUpTests`, `VoiceDestinationTests`, `VoiceMemoTests`, `TablePerformanceTests` on the branch head: 41 tests, 0 failures (the merged tree is that head plus the bump). The real 2026-11-23 note was checked by shape only (label, marker, one `> **Me:**` turn, words equal to the transcript, no double spaces), so the detector should offer the action on it. Before the install 1,353 of 2,322 library files were dataless at 50 GB free (67 GB before the worker's three build folders; another session's `xctest` was running too); per-file `brctl download` brought them to 0 in about 6 minutes, 0 after the install. Not verified: a live Clean Up run on the 2026-11-23 note (Eddie has to choose it; then look for “Voice: cleaned n of m parts.” in the `voice` log), the menu item on screen, a long memo recorded on 176.

## 2026-11-24 — Mark Up renders pages as they are shown; long PDFs (branch `feat/markup-lazy-pages`)
Eddie asked why he can't annotate a PDF longer than 150 pages, and approved fixing it by rendering pages lazily. Opening a document drew every page at 1600 px up front (~7.9 MB each, 150 pages ≈ 1.2 GB), hence `MarkupStore.maxDocumentPages = 150`.
- [x] Baseline on unmodified code (3f7fb8d6): 150 pages, time to first page and peak footprint, Mac hosted and iOS Simulator hosted.
- [x] One page-picture provider owned by the session (an actor holding the PDF): sizes up front, pictures on demand at today's size and look, a small bounded set kept, concurrent requests for one page de-duplicated, a render counter for tests.
- [x] `MarkupPaperSession`: `pageSizes` instead of `pages`; `load(pages:markups:)` seeds the provider; `write` fetches a changed page's picture through it (flattened PNG pixel-identical to before).
- [x] Measure the eager per-page `PaperMarkup` at 1,000+ pages; keep it eager unless it costs.
- [x] iOS `PaperPageCanvas`: the page at its size at once, the picture when it arrives, released when the page goes; check that pages scrolled far away do not stay alive with their pictures.
- [x] Mac `MacMarkupCanvas`: white paper until the picture arrives, then redraw; the picture only while the page is in a window and on screen.
- [x] Audit every all-pages path (export / flattened PDF, `MarkedPDF`, `pageData`, highlights capture, thumbnails, previews) and fix or confirm each.
- [x] Legacy Pencil annotator (documents before iOS 27): a document over 150 pages is not opened there; one sentence instead (pure function + test).
- [x] Tests: 1,000-page open renders a handful; provider stays bounded over every page; a mark on page ~700 saves and is back after a fresh load (its PNG shows it); pixel-identical flatten vs. before; legacy guard; 151+ pages import.
- [x] Measure after: 150 / 1,000 / 5,000 pages, Mac and iOS: time to first page, peak footprint while scrolling to the end; decide the import cap.
- [x] Snapshots: Mac annotator page 1 and a deep page with a mark; the landing screen after Done showing it.
- [x] iOS Simulator: existing Mark Up hosted tests; a long document through the real annotator, hosted (NOT a real-touch XCUITest: see Review).
- [x] DESIGN.md (Mark Up page rendering, page cap); gates; Review.
- Review (2026-11-24). Commits: 61c37dda (the marked PDF draws each page's marks as that page is written), 08ce7739 (the Pencil annotator refuses a document over 150 pages with a sentence), fdeb7f20 (pages drawn as they are shown; any length imports), then this record with DESIGN.md.
  - What changed: `Model/MarkupPagePictures.swift`, an actor that keeps the document's PDF open, reads every page's Pencil size at open (no drawing) and draws a page's picture on request with the same function as before (`MarkupPageImages.image`), keeping the latest 8 (`keptPages`). `picture(_:)` never suspends, so two requests for one page draw it once. `MarkupPaperSession.pages` became `pageSizes`, with `picture(_:)` and `picturesDrawn`. `load(pages:markups:)` seeds the actor with given pictures. `write` fetches a changed page's picture there. iOS `PaperPageCanvas`: an empty white `UIImageView` at the page's size is PaperKit's content view at once, its image is set when it arrives, and dropped on `dismantleUIView` and on the row's `onDisappear` (`PaperPageSlot`). Measured: after scrolling, SwiftUI kept 24–48 hidden `PaperPageHost`s alive and never dismantled them; `onScrollVisibilityChange` did not fire for them, `onDisappear` does. Mac `MacMarkupCanvas`: white paper until the picture arrives (asked for from `draw`), dropped on leaving the window or when the clip view scrolls it out of sight. `MarkupStore.maxDocumentPages`, `MarkupError.tooManyPages` and its message are deleted; the 150 lives on only as `PencilAnnotatorLimit.maxDocumentPages`. The per-page `PaperMarkup` stays eager: 5,000 blank ones cost 83 ms (1,000: 5 ms).
  - Measured (hosted, Debug, unsigned Mac host / iPhone 18 Pro Max Simulator iOS 27.2 `FF877ABB`, created for this run; load average 40–120 from other sessions). First page = time until page 1 shows its picture; peak = process `phys_footprint`, sampled every 5 ms, while opening and while scrolling to the end in 30 / 60 / 100 jumps.
    - Before (3f7fb8d6), 150 pages: Mac first page 2,008 ms, peak 1,191 MB; iOS 2,297 ms, peak 1,204 MB.
    - After, Mac: 150 pages 61 ms / 150 MB; 1,000 pages 143 ms / 158 MB; 5,000 pages 419 ms / 192 MB. Canvases holding a picture after the scroll: 2–3.
    - After, iOS (with the `onDisappear` release): 150 pages 104 ms / 214 MB; 1,000 pages 105 ms / 204 MB; 5,000 pages 613 ms / 261 MB (before the release: 247 MB with 48 hidden hosts holding pictures). Hosts holding a picture after the scroll: 2, all on screen.
    - Saving a box on page 3,500 of 5,000 (highlights read over every page): 211 ms. Export of a 1,000-page document with a box on 200 pages: 1.39 s, footprint +9 MB (the old code drew all 200 pages' marks first: about 200 × 7.9 MB by arithmetic, not measured). Saving those 200 changed pages at once: 6.9 s (each page's PNG flattened; a real pause saves one or two).
    - Cap decision: 5,000 pages opens in well under 2 s and stays well under 400 MB on both, so the import cap is removed entirely.
  - Audit of every all-pages path: the marked PDF (`MarkupExport.annotatedPDFData` → `flattenedPDF`: Share, Save PDF to…, `MarkedPDF`, the file's own view) was the one other per-page raster cost (every marked page's PaperKit layers drawn before the first page was written): fixed, page by page in an autoreleasepool; `.drawing` pages were already drawn page by page. `MarkupController.pageData` / `pageURLs` (Claude's reading, `cannotApply`) serve note copies only; a document never reaches them. Highlights capture: builds a stroke list for every page (cheap, inside the 211 ms save above); the extractor skips pages without highlighter strokes; it reads the whole PDF file into memory once per capture (file size, not pages). `PDFThumbnails` draws page 1 only. `PDFPreview.sameLayout` compares page bounds, no drawing. `ProjectFileText` stops at 40,000 characters. Import (`readSource` + `validatePDF`), `PDFThumbnails` and highlights capture each read the whole file into memory: O(file size), left as they are. The Pencil annotator draws every page: now refused over 150 for documents.
  - Behaviour kept: file formats and schema untouched; page sizes come from the same `pixelSize(displaySize)`; the flattened PNG is byte-identical (`testTheFlattenedPageIsTheSameAsWhenEveryPageWasDrawnFirst`); autosave, Undo/Redo and highlights untouched; white paper and shadow as before (snapshots).
  - Tests added: Mac `MarkupLazyPagesTests` (1,000 pages: opening draws none and the window draws ≤ 6; every page of 60 in order: kept ≤ 8, each drawn once, identical pixels to the old function, one draw for two simultaneous requests; a box on page 700 of 1,000 saves only that page, its PNG shows it, a fresh load has it there alone; byte-identical flatten; white paper until the picture, dropped off-window; the 400-page snapshots), `PencilAnnotatorLimitTests`, `MarkupTests.testImportPDFTakesALongDocument` (151, 212, 1,000 pages; on 3f7fb8d6 it would throw `tooManyPages`, not run there), `MarkupLongDocumentPerformanceTests` (150 always; 1,000, 5,000 and the export with `TEST_RUNNER_ECPAD_MARKUP_PERF=1`). iOS hosted `PhoneMarkupLongDocumentTests` (the same measurements; a pen stroke and a box on page 196 of 320, Done, reopened: both there with the picture).
  - Snapshots read: `apple/build/snapshots/markup-long-mac-page-1.png`, `markup-long-mac-page-300.png` (the box on page 300), `markup-long-mac-landing-page-300.png` (after Done, the file's own view's page 300 with the box), `apple/build/snapshots/ios/ios-markup-long-deep-page-reopened.png` (page 196 reopened with its stroke and box).
  - iOS hosted Mark Up tests on FF877ABB (13 classes, 49 run): 5 failures in 3 tests, none caused here: `MarkupDoneBarTests` (needs the Duo's vertical bar, as recorded), `PhonePDFMarksTests.testSwappingTheDocumentKeepsThePage` (fails the same way on main on that Simulator model, as recorded), `PhoneMarkupAfterFirstMarkTests.testAfterThePencilEveryToolStillReachesThePage` (the Pen assertion 0.3 s after choosing it, flaky as recorded on 11-19; alone: failed once, then passed). "Modifying state during view update" is printed in four Duo-fold tests, including the overlay tests this change does not touch; not compared against main.
  - Gates (from `apple/`): `xcodegen generate`; `xcodebuild … -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build build` and the same for `platform=iOS Simulator,id=FF877ABB…`: both succeeded, 0 compiler warnings; full unsigned Mac suite (`-derivedDataPath build-tests PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.lazypages CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test`): 2,205 tests, 0 failures, 3 skipped (the heavy measurements), 0 compiler warnings. `df` 65 GB free at the start, 48 GB at the end.
  - Not verified: a real-touch XCUITest (the UI-test target has no way to seed a long document; it would need a test-only launch fixture in the app, so the hosted test drives the real annotator through PaperKit's delegate and the session instead); real devices and a real Pencil; the Duo Simulator; the legacy path's sentence on an iOS 26 Simulator (the pure function is tested, the view is not); a real scanned PDF (fixtures are text pages).

- 2026-11-24: build 177 (a4358117 = build 176 + `feat/markup-lazy-pages`, merge dd32eec5; `tasks/todo.md` was the only conflict, both sides kept) installed on the iPhone Duo (00008160; `devicectl` reported 1.0 (176) before and 1.0 (177) after, not launched) and on the Mac (176 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-176-20261124-124045.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-177`, `codesign --verify --deep --strict` clean, reopened in the background, running, no errors logged in the first 3 minutes; 0 of 2,322 library files dataless before and after, 56 GB free). Signed Release from the release worktree, macOS and iOS: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed. Reviewed before the merge (Fable): the whole diff and the worker's snapshots; one fix added (d5db5c18: a Mac page whose picture could not be drawn asked for a redraw without end); full unsigned Mac suite on the branch merged with main: 2,223 tests, 0 failures, 3 skipped (the heavy measurements). Not run by the reviewer: the iOS hosted Mark Up tests (the worker's run: 49 tests, 3 failing tests it matched to earlier records, none rerun on main). Still not verified: real touches or a Pencil on a long PDF on a device. The branch's worktree and its build folders (with the snapshots named above) were removed after the merge; the tests write them again.

## 2026-11-24 — Voice notes use the summary presets (branch `feat/voice-format`)
Eddie ran Clean Up Voice Note on a 48-minute therapy session recorded as a voice note (about 7,200 words, two people on one microphone, all labeled “Me”): “the cleaned up version is not good at all. it should format it like the presets we made”. A voice note now gets the same presets a Granola recording gets.
- [x] `TranscriptSummaryEngine.summarize(…, singleMicrophone:)`, default off: appends one instruction (the Me label covers every voice in the room; attribute to another person only when the conversation makes it evident; unclear → the style's first category, neutral). Off, every style's prompt is pinned by SHA-256 taken on 2c956aec.
- [x] `VoiceFormat`: Summary, Therapy Notes, Journal Entry (the three `TranscriptSummaryStyle`s), Tidied Words (the old cleanup). A new recording under 120 words is always Tidied Words.
- [x] New recordings: a preset through the engine (first person, one microphone), laid out as a Granola import (lists, numbered references, one “Supporting excerpts” label, the fold after the excerpts, no “(Claude)” heading); a title from one small structured request over the notes; preset fails → Tidied Words → raw words, logged by kind and code.
- [x] The note's “…” › Format Voice Note (submenu of the four; replaces Clean Up Voice Note in its slot; Mac 9 entries as before); `VoiceNoteEngine.memo` finds any voice memo by shape; `reformat` rewrites heading-line-to-fold-marker from the folded transcript, one undo step, fold bytes untouched.
- [x] Recording: a labeled Format menu beside “Save to” (Mac sheet) / under it (iPhone screen: floating mic, Home's Record tile, a project's “+”, a Shortcut); hidden for the journal; remembered per device (`ecpad.voice.format`, first Summary); a therapy project preselects Therapy Notes without changing the remembered choice; read when the words are ready.
- [x] Tests, snapshots, DESIGN.md (Voice memos, in place), gates, Review.
- Review (2026-11-24). Commits: 74c8adf6 (engine parameter, `VoiceFormat`, new recordings in a format), 577e1aae (Format Voice Note and the shape detector), then the recording's Format menu with this record (one commit).
  - Layout: a preset's body is exactly `TranscriptSummaryEngine.render` (lists, then `**Supporting excerpts**` and `> [n]` quotes), composed with `VoiceNoteEngine.body` → `TranscriptFold.appending`, which puts the fold after the last excerpt (as `TherapyNotesSync` does), so there is one label and every reference resolves. The shared renderer writes no sub-heading, so none is added (a Granola meeting note's `## Summary` comes from `MeetingNoteDocument`, not the renderer).
  - Detector: a fold holding only its marker and one `> **Me:**` turn, the nearest heading above it level 1 (a new note) or titled “Voice memo · …” (a memo added to a note or the journal), a non-blank body, no `[Open in Granola](` line in it; the last such memo in the note. The body is from the end of the heading line to the start of the fold's marker line (it includes the label when the label holds only the fold), so formatting again replaces lists, label and excerpts together and the fold keeps its bytes. It no longer compares the words to the fold: on an 82,598-character note it took 1.2 ms against the old raw-only detector's 6.7 ms (Debug, measured side by side once, then the old one deleted); the menu cache (path, edit count, length) is unchanged.
  - Format Voice Note writes only when the memo is still there with the same fold and the same body (stricter than “fold unchanged”: typing into the body meanwhile is never overwritten). On an existing note a failure changes nothing (“Couldn't format the voice note. It is unchanged.”); the 120-word floor applies to new recordings only (the menu is an explicit choice).
  - Gates (from `apple/`, worktree `/Users/eddie/Code/.worktrees/ec-pad-voice-format`): `xcodegen generate`; `clean build` for macOS (`platform=macOS,arch=arm64`, `-derivedDataPath build`) and the iOS Simulator (`generic/platform=iOS Simulator`), each succeeded with 0 compiler warnings (each earlier commit also built for both and passed its focused tests); full unsigned Mac suite (`-derivedDataPath build-tests.noindex PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.voiceformat CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test`): 2,237 tests, 0 failures, 3 skipped, 0 compiler warnings; iOS hosted `PhoneScreenSnapshotTests/testTheRecordingScreenOffersAFormat` 1/1. 55 GB free at the start, 44 GB at the end. Snapshots `apple/build/snapshots/voice-sheet-destinations-light.png`, `voice-sheet-format-project-dark.png`, `voice-sheet-journal-light.png`, `apple/build/snapshots/ios/ios-recording-format-iphone-{light,dark}.png` (hosted on the iPhone 18 Pro Max Simulator 4A60BC5F).
  - Not verified: a real Claude reply (fake transports only, so how well the single-microphone instruction separates two voices is untested); the owner's 2026-11-23 note itself (not read; a synthetic note of its shape is tested); the submenu on screen (policy and model tested, no snapshot of an open menu); the Duo and iPad layouts of the recording screen.
- 2026-11-24: build 178 (72e3679b = build 177 + `feat/voice-format`, no conflicts) installed on the iPhone (00008160; `devicectl` reports 1.0 (178), not launched) and on the Mac (177 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-177-20261124-160248.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-178`, `codesign --verify --deep --strict` clean, reopened in the background, running, no errors logged in the first minutes; 2 of 2,402 library files dataless before, downloaded, 0 before and after the swap, 42–46 GB free). Signed Release from the release worktree, macOS and iOS: 0 compiler warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed. Reviewed before the merge (Fable): the diff of the model, engine prompt, detector and the recording views; the Mac sheet and iPhone recording-screen snapshots; the orchestrator's own unsigned Mac run of `VoiceFormatTests`, `VoiceDestinationTests`, `VoiceMemoPartsTests`, `VoiceMemoTests`, `GranolaImportStyleTests` on the branch head: 79 tests, 0 failures. The real 2026-11-23 note was checked by shape only after its Clean Up run (level-1 title, tidied paragraphs, one label, the marker, one `> **Me:**` turn, no Granola link), so Format Voice Note should be offered on it. The earlier Clean Up run was confirmed in the log (“Voice: cleaned 5 of 5 parts.”, 14:19). Not verified: a real Claude reply to a preset or the title request; a live Format Voice Note run on that note (look for “Voice: wrote therapy (n characters).” in the `voice` log); the open submenu on screen; a new recording on 178. The branch and its worktree (with the snapshots named above) were removed after the merge.

## 2026-11-24 — Label Speakers: voices told apart on the device (branch `feat/speaker-labels`)
Eddie's 48-minute therapy session was recorded on one iPhone microphone, so its fold is one `> **Me:**` turn holding both voices. Label Speakers separates the voices on the device (FluidAudio's offline pyannote pipeline, the owner-approved first outside package, 2026-11-24 “ok do it”) and rewrites the fold as labelled turns; Apple's `SpeechAnalyzer` still does the words.
- [x] The package: FluidAudio pinned to a release, only the diarizer (no Rust text-processing binary, no TTS); models downloaded once into the app's Application Support (excluded from backup on iOS), no network once present; Acknowledgements in Settings › General; the dependency exception recorded in the agent rules and DESIGN.md.
- [x] The engine (pure, behind protocols): diarizer + timed transcriber protocols, FluidAudio and `SpeechAnalyzer` (`.audioTimeRange`) implementations, the merge (overlap, nearest segment, no word lost or doubled, short-turn rule), labels (Me / Therapist / Them / Speaker n), matching a note to its recording.
- [x] The detector: a labelled fold under a voice-memo heading is still a memo; Granola meeting and therapy notes still rejected; Format Voice Note on a labelled memo formats from the labels with `singleMicrophone` off.
- [x] The action: “Label Speakers…” at the foot of Format Voice Note (Mac + iOS), shown only when this device holds a recording that can belong to the note; the three-step sheet; one “Label Speakers” undo step; quiet notices; iOS keeps the screen awake and stops cleanly in the background.
- [x] Tests (fakes), one real run on public audio (Mac and the Simulator), time and peak memory at 3, 20 and ~50 minutes; snapshots of the three steps (Mac + iPhone); gates; DESIGN.md (Voice memos, in place); Review.
- Review (2026-11-24). Commits: 7e9ced07 (package, model download, Acknowledgements, the rule's exception), 88e57d2f (engine and its tests, the real-run test), f03563ae (detector and Format Voice Note on labelled memos), 2835926f (the action and sheet, DESIGN.md), b65670ec (the sheet against the HIG skill: iOS bar with Cancel and one primary action, Try Again with the fix beside the error, Claude named for the rewrite, row heights, Acknowledgements' Close), then this record. Commits 1–3 were each checked out alone in a temporary worktree: built and their tests passed (12, 10 with 1 skipped, 48), 0 compiler warnings.
  - Package: FluidAudio v0.18.4 (e0c6103b, the newest release; the trial ran main @ e2ea498, whose 18 later commits touch no diarizer code, model or model revision) inside the local package `apple/Packages/VoiceSeparation`, `exact: "0.18.4"`, `traits: ["Diarizer"]` (XcodeGen 2.44 cannot write package traits, so the trait lives in that manifest). No `nemo_` (Rust) symbol and no NemoTextProcessing framework in the app; the TTS backends are compiled out (only model-name strings remain); FluidAudio's ASR code is not behind a trait and is compiled in (unused). SwiftPM still fetches the xcframework zip while resolving, but does not link it. Models: FluidAudio's own pinned revision df2625ac, downloaded once into `Application Support/EC Pad/Voice Model/speaker-diarization/` (excluded from backup); `ModelHub.offlineMode` is on whenever the files are present, so a run with the model makes no network request. Diarizer on `.cpuAndNeuralEngine` (same turns as `.all` on every public run, about half the peak memory).
  - Matching: a “Voice memo · …” heading gives the start minute (unique → certain); a retitled new note is certain when exactly one recording ended within 20 minutes before its file was created (−60 s slack); else he picks from the recordings started before the note was created (any, for a memo added to a note); none → no menu item. After the passes the sheet warns when the recording's words share under half of the note's transcript's words.
  - Short turns: a turn of ≤ 2 words and ≤ 1 s with the other voice on both sides and no sentence end before it is folded back into that voice (a word cut out of a sentence); after a sentence end it stays (“Right.” is a real interjection). Words are never dropped or moved; a voice change never splits a word.
  - Real runs (public audio, AAC 48 kHz mono like the app's recordings, Mac M4 Max, unsigned test host, told 2 voices, CPU + Neural Engine): AMI IS1009d two-speaker 5 min (from 840 s): 2 voices, 13 turns (ref 39), 420 words, 89.0 % word-weighted agreement, 8.2 s, peak 590 MB; the full 32.4 min: 62 turns (ref 146), 3,360 words, 92.5 %, 49.5 s, peak 843 MB; a 49.9 min AMI file (IS1009d pair + 17.5 min of ES2004b): 91 turns, 5,583 words, 70.7 s, peak 660 MB; VoxConverse gcvrb 20 min: 22.9 s, peak 538 MB (its speech is not English: 222 words, so agreement on it means little). With `.all` the same runs gave the same turns at 1,000–1,160 MB. The speech pass peaked at 15 MB; the voice pass holds the memory and it does not grow with length. VoxConverse zfzlc gave no English words at all. The first download of the model took 24 s.
  - Gates (worktree `apple/`): `xcodegen generate`; macOS build and iOS Simulator build (`generic/platform=iOS Simulator`), 0 compiler warnings each; full unsigned Mac suite (`-derivedDataPath build-tests.noindex PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.speakers CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test`) on 2835926f: 2,259 tests, 0 failures, 4 skipped, 0 compiler warnings (27 runtime CoreData log lines from the system); after b65670ec the speaker and voice classes again (SpeakerLabel, SpeakerMerge, LabelledVoiceMemo, VoiceDestination, VoiceFormat): 56 tests, 0 failures; the iOS app and hosted tests rebuilt for the Simulator with it, 0 compiler warnings. Signed Release (automatic signing, team 3564WUFN5X, not installed): Mac 91,192 → 107,212 KB (+16.0 MB, universal), iOS 43,148 → 51,236 KB (+8.1 MB); `codesign --verify --deep --strict` clean, the Mac bundle sandboxed with the same entitlements as before (network client was already there for Claude). iOS hosted snapshots on the iPhone 18 Pro Max Simulator (4A60BC5F): 2 tests, 0 failures. Snapshots: `apple/build/snapshots/label-speakers-{choose-light,pick-dark,working-light,review-light,review-dark,failed-light}.png`, `apple/build/snapshots/ios/ios-label-speakers-{choose,working,review}-iphone-{light,dark}.png`, `ios-label-speakers-{review,failed}-iphone-ax3-light.png`.
  - Simulator: `SpeechTranscriber` refuses to run there (SFSpeechErrorDomain 4, “unsupported configuration”, with the app's existing preset too), so the full real run cannot; a throwaway probe (deleted) ran the diarizer pass alone: 5 min 10.7 s, peak 462 MB; 49.9 min 90.5 s, peak 565 MB.
  - Not verified: the owner's phone, his 2026-11-23 recording and note (not read, by rule), memory and time on a real iPhone (the Mac figures are not phone figures), a real Claude rewrite (fakes), the open submenu on screen.
- 2026-11-24: build 179 (53ab7827 = build 178 + `feat/speaker-labels`, no conflicts) installed on the iPhone (00008160; `devicectl` reports 1.0 (179), not launched) and on the Mac (178 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-178-20261124-182507.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-179`, `codesign --verify --deep --strict` clean, reopened in the background, running, no errors logged in the first minutes; 0 of 2,403 library files dataless before and after, 37 GB free). Signed Release from the release worktree, macOS and iOS: 0 warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed, `Acknowledgements.txt` in the bundle. Reviewed before the merge (Fable): the package pin and wrapper, the session/apply/matching model, the iPhone sheet snapshots against `hig-design`; one change added (the sheet's buttons name their result: Find Voices, then Label; “Not Sure”); the orchestrator's own unsigned Mac run of `SpeakerLabelTests`, `SpeakerMergeTests`, `LabelledVoiceMemoTests`, `VoiceFormatTests`, `VoiceDestinationTests` and the real run on the public 5-minute two-speaker clip: 57 tests, 0 failures; the real run found 2 voices, 13 turns, 420 words in 9.8 s at 606 MB peak. Not verified: anything on the iPhone (time, memory, the Neural Engine, whether the 2026-11-23 recording is still kept and matched), a real Claude rewrite from labelled turns, the open submenu and the sheet on screen, Mac keyboard focus on the voice rows. The branch and its worktree (with the snapshots named above) were removed after the merge.

## 2026-11-25 — Label Speakers remembers the owner's voice (branch `feat/voiceprint`)
Eddie: “can u have it remember my voice”. His voice only, on this device only.
- [x] The voice pass returns one embedding per voice (FluidAudio's `speakerDatabase`: the 256-number centroid of the WeSpeaker embeddings of each voice's cluster; no second pass). 21accee6.
- [x] `Voiceprint`, `VoiceprintMath`, `VoiceprintStore` (`Application Support/EC Pad/Voiceprint/<library key>.json`: version, unit vector, count, date; excluded from backup; never logged), threshold and margin from public data, `VoiceprintRealRunTests`. e850cc5a.
- [x] Recognition in the sheet (“Recognized as you”, preselected), Remember My Voice on This Device (on by default, `ecpad.voice.rememberMyVoice`), saved only after Label wrote the labels, a correction replaces, Settings › Privacy › Your Voice › Forget My Voice; DESIGN.md. 4bb2b129.
- [ ] Gates not run: free disk fell to 17.72 GB (under the 18 GB stop line) after the focused tests; see the Review.
- Review (2026-11-25).
  - Measurement (`VoiceprintRealRunTests`, Mac, told 2 voices): 48 two-speaker recordings built from the public AMI corpus (`edinburghcstr/ami` on Hugging Face, CC-BY-4.0; the Edinburgh mirror answered 503): meetings IS1009a–d, every pair of their four speakers (all women, so every pair is same-gender), once from the speakers' own headsets (ihm) and once from the single far-field table microphone (sdm, Array1-01), utterances at their original times. Each voice found was named by the reference speaker it overlaps most (no recording gave both voices to one speaker). Cosine similarity: same speaker, other meeting: headset–headset min 0.828 / median 0.925 (n 216); headset–far min 0.726 / median 0.896 (n 432); far–far min 0.729 / median 0.931 (n 216). Different speakers: headset–headset max 0.436 / p95 0.346 (n 840); headset–far max 0.465 / p95 0.328 (n 1,728); far–far max 0.576 / p95 0.381 (n 840). Within a recording his own voice was at least 0.161 ahead of the other's (far print, far recording). Threshold 0.65 (in the 0.576–0.726 gap), margin 0.10 (under 0.161). Recognition run as the app does it (each speaker as the owner, recordings in order, he picks himself, a correction replaces): the Swift test at 0.60/0.15 and the Python sweep of the same rules at every threshold 0.40–0.75 and margin 0.05–0.20, including 0.65/0.10: headset only 44 right, 0 wrong, 0 asked; far-field only 44/0/0; headset then far-field 92/0/0; enrolled on headset (meetings a, b), tested on far-field (c, d) 24/0/0.
  - Checks run: commit 1 alone: SpeakerLabelTests + SpeakerMergeTests 17 tests, 0 failures; commit 2 alone: VoiceprintTests, VoiceprintRealRunTests (skipped), SpeakerLabelTests 13 tests, 0 failures, 1 skipped; the full change before the split: VoiceprintTests, SpeakerLabelTests, SpeakerMergeTests, LabelledVoiceMemoTests, VoiceDestinationTests, VoiceFormatTests, VoiceMemoTests and both real-run classes: 84 tests, 0 failures, 2 skipped, 0 compiler warnings. Mac snapshots looked at: `apple/build/snapshots/label-speakers-recognized-{light,dark}.png`, `settings-privacy-voice-{light,dark}.png`.
  - Not run (disk): macOS and iOS Simulator app builds of the final commit, signed Release for macOS and iOS, the full Mac suite, the iPhone hosted snapshots (`PhoneLabelSpeakersSnapshotTests.testTheRecognizedRow`, written but never compiled for iOS).
  - Not verified: the owner's phone and voice; a phone microphone in a room (the far-field set is a meeting-room table microphone); men or mixed pairs (all four AMI speakers here are women); more than four speakers.
- 2026-11-25: build 180 (5b7abfce = build 179 + `feat/voiceprint`, no conflicts) installed on the iPhone (00008160; `devicectl` reports 1.0 (180), not launched) and on the Mac (179 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-179-20261125-105805.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-180`, `codesign --verify --deep --strict` clean, reopened in the background, running, no errors logged in the first minutes; 0 of 2,406 library files dataless before and after, 25 GB free). The worker stopped before its last gates when free disk reached 17.7 GB (swap held 26 GB; other sessions were building) and 283 library files were evicted; per-file `brctl download` brought them to 0 in about 3 minutes, and the trial folder's reproducible downloads (models, audio, repos, tool binary; `RESULTS.md`, scripts, RTTMs kept) were deleted. Gates then run by the orchestrator, one build at a time: signed Release for macOS and `generic/platform=iOS` (the change's first iOS compile), 0 warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed; full unsigned Mac suite on the branch head: 2,273 tests, 0 failures, 5 skipped, 0 compiler warnings. Reviewed: `Voiceprint.swift` (rules, store), the Mac recognized-row and Settings snapshots; one fix added (the Mac sheet takes `noteSettingsHeight`, since the last step's closing line sat under the buttons), then `SpeakerLabelTests`, `VoiceprintTests`, `SpeakerMergeTests`, `LabelledVoiceMemoTests` again: 33 tests, 0 failures. Not run: the iPhone hosted snapshot test `testTheRecognizedRow` (compiled in no test build; the sheet's iOS code compiled in Release only), the Swift real-run test at the final 0.65/0.10 (the Python sweep of the same rules covers it). Not verified: anything on the iPhone; the owner's voice; a phone microphone at varying distance; men or mixed pairs (the measurement is four women from one corpus).

## 2026-11-25 — Label Speakers: one voice stays one, voices can be named and remembered (branch `feat/named-voices`)
Eddie, after using build 180: “i did a recording just me but it suggested 2 people. also i should be able to name people's voices. it should remember them”. The privacy line moves: named voices are remembered, on this device only; unnamed voices are still never stored.
- [x] Same-person join (`SpeakerMerge.joiningSameVoices`, `sameVoice` = 0.65 from the public audio below), applied in `SpeakerLabelSession.finish` before the summaries; one voice left is a result (“Only your voice …” / “Only one voice …”, Done; Back runs it again with the voices kept apart); the old one-voice failure text removed; counts-only logs. `SpeakerLabelRealRunTests` prints the voices' pairwise similarity before the join and the count after (`SPEAKERS-SIM`; `testSameVoiceOnPublicAudio` runs a list).
- [x] Remembered voices: `RememberedVoices` (format 2, model version, at most 20 `{id, name, isMe, vector, count, updated}`; the build-180 file loads as his entry), `VoiceprintMath.assign` (one to one, threshold and margin on both sides), `VoiceName`, the remembering rules on Label.
- [x] The review step redesigned (Who is speaking?, a “This is” menu per voice, New Person… with a validated name field, the reason line, Remember Voices on This Device) and Settings › Privacy › Remembered Voices.
- [x] The detector: a labelled fold of any cleaned speaker names, with or without Me; Granola shapes still rejected; Format Voice Note's single-microphone rule only while Me alone is named.
- [x] Gates, snapshots, DESIGN.md (Voice memos, in place), Review.
- Measurement (2026-11-25, `SpeakerLabelRealRunTests.testSameVoiceOnPublicAudio`, the app's own passes, Mac, unsigned test host, AAC 48 kHz mono like the app's recordings). Public audio only: AMI `edinburghcstr/ami` on Hugging Face (CC-BY-4.0; per-utterance rows by HTTP range reads of only meetings ES2004b and EN2002c, never the whole set) and LibriSpeech test-clean (`openslr/librispeech_asr`, readers 1089 and 4446). One speaker: that speaker's utterances overlapping nobody else's, in order, silences cut to 1 s, at most 8 min (4.4–8 min each); two speakers: both speakers' utterances at their times, shared silences cut to 1 s, 8 min. Cosine similarity of the voices found:

  | Set | n | Similarity |
  |---|---|---|
  | One speaker, told 2: the two halves (7 AMI speakers, 2 women + 2 men in ES2004b, 1 woman + 2 men in EN2002c, headset and far-field each; 2 LibriSpeech readers) | 16 | 0.284, 0.496, 0.549, 0.597, 0.735, 0.838, 0.848, 0.854, 0.882, 0.887, 0.901, 0.912, 0.921, 0.922, 0.943, 0.957 |
  | — of those, the smaller half holding ≥ 8 % of the words | 12 | min 0.735 (LibriSpeech 4446, 61/39), next 0.838 |
  | — the smaller half holding 1–4 % of the words | 4 | 0.284 (far, 2 %), 0.496 (far, 2 %), 0.549 (headset, 1 %), 0.597 (headset, 4 %) |
  | One speaker, Not Sure | 16 | 14 found one voice; LibriSpeech 4446 two at 0.735 (61/39), EN2002c MEE073 far-field two at 0.284 (98/2) |
  | Two people in one recording, told 2 (6 ES2004b + 3 EN2002c pairs × headset and far-field; same- and mixed-gender) | 18 | max 0.394, median 0.12 |
  | Two people in one recording, Not Sure (voices whose turns lie mostly with different reference speakers) | 18 rec. | max 0.421 |
  | Different people across recordings (the 2026-11-25 voiceprint measurement, IS1009a–d) | 3,408 | max 0.576 |

  `sameVoice` = 0.65: above every different-people value (0.421 in a recording, 0.576 across recordings) and below every same-person half holding 8 % of the words or more (0.735). At 0.65 one speaker told 2 comes back as one voice in 12 of 16 recordings (Not Sure: 15 of 16), and no two-person recording (0 of 36 runs) is joined. Not fixed by any line: slivers of 1–4 % of one speaker's words (0.28–0.60, inside the different-people range: up to 0.421 in one recording, 0.576 across recordings), which still show as a second voice of 1–4 % of the talking; and inside a two-person Not Sure run a third voice split from one person scored as low as −0.085, so the join cannot clean those up either.
- Review (2026-11-25). Commits: 61efd2c5 (same-person join, one-voice result, the measurement), 615966be (remembered voices, recognition and rules, the review step and Settings, the detector), then this record with DESIGN.md.
  - Deviation from the planned four commits: the detector went in with the named voices, because a note labelled with a name is not found as a voice memo without it (the Label tests fail); the model and the views share `SpeakerLabelSession`, so they went in together too.
  - Rules as built: a voice whose recognized person is given to another voice starts that person again from the voice chosen; a person recognized but given to nobody is untouched; unnamed voices are never stored; a remembered set of another model version is never compared and is replaced on the next Label (a person chosen by name starts again under that name). Unnamed labels: one unnamed voice is Therapist in a therapy project, Them when it is the only other voice, else Speaker n numbered by first speech (was by share), skipping any label a name already has. Forget All Voices… shows only with two or more voices (one voice's own Forget does the same).
  - Gates (worktree `apple/`, one derived-data folder `build-tests.noindex`, deleted at the end): `xcodegen generate`; focused Mac tests on the final code (SpeakerMerge, SpeakerLabel, Voiceprint, NamedVoices, LabelledVoiceMemo, both real-run classes, VoiceDestination, VoiceFormat, VoiceMemo): 104 tests, 0 failures, 3 skipped (env-gated), 0 compiler warnings; full unsigned Mac suite (`PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.voices CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test`): 2,293 tests, 6 skipped, 1 failure, `UploadsInAllTests.testAllWithManyFilesStaysQuick` (after-save 278.8 ms against a 100 ms limit under load), which passed alone (40.6 ms); then, after deleting that folder, the iOS Simulator build with the hosted `PhoneLabelSpeakersSnapshotTests` (scheme `ECPadPhoneUITests`, iPhone 18 Pro Max Simulator 4A60BC5F): 3 tests, 0 failures, 0 compiler warnings. Free disk 63–73 GB throughout.
  - Snapshots looked at: `apple/build/snapshots/label-speakers-{recognized,new-person,one-voice}-{light,dark}.png`, `settings-privacy-voice-{light,dark}.png`, `apple/build/snapshots/ios/ios-label-speakers-{recognized-iphone-{light,dark,ax3-light},new-person-iphone-light,one-voice-iphone-ax3-light}.png`.
  - Not verified: the owner's phone, his voice and his solo recording (a phone microphone in a room is not in the measurement); slivers of 1–4 % of one speaker's words still show as a second voice (see the table); a real Claude rewrite with names (fakes only); the open “This is” menu and keyboard focus on screen (snapshots show the closed menu); signed Release builds.
- Added in review (Fable, 2026-11-25): `SpeakerMerge.foldingSliver`. The measurement left 4 of 16 one-person recordings with a second voice of 1–4 % of the words when told 2 (a sliver's embedding is too noisy to compare: 0.28–0.60 against its own speaker; one sliver in a two-person run scored higher against the wrong person). When exactly two voices remain and one holds under 5 % of the words (`sliverShare`), it is folded into the other, words kept in place; in the 18 two-person recordings told 2 the quieter person never held under 14 %. On the measured data that makes 16 of 16 one-person recordings one voice (told 2) with 0 of 18 two-person recordings changed; computed from the logged shares, not rerun on audio (the clips were deleted). A real second person under 5 % is folded too; Back from the one-voice result keeps the voices apart. Not applied with three or more voices: “Not Sure” still left a stray third voice (1–15 %) in 6 of 18 two-person recordings, so 2 stays the default.
- 2026-11-25: build 181 (b8ac7b21 = build 180 + `feat/named-voices`, no conflicts) installed on the iPhone (00008160; `devicectl` reports 1.0 (181), not launched) and on the Mac (180 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-180-20261125-170805.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-181`, `codesign --verify --deep --strict` clean, reopened in the background, running, no errors logged in the first minutes; 0 of 2,419 library files dataless before and after, 71 GB free). Signed Release from the release worktree, macOS and iOS: 0 warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed. Reviewed before the merge (Fable): the worker's measurement log line by line, the join and session code, the Mac new-person and one-voice snapshots and the iPhone recognized snapshot against `hig-design`; the sliver rule above added; the orchestrator's own unsigned Mac run of `SpeakerMergeTests`, `SpeakerLabelTests`, `VoiceprintTests`, `NamedVoicesTests`, `LabelledVoiceMemoTests`, `VoiceFormatTests`, `VoiceDestinationTests`, `UploadsInAllTests`: 101 tests, 0 failures (the worker's full suite: 2,293 tests, 1 failure, `UploadsInAllTests.testAllWithManyFilesStaysQuick` under load, passing alone and here). Not run after the sliver rule: the full suite and the iPhone hosted snapshots (the rule changes no view). Not verified: anything on the iPhone, the owner's voice and his solo recording, a phone microphone in a room, a real Claude rewrite carrying names, the “This is” menu and the name field on a live screen.

## 2026-11-25 — New recordings are labelled when he stops (branch `feat/auto-label`)
Eddie: “label new recordings automatically when i stop”. Built on build 181 (main ee95160e).
- [x] The job and its decision (`Model/AutoLabel.swift`): `AutoLabelJob` (note path, SHA-256 of the memo's body and fold, recording file name, the format it was written in, when queued, failed runs; no words), `AutoLabelStore` (`Application Support/EC Pad/Label Speakers/<library key>.json`, excluded from backup, deleted when empty), `AutoLabel.decide` (one voice → nothing; his `isMe` voice recognized → labels; else ask), `RememberedVoices.reinforced`; `VoiceNoteEngine.memos(in:)`.
- [x] The runner (`AutoLabelAppModel.swift`): queued by `writeVoiceMemo` after the memo is written (new note, project, a memo appended to a note, the journal's day); one job at a time, never while recording or while the Label Speakers sheet is open; told 2 voices, then `joiningSameVoices` and `foldingSliver`; written only over the memo exactly as written (open note: one “Label Speakers” undo step; any other note: a checked coordinated write, the previous version in its history, `noteWrittenOutsideEditor`); recognized voices reinforced, nobody created.
- [x] Asking: “Two voices are in this recording.” on the note's quiet notice with Label Speakers… (the sheet at its review step with the voices found; step 1 when they are gone) and a close button; status “Telling the voices apart…” on the notice line and under the recording screen's “Saved …”.
- [x] Settings › Privacy › Label New Recordings Automatically (on by default; off drops the queue) with its line, which says Remember Voices off means it will always ask.
- [x] iOS: a job started on screen asks for a `BGContinuedProcessingTask`; leaving the screen without one stops the job, kept queued; jobs run again at the next activation or launch.
- [x] Tests, snapshots, a real run, DESIGN.md (Voice memos, in place), gates, Review.
- What the background investigation found (iOS SDK 27.2 headers on this Mac, `BackgroundTasks.framework/Headers/BGTaskRequest.h`, `BGTask.h`, `BGTaskScheduler.h`; Apple's pages “Performing long-running tasks on iOS and iPadOS”, `BGContinuedProcessingTask`, `BGContinuedProcessingTaskRequest`, `beginBackgroundTask(withName:expirationHandler:)`, read as the documentation JSON on 2026-11-25):
  - `BGContinuedProcessingTaskRequest` (iOS 26): submitted from the foreground in response to a person's action; may run on in the background; the system shows a Live Activity with its title, subtitle and progress, which he can cancel (the expiration handler is called); it must report progress or may be expired as stalled; Core ML and intensive CPU work are named as fitting, the GPU only with the `continued-processing.gpu` entitlement (we use CPU + Neural Engine, no GPU); queued requests are cancelled when the app is removed from the app switcher, and a running one ends without notice then. Registration of these handlers is exempt from the before-launch rule; registering one identifier twice ends the app; identifiers follow `<bundle id>.<context>.*` in `BGTaskSchedulerPermittedIdentifiers`. The completion-handler `submit` is iOS 27 only; the throwing `submit(_:)` is deprecated from 27, available on 26.
  - `BGProcessingTaskRequest`: deferrable work the system runs when it chooses, within days: not “when I stop”. Not used.
  - `beginBackgroundTask`: a short, finite grace (`backgroundTimeRemaining`), meant for finishing a write: not minutes of Core ML. Not used.
  - The audio background mode the app has for recording: not used after Stop (no keeping the app alive with audio it does not play).
  - Simulator: `BGTaskScheduler.submit` answers `BGTaskSchedulerErrorDomain` 1 (`Unavailable`: “the app is running on Simulator which doesn't support background processing”), so the continued task could not be exercised there; whether `SpeechAnalyzer` file transcription and the Neural Engine run under it on a real phone is not documented and not verified.
  - Design: Mac, no limits. iOS: the job runs while EC Pad is on screen; started on screen it also asks for a continued-processing task, which, when granted, lets it finish after he leaves (with the system's progress UI); refused, expired or cancelled, the job stops cleanly, stays queued without counting as a failure, and runs at the next activation or launch. Durable either way through the queue file.
- Review (2026-11-25).
  - What happens: app stays open → the job runs right after the memo is written (Mac real run below: 13.0 s from the memo written to the labelled note for 8 min of audio). Backgrounded mid-job on iOS → with the continued task granted the job carries on (unverified on a phone); without it the job stops, stays queued (attempts unchanged) and runs when EC Pad is active again. Quit or crash mid-job → the job is still in the file and runs once the library opens at the next launch. Offline with the voice model not yet downloaded → the download fails with a URL error: not counted as a failure, kept, tried at the next activation; dropped only when its recording passes the 30-day rule or its memo changes. A failed run (any other error) is tried at the next activation, dropped after 3.
  - Decisions as built: told 2 voices; nothing created in the remembered voices and nobody named who was not recognized; no backfill; Tidied Words (and every memo under 120 words) keeps its body and only the fold is labelled, since the labels do not change his tidied words and a second request would only risk changing them; the journal is included (its day's memo found among several by its fingerprint, rewritten as a journal entry through the same edit Format Voice Note makes); the ask is kept in memory only (after a relaunch the menu's Label Speakers… remains).
  - Gates (worktree `apple/`, one folder per kind of build, each deleted after; 61–70 GB free): `xcodegen generate`; the full unsigned Mac suite (`-derivedDataPath build-tests.noindex PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests.autolabel CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test`): 2,314 tests, 0 failures, 7 skipped, 0 compiler warnings in our code; then one change (the editor or the file chosen as `appendVoiceMemo` chooses, found by the iPhone test) and the focused Mac tests again on the final code (AutoLabel, SpeakerLabel, LabelledVoiceMemo, VoiceDestination, VoiceMemo, VoiceFormat, NamedVoices, SpeakerMerge, Voiceprint, VoiceScreen): 125 tests, 0 failures, 1 skipped (the env-gated real run); iOS Simulator build and hosted `PhoneAutoLabelTests` + `PhoneLabelSpeakersSnapshotTests` (iPhone 18 Pro Max Simulator 4A60BC5F): 4 tests, 0 failures, 0 compiler warnings in our code.
  - Real run on the Mac (`AutoLabelTests.testARealRunOnPublicAudio`, public AMI ES2004b headset audio, 8 min, FEE013 with MEE014; his remembered voice made from FEE013 alone in ES2004c): 13.0 s from the memo written to the labelled note, labels Me / Them, 97.9 % of the words labelled Me are FEE013's by the reference, not asked. iOS Simulator (`PhoneAutoLabelTests`, the same audio, real FluidAudio voice pass, words faked): queued in the file; the continued task refused (code 1, Simulator); backgrounded → stopped, still queued, attempts 0; a new model over the same folders picked it up, the voice pass found 2 voices in 18.3 s, no remembered voice → asked.
  - Snapshots looked at: `apple/build/snapshots/settings-privacy-auto-label-{light,dark,remember-off}.png`, `auto-label-{status,ask}-{light,dark}.png`.
  - Not verified: the owner's phone and voice; a locked phone mid-job; whether the continued task is granted on a phone (if `submit` answers `BGTaskSchedulerErrorDomain` 3, `NotPermitted`, `UIBackgroundModes` may also need `processing`: look for “the labelling task was not started” in the `voice` log); whether `SpeechAnalyzer` and the Neural Engine run in the background under it; battery and heat on a 50-minute recording; the iPhone recording screen's line and the notice on a live screen (no iPhone snapshot of them); a real Claude rewrite.
- Added in review (Fable, 2026-11-25): (1) a run is counted in the queue file before its passes start and uncounted when it is interrupted cleanly (`beginAutoLabelRun` / `uncountAutoLabelRun`). Before, only thrown errors counted, so a run that ended the app (a crash, or iOS taking its memory back during the voice pass on a long recording) would have run again at every launch without limit; now it is dropped after `AutoLabel.maxAttempts` (3). Test `testARunIsCountedBeforeItStartsAndUncountedWhenInterrupted`. (2) `UIBackgroundModes` gains `processing`: Apple's forum guidance for `BGContinuedProcessingTask` is Background Modes › Background processing plus the wildcard permitted identifier; without it `submit` is expected to return not-permitted (the job would still run on screen). Neither can be exercised in the Simulator.
- 2026-11-25: build 182 (65af653b = build 181 + `feat/auto-label`, no conflicts) installed on the iPhone (00008160; `devicectl` reports 1.0 (182), not launched; its Info.plist carries `UIBackgroundModes` audio + processing and the permitted identifier `com.eddie.ecpad.labelSpeakers.*`) and on the Mac (181 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-181-20261125-182240.app`; in-place rsync of the staged `apple/build.noindex/releases/1.0-182`, `codesign --verify --deep --strict` clean, reopened in the background, running, no errors logged in the first minutes; 0 of 2,419 library files dataless before and after, 74 GB free). Signed Release from the release worktree, macOS and iOS: 0 warnings each, TeamIdentifier 3564WUFN5X, the Mac bundle sandboxed. Reviewed before the merge (Fable): the runner, the queue and the continued-task code against the BackgroundTasks header; the Settings and ask-notice snapshots; the two review changes above; then the full unsigned Mac suite on the reviewed head: 2,315 tests, 0 failures, 7 skipped, 0 compiler warnings. Not rerun after the review changes: the iOS hosted tests (the worker's run before them: 4 tests, 0 failures). Not verified: anything on the iPhone, above all whether the continued task is granted (look for “the labelling task was not started” or “could not be registered” in the `voice` log), a locked phone mid-job, memory and heat on a 50-minute recording, his voice being recognized at Stop, a real Claude rewrite.

## 2026-11-28 — Open in Claude Code: named pasteboard instead of container file (branch `fix/claude-code-handoff-pasteboard`)
Eddie clicked Open in Claude Code on build 182 and Knife Terminal printed `EC Pad: no project to open. Choose Open in Claude Code on a project in EC Pad.`. Root cause (`stat` + `sandboxd` log): EC Pad wrote `~/Library/Containers/com.eddie.ecpad/Data/tmp/EC Pad/claude-code-request`, but macOS App Data Protection (`kTCCServiceSystemPolicyAppDataDetailed`) denied Knife Terminal from reading inside EC Pad's sandbox container, and the script's `2>/dev/null` turned `Operation not permitted` into a missing-request message.
- [x] Stage the project and library paths on a private named `NSPasteboard` (`<bundle id>.claude-code`, never `NSPasteboard.general`) in `ProjectHandoff.swift` and `AppModel.swift`; clear it if `runInKnifeTerminal` returns false.
- [x] Update `Open in Claude Code.command` to read and clear the named pasteboard via `/usr/bin/osascript -l JavaScript` (`ECPAD_CLAUDE_PASTEBOARD` override in tests), preserving spaces, quotes, backslashes and Unicode.
- [x] Update `ProjectHandoffTests.swift` (unique private named pasteboards released in `tearDown`, never general clipboard; add fallback-clears-pasteboard and one-line/special-character cases).
- [x] Update `DESIGN.md` and `tasks/lessons.md`.
- [x] Verify: `xcodegen generate`, macOS build, iOS Simulator build, `ProjectHandoffTests` (unsigned host, zero compiler warnings), and a sandboxed `.app` probe writing to the named pasteboard + running the built `Open in Claude Code.command` end-to-end.
- [x] Clean worktree build output and commit.
- Review (2026-11-28): `xcodegen generate`; unsigned macOS build + `ProjectHandoffTests` (separate bundle id `com.eddie.ecpad.tests.handoff`): 16/16 passed, 0 compiler warnings in our code; unsigned generic iOS Simulator build: succeeded, 0 compiler warnings in our code, no `.command` in iOS bundle; built `EC Pad.app/Contents/Resources/Open in Claude Code.command` verified `-rwxr-xr-x`; ad-hoc sandboxed `Probe.app` (`com.apple.security.app-sandbox`, `com.eddie.ecpad.probe-handoff`) wrote to `com.eddie.ecpad.probe-handoff.claude-code` and the copied built script (with no `ECPAD_CLAUDE_PASTEBOARD` override, resolving via `PlistBuddy` on `Info.plist`) ran fake `claude --add-dir <library>` in the project folder and cleared the pasteboard so a second run printed the missing-request line. Not yet done: merging to `main`, bumping build, and installing onto `~/Applications/EC Pad.app` (main checkout has unrelated uncommitted work in progress).
- 2026-11-28: build 183 (78085543 = build 182 + `fix/claude-code-handoff-pasteboard`, Mac-only fix) installed on the Mac (182 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-182-20261128-120440.app`; in-place rsync of staged `apple/build.noindex/releases/1.0-183`, `codesign --verify --deep --strict` clean, reopened in background with `open -g`, running with 0 errors logged; dataless library files fell from 1,366 pre-install to 515 right after launch; 84 GB free). Signed Release built from `ec-pad-release` at `78085543`, 0 compiler warnings in our code, TeamIdentifier 3564WUFN5X, sandboxed.

## 2026-11-28 — A recording behind the iPhone's lock (branch `fix/voice-recording-locked`)
Eddie: “EC pad recorder is not working when I lock my phone”. No phone evidence (both iPhones `unavailable` to `devicectl`, no crash or Jetsam reports synced), so the cause is from the code, Apple's guidance and tests.
- [x] Found in the code: the app lock (on by default, `ecpad.requireAuth` unset reads on) relocks after 5 min away, and `appCameBack` then set `showVoiceMemo = false`. The recording went on behind the lock, but after Face ID the screen was gone and nothing anywhere said a recording was running (the floating mic has no recording state): any such memo locked over 5 minutes looked stopped. Scope: only the cover/sheet presentation (`showVoiceMemo`: the floating mic over a note, the drawer mic, a Shortcut or the Action Button, a project's “+”, the Duo unfolded). A recording started from Home is pushed on `phonePath` (`recordVoiceMemoFromHome`) and the relock never closed that one. Now `closeVoiceMemoForLock` still closes the cover/sheet over the lock screen and `reopenVoiceMemoAfterUnlock` (in `lock.onUnlock`) brings it back while the memo is recording, writing or showing where it went; one closed by hand or an idle one stays closed.
- [x] Away, the tap stops feeding `SpeechAnalyzer` (`SpeechGate`): its words were already replaced by the file's after any background stretch, so nothing piles up in the unbounded stream and nothing depends on the analyzer running while locked. Stop with a background stretch, or after the live transcription stopped part way, cancels the analyzer instead of waiting for its backlog and returns nil, so the file is transcribed (before, a mid-run failure in front kept the partial live words as the memo).
- [x] `VoiceFileWriter` swaps its converter and input under its lock (`follow`) and `write` takes its own copy of the converter under the lock, since `removeTap` is not documented to wait for a tap block already running (review, second commit).
- [x] `VoiceFileWriter` counts seconds written and failed buffers (the first failure logged with step and code; `try?` gone; a conversion counts only when the converter reports an error, `PCMConverter.lastFailed`) and follows a new input format into the same file (`follow(input:)`).
- [x] `EngineVoiceRecorder`: `AVAudioEngineConfigurationChange` → a new engine on the current input (unless paused; at most 3 rebuilds in 10 s); iOS media services reset → paused (`stoppedBySystem`), Resume sets the category again (`MicrophoneAccess.configureSession`) and builds a new engine; a failed rebuild pauses the same way. The controller shows it as “Paused — tap to resume”, never resumed by a later interruption's end.
- [x] Back in front the recorder reports the seconds written while away; less than the clock ran (`VoiceMemoController.missedTime`: beyond 2 s or a tenth) shows “Part of the time away wasn't recorded · m:ss” instead of “Recording in the background”. A memo paused when the app left still counts as away.
- [x] `voice` log lines (counts and codes only): “in the background with n s written (engine running, paused)”, “back in front; n s written while away, m write failures so far”, “n s of m s away were written to the file”, “a buffer could not be written (write|convert: domain code)”, “interruption began/ended (reason r, should resume)”, “the interruption ended; resuming / without resume”, “the audio route changed (reason r)”, “the audio configuration changed … / the engine restarted / could not restart”, “media services were reset”, “the file holds n s (m write failures)”, “live words set aside (…)”, “the live transcription stopped: domain code”, “the app locked during a memo; its screen returns at the unlock”.
- [x] Checked, not changed: a process killed mid-recording loses the whole memo. A 10 s AAC `.m4a` written by `AVAudioFile` and SIGKILLed before `close()` is unreadable (`1685348671`, `'dta?'`); AAC in CAF reads as 0 s (no packet table). A crash-safe file (LPCM CAF, about 345 MB/h at 48 kHz Int16, or rotating segments) changes storage, labelling and pruning, so it is Eddie's call.
- [x] Tests (Mac, fakes, synthetic audio, never the microphone): `VoiceShortcutTests.testARecordingHiddenByTheRelockComesBackAtTheUnlock` (fails on main's `AppModel` at “the recording screen is back with the unlock”); `VoiceMemoTests`: the recorder hears the background and a missed stretch is said, `missedTime` edges, the system stopping the audio pauses until Resume, the fallback passes the background on, the interruption log line, the writer's counts, refused writes and a new input.
- [x] DESIGN.md Voice memos entry (background, relock, log, kill risk); gates; Review.
- Review: the one definite cause found in code is the relock hiding a running recording. Apple's guidance (DTS, forum thread 826462) is that the `audio` background mode alone keeps a recorder alive, with the session activated only in front; nothing here deactivates or pauses on lock, and `UIBackgroundModes` audio is in the installed build. A system kill while locked (that thread: SIGKILL about 50 s after lock on iOS 26.5, cause unknown) would also match the report and would lose the whole memo (see the kill check above); the new log lines tell those apart.
  - Gates (worktree `apple/`, `-derivedDataPath build`, deleted after; 82 GB free): `xcodegen generate`; macOS build and iOS Simulator build (iPhone 17 Pro Max 9E7FB995), 0 compiler warnings each; full unsigned Mac suite (`PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`, the installed EC Pad left running): 2,329 tests, 0 failures, 7 skipped; then the 3-rebuild cap and the focused classes again on the final code (VoiceMemo, VoiceShortcut, Dictation, AutoLabel, SpeakerLabel, HomeAfterAway, VoiceDestination, VoiceScreen, LockPolicy): 114 tests, 0 failures, 1 skipped, 0 warnings.
  - Not verified: anything on a phone (both unavailable); whether the engine, the AAC writer and the session really keep running for a long lock on iOS 26 (look for “back in front; n s written while away” with n close to the time away); whether iOS kills EC Pad while locked (an `EC Pad` crash or Jetsam report, no “back in front” line, and an unreadable `.m4a`); `AVAudioEngineConfigurationChange` and media services reset handling on a device (no Simulator or Mac test drives them; a rebuilt engine starting in the background is untested); the relock path on screen (model-tested only); whether a pushed recording screen (Home's, `phonePath` `.recording`) comes back intact after `LockView` replaces the stack; a Simulator background run (not done: it would record the Mac's microphone and might raise a microphone permission dialog on the desktop).
- 2026-11-28: build 185 (bf2a0900 = build 184 + `fix/voice-recording-locked`, merge 32946bc8, no conflicts) built and staged, NOT installed anywhere. Signed Release from the release worktree (`ec-pad-release` at bf2a0900, `build-release`), macOS and iOS: 0 compiler warnings each, 1.0 (185), TeamIdentifier 3564WUFN5X, `codesign --verify --deep --strict` clean, the Mac bundle sandboxed, the iOS Info.plist carrying `UIBackgroundModes` audio + processing. Staged: `apple/build.noindex/releases/1.0-185/EC Pad.app` (Mac) and `apple/build.noindex/releases/1.0-185/iphoneos/EC Pad.app` (iPhone). iPhone (00008160): `available (paired)`, `devicectl` reported 1.0 (184) before; the `devicectl device install app` was refused by Claude Code's auto-mode permission check, so the phone still runs 184 until Eddie installs 185 himself. Mac: deliberately not installed (an iPhone fix); the running 184 was not quit or replaced. Library: 4 of 2,491 files dataless before, 4 of 2,492 after; 81 GB free. Gates on the branch before the merge: full unsigned Mac suite 2,329 tests, 0 failures, 7 skipped (on fe0276b8); the voice and lifecycle classes 114 tests, 0 failures, 1 skipped, 0 warnings on the final head (fee1e377). Not run: `ECPadPhoneUITests` (the one phone UI test on the recording screen runs with the microphone revoked, so it never reaches the recording state where the changed status line shows). Not verified: anything on the phone (see the branch entry's list).

## 2026-11-29 — Project Highlights doc always visible under Docs (branch `feat/project-highlights-always-in-docs`)
Eddie (on IM Future's Docs card): "add a doc here for highlights that automatically get added when i highlight but i can also copy and paste things into it". `Projects/<name>/Highlights.md` already exists and auto-appends highlights while keeping user edits, but `ProjectMasterDocCards` hid the row until a highlight or file already existed.
- [x] Always show the **Highlights** row in `ProjectMasterDocCards` (empty preview "Highlights appear here, or paste notes…", count when > 0 else modified date once created, Option-click + context menu **Open Beside** and **Share PDF…**).
- [x] Add `openProjectHighlightsPageBeside(_:)` (`ProjectHighlightsAppModel.swift`), allow `openBeside` + `flushBesideSave` for `ProjectHighlightsPage` (staying in `projectDocuments`, never `sheets`), and live-append highlights into `besideEditor` in `editHighlightNote` when open beside.
- [x] Strip excerpt-box callout markers (`> [!excerpt]`, `> From […]`, leading `>`) in `ProjectMasterDocs.preview` and hide `"0"` badge in `ProjectRail.Row.highlights(0)`.
- [x] Add unit tests and offscreen light/dark snapshots (`ProjectHighlightsTests`, `ProjectMasterDocsTests`); update `DESIGN.md`.
- [x] Verify: `xcodegen generate`, unsigned macOS build + focused tests, unsigned iOS Simulator build (0 compiler warnings), visually inspect offscreen snapshots, clean build folders, and commit.
- Review (2026-11-29): `xcodegen generate`; unsigned macOS build + focused tests (`ProjectHighlightsTests`, `ProjectMasterDocsTests`, `ProjectRailTests`, `OpenBesideTests`, `HighlightBlocksTests`, `NotePDFShareTests`, bundle id `com.eddie.ecpad.tests.highlightsdoc`): 46/46 passed, 0 compiler warnings in our code; unsigned generic iOS Simulator build: succeeded, 0 compiler warnings in our code. Visually inspected offscreen snapshots `project-docs-highlights-{empty,filled}-{light,dark}.png`: clean alignment, single-line empty preview ("Highlights appear here, or paste notes…") fits without clipping at 340 pt, filled preview strips excerpt-box syntax ("only the deal" with count `1`). Not yet merged/installed (main checkout has uncommitted dark-mode typography edits).
- 2026-11-29: build 187 (a10b44d5 = build 186 + `3078ada6` dark-mode prose tracking + `edf4def8` new notes in projects + `feat/project-highlights-always-in-docs`, merge `cc4340ce`) installed on the iPhone (00008160; `devicectl` reports 1.0 (187), not launched) and on the Mac (186 kept as `~/Applications/EC Pad Backups.noindex/EC Pad-186-20261129-111959.app`; in-place rsync of staged `apple/build.noindex/releases/1.0-187`, `codesign --verify --deep --strict` clean, reopened in background with `open -g`, running with 0 errors logged; 0 of 2,504 library files dataless before and after; 80 GB free). Signed Release built from `ec-pad-release` at `a10b44d5` for macOS and iOS, 0 compiler warnings in our code, TeamIdentifier 3564WUFN5X, sandboxed.
