# EC Pad design review: iPhone, the Duo and iPad (build 153, 2026-11-14)

Read-only review. Evidence: the renders in `apple/build/snapshots/`, the view and theme code, and `tasks/design-research-2026-11-14.md` (rule numbers below are its section A).

**Read this caveat first: most "phone" and "iPad" renders are not drawn by iOS.** `phone-home-*`, `phone-drawer-*`, `phone-list-cards-*`, `home-cards-*`, `project-page-iphone-*`, `voice-*-phone-*`, `markup-*-iphone-*` and `selection-bar-*` come from `NSHostingView` on macOS (`ECPadTests/PhoneNavigationSnapshotTests.swift:114`, with `phoneLayout` set). They are 2× images of a 402 pt or 393 pt frame, so every `#if os(iOS)` branch is missing from them. The 44 pt iPhone drawer rows draw at the Mac's 30 pt, the iOS date headers draw at 13 pt instead of 11.5 pt, and Dynamic Type does nothing. `ipad-note-toolbar-*` is a hand-drawn `HStack` fixture (`ECPadTests/EditButtonTests.swift:47`), not the app's toolbar. Only the 3× Duo renders (`open-beside-duo-*`, `annotate-duo-*`, `book-reader-*`, `overlay-duo-*`) and `phone-handwriting-*` / `phone-highlight-tables` come from UIKit. Where a measurement below comes from a Mac-hosted render, I say so and give the iOS value from the code.

## A. First impression

- **iPhone.** The structure is calm and right: capture tiles, then day-grouped cards, a ChatGPT-style drawer, a 64 pt mic. It reads like a Mac app shrunk to a phone, though. The chrome type is the Mac's (13 pt drawer rows, 11.5 pt previews, dates and headers), and the note bar has four unlabeled glyphs.
- **iPhone (cards).** The cards are clean and consistent in gutter and rhythm. Their small parts (10.5 pt tag chips, 17 pt-tall filter chips) are below the platform's floors.
- **Duo unfolded.** It reads as a proper regular-width layout: equal columns, the Open Beside divider on the fold, Swap and Close at the outer edge. The bar is a row of six glyphs, and the same "square and pencil" glyph appears twice, once for New Note and once for Edit.
- **Duo outer display.** It behaves like a normal compact phone. The one place it breaks is the PDF annotator's bar, where four text buttons squeeze the title to "Re…".
- **iPad.** Columns and margins are sensible. The note toolbar the owner called "confusing as hell" is very probably still icon-only on the device. The render that shows "Edit" and "Claude" with labels is a mock-up, and the real code path (the same one the Duo draws) shows bare glyphs.

## B. Findings (ranked)

### 1. The iPad and unfolded-Duo note toolbar is icon-only on the device, and New Note and Edit share one glyph
- **Kind:** CONSISTENCY / PLATFORM-FIT
- **Evidence:**
  - `open-beside-duo-portrait-light.png` and `open-beside-duo-landscape-light.png` are real UIKit renders of the regular-width split.
  - The leading group is sidebar plus `square.and.pencil` (New Note). The trailing group is `square.and.pencil` (Edit), `pencil.tip.crop.circle` (Mark Up), `sparkles` (Claude) and `ellipsis.circle`. There is no text on any of them.
  - The code puts `Label`s there (`Views/ContentView.swift:280-283`, `Views/EditToolbarButton.swift:34-38`, `Views/NoteInspector.swift:307-311`), and iOS 26/27 bars draw a `Label` as its icon unless told otherwise.
  - `ipad-note-toolbar-light.png` shows "Edit · Claude · ⋯" only because `IPadEditToolbarSnapshotFixture` draws that row by hand. It also leaves out Mark Up, which the real bar has.
  - Edit uses the same symbol as New Note (`EditButtonPresentation`, `EditToolbarButton.swift:9`; `ComposeButton`, `ContentView.swift:473`).
- **Rules:**
  - The owner's preference for labeled buttons over mystery icons.
  - Rule 83 `EXPERT`: label a sparkles glyph.
  - Rule 29 `APPLE`/`HARD` is already met: each item has a title and a symbol, so the Duo's vertical bar still works.
