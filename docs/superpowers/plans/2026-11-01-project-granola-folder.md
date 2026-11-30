# Project Granola Folder Implementation Plan

> **For agentic workers:** Execute inline with the executing-plans skill. Steps use checkbox syntax for tracking. The owner has explicitly requested this feature; make routine implementation choices within that scope and continue through verification.

**Goal:** A project can link a Granola folder, backfill existing notes and automatically add new notes without duplicates or overriding removals.

**Architecture:** Persist a single folder connection and handled-note IDs in the project's own Markdown index. Reuse GranolaClient's folder-filtered listing and the existing shared meeting importer; a small observable coordinator owns per-project jobs, throttling, status and cancellation. Use a focused AppModel extension, exposing only the existing library/project-update/import seams it needs.

**Tech Stack:** Swift 5, SwiftUI, Observation, Foundation/NSFileCoordinator, native XCTest, XcodeGen; no new dependencies.

## Task 1: Connection format

Files: create `apple/ECPad/Model/ProjectGranolaFolder.swift`; modify `apple/ECPad/Model/ProjectFile.swift`; create `apple/ECPadTests/ProjectGranolaFolderTests.swift`.

- [x] Write failing tests for setting/reading a connection, deterministic JSON, hidden metadata, preservation of unrelated index text, disabled state, idempotence and malformed settings.
- [x] Run the new class with `xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build -only-testing:ECPadTests/ProjectGranolaFolderTests test` from `apple/`; prove red.
- [x] Implement `ProjectGranolaFolder: Codable, Equatable, Sendable` with folderID, name, enabled, revision, handledNoteIDs and fallback removedPaths. Encode IDs sorted in one HTML comment; escape comment-closing characters in JSON strings. Read only the preamble. Exclude all recognized setting lines from the parsed description, including malformed settings.
- [x] Add an optional parsed connection to `ProjectFile.Parsed` and expose it on `Project`. Keep disabled settings so explicit unlink overrides legacy Therapy catch-up.

## Task 2: Folder listing and safe imports

Files: modify `apple/ECPad/Model/GranolaController.swift`, `apple/ECPad/Model/GranolaClient.swift`, `apple/ECPad/Model/AppModel.swift`; extend the new tests.

- [x] Test all-pages listing with no date cutoff, `folder_id` on every page, duplicate note IDs and repeated-cursor failure. List only the selected source and skip deleted summaries.
- [x] Expose throwing folder loading for the picker, sharing existing test-connection behavior. Expose `notes(inFolder:)` using `client.notes(createdAfter:nil,cursor:...,folderID:...)` and cursor/ID sets.
- [x] Add optional `deletedAt` metadata to GranolaNoteSummary with a default preserving existing callers/decoding.
- [x] Make the existing read-only library store, coordinated project update and meeting import result/path available to the focused extension. Add explicit background/continuation parameters to materialization; ordinary picker defaults stay unchanged. Pass background policy into finishing project reference rewrites.
- [x] Reuse a live existing ledger note without reading or rewriting its bytes. Skip tombstones, Trash and missing previously imported notes. Defer downloading placeholders. Use existing materialization/shared identity for unimported notes.

## Task 3: Coordinator and integration

Files: create `apple/ECPad/Model/ProjectGranolaFolderSync.swift`; modify AppModel; extend tests.

- [x] Test initial historical backfill, new arrivals, idempotent repeat, same source in two projects, byte preservation, manual removal, tombstones, failures/retries and background lock policy.
- [x] Implement per-project Task jobs keyed by library root and connection revision, with token checks and the existing sync-interval throttle. Expose awaitable tasks for deterministic tests.
- [x] Implement `linkProjectToGranolaFolder`, `unlinkProjectGranolaFolder` and `syncProjectGranolaFolders` in an AppModel extension. Link saves the connection and starts a forced pass; changing/unlinking cancels that project's job. Same-source relinking preserves handled IDs; changing source resets its history but keeps existing notes.
- [x] Merge each successful entry and handled ID into the latest index in one coordinated update. Preserve existing project labels/sections/tags and union handled IDs. Return unchanged text if disabled, revision changed or already handled. A manual remove retains the handled ID; record local/shared IDs and fallback paths at removal too, and remap paths during moves.
- [x] Test unlink/change/library-switch races using delayed mock replies. Check project, source revision, root, current job and background policy before requests/imports/writes. Stale work must not mutate the new connection/library or recreate a project.
- [x] Start due jobs after refresh and from syncGranola/foreground/timer opportunities. Keep the existing Mac background policy and iOS unlocked policy; scans must not create rapid repeated requests. Skip legacy Therapy catch-up whenever the project has an explicit connection setting, including disabled/invalid settings.

- [x] Keep card caches stable across connection-history and status writes; verify real item changes and scoped membership still update, without relaxing performance budgets.

## Task 4: Native controls

Files: create `apple/ECPad/Views/ProjectGranolaFolderPicker.swift`; modify `ProjectColumn.swift`, `ProjectChipViews.swift`, `ContentView.swift`; add offscreen view coverage.

- [x] Add a searchable themed picker: loading/ready/empty/no-key/error with Retry, current-folder checkmark, cancel, keyboard navigation on Mac and flexible iOS sizing. Choosing a row saves/starts and dismisses.
- [x] Add Link Granola Folder… to the shared + menu and manage connection through project actions. Show a quiet folder/status line in shared project headers and the Mac overview.
- [x] Hide the picker when locking or changing libraries. Use existing theme values and native controls; do not drive the owner's desktop.
- [x] Render ready/empty or error states offscreen in light/dark and inspect the generated test images.

## Task 5: Delivery

Files: `apple/project.yml`, `DESIGN.md`, `tasks/todo.md`, this plan.

- [x] Run the focused new and existing Granola/project/removal tests, with red/green evidence for meaningful behavior. Fix any regressions without changing owner data.
- [x] Bump 117, regenerate with `cd apple && xcodegen generate`; run macOS build, iPhone 17 Pro Max Simulator build and full standalone macOS tests. Require zero compiler warnings.
- [x] Record outcome/snapshots/limitations and package the signed Mac app in the excluded build/release folder.
- [x] Commit focused improvements and push the verified source under the owner's existing authorization.
- [x] Preserve the explicitly reopened build 116 session. Ask only at the final step if activating 117 needs closing that session.

Verification: final XcodeGen and both platform builds passed, zero compiler warnings; 52 focused checks and the full 1,358-test macOS suite passed. Offscreen light/dark images were inspected. Evidence and signed package manifest: `/tmp/ec-pad-project-granola-20261101/`. The original performance limits remain unchanged.

Delivery: `714e643` plan, `65dd704` deterministic async fixture, `2d20c86` native folder connections. The tested source tree was fast-forwarded to `main` and the remote source commit was verified. Build 116 remains running; activating 117 requires a separate authorized restart.
