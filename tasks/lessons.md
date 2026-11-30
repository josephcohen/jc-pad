# Lessons (EC Pad)

- 2026-10-04 · "The AI folders are useless, there is nothing in them." The Library AI index had never completed: every run failed on its first batch for a week while the UI only said "Analysis paused". Rule: an AI feature is not done until a live run is confirmed in the app's own log (`log show --predicate 'subsystem == "com.eddie.ecpad"'`, categories ai-analysis / ai-request / granola-sync); check those logs at the start of any AI session before touching code. Use structured outputs (`output_config` JSON schema) for every Claude request that must parse, and never let one bad batch pause a whole analysis.
- 2026-10-04 · Nine pasted 2025 therapy sessions failed, the fix shipped, and nobody re-ran the import. Rule: after a fix for a failed batch, the next step is the retry itself (or a clear hand-off saying it is owed), and the ledger (`~/Library/Containers/com.eddie.ecpad/.../Connections/*/<id>.json`, counts only) is the proof.
- 2026-10-04 · The iPhone 17 Pro Max Simulator sometimes fails the name-based `-destination`; use `id=43FBC0B5-3107-48B3-8593-F5B13FA1B451` when it does.
- 2026-10-05 · Opening a note crashed on iPhone: the text storage invalidated layout/display from `processEditing`, and TextKit raises on glyph generation while the storage is editing (UITextView lays out non-contiguously; the macOS view never hit it). Rule: never call `NSLayoutManager` APIs that map characters to glyphs or lay out (`invalidateDisplay(forCharacterRange:)`, `glyphRange…`, `ensureLayout…`) inside `processEditing`/before `endEditing` returns; defer them to an `endEditing` override. Editor storage tests must include a non-contiguous layout manager.
- 2026-10-05 · App-hosted unit tests read the owner's real Keychain items (same container), and an `xctest` process showed Personal OS replies in the log. Rule: credentials of the app's own services must be unreadable in the test host (`KeychainItem.isTestHost`); after adding any closure between long-lived controllers, capture weakly and run the FULL suite, since a leaked controller's timer fires in a later test.
- 2026-10-11 · "why so long": "for journal granolas they should be journal mode not summary" took about 90 minutes to reach an installable build. The fix for new imports was green after the first round, but it waited behind a rewrite of entries already in the journal, which was briefed for every earlier entry before Eddie said "rewrite the most recent entry", and whose first "most recent" version could have rewritten an older entry instead. Rule: stage and install the core fix as soon as it is green, and do any rewrite of text already in his notes as a second step; before briefing such a rewrite, fix which entries it may touch (default: only the one he is looking at, the most recent) and make "the latest" mean that one entry, never the next older one that happens to qualify; in budget mode every worker round costs two builds and the full suite, so settle scope before dispatch.
- 2026-10-15 · Build 60 crashed at launch (SIGTRAP in `EnvironmentValues.subscript`): a new `MoveNoteMenu` read `@Environment(AppModel.self)` and was used inside `AppCommands` (the menu bar), which has no SwiftUI environment; tests never build the menu bar, so 747 green tests missed it. Rule: any view used from `AppCommands` takes the model as a stored property, never from the environment; after installing, confirm the process is still alive 10 s later before reporting it open.
- 2026-10-15 · "I don't love the whole chat feature": the note panel's Chat tab (a list of past conversations, a composer, bubbles) read as a bolted-on chatbot, and a merge of Chat with Draft with Claude was briefed on that same foundation before he saw it. Rule: EC Pad's AI is a reader of the note, not a chat partner; present what Claude sees (a reflection, questions, connections with verified quotes) and give one field whose answer lands as a block that can go into the note or become a draft; no threads, no recents list, no bubbles, nothing stored outside the notes. When a worker is building on a surface the user has just rejected, stop it before it writes code.
- 2026-10-17 · "I don't see any projects here, or folders … a lot of the same note": the iPhone opened on the last note, two unlabeled Backs from the only screen with Projects and Folders, and its lists showed a pinned note twice, EC Pad's own container note (written again by the phone's old build) and rows that all read “IM 2026 Thinking”. The Simulator walk that shipped it started from a fresh library and a cold launch on an empty note. Rule: the phone opens where Projects and Folders are visible; every list row must be distinguishable from its neighbours (title plus date and first words; one row per note, never a note under two headings); verify phone flows from a cold launch on a realistic migrated library (`PhoneFixtureLibrary`: migration, later builds, iCloud copies, placeholders, the old build's writes), not a fresh fixture.
- 2026-10-18 · Before diagnosing a phone-only bug, establish which folder each device opened (the bookmark's path) — the phone had the Mac library's parent open; a fixture that assumes the same root hides it.

## 2026-10-18: install from a pinned build, never the shared build folder
- What happened: the Mac install command copied `apple/build/Build/Products/Debug/EC Pad.app`, which a later gate (a merge I then aborted, with a typing regression) had overwritten, so Eddie installed a withdrawn "84" instead of build 83.
- Rule: build every release from a detached worktree at the release commit (`/Users/eddie/Code/.worktrees/ec-pad-release`), check `CFBundleVersion` and the commit before handing over the command, and point the command at that worktree's product. Gates and merges may reuse the main build folder freely.
- 2026-10-18 · "this is very messy" (build 85 Home): rows crammed time · preview · folder into one truncated line, previews opened with dates/labels/paths, Recent ran back ten months ungrouped, headers sat on a different inset than the tiles and cards. Rule: a note list shows title, two preview lines and a footer; previews skip boilerplate (pure, tested per case); date-sorted lists carry Apple Notes date headers; every header, chip row, tile and card shares one gutter with no full-bleed dividers; snapshot lists with realistic fixtures (bylines, stamps, labels, checklists, screenshots), not clean lorem notes.

## 2026-10-18 — iPad crashed at launch with a Debug build (main-thread stack overflow)
- Pattern: iOS main threads get ~1 MB of stack. Unoptimized Debug SwiftUI bodies built from big inline `some View`
  properties (SidebarView) put huge frames on one call chain; the iPad's split view draws the sidebar at launch and
  overflowed after 134 frames. Mac (8 MB) and iPhone (drawer not drawn) never showed it.
- Rule: build device installs (iPhone/iPad) with `-configuration Release`. Keep view bodies shallow: a section is its own
  `View` struct, not a computed property. Pull crash logs with
  `xcrun devicectl device copy from --device <UDID> --domain-type systemCrashLogs --source / --destination <dir>`
  and check `vmRegionInfo` for "STACK GUARD".

## 2026-10-18 — a 1.3 GB build folder got committed during a merge
- Pattern: resolving a merge in the main checkout with `git add -A apple …` staged the untracked `apple/build-merge/`
  (6,665 build files) into 184dddf. Only `build/` and `build-fable/` were ignored.
- Rule: stage merge resolutions by explicit path (`git add <the conflicted files>`), never `-A` on a directory that holds
  build output; `apple/.gitignore` now ignores `build-*/`. Before any push, purge 184dddf's `apple/build-merge` blobs
  from history (`git filter-repo --path apple/build-merge --invert-paths`) — never pushed so far.

## 2026-10-18 — phone UI tests drifted unnoticed for several builds
- Pattern: the release gate ran only the macOS unit suite. Three ECPadPhoneUITests broke as the iPhone UI changed
  (removed rows, renamed labels) and nobody saw it until a Simulator walk. Two more failures were order-dependent: the
  drawer remembers its Projects | Folders space (`ecpad.sidebar.space`) across runs because the fixture only syncs
  Application Support.
- Rule: any change touching iOS views runs the whole ECPadPhoneUITests scheme on the fixture clone before merge
  (`-collect-test-diagnostics never`, or a failure hangs in `simctl diagnose`). UI tests set the state they depend on
  (tap "Projects" before looking for a project) and scope negative checks to a container identifier
  (e.g. "library-drawer") so a same-labelled button elsewhere can't satisfy or break them.

## 2026-10-19 — device-side state outlived the iCloud move ("Note sync stopped: LibraryError, code 0")
- Pattern: after "Move Library to iCloud…" the library is shared with the iPhone and iPad, but note connections
  (and pins, journal designation, ledgers…) stay device-side in Application Support, copied to the new key once.
  A connected note trashed on another device left the Mac's record naming a missing path; the sync's destination
  read threw `LibraryError.notFound` (bridged NSError code 0: Swift numbers payload cases first) every 15 minutes
  for 11 hours, and the log said only "LibraryError, code 0". Project meeting links failed the same way, silently
  (`try?` everywhere, no log, retried forever).
- Rule: any device-side record that names a library path must survive the file changing on another device:
  check the path before use and reconcile (follow a unique move, pause a trashed/missing one) once the disk and
  the last scan agree; never throw on it every cycle. Log errors by type and case name
  (`GranolaController.errorKind`), never `code`, and never swallow a lookup failure without a counted log line
  and a retry limit the UI can show.
- Same session · a serial queue that captures its work item before waiting runs it stale: two requests for one
  meeting wrote `… 2.md` 1.25 s apart. Rule: re-read shared state after acquiring the turn, and make an import
  idempotent by source id per library (device ledgers can't see each other: `.ecpad/meetings.json`).

## Codex sandbox writes only inside the main checkout (2026-10-20)
- `codex exec --sandbox workspace-write` can write under the repo's `apple/` (the invoking cwd), `/tmp` and `$TMPDIR` only. A `git worktree add` succeeds but every write into the worktree fails with "Operation not permitted".
- Rule: Codex may only write under the directory it is STARTED in. A worktree is fine (Eddie prefers it, 2026-10-20) as long as the relay `cd`s into the worktree before `codex exec`; starting in the main checkout and pointing the brief at a worktree fails. Keep whichever checkout it uses free of other edits; run gates and commit from here.

## Swapping the Mac app can evict the iCloud library (2026-10-20)
- After the build-94 install, 720/892 library files were dataless and downloads failed (FP -5009, BRCloudDocs 140). `killall bird` + `brctl download` recovered them. Probable cause: the install left `~/Applications/EC Pad.app` absent for seconds, so iCloud treated the app as uninstalled.
- Rule: stage the new bundle beside the old one and swap with two consecutive `mv`s (template in memory: ec-pad-install-procedure). After every install, run the dataless count once before calling the release done.
- Launch hang (build 95): `MarkupStore.load` read an evicted sidecar synchronously on the main thread inside `openLibrary`, so the app sat "Not Responding" until iCloud delivered the file. Diagnose with `sample "EC Pad" 1`, never Force Quit guesses. Unblock by renaming the package out of `.ecpad/markup` (it stays in iCloud and keeps downloading), relaunch, move it back when `ls -lO` shows no `dataless`. Fixed properly in build 96: launch-path reads skip dataless files and ledger/markup loads run off the main actor.

## `xcodebuild test` (macOS) quits the user's running EC Pad (2026-10-20)
- The unit tests are hosted in EC Pad.app with the same bundle id, so xcodebuild quits any running instance (clean exit 0, window state saved) before launching the host. Eddie saw it as "crashing when I drag a note into a project"; the timing matched a worker's `xcodebuild … test` launched 7 min earlier.
- Rule: never run the Mac test gate (gate-87.sh or any `xcodebuild test` on platform=macOS) while Eddie is using the app. Check `pgrep -x "EC Pad"` first; if it is running, ask, or wait. Workers: build only, never `test`. Fix for good: give the test host its own bundle id (xcodegen test configuration), tracked in tasks/todo.md.
- My own watchdog `pgrep -f "xcodebuild.*build-codex.* test"` matched the Codex worker's command line (its brief mentions both strings) and killed the workers themselves (their relays saw "exit 144 at session start"). Match the xcodebuild process by name (`pgrep -x xcodebuild` + args), never by a brief's text.
- Safe focused test runs while Eddie's app is open (verified 2026-10-20): `xcodebuild … -derivedDataPath build-tests PRODUCT_BUNDLE_IDENTIFIER=com.eddie.ecpad.tests CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO -only-testing:ECPadTests/<Class> test` launches an unsigned host with a different identity and leaves the live EC Pad running. Fine for pure layout/model tests; entitlement-dependent tests (Keychain, iCloud container) still need the signed run with the app closed. Regenerate the project first when the tree changed (`xcodegen generate`).

## 2026-10-22: a drag that "doesn't work" can be a main-thread stall, not a broken drop
- Build 101's project drop passed every hosted drag test, yet beachballed on the real library: each `project.md` write invalidated the note-card catalog, whose rebuild scanned every listed note's full text (per-call regex per person, Unicode `contains("![")`) inside the list's body. macOS cancels a drag while the main thread is stuck.
- Rule: before calling a drag/drop fix done, measure the list rebuild that the drop triggers at realistic size (hundreds of notes, ~20 KB each, transcripts) in the Debug build, and keep a timing test (`NoteCardCatalogPerformanceTests`).
- Rule: anything a view body calls must be memoized by a cheap stamp (mtime, size), never re-scan note text or stat files; compile regexes once.
- Diagnose with the CPU-spike sampler (`sample` when EC Pad > 60% CPU) and read the main thread's hot frames before guessing.

## 2026-10-25: a SwiftUI drop delegate may only ask `hasItemsConforming` before the drop
- Every note drag onto a project died the instant it started on macOS 27: `DropInfo.itemProviders(for:)` in `dropUpdated` made SwiftUI start receiving the drag's file promises, AppKit raised "receivePromisedFilesAtDestination… can only be called during -performDragOperation:" and cancelled the drag. The system log redacts the reason; the Debug exception tracer (`ExceptionTrace`, category `exceptions`) showed it in one try.
- Rule: in `validateDrop` / `dropEntered` / `dropUpdated` / `dropExited`, never call `itemProviders(for:)`; use `hasItemsConforming(to:)` and the model's `draggedNote`. `DropInfoRulesTests` enforces it on the source.
- Rule: hosted `NSDraggingInfo` tests (`DragLayoutStormTests`, `ProjectDragTests`) do not exercise SwiftUI's `DropInfo`; when a drag "crashes" or "freezes" with the app idle, read `log show … category == "DragAndDrop"` first, and with 0% CPU stop looking for a stall.

## 2026-10-25: look before `cat >` creates a file
- `cat > ECPad/Model/JournalTitles.swift` silently replaced an existing file of that name (prose extraction for margin notes); the build broke two steps later with "cannot find 'JournalTitles'". `git checkout --` restored it.
- Rule: before creating a file, `ls` the path (or `test -e`), and grep the type name for clashes; new helpers get a name no existing type uses.

## 2026-10-25: "do it for me" means the app does it at launch, not me at the keyboard
- The HARD SAFETY RULES forbid driving the desktop, so a one-click migration still waits for Eddie. When he says "I want you to do it", make the app run the step itself once per library open after the first scan (idempotent, logged with counts, skipped while notes are still downloading), and keep the button for later.
- Before moving text between notes, find the authoritative copy (here the collection note's section) and bound removals by it, so a writer's lines under an imported heading survive.

## 2026-10-26: worktree build output fills the disk; a heredoc ends an `&&` chain
- Six worktrees × `build-tests` (2 GB each) plus old `apple/build` folders took free space from 56 GB to 921 MB in one evening; a snapshot test then failed with "can't save the file" (NSCocoaErrorDomain 640) and iCloud eviction was one step away. After merging a branch, delete its worktree's `apple/build-tests` and `apple/build`; keep only the release worktree's `build`.
- In a shell chain, the lines after a `<<'EOF' … EOF` heredoc are new statements, not part of the `&&` chain: a commit/merge/bump sequence written that way runs even when the tests before it failed. Write the message to a file first, then chain.

## 2026-10-31: "typing is slow" on the phone was the pause, not the keystroke
- Per-keystroke editor cost was ~1 ms; the stall came at each 0.6 s pause: autosave hashed every note (Library AI) and read
  every note's history index on the main thread, and our own `.ecpad/history/` writes triggered a full rescan. None of it
  showed in typing benchmarks that never pause. Rule: time a typing run WITH pauses on a realistic library (hundreds of
  notes, history present) and log `flushSave`'s parts; anything a save or snapshot change runs must be O(changed note).
- Test iPhone typing with the software keyboard's own keys (XCUITest `app.keyboards.keys[...]`), not only `typeText`:
  inline predictions are marked text inside the storage, and autocorrect/double-space replace text without moving the
  selection. `ECPadPhoneTests` drives a real UITextView the same way (`PhoneEditorHarness`).

## 2026-11-01: release tests must yield and own their offscreen geometry
- In async main-actor tests, polling an async result with `RunLoop.run` can prevent the task being awaited from running. Conditional waits must suspend with `Task.sleep`; keep run-loop spins only for synchronous offscreen rendering.
- Offscreen margin geometry tests must set the scroll view's scroller style explicitly. The Mac's Show scroll bars preference can otherwise consume 17 pt of viewport width and change the expected column and margin layout.

## 2026-11-02 — the build-121 install evicted the iCloud library again (859 of 1583 files dataless)
- What happened: the same stage-beside / double-`mv` script had installed 119 and 120 cleanly minutes earlier. The 121 run was killed (exit 137) after the app was open, and the Home list came up "Downloading 1031 from iCloud…" with "Couldn't Update Therapy Project: the shared library setting is still downloading". Recovery took under two minutes: `killall bird`, then `brctl download <file>` for every `ls -lO … dataless` file, recount until 0.
- Rule: the double-mv swap is not a guarantee. After every install, count dataless files at once and run the recovery before reporting; keep the previous bundle (move it to `~/Applications/EC Pad Backups.noindex/`, never `rm -rf` it) so a bundle with the container's id always exists on disk; never let the install script be killed mid-way (run it in the foreground with a long timeout, nothing heavy after `open`).
- The app's own guard held: a dataless `project.md`/shared setting produced one dialog, not a hang or a bad write (build 96's launch-path rule).

## 2026-11-03 — the build-122 install evicted the library a third time (779 of 1594), script uninterrupted
- What happened: the stage-beside / double-`mv` script ran clean (exit 0, old bundle kept in Backups.noindex) and iCloud still evicted 779 files within the 10 s before the count. So the 2026-10-20 "gap of seconds" and the 2026-11-02 "killed mid-way" explanations were both wrong: the trigger is the registered bundle at `~/Applications/EC Pad.app` becoming a different directory (new inode), however briefly the path is empty. 119/120 not evicting was luck, not the method.
- Recovery (same as before, ~4 min for 779): `killall bird`, `brctl download` each dataless file (recurse with `find`, not top-level `ls`), watch the count to 0 with a Monitor until-loop.
- Rule: install in place so the bundle directory survives: `rsync -a -X --delete staged/ "~/Applications/EC Pad.app/"` after quitting, then `codesign --verify --deep --strict`, then `open` (scratchpad template `install-inplace.sh <build>`; untested until the next install, verify with the dataless count). Count dataless with `find … | xargs ls -lO | grep -c dataless`, never the top-level `ls -lO` (that showed 2 while 170 were evicted).

## 2026-11-10 — the "install evicts the iCloud library" mystery was a full disk
- Before the 124 and 125 Mac installs the library was already 1588 / 1428 of 1600 files dataless with the app untouched for hours. `df -h /System/Volumes/Data` showed 3.2 GB free of 926 GB with Optimize Mac Storage on: iCloud evicts the container whenever space runs out, and installs (builds, simulator runtimes, DerivedData) are simply when the disk fills. The gap / killed-script / new-inode explanations of 2026-10-20, 11-02 and 11-03 were coincidences.
- Rule: check free space before any build or install (`df -h /System/Volumes/Data`); under ~20 GB free, clean first (worktree build folders, `apple/build.noindex` caches, `simctl erase` of test simulators) and tell Eddie. After an install, recover with per-file `brctl download`, and report free space with the dataless count.

## 2026-11-11 — WKWebView reader traps (EPUB reader)
- A CSS transition never advances in a hidden, occluded or throttled page, so geometry read during or after it (getClientRects, caretRangeFromPoint) still reflects the old frame. Anything that measures must not depend on an animation finishing: book page turns are instant.
- WebKit's own gesture recognizers win a finger's tap/swipe on a WKWebView on iOS; a `UITapGestureRecognizer` beside them (even "simultaneous") never fired. Watch touches with a recognizer that never recognizes (`BookTurnWatcher`) and decide on lift.
- XCUITest: an element-relative `coordinate(...).tap()` on the representable hosting the web view was never delivered; the same point from `app.coordinate(withNormalizedOffset: .zero).withOffset(...)` was. A drag from the element worked. Wait on an explicit ready state (an accessibility value), never on a label that also shows while loading.
- `callAsyncJavaScript` can hang on a cold content process (seen on the iPhone Duo Simulator): give every call a timeout and reload on `webViewWebContentProcessDidTerminate`.
- Ids derived only from content (anchor + quote) collide with "removed ids never come back" ledgers: the same passage re-marked stayed removed. Include the creation time in such ids.

## 2026-11-12 — Highlights folder: provenance is not privacy; names are not identity
- "Claude wrote this" (tags, Mark as Mine) and "keep out of Claude's reading" were one predicate (`isClaudeWritten`). A second kind of excluded note (highlights: other people's words) needed both apart: `isClaudeWritten` for the UI, `isExcludedFromAI` / `aiExcludedPaths` at every AI consumer. Rule: when adding a class of notes to an AI exclusion, audit every `isClaudeWritten` / `claudeWrittenPaths` use and sort it into UI or AI first; UI copy that assumes "Claude wrote it" (the Claude tab's Mark as Mine) must branch.
- `NoteConnections.relocation` finds a moved note by file name alone. Before writing into what it finds, check something only our file has (here the exact first-line heading); a same-named note elsewhere may be the owner's.
- A coordinated write of a picture beside a note whose folder did not exist yet failed, and XCTest printed it as `CancellationError()`. When a library write "cancels", look for a missing parent folder; make the folder before anything is written beside a new note.
- Compare text the owner may edit by its UTF-8 bytes (`Data(s.utf8)`), never `String ==`: Swift treats NFC and NFD forms as equal, so an edited block would read as untouched and be deleted.
- Two workers ran `ECPadPhoneUITests` on the same Simulator (9E7FB995) at once, from different worktrees: each install of `com.eddie.ecpad` killed the other's host and runner, and six tests "crashed with signal kill" with no assertion. Rule: before a Simulator gate, `pgrep -fl "xcodebuild.*<simulator id>"`; if another run holds it, wait for it to finish (never kill it), then run.

## 2026-11-12 — "way too confusing": the Claude pane was organised by mechanism, not by the job
- Eddie on the five-tab pane (Polish · Draft · Analysis · Live · Margin Notes): "I like the spirit of this but i think it is way too confusing", then "think from first principles how to make this more simple and effective. the goal is to be able to use ai to enhance my thinking". A menu with descriptions was my first answer and only explained the same five choices better; he approved one screen with no modes instead.
- Rule: organise an AI surface by what the writer is doing (think, then write it up), never by how the AI does it; if a surface needs tabs or a menu to choose a mechanism, merge the mechanisms. What makes him think (questions he answers in his own words, his own earlier notes, pushback) comes before what writes for him, and his answers land in his note.
- Rule: say a thing once (no title + subtitle + sentence + radio naming the same material); no empty editor or panel before there is content; a primary button's label must be readable when disabled; snapshot the first screen a person sees.
- He likes the see-through glass of the sidebar and project column ("re transparent, i like this"); side panes should use it.
- When the request turns into a rethink, stop the worker building the old answer at once and keep only the pieces that survive any design.

## 2026-11-12 — a fix for one path of a shared failure left the other paths failing (Granola 400s)
- The 2026-11-03 fix kept ids Granola can't serve away from Get Note in the folder sync only. The meeting backfill, Try Again and the picker reach the same request with ledger ids, so the Mac kept logging five `HTTP 400 on notes/uuid(36)` per pass (140 in four hours on 11-12, builds 130 to 135), and the failure, remembered nowhere, held the backfill's five places so the meetings behind them never came in.
- Rule: when a fix guards one caller against a request that always fails, grep every caller of that request (`client.note(`, `MeetingNoteSource`, …) and either guard it at the shared seam just before the request or say in the review why each other caller is safe. A pass that picks "the first N pending" must skip what can never succeed and remember what failed, or one dead item starves the rest.

## 2026-11-12 — a new way in must cover every way that thing already comes in
- The Google Docs import (build 135) was given File › Import from Link… and sidebar drops on the Mac while the brief said "a drop on a project keeps today's behaviour". Eddie works in projects: his first try was Add Link… in a project, and he got a link card showing Google's "JavaScript isn't enabled" page, twice.
- Rule: before scoping a new way to bring something in, list every place that kind of thing can already be added (a project's +, the project box, drops on rows, lists and drop zones, paste, share) and decide each one on purpose from how the owner works, not from keeping the diff small. A place left out must still behave honestly (a Google link never shows Google's boilerplate as its page).

## 2026-11-12 — hosted Duo snapshots put the toolbar where the outer display's edge is
- The Open Beside snapshots at 669 × 951 and 951 × 669 showed the system's vertical toolbar over the right note, at x ≈ 399 pt in both sizes. It is a host artifact: the Duo Simulator's scene is the outer display (466 pt wide) and a hosted test only resizes its own `UIWindow`, while the bar follows the scene's right edge (466 − 84 + margin). On the unfolded device it sits in the 84 pt right safe area. Rule: in a hosted Duo snapshot, judge the app's own layout and ignore the system bar's x; to check a control's real place, print frames (`_UIButtonBarButton` views) and compare against the scene, not the window.
- A wait loop `until ! pgrep -f "xcodebuild.*<sim id>"` waits forever when its own command line contains that text (the loop runs the xcodebuild after it). Put the wait in a script whose arguments do not repeat the pattern, and exclude your own runs by a unique string (the derived-data folder) when you list the others.

## 2026-11-12 — "changed elsewhere?" must be judged against what this reader saw, not a shared snapshot
- The save kept a version written elsewhere only if the file's date differed from the library scan's. The watcher rescans ~250 ms after an outside write, before the 600 ms autosave, so the scan had already taken the new date and the save saw nothing: outside writes landing 0–300 ms after the last keystroke were lost every time in a real-timing run (6/18 kept on the base, 18/18 after).
- Rule: a check "did someone else change X since I last looked?" must compare against a stamp only the looker updates (its own last read/write: text and date together), never state another path refreshes (scan snapshot, cache, ledger). A test for it must put the refresher between the change and the check, not only check-after-change.

## 2026-11-13 — a date read from a file name is a day, not a time
- Eddie's 7:29 PM voice memo into the Journal "disappeared": it was in `Inbox/2026-11-12.md`, but `NoteDates.date(for:)` sorted a day-named note at the day's midnight, so today's entry ranked below every note touched since and fell off Home's 20 cards (about 45 had been). The cards were right (they show the day), only the order was wrong, so no snapshot showed it.
- Rule: a date parsed from a file name (or any other day-only source) is a day; anything that orders by it needs a time within that day (the file's edit time, held inside the day), never the day's start. Test an ordering with a realistic day: many notes edited today plus the dated one edited late, and a cap that would cut it.

## 2026-11-13 — an automatic behaviour gets a rule he could predict
- Eddie, on a two-clause rule for which project a new journal day joins (lists the legacy note, or at least half the days): "i dont want to have convulated rules". Agreed instead: a new journal day is listed in whichever project lists the previous day.
- Rule: an automatic behaviour must be explainable in one sentence he could predict himself; if it needs a threshold or an "or", pick the single plainest case and drop the rest. And when one note becomes many (the journal split into days), whatever listed the one must keep receiving the new ones.

## 2026-11-17 — a hand-off to another app is not verified until it runs from a sandboxed build
- Open in Claude Code shipped twice (157, 158) with green tests and failed on the first real click: macOS quarantines every file a sandboxed app writes (flag `0086`), the sandbox denies `removexattr` of `com.apple.quarantine`, and Gatekeeper calls the script "damaged". The unit-test host is unsigned, so it is not sandboxed and none of this happens there.
- Rule: anything that crosses the sandbox boundary (running or opening a file the app wrote, opening another app, a URL scheme, reading outside the container) must be proven from a binary signed with `com.apple.security.app-sandbox` before it is called done; a 20-line Swift probe signed ad hoc with that entitlement is enough. A "Not verified yet: Eddie clicking X" line is a warning that this step was skipped. Never plan around executing a file the app itself wrote.
- The one exception: a script that ships inside the signed app bundle is not quarantined, so the app can have another app run that (Open in Claude Code hands its bundled `Open in Claude Code.command` to Knife Terminal).
- 2026-11-28 update: macOS App Data Protection (`kTCCServiceSystemPolicyAppDataDetailed`) blocks other apps (including Knife Terminal) from reading files inside `~/Library/Containers/<bundle id>/Data/`, and silencing stderr (`2>/dev/null`) hid `Operation not permitted` behind "no project to open". Rule: never hand data to another app through a file inside our sandbox container; use a private named `NSPasteboard` (`<bundle id>.claude-code`, never `NSPasteboard.general`), and prove the cross-process read from an unsandboxed process without Full Disk Access.

## 2026-11-17 — he named two decks; I built a tool and handed him the steps
- Eddie: “i want to be able to quickly add this … and this … to my ec pad”, then, after I shipped a Chrome extension with a Load unpacked step and “try one click on each”: “do it for me”. Both decks could have gone in during the first turn: his signed-in Chrome exports each as a PDF and `open -b com.eddie.ecpad <pdf>` raises EC Pad's own “which project” sheet.
- Rule: when he names the things he wants somewhere, put those things there in the same turn, then build the faster way for next time. A step only he can do (Chrome's Load unpacked) is stated once with the reason, never left as the thing standing between him and what he asked for.

## 2026-11-17 — a fix installed from a side branch is undone by the next session's install
- Several sessions ship from `main` on the same day, each bumping the build and installing on the Mac and the Duo. A build made from a side branch (even with a higher-looking number) is overwritten by the next install from main, and its number can be reused there. Rule: merge to `main` first, read `CURRENT_PROJECT_VERSION` on main and `git log --all --grep="bump build to"` right before bumping, build from that exact main commit, and check what each device reports before and after.

## 2026-11-18 — "share a project with another user" meant work on it together; I built send-a-copy
- Eddie: “build a feature that allows me to share a project with another use of ec pad”. I picked a one-way copy (a file over AirDrop, no sync) as the default, stated it, and shipped it as build 167. His reply: “when i share a project, that means i want it to be collaborative to soembody else that has the ec pad app”.
- Rule: act-first does not cover a word whose two readings are different architectures (share = send a copy or work on it together; likewise sync, publish, invite). Ask that one question before dispatching a worker. In a notes app, “share with another user” means working together unless he says copy. (My reading of why it went wrong: I chose the meaning I could build and test alone in one session; that is not a reason to choose it.)

## 2026-11-18 — saved is not shown: the same report came back a day later
- Eddie, 11-17: “on my duo i dont see the markups saving on a pdf”. Answered with autosave. Eddie, 11-18: “i just annotated a pdf olto price and when i saved it it disappeared”. The ink was on disk both times; the PDF he went back to (the project's viewer) showed the file without it, and only a filled pen glyph said otherwise.
- Rule: when he says something is not saving, first look at the screen he lands on after saving and ask whether it shows what he made. Work that is stored but not shown where he looks is lost to him. A fix for a “not saving” report is verified by a snapshot of that landing screen, not by the file on disk.

## 2026-11-19 — "default to a new page" meant Home, not a new note
- Eddie, 11-18: “when I open the app for the first time, it should just default to a new page”. I built a blank new note at every cold launch (build 170) and told him my reading without asking. Eddie, 11-19: “the main screen upon opening should be the home screen”. What he wanted was a fresh start on Home when he opens the app, also after it sat in the background, not a note.
- Rule: a request about what the app shows “when I open it” has two axes, which screen and which kind of opening (cold launch or coming back from the background); on the iPhone he almost never cold launches. Ask both before building, in one question each with the options spelled out. Stating my reading in a status message is not asking: he reads those after the work is done.

## 2026-11-19 — a touch gate decided in hitTest blocked the Pencil after its first stroke
- Eddie: “pad markup doesnt work after the first item on a pdf”. `PaperPageHost.hitTest` let a touch through, once the page was Pencil-only, only if `event.allTouches` held a Pencil touch. UIKit hit-tests before it lists the touch on the event (empty there with real touches), so after the first Pencil stroke nothing reached the page. Every in-process test passed: they called the handlers directly or built the event by hand. A real-touch XCUITest in the Simulator, with one log line in `hitTest`, showed it in minutes.
- Rule: never decide by touch type in `hitTest`. Decide where the touch arrives (`touchesBegan`, a recognizer's `allowedTouchTypes` or its delegate's `shouldReceive`). For any input gate (Pencil only, palm, finger scrolls), prove it with real touches in the Simulator before calling it done, not only with handlers called directly. The same pattern is still in `HandwritingCanvasView` and the book page's Pencil layer.