- **Change:**
  - In the regular-width split only (not `phoneLayout`), add `.labelStyle(.titleAndIcon)` to Edit, Mark Up and Claude.
  - Change the Edit symbol from `square.and.pencil` to `pencil` (Done stays `checkmark`).
  - Width check for the Duo's 669 pt inner portrait with the sidebar hidden: the leading pair is about 110 pt and the trailing group (Edit ~70, Mark Up ~100, Claude ~90, ⋯ ~44) is about 300 pt. That fits.
  - Replace the `EditButtonTests` fixture render with a UIKit-hosted render of `IPadDetailColumn`'s real toolbar (see finding 3).
- **Size:** S.
- **Could break:** `ipad-note-toolbar-*` and `open-beside-duo-*` baselines; `EditButtonTests.testToolbarPresentation…` asserts the symbol `square.and.pencil` (update it). Check on a real iPad that the labels show and nothing goes to overflow at 1024 pt with the sidebar shown.
- **Verdict:** CLEAR FIX (it restores what the owner already asked for; the glyph clash is objective).

### 2. The iPhone note bar: Mark Up is offered twice, and Edit reuses New Note's glyph
- **Kind:** CONSISTENCY / WORDING
- **Evidence:**
  - The phone note bar is Back plus four glyphs: Edit, Mark Up, Claude, ⋯ (`Views/PhoneShell.swift:143-148`, all icon-only through `phoneLayout`).
  - The ⋯ menu also offers **Share ▸ Mark Up with Pencil** (`Views/NoteSettings.swift:335`, `.iOS` descriptor). That is the same action under a different name, filed under "Share" although it shares nothing.
  - On the phone, the list screen's New Note button is `square.and.pencil` (`PhoneShell.swift:184`), and one tap later the note screen's Edit is the same glyph.
  - No render shows the phone's note bar. Check it on the iPhone 17 Pro.
- **Rule:** the owner's "no duplicate surfaces"; rule 36 `APPLE` (keep commands short and in one place) by analogy.
- **Change:**
  - Delete the iOS `NoteMenuDescriptor(action: .markup, title: "Mark Up with Pencil", platform: .iOS)` line. Mark Up stays in the bar on the iPhone, the Duo and iPad.
  - Change the Edit glyph as in finding 1.
  - Whether the phone bar should carry words is decision D1.
- **Size:** S.
- **Could break:** the `NoteMenuPolicy` tests that count iOS share items; any UI test that taps "Mark Up with Pencil".
- **Verdict:** CLEAR FIX.

### 3. The phone and iPad renders do not show the phone or the iPad, so the large-text render proves nothing about large text
- **Kind:** ACCESSIBILITY / STATE
- **Evidence:**
  - `phone-home-ax-light.png` is drawn on macOS with `.dynamicTypeSize(.accessibility3)` (`PhoneNavigationSnapshotTests.swift:170-172`). The tiles restack (the `isAccessibilitySize` branch, `PhoneHomeView.swift:76`), but every glyph is the same size as in `phone-home-light.png` ("Launch notes 0" is 17 pt in both). `Font.custom(_:size:relativeTo:)` does not scale on macOS.
  - `phone-drawer-light.png` shows 30 pt rows. That is `drawerRowHeight`, the Mac value; the iPhone gets `drawerRowHeightTouch` = 44 (`Theme.swift:215-217, 620-626`).
  - The date headers render at 13 pt, but the iPhone uses 11.5 pt (`NoteCard.swift:146-152`).
  - So nobody has seen Home, the drawer or a note list at AX sizes, and the baselines cannot catch an iOS-only regression.
- **Rule:** rule 43 `APPLE`/`STD` (Dynamic Type through AX5, nothing important truncates, side-by-side restacks); lessons 2026-11-12 ("snapshot the first screen a person sees").
- **Change:**
  - Move `phone-home-*`, `phone-drawer-*`, `phone-list-cards-*`, `project-page-iphone-*` and `ipad-note-toolbar-*` to a UIKit host in `ECPadPhoneTests`, the same way `PhoneAnnotateTests` already renders `annotate-duo-*` in a `UIWindow`.
  - Add AX3 renders of the drawer and a card list, not only Home.
  - Things to look at once they exist:
    - Cards at AX3: the title has a two-line limit, and the footer's date and chips fall back to a `VStack` through `ViewThatFits`, which should hold.
    - Drawer rows: `rowFrame(height:)` is a fixed `frame(height:)` for non-subtitle rows (`SidebarRows.swift:362-366`), so AX text will clip inside a 44 pt row. Switch it to `minHeight` on iOS.
    - The 26 pt footer: `@ScaledMetric` scales it, which is good.
