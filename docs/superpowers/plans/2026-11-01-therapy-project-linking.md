# Therapy Project Linking Implementation Plan

**Goal:** Existing and new Granola therapy imports appear in the existing Therapy project automatically.

**Architecture:** Reconcile live ledger entries after refresh using a single existing coordinated project-file mutation. Existing note files and links are preserved.

**Tech stack:** Swift, Foundation, SwiftUI, XcodeGen, XCTest.

- [x] Add temporary-library regression tests in `apple/ECPadTests/TherapyProjectLinkingTests.swift`; run them red.
- [x] Add `AppModel.linkTherapyImportsToProject()` and invoke after refresh, once Granola state is loaded. Run the focused tests green.
- [x] Verify already-linked entries retain sections and detail, duplicates are not written, new arrivals link after refresh, and unrelated/missing/deleted entries do not link.
- [x] Update the existing handbook without exceeding 179 lines. Run XcodeGen, macOS build, iPhone 17 Pro Max Simulator build and full macOS tests, with zero compiler warnings.
- [x] Add the owner's October 26 project link via a coordinated metadata-only operation, verify exactly one link and preserve a backup.
- [x] Review, commit the focused change and publish using existing GitHub authorization. Leave the running Mac app alone; report that automatic behavior requires the updated app.
