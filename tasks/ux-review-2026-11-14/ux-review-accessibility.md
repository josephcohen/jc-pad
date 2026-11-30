# EC Pad: accessibility, system settings and consistency review (build 153, main)

Read-only review. Nothing in the repository was changed. Contrast numbers come from a script over the hex values in `apple/ECPad/Theme/Theme.swift`. Where a render exists I also sampled pixels from `apple/build/snapshots/`. Scripts are in the scratchpad (`contrast.py`, `px2.py`).

## A. Overall state

1. The token system is well kept. Views contain no literal font sizes. Only 3 paddings, 4 corner radii, 7 opacities and 2 durations are written as numbers rather than tokens. Every colour has a light and dark pair, and there are tests for contrast and for Increase Contrast (`ECPadTests/DrawerTests.swift:134-189`).
2. The biggest measurable gap comes from the glass the owner chose. Fixed greys (`textMuted` #6b6b6b / #9b9b9b) sit on the Mac's see-through behind-window material in the sidebar, the list, the Claude pane and the note panel. In light mode they only reach 4.5:1 while the material reads at #ececec or lighter; in dark mode, while it reads at #333333 or darker. The contrast tests check only the solid fills, never the material.
3. Several places dim text a second time with opacity on top of an already muted colour. Margin notes at rest measure 2.19:1 on the render. Resting project rows, skipped Draft questions and the earlier analysis while a new one loads also fall below 4.5:1.
4. Settings are partly honoured. Reduce Motion, Reduce Transparency and Increase Contrast are wired through central helpers (`Motion`, `ecGlass`, `ThemeColor`). Bold Text, Differentiate Without Color and the Mac sidebar icon size are never read. The Mac text-size control reaches only 141% and covers only the editor. iOS Dynamic Type is never actually rendered by any test.
5. VoiceOver labels are thorough: 192 labels, 46 headings, a Headings rotor, and spoken stand-ins for tables and images. However, nothing is announced when Claude finishes, files a note or a save fails, and a checked task sounds the same as an unchecked one. On iOS many controls are 28 pt or smaller, and on the Mac the plain text buttons are about 14 pt tall.

## B. Measurements

### B1. Contrast

Thresholds: 4.5:1 for text under 18 pt (rule 49, `APPLE`/`STD`); 3:1 for icons, control edges and state indicators (rule 51, `STD`).

**Glass and material backdrops (assumed).** The snapshots cannot render glass. In the glass renders (`window-glass-light/dark.png`) the material comes out as flat #f0f0f0 in light and #282828 in dark, which looks like the inactive-window fill. For the live see-through material I assumed:

| Mode | Most favourable backdrop | Least favourable backdrop |
|---|---|---|
| Light | #f5f5f5 (white wallpaper) | #c0c0c0 (dark wallpaper behind the window) |
| Dark | #1a1a1a | #505050 (bright wallpaper) |

These are estimates, not measurements. Before acting on the "material worst" rows, check them with Accessibility Inspector's contrast tool on a dark and on a bright wallpaper.

**Failures first.**

| Token / case | Where drawn | Light | Dark | Needs | Result |
|---|---|---|---|---|---|
| `marginNoteFg` at rest (whole box at `marginNoteRestOpacity` 0.5) | margin notes, Mac and iPad (`MarginOverlay.swift:171, 423`) | 2.26 computed / **2.19 rendered** (`margins-light.png`) | 3.49 computed / **3.15 rendered** (`margins-dark.png`) | 4.5 | FAIL |
| `textMuted` on the sidebar material, worst case | sidebar headers, list dates, previews and chips, Claude pane labels ("Go Deeper", "Questions for you", quote lines), note panel | 2.93 (#6b6b6b on #c0c0c0) | 2.90 (#9b9b9b on #505050) | 4.5 | FAIL (assumed backdrop) |
| `textMuted`, Increase Contrast variant, same backdrop | same | 3.62 | 3.89 | 4.5 | FAIL (assumed backdrop) |
| `menuDanger` on the material, worst case | save error and Settings errors | 2.99 | 2.88 | 4.5 | FAIL (assumed backdrop) |
| `textPrimary` × `restingRowOpacity` 0.55 | sidebar project that is on hold or done (`SidebarRows.swift:109`) | 4.25 on solid drawer; 3.56 on material worst | 5.46; 3.31 | 4.5 | FAIL |
| `textMuted` × 0.55 | that row's status chip and subtitle; skipped Draft question (`DraftPane.swift:265`) | 2.18 / 2.22 | 2.82 | 4.5 | FAIL |
| `textPrimary` × `previousResultOpacity` 0.45 | earlier analysis while a new one loads (`AnalysisPane.swift:162`) | 3.11 | 3.88 | 4.5 | FAIL |
| Small `MutedChip` (10.5 pt, `fieldBg` × 0.7) on the material, worst case | card chips such as "Work", in the Mac list | 4.00 | 4.16 | 4.5 | FAIL (assumed backdrop) |
| Disabled filter chip (× 0.5) | project filter with a count of 0 (`ProjectChipViews.swift:109`) | 2.01 | 2.57 | exempt (disabled) | note only |
| System placeholder in glass fields | "Ask or tell Claude" and other field prompts | **3.47 rendered** (#808080 on #f0f0f0) | **3.53 rendered** | 4.5 | FAIL (system colour) |
| Disabled "Send" | Claude field | 3.51 rendered | 4.27 rendered | exempt (disabled) | readable |
| `mdTaskDoneFg` | text of a checked task | 3.45 (also on the render, `task-check-after.png`) | 3.94 | 4.5 | FAIL by default; passes with Increase Contrast (4.54 / 6.92), which rule 52 allows. A test asserts ≥ 3 on purpose. |
| `focusDimFg` | text outside the focused unit in Focus mode | 2.07 (rendered, `typewriter-paragraph-light.png`) | 3.04 | 4.5 | FAIL by default; with Increase Contrast 4.54 / 6.08. Intentional, rule 52. |
| `editorSelection` against the page | selection highlight | 1.41 | 2.26 | 3 | FAIL; no Increase Contrast variant |
| `mdHighlightBg` against the page | highlights | 1.24 | 2.96 | 3 | FAIL as a state indicator; no Increase Contrast variant |
| `rowHighlight` against `drawerBg` | selected row | 1.12 | 1.57 | 3 | Fill alone fails. With Increase Contrast it is 1.34 / 1.85 plus an `iconFg` outline (`SidebarRows.swift:240-256`), which passes. |
| `cardBorder` against `mainBg` | note card edge | 1.28 | 3.19 | 3 | Light fails. The edge is decorative and the card text identifies it, so this is a note only. |
| `tableScrollbarThumb` against its track | table scrollbar | 2.17 | 3.18 | 3 | Light fails |
| `marginThreadSendBg` against the card | conversation Send circle | 18.5 | **1.35** (ink circle on #2a2a2a) | 3 | Dark fails. The white arrow on the circle is 19:1, so the icon still reads. |

**Passes.**

| Token | Where | Light | Dark |
|---|---|---|---|
| `textPrimary` | editor and every surface; material worst | 19.44; 10.68 | 17.78; 6.83 |
| `textMuted` on `mainBg` / `drawerBg` / `answerBlockBg` / `rowHighlight` and `fieldBg` | footer ("27 words"), dates, disabled primary label | 5.33 / 5.06 / 4.80 / **4.51** | 7.56 / 7.56 / 5.16 / 4.82 |
| `textMuted` on the material as the snapshot draws it (#f0f0f0 / #282828) | sidebar, list, Claude pane | 4.68 rendered | 5.30 rendered |
| `iconFg` (3:1) | glyphs on the page / selected row / material worst | 6.58 / 5.57 / 3.62 | 10.13 / 6.46 / 3.89 |
| `statusbarFg`, `mdQuoteFg`, `mdListMarker`, `mdImagePlaceholderFg` (all the same values as `textMuted`) | footer, quotes, bullets, picture box | 5.33 (4.80 on the box) | 7.56 (4.82) |
| `mdCodeFg` | code spans and blocks | 10.25 | 8.42-9.03 |
| `menuDanger` on `mainBg` | save failed | 5.44 | 7.51 |
| Primary button (`accentFg` on `accent`) | | 19.44 | 16.45 |
| Disabled primary (`textMuted` on `rowHighlight`, `DisabledPrimaryCapsule`) | Write Draft and similar (`primary-action-glass-*.png`) | 4.51 | 4.82 |
| Text on the selection | | 13.77 | 7.86 |
| Ink on a highlight | | 15.62 | 6.01 |
| Caret (2 pt) | | 19.44 | 17.78 |
| Links (`mdLink`, ink plus underline) | | 19.44 | 21 |
| `marginNoteFg` on hover or tap | | 6.05 | 9.71 |

`mdMarkup` and `mdUrl` (1.59 / 1.85) only ever colour hidden characters (`MarkdownHighlighter.swift:540, 767`), so they are not drawn and do not count.

**Snapshot artifact, not an app bug.** In `window-glass-*.png`, "Add to Note" and "Write It Up" measure 1.04:1. Those are enabled `.glassProminent` buttons, which offscreen rendering cannot draw, so their white label lands on nothing. The same frame in `window-glass-solid-*.png` shows them as readable ink pills. The consequence is that no snapshot proves an enabled glass primary label is readable.

### B2. System settings

| Setting | Honoured where | Not honoured where | What a person with it on gets |
|---|---|---|---|
| Reduce Motion | `Motion` helper (`Theme.swift:676-703`). Sidebar and list slide becomes a fade (`MacShell.swift:30, 41`). The drawer, the Focus toggle, the iPhone drawer (`PhoneShell.swift:121`), the iPad split (`SplitColumns.swift:119`), the footer notice, Typewriter re-centring, margin-note fades, the live-transcript scroll and the streaming caret pulse (`MarginThreadCard.swift:247`) all stop or jump. The selection popover stops animating (`SelectionPopover.swift:36`). | `InsightsPage.swift:52` and `ProjectReadAllView.swift:52` scroll with a default `withAnimation`. The Home → Record zoom transition (`PhoneShell.swift:163`) relies on the system; I could not tell without running whether it cross-fades under Reduce Motion. | Almost everything is still. Two programmatic scrolls still glide. |
| Reduce Transparency | `ecGlass` (`ThemeGlass.swift:47-61, 90-116`) switches every glass kind to its solid fill with an outline. `drawsGlass` gates primary and secondary buttons. `SidebarMaterial` is left to AppKit. iOS `.ultraThinMaterial` and `.regularMaterial` are left to the system. | Nothing found. | Solid surfaces; the renders are `window-glass-solid-*`. |
| Increase Contrast | `ThemeColor` resolves high-contrast values on both platforms (`Theme.swift:47-57`). Glass gets an `iconFg` outline. The selected row gets an outline. Margin notes go to full opacity. | Only 6 of about 50 colour tokens have a high-contrast value. `statusbarFg`, `mdQuoteFg`, `mdListMarker`, `mdImagePlaceholderFg`, `editorSelection`, `mdHighlightBg`, `marginNoteFg`/`Bg` and `menuDanger` stay the same. `textMuted`'s high-contrast value still fails on the worst assumed material (3.62 / 3.89). | Muted text strengthens in lists, but the footer, quotes, bullets, the selection and highlights do not change. |
| Differentiate Without Color | Never read (0 references). The app is monochrome. Save failure has words as well as red. Margin notes are identified by position. The selected chip also changes weight. | Highlights are a fill only and the `==` markers are silent to VoiceOver. | Little to fix. |
| Bold Text (iOS) | Never read (no `legibilityWeight`, no `isBoldTextEnabled`). | The editor's `UIFont` is built from a descriptor at a fixed weight (`Theme.swift:506-544`). The chrome uses `Font.custom("Helvetica Neue")`. The HIG says a custom font must supply its own Bold Text behaviour. Whether SwiftUI bolds `Font.custom` on its own is unverified. | The editor certainly stays regular weight; the chrome probably does too. |
| Dynamic Type (iOS) | `theme.ui` uses `relativeTo: .body` (`Theme.swift:632`). The editor uses `UIFontMetrics` and re-lays out on change (`EditorController.swift:1267`). The footer height is `@ScaledMetric` (`NotePane.swift:267`). Home restacks its tiles at accessibility sizes (`PhoneHomeView.swift:76`). Nothing caps the size (no `.dynamicTypeSize(...)`). | Fixed sizes: UIKit margin notes and their buttons (`MarginOverlay.swift:317, 592, 602`), the excerpt source line (`MarkdownHighlighter.swift:220`), the picture placeholder (`MarkdownLayoutManager.swift:486`), and 39 `.font(.system(size: theme.…))` glyphs. Fixed heights: the iPhone Note/Live segment (`NotePane.swift:153`) and the book reader bars (`BookReaderView.swift:215, 298`). No test renders it: `phone-home-ax-light.png` is rendered on macOS (`ECPadTests` is a macOS target), so its text is the same size as `phone-home-light.png` and only the tile restack is proven. | Chrome and the editor grow. Margin notes, glyphs and two fixed bars do not. Nobody has seen AX5. |
| Liquid Glass clear-to-tinted slider | Controls use `.glassEffect(.regular)`, so they follow whatever the system does. | Unverified: section C items 1, 7 and 9 leave open how the slider behaves, whether it reaches `NSVisualEffectView(.sidebar)`, and whether apps get it without rebuilding. At the clearest end, the floating selection bar (`SelectionBar.swift:120`) puts glyphs over the note's own words. | Not testable from code. |
| Dark mode | Every token is a pair. The note surface is true black (owner's choice). | The app adds its own System / Light / Dark switch (`ThemeMode`, `Theme.swift:711-742`). Rule 37 (`APPLE`) advises against it; see the decisions in D. | Works. |
| Mac text size (View › Make Text Bigger) | Editor only: `sizeRange` 13…24 with a default of 17 (`TypographyPreferences.swift:104`). The book reader has its own 13…30. | The maximum is 24/17 = **141%**, short of the **200%** in rule 44. The sidebar, list, cards, Claude pane, footer and note panel stay at 10-13.5 pt. System Settings › Appearance › Sidebar icon size is ignored, because the sidebar is custom, not `List(.sidebar)`. | A person who needs larger type can enlarge the note but not the places used to find it. |
| Inactive window | `SidebarMaterial` follows the window's active state. | `appearsActive` is never read (0 references). Section B1 says macOS 27 dims inactive windows on its own; custom surfaces are not checked. | Probably fine. |

### B3. Hit targets

Rule 54 (`APPLE`): iOS 44 × 44 pt, absolute floor 28; Mac default 28 × 28 pt, floor 20.

**iOS, under 44 pt:**

| Control | Size | Code / render |
|---|---|---|
| Note / Live segment buttons | **24 pt tall**, below the 28 floor | `NotePane.swift:153` |
| Margin thread close × | **16 × 16** | `MarginThreadCard.swift:139`, `marginNoteHideSize` |
| Margin thread send | **26** | `marginThreadSendSize` |
| `titleIconSize` 28 × 28 controls: project "+", dictation mic in every field, Note Settings, Draft and Live "…" menus | 28 | `ProjectColumn.swift:571`, `DictationButton.swift:18`, `NoteSettings.swift:286`, `DraftPane.swift:106`, `LiveVersionPane.swift:89`; the "+" measures 56 px = 28 pt in `phone-project-tags-light.png` |
| Book reader and Highlights "…" buttons | 32 | `BookReaderView.swift:232, 257, 406`, `HighlightsPage.swift:126` |
| iPad project rail rows (`drawerRowHeightPad`) | 34 | |
| Plain text buttons with no padding: field "Send" and "Stop", "Read All", the sort menu "Date Added ⌄", footer "Undo", "Write It Up" | about 15-20 | `ClaudeReadingView.swift:61, 278`, `ProjectBox.swift:131`, `ProjectColumn.swift:245`, `ProjectDrop.swift:365` |

**iOS, at or above 44 (good):** task box tap (`taskBoxTouchTarget`), margin note box, drawer rows, Home tiles (68), voice buttons (52-76), floating mic (64), the book bar.

**Mac, under the 20 pt floor:**

| Control | Size | Code |
|---|---|---|
| Margin note hide × | 16 × 16 | `MarginOverlay.swift:282`, `marginNoteHideSize` |
| Thread close × | 16 × 16 | `MarginThreadCard.swift:139` |
| Plain text buttons in the Claude pane ("Make a Draft", "Ask Again", "Send", "Note Options", "Go Deeper") and the footer ("Undo", "Edited …", "Try Again") | about 14 tall (11.5 pt text, no padding) | |
| Project filter chips | about 18 | |
| Table scrollbar | 12 tall | It also has increment and decrement for VoiceOver (`EditorTableInteraction.swift:493`) |

**Mac, between 20 and 28:** `smallControlHeight` 20 (small primary capsule, at the floor), `projectRailRowHeightMac` 26, `marginThreadSendSize` 26. Everything else is 28 or more: title glyphs 28, sidebar rows 30, selection bar 28 × 34.

### B4. Motion inventory

| Duration / curve | Where | Reduce Motion | Note |
|---|---|---|---|
| 250 ms ease-in-out (`drawerAnimation`) | Mac sidebar and list slide, Focus toggle (`AppModel.swift:9166`) | becomes an instant change or a fade | OK |
| 250 ms ease-out | iPhone drawer (`PhoneShell.swift:123`), iPad split (`SplitColumns.swift:120`), live transcript scroll (`VoiceParts.swift:31`) | none | OK |
| 250 ms ease-in-out opacity (`statusbarNoticeFade`) | footer "Filed in …" | none | OK |
| 200 ms ease-out (`ListSwipe.settleDuration`) | list indent swipe settling | not guarded | Follows the finger; acceptable |
| 150 ms (`marginNoteFade`) | margin note rest ↔ hover | none | OK |
| 120 ms ease-out (`typewriterScrollDuration`) | Typewriter re-centre | jumps | OK |
| 120 ms ease-out, opacity 0.72 (literal, `NoteCard.swift:431`) | card press | not guarded | Opacity only; fine. The literal should be the `pressedOpacity` token (0.8). |
| **650 ms** ease-in-out, repeating forever | streaming caret pulse (`MarginThreadCard.swift:250`) | static at 0.65 | A looping status indicator, not a transition; acceptable |
| **2 s**, 8 steps | Live Version changed-paragraph fade (`AppModel.swift:4835`) | not guarded | A fading highlight, not movement; acceptable |
| Default spring | `scrollTo` in Insights and Read All (`InsightsPage.swift:52`, `ProjectReadAllView.swift:52`) | **not guarded** | Fix (finding 10) |
| System zoom | Home Record → recording screen (`PhoneShell.swift:163`) | system's; unverified | |

Nothing bounces. No place changes state abruptly where a transition would help understanding; the side panes appear at once, which suits the "quick" brief. I do not recommend adding any motion.

## C. Findings (ranked: reach divided by risk)

### 1. Muted text is too light for the see-through panes. CLEAR FIX

- **Evidence.** `textMuted` is used 326 times, mostly in the sidebar, list, Claude pane and note panel, all drawn on `SidebarMaterial` (`MacShell.swift:29, 38, 75, 114`; `ThemeGlass.swift:98`).
  - In light mode #6b6b6b drops below 4.5:1 on any backdrop darker than #ececec. In dark mode #9b9b9b drops below it on any backdrop lighter than #333333.
  - Even the snapshot's flat stand-in only gives 4.68 / 5.30. With the assumed worst wallpaper it is 2.93 / 2.90, and 3.62 / 3.89 with Increase Contrast on.
  - The research notes that a fixed grey on a translucent background is Apple's own "incorrect" example (B2, pitfall 5).
- **Rules.** 49 (`APPLE`/`STD`), 52 (`APPLE`), 10 (`APPLE`).
- **Change.**
  - `textMuted` light: #6b6b6b → #5d5d5d (`gray700`). That gives 6.58 on white, 5.57 on `rowHighlight`, and holds 4.5 down to a #d6d6d6 backdrop.
  - `textMuted` dark: #9b9b9b → #b4b4b4 (`gray400`). That gives 10.13 on black, 6.46 on #2f2f2f, and holds up to #464646.
  - Increase Contrast pair: (#5d5d5d, #b4b4b4) → (#4a4a4a, #c8c8c8). That gives 4.87 / 4.82 even on the assumed worst backdrop.
  - This also makes muted text match `iconFg`, so text and icons share one grey. The hierarchy stays clear: ink is 19:1, muted 6.6:1.
- **Before shipping, verify** with Accessibility Inspector over a dark and a bright wallpaper. The worst backdrop is an assumption.
- **Size:** S (one line in `Theme.swift`).
- **Could break:** nearly every snapshot (a slightly darker grey), and `DrawerTests.testHighContrastMeetsAA`'s "no weaker with Increase Contrast" check, which should still pass.

### 2. Dimming applied twice. CLEAR FIX

- **Evidence.**
  - Resting project row: `.opacity(restingRowOpacity)` over the whole row (`SidebarRows.swift:109`). The title is 4.25 on the solid drawer and 3.56 on the worst material. The "On Hold" chip is about 2.2.
  - Skipped Draft question: `textMuted` × 0.55 = 2.22 / 2.82 (`DraftPane.swift:262-265`).
  - Earlier analysis while a new one loads: × 0.45 = 3.11 / 3.88 (`AnalysisPane.swift:162`).
- **Rule.** 49 (`APPLE`/`STD`).
- **Change.**
  - Resting row: drop the opacity. Draw the title in `textMuted` (5.06 on the solid drawer) and leave the status chip as it is.
  - Skipped question: drop the opacity; `textMuted` alone already marks it (5.33).
  - `previousResultOpacity`: 0.45 → 0.6 (5.10 / 6.41).
- **Size:** S.
- **Could break:** the `sidebar-project-status-light`, `draft-polish-questions-*` and `analysis-pane-*` snapshots.

### 3. iOS controls smaller than 44 pt. CLEAR FIX

- **Evidence.** See B3.
  - `titleIconSize` 28 is used on iOS for "+", the dictation mic, Note Settings and the "…" menus. It is 28 pt on `phone-project-tags-light.png`.
  - The Note/Live segment is 24 pt.
  - The thread × is 16 and its Send is 26.
  - Plain text buttons (Send, Read All, sort, Undo) are about 15-20 pt.
- **Rule.** 54 (`APPLE`).
- **Change.** Keep every visual size and enlarge only the hit area on iOS:
  - `.frame(minWidth: theme.drawerRowHeightTouch, minHeight: theme.drawerRowHeightTouch).contentShape(Rectangle())` around 28-pt glyphs. The token already exists and is 44.
  - Segment height `titleIconSize - 4` → 44 on iOS (visual capsule unchanged inside).
  - Text buttons: `.padding(.vertical, theme.space4)` and `.contentShape(Rectangle())` on iOS.
- **Size:** M (about 12 sites).
- **Could break:** layout of field rows (the mic and Send grow the field's minimum height to 44); `PhoneNavigationUITests` frame assertions, if any.

### 4. Mac controls under the 20 pt floor. CLEAR FIX

- **Evidence.**
  - Margin note hide × and thread close × are 16 × 16 (`marginNoteHideSize`).
  - Claude-pane and footer text buttons are about 14 pt tall.
  - Filter chips are about 18.
- **Rule.** 54 (`APPLE`), 56 (`STD`, 24 px).
- **Change.**
  - Hit frame for both × buttons: `marginNoteHideSize` 16 → 20, keeping the glyph at `marginThreadLabelSize`.
  - Give `ClaudeAnswerActions`, the Claude field's buttons and the footer buttons `.padding(.vertical, theme.space2)` plus `.contentShape(Rectangle())`. That is 14 + 8 = 22.
  - Filter chips: vertical padding `space1` → `space2`.
- **Size:** S.
- **Could break:** `margins-*`, `margin-thread-*` and `claude-*` snapshots move by a few points.

### 5. Margin notes are unreadable at rest. TASTE

- **Evidence.**
  - Rendered 2.19:1 light and 3.15:1 dark (`margins-light/dark.png`), because `alphaValue` 0.5 applies to the whole box (`MarginOverlay.swift:171`).
  - On iOS there is no hover, so a note stays at 50% until tapped (`MarginOverlay.swift:423, 625-632`). Increase Contrast restores it to 1.
- **Rule.** 49 (`APPLE`/`STD`); rule 52 is met only with Increase Contrast on.
- **Change, recommended.** Apply the rest dimming to the box's fill only, and draw the words at full `marginNoteFg`: 6.05 / 9.71 at rest, with the box still quieter.
- **Alternative.** `marginNoteRestOpacity` 0.5 → 0.8, giving 3.94 / 6.59 (light still fails).
- **Size:** S.
- **Could break:** `margins-*` snapshots and any test asserting the rest alpha.

### 6. Make Text Bigger stops at 141%. CLEAR FIX for the range; the reach is in D

- **Evidence.** `TypographyPreferences.sizeRange = 13...24`, default 17 (`TypographyPreferences.swift:104`). The sidebar, list, cards and side panes are fixed at 10-13.5 pt.
- **Rule.** 44 (`HARD` + `STD` + `INFER`).
- **Change.** `sizeRange` 13…24 → 13…34 (200% of 17). The slider and stepper in `TextSettings.swift:31, 37` follow the constant.
- **Size:** S.
- **Could break:** `TypographyTests.swift:71, 83, 346-347` assert 24. Also check that `editorMeasure` 520 pt still holds about 40 characters at 34 pt; it holds about 37, so suggest Line Width Wide at that size. This is a layout check, not a blocker.

### 7. Nothing is announced to VoiceOver. CLEAR FIX

- **Evidence.**
  - Only 3 accessibility notifications exist in the app (`MarginOverlay.swift:620`, `EditorTableInteraction.swift:490, 499`).
  - Claude finishing an answer: `ClaudeAnswerBlock.swift:29-34` swaps the content silently.
  - "Filed in X" (`ProjectDrop.swift:356-377`) appears in the footer silently.
  - A failed save turns the footer red with words (`NotePane.swift:327-331`) but is not announced.
- **Rule.** 68 (`APPLE`: "VoiceOver is told when layout changes").
- **Change.** Post `AccessibilityNotification.Announcement(...)` when:
  - an exchange moves from answering to answered ("Claude answered"), or to failed (the error text);
  - an auto-file notice appears (the `accessibilityLabel` string already built at `ProjectDrop.swift:374`);
  - `saveState` becomes `.failed`.

  Throttle to one announcement per 0.3 s (B5, WWDC26-220).
- **Size:** S-M.
- **Could break:** nothing visual.

### 8. VoiceOver does not say whether a task is checked. CLEAR FIX

- **Evidence.** `EditorAccessibility.hiddenParts` speaks "" for every hidden prefix (`EditorAccessibility.swift:21-27`), so `- [ ]` and `- [x]` both vanish. The state is shown only by the drawn box and the grey text. The custom action's name ("Check Item" or "Uncheck Item", `TaskCheck.swift:21, 110`) hints at it only on the caret line.
- **Rules.** 68 and 53 (`APPLE`/`STD`).
- **Change.** When a hidden prefix range covers a task marker, return "checkbox, checked, " or "checkbox, not checked, ". The highlighter already classifies the line as `ListMarker.task` or `.done` (`MarkdownHighlighter.swift:735`), so store that on the range or re-derive it. Both the Mac and iOS paths call the same function.
- **Size:** S.
- **Could break:** `EditorAccessibility` unit tests that expect "" for list prefixes.

### 9. iOS Dynamic Type: fixed pieces and no real test. CLEAR FIX

- **Evidence.** See B2.
  - UIKit margin-note text and buttons, the excerpt source line and the picture placeholder use `uiPlatformFont`, which never scales (`Theme.swift:636`).
  - 39 glyphs use fixed `.font(.system(size:))`.
  - The Note/Live capsule and the book bars have fixed heights.
  - `phone-home-ax-light.png` is rendered on macOS, where `dynamicTypeSize` does nothing; its type matches `phone-home-light.png`.
- **Rule.** 43 (`APPLE`/`STD`).
- **Change.**
  - On iOS, `uiPlatformFont` returns `UIFontMetrics(forTextStyle: .body).scaledFont(for:)` and sets `adjustsFontForContentSizeCategory` on its labels.
  - Glyphs use `theme.ui(size)` (`Font.custom` relative to body), or `@ScaledMetric` for icon sizes.
  - Fixed `.frame(height:)` becomes `minHeight` (`NotePane.swift:153`, `BookReaderView.swift:215, 298`).
  - Add one iOS-hosted snapshot (in `ECPadPhoneTests`, a UIKit host) of Home, a note card list and the Claude reading screen at `.accessibility3`.
- **Size:** M.
- **Could break:** none of the current snapshots (they are Mac-rendered); the new test needs a baseline.

### 10. Two scrolls ignore Reduce Motion. CLEAR FIX

- **Evidence.** `InsightsPage.swift:52` and `ProjectReadAllView.swift:52` use `withAnimation { proxy.scrollTo(...) }`. Every other animation goes through `Motion`.
- **Rule.** 57 (`APPLE`).
- **Change.** `withAnimation(Motion.animation(.easeOut(duration: theme.drawerAnimation), reduced: reduceMotion))`, which also gives the scroll a token duration instead of the default spring.
- **Size:** S.
- **Could break:** nothing.

### 11. Increase Contrast misses the look-alike muted tokens, the selection and highlights. CLEAR FIX

- **Evidence.**
  - `statusbarFg`, `mdQuoteFg`, `mdListMarker` and `mdImagePlaceholderFg` copy `textMuted`'s values (`Theme.swift:413, 450, 451, 455`) but not its high-contrast variant.
  - `editorSelection` is 1.41:1 against the page and has no variant.
  - `mdHighlightBg` is 1.24:1 and has no variant.
- **Rules.** 9 and 52 (`APPLE`).
- **Change.**
  - Replace the four look-alike tokens with `textMuted` itself (delete them, or define them as `textMuted`). They then follow finding 1's values and its Increase Contrast variant automatically.
  - Give `editorSelection` a high-contrast pair (#b4b4b4, #5d5d5d): 2.07 / 3.19 against the page, with text on it at 9.37 / 5.57.
  - Give `mdHighlightBg` a high-contrast pair (#FFCC33, #8A6F00): 1.51 / 4.35 against the page, with text 12.9 / 4.08. In dark mode that misses 4.5 by a little, so keep #6B5600 for dark if that matters more.
- **Size:** S.
- **Could break:** `DrawerTests.testTextContrastMeetsAA` (still passes), `HighlightLookTests:54-55` (dark mode stays above 4.5 only if the dark highlight is kept), and `highlight-*` snapshots.

### 12. Text below the platform floor. CLEAR FIX

- **Evidence.**
  - `markupLabelSize` 9, and 8 for the −1 variant (`MarkupEditorPage.swift:167, 184`).
  - `marginThreadLabelSize` 9.5 ("Claude" / "You", `MarginThreadCard.swift:178`).
  - On iOS, `uiSizeXs` 10 ("Downloading N from iCloud…", version, link status: `SidebarView.swift:497, 517`; `AppVersion.swift:48`) and `chipSize` 10.5 (card chips).
- **Rule.** 41 (`APPLE`: Mac ≥ 10, iOS ≥ 11).
- **Change.**
  - `marginThreadLabelSize` 9.5 → 10.
  - `markupLabelSize` 9 → 10, and remove the −1.
  - On iOS only (`#if os(iOS)`, as `tableColumnMaxFraction` already does): `uiSizeXs` 10 → 11 and `chipSize` 10.5 → 11.
- **Size:** S.
- **Could break:** `markup-editor-page-*`, `margin-thread-*` and phone card snapshots, and markup page layout tests if they measure the label.

### 13. Bold Text is not honoured on iOS. CLEAR FIX

- **Evidence.** There are zero reads of `legibilityWeight` or `isBoldTextEnabled`. The editor face is built at a fixed weight (`Theme.swift:506-515`). The HIG says a custom font must supply its own Bold Text behaviour (B1 Typography).
- **Rule.** B1 accessibility settings (`APPLE`); the HIG accessibility list in B5.
- **Change.**
  - In `Theme.ui`, read the environment's `legibilityWeight` and step the weight up one (regular → semibold).
  - In `editorFont`, apply `.traitBold` when `UIAccessibility.isBoldTextEnabled`, and re-style on `boldTextStatusDidChangeNotification`, as the size-category observer already does (`EditorController.swift:1267`).
- **Size:** M.
- **Could break:** nothing visible by default.

### 14. Tokens that do not cleanly differ, and one non-concentric corner. Mixed

- **Evidence.**
  - `rowHighlight` == `fieldBg` (#ececec / #2f2f2f), so a selected filter chip's fill equals an unselected one's (`ProjectChipViews.swift:23`). Only the text weight and colour change.
  - `answerBlockBg` == `rowHover` == `mdCodeBg`.
  - In dark mode, `mdCodeBg` (#2a2a2a) and `mdCodeblockBg`/`excerptBg` (#2f2f2f) are one step apart.
  - The grey names are not monotonic: `gray650` #474747 is darker than `gray700` #5d5d5d, and `gray720` #5a5a5a is darker than `gray700`. `gray900` == `gray950` == #000. `paper` == `gray150`.
  - Type sizes come in half-point pairs: 13 / 13.5 (`uiSize` / `uiSizeTitle`), 9 / 9.5, 10 / 10.5, 17 / 17.5.
  - There are nine radii: 2 (literal ×4), 3, 4, 6, 8, 10, 12, 16, 20.
  - The thread card's field uses `radiusLg` 10 inside a 12-pt card with 8-pt padding (`MarginThreadCard.swift:234`). Concentric would be 4.
  - Card press uses the literal 0.72 while `pressedOpacity` is 0.8 (`NoteCard.swift:430`).
- **Rule.** 11 (`APPLE`, concentric corners); the rest is consistency (`CONV`).
- **Change.**
  - CLEAR: `MarginThreadCard.swift:234` `radiusLg` → `radiusSm` (4, concentric); `NoteCard.swift:430` 0.72 → `theme.pressedOpacity`.
  - TASTE: a selected chip fill one step darker (`rowHighlight` light #ececec → `gray250` #d9d9d9 for chips only, or give chips `controlOn`); fold `uiSizeTitle` 13.5 into 13 or make it 14; rename the greys monotonically. The renaming is a large diff for no visible change, so leave it unless the palette is touched anyway.
- **Size:** S (clear part), M (rename).
- **Could break:** `margin-thread-*`, `project-items-chips-dark` and `list-cards-*` snapshots.

### 15. Field placeholders are lighter than muted text. TASTE

- **Evidence.** The system placeholder renders #808080 on #f0f0f0 = 3.47:1 and #7c7c7c on #282828 = 3.53:1 in the Claude field (`window-glass-*.png`; `ClaudeReadingView.swift:264`). The same applies to every `TextField` prompt.
- **Rule.** 49 (`STD` counts placeholder text). Apple's own fields use this colour.
- **Change.** `prompt: Text("Ask or tell Claude").foregroundStyle(theme.textMuted.color)` in the app's own composer fields (Claude, project box, Draft, Polish, Ask About Selection). That gives 4.68 / 5.30 (more after finding 1). Leave Settings' system fields alone.
- **Size:** S.
- **Could break:** field snapshots.

## D. Decisions for the owner

1. **Margin notes at rest.** Should they stay half-transparent, which reads at 2.2:1, or keep the box quiet while the words are always fully readable? Recommendation: words full, box quiet (finding 5).
2. **What Make Text Bigger reaches on the Mac.** Should it also scale the sidebar, list, cards and side panes, or should those at least follow System Settings › Sidebar icon size? Recommendation: let the same control scale the chrome by the same ratio, capped at 150% so the columns still fit. Widening the range to 200% for the editor (finding 6) is a clear fix either way.
3. **EC Pad's own System / Light / Dark setting.** The HIG says apps should not have one (rule 37, `APPLE`). Recommendation: keep it only if you actually force a mode; otherwise drop it and follow the system.
4. **Selection grey.** It is 1.41:1 against white, so a selection is hard to see on some displays. Options are to darken it a step for everyone (#cdcdcd: still 1.6) or only under Increase Contrast (finding 11). Recommendation: change it under Increase Contrast only and keep the monochrome look.
5. **Checked-task text (3.45:1) and Focus-mode dimmed text (2.07:1).** Both are deliberately below 4.5:1 and pass only with Increase Contrast, which rule 52 allows. Recommendation: keep Focus as it is (dimming is its purpose). Darken checked tasks to #767676 (4.54:1), which looks nearly the same and passes for everyone.

## E. Files each fix touches (for grouping into branches)

| Finding | Files |
|---|---|
| 1 Muted grey | `apple/ECPad/Theme/Theme.swift` (`textMuted` line 408); snapshot baselines |
| 2 Dimming twice | `Views/SidebarRows.swift`, `Views/DraftPane.swift`, `Theme/Theme.swift` (`previousResultOpacity`) |
| 3 iOS targets | `Views/DictationButton.swift`, `Views/ProjectColumn.swift`, `Views/NoteSettings.swift`, `Views/DraftPane.swift`, `Views/LiveVersionPane.swift`, `Views/NotePane.swift`, `Views/MarginThreadCard.swift`, `Views/ClaudeReadingView.swift`, `Views/ProjectBox.swift`, `Views/ProjectDrop.swift`, `Views/BookReaderView.swift`, `Views/HighlightsPage.swift` |
| 4 Mac targets | `Theme/Theme.swift` (`marginNoteHideSize`), `Editor/MarginOverlay.swift`, `Views/MarginThreadCard.swift`, `Views/ClaudeAnswerBlock.swift`, `Views/ClaudeReadingView.swift`, `Views/NotePane.swift`, `Views/ProjectDrop.swift`, `Views/ProjectChipViews.swift` |
| 5 Margin rest | `Editor/MarginOverlay.swift` (`configure` / `setActive`, Mac and iOS), possibly `Theme/Theme.swift` |
| 6 Text range | `Theme/TypographyPreferences.swift`, `ECPadTests/TypographyTests.swift` |
| 7 Announcements | `Views/ClaudeAnswerBlock.swift` or the exchange model, `Views/ProjectDrop.swift`, `Views/NotePane.swift` (or `AppModel` save state) |
| 8 Task state | `Editor/EditorAccessibility.swift` (+ its tests), maybe `Editor/MarkdownHighlighter.swift` |
| 9 Dynamic Type | `Theme/Theme.swift` (`uiPlatformFont`), `Editor/MarginOverlay.swift`, `Editor/MarkdownHighlighter.swift:220`, `Editor/MarkdownLayoutManager.swift:486`, `Views/NotePane.swift`, `Views/BookReaderView.swift`, glyph sites in `Views/SidebarRows.swift` and others, new test in `ECPadPhoneTests/` |
| 10 Reduce Motion scrolls | `Views/InsightsPage.swift`, `Views/ProjectReadAllView.swift` |
| 11 Increase Contrast tokens | `Theme/Theme.swift` only (+ `HighlightLookTests` if the dark highlight changes) |
| 12 Floor sizes | `Theme/Theme.swift`, `Model/MarkupEditorPage.swift:184` |
| 13 Bold Text | `Theme/Theme.swift` (`ui`, `editorFont`), `Editor/EditorController.swift` (observer) |
| 14 Consistency | `Views/MarginThreadCard.swift:234`, `Views/NoteCard.swift:430`; TASTE parts in `Theme/Theme.swift`, `Views/ProjectChipViews.swift` |
| 15 Placeholders | `Views/ClaudeReadingView.swift`, `Views/ProjectBox.swift`, `Views/DraftPane.swift`, `Views/SelectionAskView.swift`, `Views/SelectionEnhanceView.swift`, `Views/PhoneWriteUpView.swift`, `Views/ChatView.swift` |

**Branches that will not collide:**

- **Theme-only:** 1, 11, 12 and the `Theme.swift` half of 2. One branch, since they share `Theme.swift`.
- **Editor accessibility:** 8 and 13. Note that 13 also edits `Theme.swift`; land it after the theme branch.
- **Margins:** 5 and the `MarginOverlay` / `MarginThreadCard` parts of 4 and 14.
- **Hit targets:** 3 and the remaining parts of 4. This overlaps `ClaudeReadingView` and `ProjectBox` with 15, so do 15 in the same branch.
- **Announcements:** 7, which touches `ProjectDrop` and `NotePane`, as the hit-target branch does. Merge it after that branch or combine the two.
- **Small and standalone:** 6, 10.
- **Dynamic Type:** 9 is the largest and touches `Theme.swift`, `NotePane` and `MarginOverlay`; do it last.