- **Size:** M.
- **Could break:** the snapshot file names stay the same and the images change (that is the point). It adds Simulator time to the gate.
- **Verdict:** CLEAR FIX.

### 4. iPhone chrome uses the Mac's type sizes
- **Kind:** TYPE / PLATFORM-FIT
- **Evidence:**
  - `theme.ui(_:)` scales with Dynamic Type (good, `Theme.swift:630-633`), but the base sizes are the Mac's: `uiSize` 13, `uiSizeSm` 11.5, `uiSizeTitle` 13.5 (`Theme.swift:111-114`). On the iPhone at the default text size this means:
    - drawer rows are 13 pt text in 44 pt rows (`SidebarRows.swift:18, 74`);
    - card previews and dates are 11.5 pt (`NoteCard.swift:70, 108`);
    - Home's date line is 11.5 pt (`PhoneHomeView.swift:29`);
    - the New Note and Record tiles are 13.5 pt (`PhoneHomeView.swift:197`);
    - "See All Notes" is 13 pt (`:52`);
    - day headers are 11.5 pt (`NoteCard.swift:148`).
  - Only card titles (17 pt bold) are phone-sized. A 17 pt title over an 11.5 pt preview is a larger jump than iOS's own lists, where 17 pt is over 15 pt.
  - In `home-cards-iphone-light.png` the previews read as captions.
- **Rule:** rule 41 `APPLE` (iOS body 17 pt; Subhead 15; Footnote 13).
- **Change:** iOS-only values, the way `tableColumnMaxFraction` is already split by `#if os(macOS)` (`Theme.swift:173-177`). Proposed:
  - `uiSize` 13 → 17 (drawer rows, See All Notes);
  - `uiSizeSm` 11.5 → 15 (card preview, Home date, day headers);
  - a new `phoneMetaSize` 13 for the card date;
  - `uiSizeTitle` 13.5 → 17 semibold (tiles).
  - The Mac is untouched.
- **Size:** L. It touches every iOS screen through two tokens, so walk the Claude sheet, Settings and the voice screen after it.
- **Could break:** no Mac baselines. iOS renders change only once finding 3 lands. Watch truncation on the 466 pt outer display.
- **Verdict:** TASTE (density against convention; see D2).

### 5. Text below the 11 pt floor on iOS
- **Kind:** TYPE / ACCESSIBILITY
- **Evidence:**
  - Card tag chips use `chipSize` 10.5 (`Theme.swift:318`, `ProjectChipViews.swift:19`). The "Work" and "Raw thoughts" chips in `home-cards-iphone-light.png` are about 12 pt tall.
  - The drawer's version line "EC Pad 1.0 (152)" uses `uiSizeXs` 10 (`Theme.swift:113`, `SidebarView.swift:497, 517`).
  - Contrast is fine: the chip text is about 4.8:1 in light and 5.8:1 in dark. Only the size fails.
- **Rule:** rule 41 `APPLE` (nothing below 11 pt on iOS).
- **Change:** on iOS, `chipSize` 10.5 → 12 and `uiSizeXs` 10 → 12. Keep the Mac's values (its floor is 10).
- **Size:** S.
- **Could break:** iOS card heights grow about 2 pt.
- **Verdict:** CLEAR FIX.

### 6. Tap targets under 44 pt on iOS
- **Kind:** ACCESSIBILITY
- **Evidence:**
  - **(a) Tag filter chips.** "All 8 · Raw thoughts 3 · Memo 1" in `phone-list-cards-light.png` are 17 pt tall with 4 pt gaps. `MutedChip` pads 2 pt vertically and nothing widens the hit area (`ProjectChipViews.swift:19-22, 203-218`). The same chips are on a project's Items (`phone-project-tags-light.png`).
  - **(b) Mark Up review buttons.** "Edit" and "Reject" are bare `.plain` text buttons about 17 pt tall and 8 pt apart, next to a roughly 24 pt "Accept" (`markup-review-iphone-light.png`; `MarkupViews.swift:293-298`). The render is Mac-hosted; the code has no iOS sizing.
  - **(c) Selection/format bar.** It is 34 pt tall with 28 pt buttons on iOS too (`Theme.swift:219-223`; `selection-bar-light.png`, 390 × 50 at 2×). That is the absolute 28 pt floor, not 44.
