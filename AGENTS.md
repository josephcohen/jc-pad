<!-- BEGIN:nextjs-agent-rules -->

# This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` (resolved from this file's directory; in monorepos the `next` package may not be visible from the repo root) before writing any code. Heed deprecation notices.

This block is written and re-added by `next dev` — verify at `node_modules/next/dist/server/lib/generate-agent-files.js`. Removing it from a diff only re-creates the uncommitted change; committing it with your work keeps the tree clean.

<!-- END:nextjs-agent-rules -->

# JC Pad: read before any work

JC Pad (Joe's copy of EC Pad) is a minimal Markdown editor: a native macOS + iOS SwiftUI app in `apple/` (generate the Xcode project with `cd apple && xcodegen generate`; scheme `ECPad`) plus a Next.js web version at the repo root.

Before changing anything, read:
1. `.claude/agents/ec-pad-improver.md`: product rules (Helvetica Neue, monochrome, hidden Markdown with no caret-line reveal, ChatGPT-style drawer) and HARD SAFETY RULES. Never send synthetic keystrokes, clicks or scrolls to the Mac desktop, never screenshot the desktop, and never read note contents in `~/Documents/Writing`. Verify with tests, offscreen snapshots and the iOS Simulator.
2. `DESIGN.md`: where every token, view and editor behavior lives.
3. `tasks/todo.md`: history, performance baselines and open items.
4. `NOTES.md`: what changed from EC Pad, the backend, and the self-driving loop (`selfdrive/PLAYBOOK.md`).

Every change must keep `xcodegen generate`, the macOS build, the iOS Simulator build and `xcodebuild … test` green with zero compiler warnings. Commit one improvement at a time.
