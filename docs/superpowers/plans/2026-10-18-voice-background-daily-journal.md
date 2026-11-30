# Background Voice and Daily Journal Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep mobile voice recordings complete in the background, quietly suggest splitting large dated notes, and turn a split journal into daily notes without breaking stored references.

**Architecture:** Keep audio capture independent of foreground speech recognition and use the continuously written file as the authoritative transcript whenever live recognition has a gap. Persist split UI provenance outside Markdown. Extend the shared journal setting with a daily destination and make the split completion path migrate day-based references atomically after files exist.

**Tech Stack:** Swift 5, SwiftUI, AVFoundation, Speech, Foundation file coordination, XCTest, XcodeGen.

---

### Task 1: Background-safe voice recording

**Files:** `apple/project.yml`, `apple/ECPad/Model/VoiceMemo.swift`, `apple/ECPad/Model/Dictation.swift`, `apple/ECPad/Model/AppModel.swift`, `apple/ECPad/Views/VoiceRecordingScreen.swift`, `apple/ECPadTests/VoiceMemoTests.swift`

- [ ] Add failing tests for background continuity, interruption pause/resume, and file-authoritative catch-up transcription.
- [ ] Add the iOS `audio` background mode and an injected audio-session abstraction retained until Stop/Discard.
- [ ] Keep the recorder running when the app backgrounds; mark a live-recognition gap and transcribe the full file at Stop.
- [ ] Handle interruption began/ended with `.shouldResume` and show the paused/catching-up states.
- [ ] Run the focused voice tests.

### Task 2: Split suggestion banner

**Files:** `apple/ECPad/Model/NoteSplit.swift`, `apple/ECPad/Model/AppModel.swift`, `apple/ECPad/Views/NotePane.swift`, `apple/ECPadTests/NoteSplitTests.swift`

- [ ] Add failing eligibility and persistence tests.
- [ ] Store split-generated paths and dismissed source paths outside notes, keyed to the library.
- [ ] Offer only notes with at least three detected entries and 1,500 words, excluding generated and Claude/master-doc notes.
- [ ] Render the quiet one-line banner and route its action to the existing preview.
- [ ] Run the focused split tests.

### Task 3: Daily journal conversion and migration

**Files:** `apple/ECPad/Model/JournalNote.swift`, `apple/ECPad/Model/LibraryStore.swift`, `apple/ECPad/Model/AppModel.swift`, `apple/ECPad/Model/GranolaController.swift`, project/insights/dating state models as needed, `apple/ECPad/Views/NoteSplitView.swift`, `apple/ECPadTests/NoteSplitTests.swift`, `apple/ECPadTests/JournalNoteTests.swift`

- [ ] Add failing tests for conversion, today creation/opening, voice routing, reference migration, and duplicate-free later imports.
- [ ] Persist daily folder/date style in shared journal settings with backward-compatible decoding.
- [ ] Make journal split output use the daily folder, reuse identical day files, and expose the day-to-path mapping.
- [ ] Route Today and voice Journal writes to today's daily note without recreating a master note.
- [ ] Rewrite project passage targets, project suggestion keys, insight quote paths, and dating selections/documents from `old#day` to daily note paths.
- [ ] Run focused journal/split tests.

### Task 4: Documentation and gates

**Files:** `DESIGN.md`, `tasks/todo.md`

- [ ] Update the Apple design handbook within its 180-line cap and finish the task review.
- [ ] Run `xcodegen generate`.
- [ ] Run macOS and generic iOS Simulator builds with zero Swift compiler warnings.
- [ ] Run the macOS test suite and focused tests; document any sandbox-only runner limitation.
- [ ] Commit focused improvements with the required trailer; never push.