- **Rule:** rule 54 `APPLE` (44 × 44, floor 28); rule 56 `STD`.
- **Change:**
  - (a) On iOS, the filter chip's vertical padding goes from `space1` (2) to `space3` (8), giving about 30 pt visible, plus `.contentShape(Rectangle().inset(by: -6))`. The row gap stays 4 pt, so the hit areas meet but do not overlap the chips' faces.
  - (b) On iOS, give all three review actions the same `.secondaryAction()` with `.controlSize(.large)` and `frame(minHeight: 44)`, spaced `space4`. Keep Accept visually first.
  - (c) On iOS, `selectionBarHeight` 34 → 44 and `selectionBarButtonWidth` 28 → 32, so the width is about 380 pt. That fits the 402 pt phone with 11 pt margins and the 466 pt outer display. Before changing it, check on the device whether the bar overlaps the system edit menu.
- **Size:** M (three files).
- **Could break:** `phone-list-cards-*`, `phone-project-tags-*`, `markup-review-iphone-*` and `selection-bar-*` baselines; `SelectionBarTests` frame math (it is width-driven); if the iOS frames are written into the shared tokens, the Mac's bar size changes too.
- **Verdict:** CLEAR FIX.

### 7. Two header styles in one note list
- **Kind:** CONSISTENCY / HIERARCHY
- **Evidence:**
  - On the iPhone, day headers ("Today", "Previous 7 Days") are 11.5 pt semibold and muted (`NoteCard.swift:146-160`).
  - "Written by Claude (N)" in the same list is 20 pt bold primary (`ListColumn.swift:474-475`, `phoneListSectionTitleSize`).
  - `Theme.swift:256-258` still describes "20 pt date headers", so the tokens and the code disagree.
  - No phone render shows the Claude section. Check a folder with Claude-written notes on the iPhone.
- **Rule:** judgement (one list, one header style); lessons 2026-10-18 (every header on one system).
- **Change:** `ClaudeNotesHeader` on the phone uses `NoteDateSectionHeader`'s font and colour, keeping its chevron. Then delete the unused `phoneListSectionTitleSize` and `homeRecentTitleSize` tokens and fix their comments.
- **Size:** S.
- **Could break:** none of the current baselines show it.
- **Verdict:** CLEAR FIX.

### 8. Tag chips sit in different places on the same card
- **Kind:** CONSISTENCY / SPACING
- **Evidence:**
  - Note cards on Home and in lists put the chips straight after the date ("1:32 PM  Work  Raw thoughts", `phone-home-light.png`, `home-cards-iphone-light.png`).
  - Project Items cards put the chip at the right edge ("2:32 PM ……… Raw thoughts", `project-page-iphone-light.png`).
  - Cause: `NoteCardFooter` has a `Spacer` meant to push the capsules right (`NoteCard.swift:93-97`, and the doc comment says "bottom-right"). But the note card's capsules are a `FlowLayout`, whose `sizeThatFits` returns the whole proposed width (`ProjectChipViews.swift:36`, `proposal.width ?? width`), so it fills the row and lays the chips out from the left. The project card's chip is a fixed-size `MutedChip`, so the `Spacer` works there.
- **Rule:** judgement (one component, one layout).
- **Change:** drop the `Spacer` in `NoteCardFooter` so both read as one metadata line, "date · chips". This keeps Home as it looks today. (The alternative is to make `FlowLayout` report its used width; see D3.)
- **Size:** S.
- **Could break:** project page baselines (`project-page-*`, `phone-project-items-*`, `project-artifacts-*`).
- **Verdict:** CLEAR FIX for consistency; TASTE for which side (D3).

### 9. The recording screen has a dead "Done" and an unlabeled Stop
- **Kind:** STATE / WORDING
- **Evidence:**
  - In `voice-live-phone-light.png` the top-right "Done" is grey while recording, because it is disabled (`VoiceRecordingScreen.swift:63-76`). Stop, the real way to finish, is the 76 pt button below.
  - Discard and Pause carry labels under them; the Stop button has none (`:110-121`).
