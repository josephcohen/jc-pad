# Library Intelligence Implementation Plan

> **For agentic workers:** Use subagent-driven-development for independent corpus work and reviews; root integrates engine and UI. The user clarified automatic organization and synthesis as the desired implementation.

**Goal:** AI discovers dynamic collections, synthesizes connections and answers questions over all saved notes.

**Architecture:** Provider-independent chunk/evidence model, cached per-chunk analysis, batched library synthesis, grounded question answering, observable controller tied to library lifecycle. Derived data stays outside Markdown; UI uses the drawer and a library-level workspace.

**Tech Stack:** Swift 5, SwiftUI, URLSession, XCTest; no dependencies.

- [x] Add pure corpus chunking, stable identities and citation validation tests before implementation.
- [x] Implement provider transport with Claude as the initial default; mock all network verification.
- [x] Implement incremental cached analysis, automatic groups/insights and Ask with bounded prompts and full coverage reporting.
- [x] Connect AppModel lifecycle, cancellation, lock, source navigation and virtual folder filtering.
- [x] Add Library AI workspace, automatic folder rows, provider settings and honest coverage/error states.
- [x] Review spec and code quality, add regressions for findings; render synthetic offscreen previews.
- [x] Regenerate project, build Mac and iPhone 17 Pro Max Simulator, run full macOS tests without compiler warnings; update docs and stage version 1.0 (4).
