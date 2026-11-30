# Note Connections Implementation Plan

> **For agentic workers:** Use subagent-driven-development for independent parser work and review; integrate and validate in the current task. User has approved the design and implementation.

**Goal:** Give any note a Granola connection and a hideable right-hand contents/settings panel.

**Architecture:** Generalize the existing append-only collection with an explicit destination and separate headings. Persist library-scoped note connection records with stable IDs and independent ledgers. AppModel mediates lifecycle changes and open-editor safety; a focused SwiftUI panel uses pure Markdown heading parsing.

**Tech Stack:** Swift 5, SwiftUI, TextKit 1, XCTest, XcodeGen; no dependencies.

### 1. Collection and connection model
- [x] Add regression tests to `apple/ECPadTests/TherapyNotesSyncTests.swift` for separate headings; observe failure before modifying formatter.
- [x] Generalize `apple/ECPad/Model/TherapyNotesSync.swift` with explicit destination/adoption policy; preserve old default safety. Add all-history option for per-note collections.
- [x] Add `NoteConnections.swift` and temporary-file tests for persisted records, stable ledger IDs, disconnect/reconnect, path remapping and corruption. Include tests for existing-note adoption and missing destinations.

### 2. Contents parser and editor navigation
- [x] Add `NoteOutline.swift` and tests for hierarchy, fences, Unicode offsets, duplicate titles, empty state. Verify failures before implementation.
- [x] Add heading navigation via EditorController existing selection/scroll behavior. Refresh outline after load, edits and sync; debounce large text work.

### 3. Sync and note lifecycle
- [x] Extend GranolaController to accept configured note destinations, all-history collection sync, per-note status and post-await validity checks.
- [x] AppModel loads per-library connections, configures current note, follows in-app renames/moves/Trash/restore, pauses deleted destinations, and coordinates saved open-editor appends. Preserve legacy therapy dedup ledger when adopting that note.
- [x] Test full mocked sync including old meetings, disconnection during fetch, multi-note destinations and safe open-editor refresh.

### 4. Panel integration
- [x] Add `Views/NoteInspector.swift`, tokens in Theme and model panel state. Contents/Settings tabs, source picker, refresh/sync/disconnect, status and empty states. Key stays in app Settings.
- [x] Integrate right panel and toggle in MacShell, sheet in PhoneShell, Focus behavior and Trash guards. Update global settings help to direct new connections to notes.
- [x] Add offscreen light/dark snapshots of Contents and Settings with synthetic content.

### 5. Verify and deliver
- [x] Regenerate with `cd apple && xcodegen generate`.
- [x] Run `xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build test`; expected all tests pass.
- [x] Run both macOS and iOS Simulator (iPhone 17 Pro Max) builds; expected zero compiler warnings.
- [x] Review spec compliance then code safety, fix findings, inspect offscreen images, update DESIGN.md (<180 lines) and tasks/todo.md.
- [x] Commit the verified improvement and stage build 1.0 (3). Do not launch/quit the owner's app.