- **Rule:** the owner's "hide, don't explain" and "labeled buttons"; rule 24 `APPLE` (one way to finish, clearly placed).
- **Change:**
  - Show "Done" only when not recording (`if voice.stage != .done && !voice.isRecording`).
  - Add a "Stop" caption under the record button in the same style as "Discard" and "Pause".
- **Size:** S.
- **Could break:** the `voice-live-phone-*` baselines; any UI test that looks for "Done" while recording.
- **Verdict:** CLEAR FIX for hiding Done; TASTE for the Stop caption.
- **Check on the device:** in `voice-saved-phone-light.png`, "Open Note" (primary) and "Done" (secondary) render the same grey. That is probably the Mac host's glass fallback, but confirm that "Open Note" is ink on the iPhone.

### 10. "Voice note" and "voice memo" both name the same thing
- **Kind:** WORDING
- **Evidence:**
  - The kind label and provenance say "Voice note" (`Model/ProjectTags.swift`, `Model/AppModel.swift`), and so does Home's Record hint, "Starts a voice note" (`PhoneHomeView.swift:210`).
  - The saved title is "Voice memo · Oct 14 at 1:46 PM" (`voice-saved-phone-light.png`; `Model/VoiceNote.swift` around line 102 and `AppModel.swift` around line 1014).
  - The floating mic's VoiceOver label is "Record Voice Memo" (`FloatingMicButton.swift:54`), and the Mac sheet title is "Voice Memo" (`VoiceMemoSheet.swift`).
- **Rule:** judgement (Jakob/consistency, B5).
- **Change:** use "Voice note" everywhere user-facing (titles of new notes, labels, the Mac menu item). Existing notes keep their titles.
- **Size:** S.
- **Could break:** title-format tests in `VoiceNote` and the journal tests; the Siri/App Shortcuts phrases in `App/VoiceShortcuts.swift` and `AppShortcuts.swift` (change their display strings only if a phrase depends on them).
- **Verdict:** CLEAR FIX on consistency; the choice of word is minor TASTE.

### 11. The annotator bar on the Duo's outer display truncates its title to "Re…"
- **Kind:** PLATFORM-FIT / CONSISTENCY
- **Evidence:**
  - In `annotate-duo-outer.png` (466 pt, UIKit) the bar reads "Cancel | **Re…** | Share  Save PDF to…  **Done**".
  - The PDF annotator's `documentToolbar` spells out Share and Save PDF to… as two text buttons (`MarkupViews.swift:448-461`).
  - The note-copy annotator's `noteToolbar` folds its secondary actions into one ⋯ menu (`:433-446`).
- **Rule:** rule 21 `APPLE` (let items collapse instead of crowding); rule 28 `APPLE` (nothing jumps or disappears across folds).
- **Change:**
  - In `documentToolbar`, put Share and Save PDF to… in one `Menu` labeled like `noteToolbar`'s (`ellipsis.circle`, accessibility label "More Actions"), so the two annotators match.
  - Alternatively, give Share `.visibilityPriority(.low)` so the system moves it into overflow on compact width.
- **Size:** S.
- **Could break:** `annotate-duo-*` baselines; UI tests that tap "annotator-save-pdf" directly (they now need to open the menu first).
- **Verdict:** CLEAR FIX.

### 12. Open Beside on the unfolded Duo in portrait: the two notes' first lines do not line up
- **Kind:** SPACING / CONSISTENCY
- **Evidence:**
  - In `open-beside-duo-portrait-light.png` (669 × 951) the left note's H1 starts about 236 pt down and the right note's about 210 pt down, a 26 pt step across the fold.
  - In `open-beside-duo-landscape-light.png` they are level.
  - The header rows themselves are level (`besideHeaderHeight` 44).
  - I did not find the cause in the code. It is likely the left editor's top inset (`editorPadTop` against the beside pane's own inset) at narrow column widths.
- **Rule:** judgement (lessons 2026-10-18: one rhythm across columns).
- **Change:** in portrait, give the left column the same top inset as `BesideColumn`. Find which inset differs by printing both editors' `textContainerInset.top` in the hosted test.
- **Size:** S once found.
- **Could break:** `open-beside-duo-portrait-*`.
- **Verdict:** CLEAR FIX if the device shows the same step.

