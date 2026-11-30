# Therapy Notes Implementation Plan

> **For agentic workers:** Use subagent-driven-development or executing-plans to implement task by task.

**Goal:** Collect the selected Granola therapy folder's full transcripts in one editable Therapy Notes Markdown note.

**Architecture:** A separate TherapyNotesSync uses the existing GranolaClient and a library-scoped write-ahead ledger. LibraryStore provides coordinated read–modify–write. GranolaController schedules collection beside existing individual imports, which exclude the collection's selected source folder.

**Tech Stack:** Swift, Foundation, SwiftUI, XCTest, XcodeGen. No new dependencies.

## Task 1: Collection persistence and rendering

Files: create `apple/ECPad/Model/TherapyNotesSync.swift` and `apple/ECPadTests/TherapyNotesSyncTests.swift`; modify `apple/ECPad/Model/LibraryStore.swift`.

- [x] Write failing tests for a dated transcript section, merged adjacent speakers, multiple appended sessions, duplicate IDs, preserved user edits, and empty transcript retry.
- [x] Add collision, deletion, malformed ledger and crash-recovery tests. Inject a ledger persistence failure before and after the Markdown write; recreate the collector to test restart recovery.
- [x] Add `LibraryStore.updateFile` to read and conditionally write a Markdown file in one writing coordination scope, creating without overwriting if absent.
- [x] Implement the collection ledger: created flag, imported IDs, pending {meetingID, beforeHash?, afterHash}. Persist pending before file mutation; recover exactly as specified. Store under Application Support using a hash of the normalized library root. Keep notes and credentials out of the ledger.
- [x] Render `# Therapy Notes`, then `## <date> — <title>`, optional source link, and transcript speaker paragraphs. Preserve existing bytes and append sections. Only mark nonempty transcripts imported.

## Task 2: Granola routing and app integration

Files: modify `GranolaSync.swift`, `GranolaController.swift`, `AppModel.swift`, `Views/SettingsView.swift`; test in `TherapyNotesSyncTests.swift` and `GranolaSyncTests.swift`.

- [x] Test folder membership checked before transcript fetch, collection working with no general allow-list and transcripts toggle off, and prior individual-import state not blocking collection.
- [x] Implement a bounded 60-day paginated collection pass using the existing client. Skip imported IDs before detail reads, fetch membership before transcripts, and append only the selected folder. Use stable date ordering within the available batch.
- [x] Add an optional Therapy folder picker in Settings (None plus available folders), persisted as a folder ID. Keep existing configuration unchanged until a folder is selected.
- [x] Exclude the selected collection folder from the individual-file importer, including notes also belonging to other selected folders.
- [x] Guard the collection append on the main actor with a closure that checks the currently open sheet after network awaits. Check the active library and unlocked state too; stale syncs must not write after library changes or locking.
- [x] Start collection via existing sync lifecycle and Sync Now; allow the button when either normal folders or a therapy folder is configured. Report collection failures and deferral clearly.

## Task 3: Verification and delivery

- [x] Run focused failing tests first, then run them after implementation.
- [x] Run `xcodegen generate` in `apple/`.
- [x] Run `xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build build`.
- [x] Run `xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath build build`.
- [x] Run `xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build test`.
- [x] Check zero compiler warnings, review changes, update DESIGN.md within its 180-line limit and tasks/todo.md, and commit this independent improvement. No deployment, live library access, desktop interaction or credential changes.

The separate Personal OS journal flow remains dependent on the pending journal-source clarification. Do not guess a source or process private data to test it.