### 13. A project page on the iPhone explains drag-and-drop instead of hiding, and its two header buttons don't match
- **Kind:** STATE / CONSISTENCY
- **Evidence:**
  - In `project-page-iphone-light.png`, under the items sits an 88 pt dashed box, "Drop PDFs, notes, links or recordings here" (`ProjectArtifacts.swift:337`, `artifactDropZoneHeight`). Dropping into an iPhone app is rare, and "+" already adds.
  - In the header, "+" is a filled 44 pt glass circle and "⋯" beside it is a bare glyph.
- **Rule:** the owner's "empty states hidden rather than explained"; rule 7 `APPLE` (one prominent action per bar; here the two siblings differ for no reason).
- **Change:**
  - Hide the drop zone when `phoneLayout`; keep it on the Mac and iPad.
  - Give "⋯" the same 44 pt circular hit area as "+" (`frame(width: 44, height: 44)`) without the fill, or give both the fill.
- **Size:** S.
- **Could break:** `project-page-iphone-*`, `phone-project-*` baselines.
- **Verdict:** TASTE (D5).

### 14. Home card thumbnails leave a hole
- **Kind:** SPACING
- **Evidence:** in `home-cards-iphone-light.png` and `home-cards-ipad-light.png`, "Morning walk" has a one-line preview beside a 40 pt thumbnail, so about 20 pt of blank space opens between the preview and the date line. Cards without a picture are 84 pt tall; this one is about 110 pt.
- **Rule:** judgement (density, NN/g cards B4 `EXPERT`).
- **Change:** align the thumbnail to the top of the title row (`HStack(alignment: .top)` around the title and preview block, thumbnail trailing), so it spans title and preview instead of pushing the footer down. The card grows only when the preview has two lines.
- **Size:** S.
- **Could break:** card baselines on every platform (shared `NoteCard`).
- **Verdict:** TASTE.

### 15. Drawer rows clip at large text sizes
- **Kind:** ACCESSIBILITY
- **Evidence:**
  - `rowFrame(height:)` fixes the height (`frame(height:)`) for every drawer row without a subtitle (`SidebarRows.swift:362-366`), and the row text scales with Dynamic Type through `theme.ui`.
  - At AX sizes the 13 pt text (about 30 pt at AX3) in a fixed 44 pt row will clip or squeeze. The project rows' status chip and count share the line.
  - There is no iOS render to show it (finding 3).
- **Rule:** rule 43 `APPLE`/`STD`.
- **Change:** on iOS use `frame(minHeight:)` for all drawer rows (as the subtitle rows already do) and let the project status chip wrap under the name at accessibility sizes.
- **Size:** S.
- **Could break:** only Mac baselines if the change is not `#if os(iOS)`.
- **Verdict:** CLEAR FIX.

## C. Already good; leave it alone

- **Home:** one 16 pt gutter for the date, tiles, headers and cards; the tiles stack at AX sizes; a light impact haptic on capture; the empty hint waits for the first scan.
- **Drawer:**
  - 84% of the width, capped at 360.
  - A 25% scrim that closes on tap.
  - A real edge pan.
  - 44 pt rows on iPhone (in code).
  - VoiceOver hides the covered layer.
  - It slides at 0.25 s and switches instantly with Reduce Motion.
- **Back buttons** name their destination ("‹ EC Pad", "‹ project name").
- **Claude sheet:** `.medium` / `.large` detents with a visible grabber (rule 25).
- **Floating mic:** 64 pt, hidden with the keyboard, the drawer and Focus; the zoom into the recording screen falls back to no zoom with Reduce Motion; touch and hold chooses the destination.
- **Duo unfolded:** equal columns; the beside divider sits on the fold with no control on it; Swap and Close are labeled and at the outer edge; the Markup review goes to a sheet when the note would drop below 360 pt.
- **Book reader on the outer display:** reads as a normal compact screen (Done, title, three glyphs, pager at the bottom).
- **Monochrome contrast passes AA everywhere I measured:**
  - `textMuted` is #6b6b6b, 5.3:1 on white.
  - Dark `textMuted` is #9b9b9b, 7.6:1 on black.
  - Small chips are about 4.8:1 in light and 5.8:1 in dark.
- **Glass is used only on controls and navigation** (tiles, mic, drawer, bar capsules), not on cards (rule 1).

## D. Decisions for the owner

1. **The iPhone note bar.** Should it carry words, as iPad does after finding 1? My recommendation, which fits 402 pt: "Edit"/"Done" as text, "Claude" as text with the sparkle, ⋯, and Mark Up moved into ⋯ (top level, not under Share) on the iPhone only.
2. **iPhone type sizes.** Should the iPhone's chrome move to iOS sizes (drawer rows 17, previews 15, dates 13), or keep the Mac's compact 13 / 11.5? I recommend the iOS sizes (finding 4).
3. **Where tag chips sit on a card.** Straight after the date, as Home does today, or at the card's right edge, as the project page does? I recommend after the date: one metadata line.
4. **"Voice note" or "voice memo".** I recommend "voice note", since it is a note.
5. **The project page's drop zone on the iPhone.** Hide it there? I recommend hiding it; "+" covers adding.

## E. Files each fix touches (for branching)

| Fix | Files |
|---|---|
| 1 iPad/Duo bar labels + Edit glyph | `Views/ContentView.swift`, `Views/EditToolbarButton.swift`, `Views/NoteInspector.swift`, `ECPadTests/EditButtonTests.swift` |
| 2 Mark Up duplicate | `Views/NoteSettings.swift` (NoteMenuPolicy) + its tests. Shares `EditToolbarButton.swift` with fix 1, so put them in one branch |
| 3 iOS-hosted renders | `ECPadTests/PhoneNavigationSnapshotTests.swift`, `ECPadTests/EditButtonTests.swift`, new files in `ECPadPhoneTests/` |
| 4 iOS type scale | `Theme/Theme.swift` only (tokens), then a walk of the iOS screens |
| 5 sub-11 pt text | `Theme/Theme.swift`. Same file as 4; same branch |
| 6 tap targets | `Views/ProjectChipViews.swift`, `Views/MarkupViews.swift`, `Theme/Theme.swift` (selection bar tokens), `Editor/EditorSelectionBar.swift` if the frame math needs it |
| 7 header styles | `Views/ListColumn.swift`, `Views/NoteCard.swift`, `Theme/Theme.swift` (delete dead tokens) |
| 8 chip alignment | `Views/NoteCard.swift` (NoteCardFooter). Branch with 7 and 14 (same file) |
| 9 recording screen | `Views/VoiceRecordingScreen.swift` |
| 10 voice wording | `Model/VoiceNote.swift`, `Model/AppModel.swift`, `Views/FloatingMicButton.swift`, `Views/VoiceMemoSheet.swift`, `Views/MacShell.swift`, `App/AppShortcuts.swift`, `App/VoiceShortcuts.swift`. Branch with 9 |
| 11 annotator bar | `Views/MarkupViews.swift`. Branch with 6(b), same file |
| 12 beside alignment | `Views/BesidePane.swift` and/or `Views/ContentView.swift` (`IPadDetailColumn`) |
| 13 project page phone | `Views/ProjectArtifacts.swift`, `Views/ProjectColumn.swift` |
| 14 card thumbnail | `Views/NoteCard.swift`. Branch with 7 and 8 |
| 15 drawer row heights | `Views/SidebarRows.swift`, `Views/SidebarView.swift` |

Suggested non-colliding branches:

- **A:** 1 + 2.
- **B:** 3 (land first; it makes every other iOS change visible).
- **C:** 4 + 5.
- **D:** 6 + 11.
- **E:** 7 + 8 + 14.
- **F:** 9 + 10.
- **G:** 12.
- **H:** 13.
- **I:** 15.

C and D both touch `Theme.swift` in different blocks (type tokens against selection-bar tokens); merge C first.

**Not reviewed for lack of an iOS render (check on the device):**

- the phone search sheet;
- the lock screen on iPhone;
- the Claude sheet's "Contents · Claude · Margin Notes" control at the medium detent with the keyboard up;
- the phone note bar itself;
- the iPad project page's real toolbar;
- glass tiles on a plain white Home at both ends of the Liquid Glass slider (rule 10).
