# EC Pad design review: the writing and reading experience (build 153)

Read-only review. Evidence is the 453 renders in `apple/build/snapshots/` (2x; measurements below are in points, taken from pixel scans of the PNGs), the tokens in `apple/ECPad/Theme/Theme.swift` and `Theme/TypographyPreferences.swift`, and a CoreText measurement of characters per line (Helvetica Neue, a 700-character English paragraph, full lines averaged). Nothing in the repository was changed.

## A. Overall impression

A typographer's first ten seconds: this is a calm, well-made page. One face, one ink, a 65-character line, generous leading, nothing competing with the text. The weak points are not in the body text but around it: headings float halfway between the paragraph above and the one below, the boxes (excerpts, tables, pictures) each have their own inner edge and their own corner radius, and the secondary reading surfaces (Read All, History) do not use the editor's typography even though they are meant to. The Mac's text-size control stops at 141%, and the measure is fixed in points, so it drifts out of range at the size extremes.

| | Mac (default) | iPhone (default Dynamic Type) |
|---|---|---|
| Body | Helvetica Neue 17 pt regular | Helvetica Neue 17 pt (scales with Dynamic Type) |
| Line height | 1.55 = 26.35 pt (measured pitch 26 pt in `editor-light.png`) | 1.55 |
| Paragraph spacing | 0 by default; a blank line adds a full 26.35 pt line (measured gap 37 pt descender to cap) | same |
| Measure | 520 pt = **65 characters** (CoreText; 64 to 65 counted in `rhythm-light.png`). Wide window: still 65, centred. Narrow 480 pt = 61, Wide 640 pt = 81. At 13 pt: 85; at 24 pt: 46 | 20 pt gutters: 362 pt on a 402 pt phone = 43 characters; 400 pt on a 440 pt phone = 50 |
| Headings | h1 25.5 / h2 21.25 / h3 18.0 / h4 to h6 17, all bold, line height 1.2; space before 1.0 em of the heading, after 0.5 em | same ratios |
| Measured heading space (with the usual blank lines) | above h2 59.5 pt, below 45.5; above h3 60, below 43; title to first line 50.5 | same model |

Convention ranges for comparison (rule 45, `CONV`/`EXPERT`/`STD`): about 60 to 75 characters, never above 80, outer bounds 45 to 90. Line height 1.2 to 1.45 by convention, 1.5 for WCAG AAA (rule 46, `CONV`/`STD`). These are craft conventions, not findings from studies; I lean on them only where the app is outside them.

## B. Findings (ranked: noticeable improvement divided by risk and taste-dependence)

### 1. Read All ignores the editor's line height, uses a different heading ladder and shows a blue link
- **Kind:** CONSISTENCY
- **Evidence:** `read-all-iphone-light.png` and `read-all-mac-light.png`: the "Granola" link is system blue (the only hue on the page). Wrapped lines in the iPhone render sit 20 pt apart (17 pt type, about 1.18), against the editor's 26.35 pt. Headings are 20 / 19 / 18 pt semibold, not 25.5 / 21.25 / 18 bold. The cause is `apple/ECPad/Views/ProjectReadAllView.swift:140`: `.lineSpacing(max(0, theme.editorLineHeight - theme.editorSize))`. `editorLineHeight` is a multiple (1.55), not points, so this computes `max(0, 1.55 - 17) = 0`. Line 151 builds its own heading sizes (`editorSize + (4 - level)`). The link colour comes from `SynthesisMarkdown.inline` attributed links taking the default tint. `NoteHistoryPane.swift:222` makes the opposite error: `editorSize * (lineHeight - 1)` added to the natural line (about 20 pt) gives about 29 pt, not 26.35.
- **Rule:** judgement (the brief says side panes reuse the editor). The blue link breaks the owner's monochrome rule.
- **Change:** line 140 → `.lineSpacing(max(0, theme.editorSize * theme.editorLineHeight - <natural line height of editorFont>))` (the same formula `EditorTables.swift:124` already uses); headings → `editorSize * h1Size/h2Size/h3Size` bold; links → `.tint(theme.mdLink.color)` and underline, as in the editor. Apply the same line-height formula in `NoteHistoryPane.swift:222`.
- **Size:** S
- **Could break:** `read-all-*` and history snapshots; no layout test found that pins Read All spacing.
- **Verdict:** CLEAR FIX

### 2. Inside an excerpt box, prose, table, caption and picture each start at a different left edge
- **Kind:** SPACING / CONSISTENCY
- **Evidence:** `excerpt-box-light.png`: picture flush with the box edge (0 pt inset, square bottom corners against a rounded box), table grid at 20 pt, table cell text at 32 pt, prose and "From" caption at 39 pt. `highlights-page-boxes-light.png`: the left padding to the prose is 38.5 pt while the visual top and bottom padding is about 29 pt. `phone-highlight-tables.png` (real iOS): the same 39 pt indent on a 400 pt-wide box leaves the quote 32 characters a line, and the small table's grid (20 pt) does not line up with the text above it (39 pt). Cause: `MarkdownHighlighter.swift:255-256` adds `excerptPad` (20) on top of the quote's own indent (`quoteParagraph`, lines 280-283: `space5 + quoteRuleWidth` = 19), which is meant for the rule that a box does not draw. Line 251 skips pictures entirely ("a picture keeps its place"). Tables start at `line.minX + excerptPad` (`MarkdownLayoutManager.swift:305-307`). `tasks/todo.md:3625` already notes that a picture in a box is not inset.
- **Rule:** judgement (one inner edge per container); rule 11 `APPLE` for the picture's corners inside the rounded box.
- **Change:** inside a box, drop the quote's 19 pt indent so prose and caption start at `excerptPad`. Place the table so its cell text aligns with the prose: grid at `excerptPad - tableCellPaddingX`, which lets the grid's hairlines hang into the padding, or grid at `excerptPad` and prose at `excerptPad + tableCellPaddingX`. Pick one and use it everywhere. Inset a picture by `excerptPad` on both sides, with radius = box radius minus the padding. Bullets in a box keep their gutter after the new edge, as in the column. Result in the Mac box: text 39 → 20 pt from the box edge (or 32 with the second option), picture 0 → 20.
- **Size:** M
- **Could break:** `ExcerptBoxTests`, `ExcerptBoxTableWidthTests`, `ExcerptBoxLongPageTests`, `PhoneHighlightTableTests`, `EditorImageTests` (picture geometry), and the snapshots `excerpt-*`, `highlights-page-*`, `highlight-table-*`, `phone-highlight-tables`. Wrapping inside boxes changes, so line-count assertions may move.
- **Verdict:** CLEAR FIX on alignment. The exact inner padding value is mildly TASTE.

### 3. The stray rule above a wide-table box is still there
- **Kind:** STATE (rendering)
- **Evidence:** `highlights-page-boxes-dark.png`: a brighter half-point line across the text column's width (x 371 to 890 pt) on the top edge of the wide box. At device row y=1011 the pixel value is 46 inside the column span and 24 (anti-aliased) outside it. The column's part of the box is filled square by the background pass, while the parts past the column are a rounded path clipped by x (`MarkdownLayoutManager.swift:217-238`, `excerptPanel` at 197-200). The two fills anti-alias the top edge differently. It is invisible in light mode (243 vs 255) and visible on black. `tasks/todo.md:3625` lists it as "to fix".
- **Rule:** judgement
- **Change:** draw a grown box in one rounded fill: skip the square column fill when `widePanel(box)` is non-nil. Alternatively, snap `panel.minY` and `maxY` to device pixels in both passes so both fill the same rows.
- **Size:** S
- **Could break:** `ExcerptBoxTableWidthTests` geometry, plus the `highlights-page-boxes-*` and `wide-table-*` snapshots.
- **Verdict:** CLEAR FIX

### 4. On the Mac the text-size control stops at 141%
- **Kind:** ACCESSIBILITY
- **Evidence:** `TypographyPreferences.swift:104`: `sizeRange = 13...24`. View › Make Text Bigger (⌘+) and Settings › Writing › Text both clamp there; 24 / 17 = 141%. iOS scales through `UIFontMetrics` (`Theme.swift:508`) and reaches the accessibility sizes, so this is Mac-only. The control is discoverable (View menu with standard shortcuts, plus Settings).
- **Rule:** 44 (`HARD` no Dynamic Type on macOS + `STD` WCAG 1.4.4 + `INFER`): the editor's own control should reach 200%.
- **Change:** `sizeRange` 13...24 → 13...34. Pair it with finding 5, or the line drops to 31 characters at 34 pt.
- **Size:** S
- **Could break:** `TypographyTests` (clamp bounds, `canMakeBigger`); Settings slider snapshots (`settings-writing-*`).
- **Verdict:** CLEAR FIX

### 5. The measure is fixed in points, so the line leaves the readable range at small and large sizes and at "Wide"
- **Kind:** TYPE
- **Evidence:** CoreText at the 520 pt measure gives 85 characters at 13 pt, 65 at 17, 55 at 20, 46 at 24 and 31 at 34. Line width Wide (640 pt) at 17 pt gives 81. The code comment at `Theme.swift:119` says "~72 characters", but it is 65.
- **Rule:** 45 (`CONV`/`EXPERT`; 80 is the WCAG 1.4.8 AAA cap, `STD`). 85 and 81 are over the 80 cap; 31 is under the 45 outer bound.
- **Change:** express each Line Width in em of the body size (Narrow 28.2, Medium 30.6, Wide 34 em, with Wide reduced so it stays at or under 75 characters), clamped to the pane minus gutters. Default stays 520 pt at 17 pt. Fix the comment to "~65 characters".
- **Size:** M
- **Could break:** everything that reads `editorMeasure` as a constant: `marginPaneMinimum` / `marginPaneSqueezed`, `windowMinWidth` (640, "measure + padding"), footer inset tests, overscroll and margin geometry tests, `TypographyTests` (defaults = tokens), and every Mac editor snapshot at non-default sizes (`editor-text-preferences-*`).
- **Verdict:** TASTE (light). The direction is clearly better, but it changes what the Line Width setting means.

### 6. Short notes (and Focus) render with the first line far down the window
- **Kind:** STATE / alignment. **Not confirmed: verify on the real app first.**
- **Evidence:** `window-note-aligned-dark.png`, the snapshot whose test comment says "the note beside it level with the list's title" (`PhoneNavigationSnapshotTests.swift:310-320`), shows the title "IM 2026 Thoughts" about 400 pt down a 625 pt window, while "All Notes" sits at about 38 pt. `window-journal-light.png` (a two-line note) is the same. `window-focus-light.png` (a long note, Focus) puts the title at about 242 pt rather than at `editorPadTop` 96. `window-open-light.png` (long note, sidebar shown) is correct, with the title at about 45 pt. The mechanism is the "room above the first line" overscroll in `EditorController.swift:1760-1800`. The note should open scrolled down by `room`. If the clip is scrolled before the inset has grown the document, a short document clamps the scroll to 0 and the room shows. `OverscrollTests` assert the right result in a harness, so this may be an artifact of the whole-window offscreen render.
- **Rule:** judgement (the owner's own alignment rule: `editorPadTopBesideList`)
- **Change:** if it reproduces, apply the clip scroll after the new inset (the document height) is set, or re-apply `keptClipY` on the next layout pass. Then add a whole-window test that reads the first line's y.
- **Size:** S to M
- **Could break:** `OverscrollTests`, `AutoDateScrollTests`, typewriter tests.
- **Verdict:** CLEAR FIX if real. I cannot tell from renders alone.

### 7. Headings sit almost halfway between the text above and below
- **Kind:** HIERARCHY / SPACING
- **Evidence:** `rhythm-light.png` and `editor-light.png`: above h3 59 to 60 pt, below 43 pt (ratio 1.37); above h2 59.5, below 45.5 (1.31). The gap between ordinary paragraphs is 37 pt, so the space under a heading is barely larger than a paragraph break. In `meeting-note-light.png`, "Transcript" (h2) followed by "Partnership structure" (h3) stacks to about 79 pt baseline to baseline. Tokens: `headingSpaceBefore` 1.0 em, `headingSpaceAfter` 0.5 em (`Theme.swift:145-146`), plus a full blank line on each side.
- **Rule:** judgement (a heading should sit closer to what it introduces). No rule in section A.
- **Change:** `headingSpaceBefore` 1.0 → 1.75 em. That makes h3 about 73 pt above against 43 below (1.7:1) and h2 about 75 against 45.5. Keep `headingSpaceAfter` and the full blank line under a heading: `HeadingSpacingTests.testBlankLineUnderHeadingKeepsItsHeight` pins the owner's earlier report, and 0.2 em was rejected on 2026-10-15. Optionally drop the space before a heading that directly follows another heading.
- **Size:** S
- **Could break:** `HeadingSpacingTests.testHeadingHasMoreSpaceBeforeThanAfterAndAGapWithoutBlankLine`, `TypographyTests.testChangeKeepsTheFirstVisibleCharacterAndTheSelection`, `AutoDateScrollTests`, the `editorPadTopBesideList` alignment (it subtracts `leadingSpaceBefore`, so it should follow), and the `rhythm-*`, `heading-title-*`, `editor-*` and `window-*` snapshots.
- **Verdict:** TASTE (he has tuned this twice)

### 8. h3 is nearly indistinguishable from a bold body line
- **Kind:** HIERARCHY
- **Evidence:** h3 is 18.0 pt bold and a `**bold**` line is 17 pt bold. In `transcript-expanded-light.png`, "Therapy" (h3) and "Key points" (bold line) read as the same level. In `meeting-note-light.png`, "Partnership structure" (h3) and "Me:" (bold) are hard to tell apart. Journal day headings are h3. The ladder steps are 1.20, 1.18, 1.06.
- **Rule:** judgement
- **Change:** `h3Size` 1.06 → 1.15 (19.6 pt). That gives an even ladder of 1.5 / 1.25 / 1.15 / 1.0.
- **Size:** S
- **Could break:** the heading snapshots, `HeadingSpacingTests` (space is in em of the heading, so it grows slightly), and auto-date tests on level-3 journals.
- **Verdict:** TASTE

### 9. The footer sits about 8.5 pt to the right of the text column
- **Kind:** ALIGNMENT
- **Evidence:** `footer-edited-light.png`: "12 words" starts at 190 pt while the text column starts at 181 pt; "Edited 5 min ago" ends 8.5 pt past the column's right edge. `window-open-light.png` shows the same 8.3 pt offset. `StatusBar` (`NotePane.swift:279-283`) centres the column in its own full width. The editor centres it in the text view's width, which is narrower when the scroll view shows a legacy scroller (17 pt; `tasks/lessons.md` 2026-11-01 notes the test host does). Real users get this with a mouse attached or with Show scroll bars set to Always.
- **Rule:** judgement (DESIGN.md: "the footer aligns to it")
- **Change:** derive the footer's left and right from the editor's actual content width (the text view's frame, or the clip view's width minus the scroller), not from the pane's GeometryReader.
- **Size:** S
- **Could break:** the "text column = footer inset" test (`tasks/todo.md:648`); the `footer-*` and `window-*` snapshots.
- **Verdict:** CLEAR FIX

### 10. Four corner radii for blocks in one column
- **Kind:** CONSISTENCY
- **Evidence:** code block `radiusMd` 6 (`MarkdownLayoutManager.swift:769`), table `tableRadius` 8, picture `drawerRowRadius` 8 (`:457`), excerpt box `glassBlockRadius` 12 (`:235`, `:793`). They are visible together in `highlights-page-boxes-*`, `excerpt-box-*` and `editor-*`.
- **Rule:** 11 (`APPLE`, concentric nesting) applies to the picture and table inside a box; otherwise judgement.
- **Change:** one top-level block radius for code, table, picture and box. I suggest `radiusLg` 10. Nested content (a table or picture in a box) gets 10 minus its inset, with a floor of 4.
- **Size:** S
- **Could break:** the snapshots only.
- **Verdict:** CLEAR FIX on having one value; the value itself is TASTE.

### 11. On iPhone a wide-table box runs to the screen edge
- **Kind:** SPACING / PLATFORM-FIT
- **Evidence:** `phone-highlight-tables.png`: the third and fourth boxes start at x = 0 with their rounded corners touching the display edge. The quote and small-table boxes keep the 20 pt gutter. On the Mac a wide box bleeds evenly beyond the measure on purpose (`highlights-page-boxes-light.png`), but its "From" caption stays at the text column (293 pt) rather than at the box's inner edge (63 pt).
- **Rule:** judgement; rule 27 (`APPLE`, compact width, no display-specific metrics) is relevant to the phone.
- **Change:** on compact width, clamp a grown box to `editorPadXCompact` on both sides. The table already scrolls inside it. On the Mac, leave the caption: moving it outside the text container is not cheap. Mention it to the owner instead.
- **Size:** S to M
- **Could break:** `PhoneHighlightTableTests`, `ExcerptBoxTableWidthTests`.
- **Verdict:** CLEAR FIX (phone gutter)

### 12. With paragraph spacing on, every list item gets paragraph space
- **Kind:** SPACING
- **Evidence:** `editor-text-preferences-light.png` (Medium spacing) shows bullets, numbers and tasks each separated by about a half line, so a tight checklist reads as loose paragraphs. The cause is `listParagraph` (`MarkdownHighlighter.swift:339-343`) applying `spaceAfter`. DESIGN.md states this as intended ("after body, list and quote lines").
- **Rule:** judgement
- **Change:** list items get `paragraphSpacing` 0, and the last item of a run gets `spaceAfter`.
- **Size:** S
- **Could break:** `TypographyTests` paragraph-spacing assertions; `editor-text-preferences-*`.
- **Verdict:** TASTE (light)

### 13. Contents outline truncates the long titles it was built to show
- **Kind:** STATE
- **Evidence:** `note-panel-contents-light.png`: the fixture row "A longer meeting title that wraps naturally" renders as "A longer meeting title that wraps natu…". `NoteInspector.swift:237-238` sets `lineLimit(1)` and tail truncation in a 280 pt panel.
- **Rule:** judgement (an outline row should be identifiable on its own)
- **Change:** `lineLimit(2)`, with the row height as a minimum rather than fixed (`outlineRowHeight` 28).
- **Size:** S
- **Could break:** the `note-panel-contents-*` snapshots; outline keyboard navigation tests if they assume a fixed row height.
- **Verdict:** CLEAR FIX

### 14. Each transcript turn draws its own short quote rule
- **Kind:** CONSISTENCY
- **Evidence:** `transcript-expanded-light.png`: eleven separate 3 pt rule segments with gaps, one per turn, separated by blank lines. This reads as a dashed line rather than one quoted transcript. It is faithful to the Markdown (each turn is its own `>` paragraph).
- **Rule:** judgement
- **Change:** in a folded excerpts or transcript region, draw one continuous rule across consecutive quote paragraphs and the blank lines between them.
- **Size:** M
- **Could break:** `ExcerptsFoldTests` and the transcript snapshots.
- **Verdict:** TASTE

One line outside my area: margin notes at rest are 50% opacity, about 2.3:1 for the text (`margins-light.png`). Increase Contrast restores full opacity, so rule 52 is met, but the AI-surfaces reviewer should weigh it.

## C. Already good: leave alone

- **Measure.** The 520 pt centred column gives 65 characters at the default, inside the 60 to 75 target, and stays 65 at any window width. The phone's 43 to 50 characters is right for a phone.
- **Secondary text contrast.** Every secondary text token passes on its surface:
  - footer, quote text and list markers: gray600 on white 5.33:1, gray500 on black 7.55:1
  - excerpt caption: 4.8:1 in light and dark
  - checked-task text: 3.45:1 light and 3.94:1 dark, both raised to 4.5:1 or better by the Increase Contrast pairs (rule 52)
  - focus-mode dim: 2.07:1, the same, and it is meant to recede
- **Selection.** Gray selection is 1.41:1 against white and 2.26:1 against black. That is about what the system's blue selection gives against white, and selected text stays ink.
- **Caret.** A 2 pt, draw-only ink caret that takes heading height on a heading line (`caret-heading-*`).
- **Lists.** Hanging indents land exactly under the text; task boxes sit at the column edge and bullets in the gutter (`task-check-*`, `editor-*`). The empty-item line height fix holds.
- **Tables.** Bold header above a hairline, 0.5 pt rules, 12/8 cell padding on the 4 pt grid, horizontal scroll with a visible bar on the phone (`phone-editor-table-light.png`), and alignment taken from the Markdown.
- **Dark mode.** True black with gray800 panels keeps code, boxes and tables legible. Highlight yellow measures 6.0:1 in dark.
- **Margin layout.** Notes are top-aligned with their paragraph, with 16 pt gaps (`margins-*`).
- **Chrome.** It recedes while writing: Focus removes everything but the traffic lights, and Typewriter's sentence and paragraph dimming have Increase Contrast fallbacks.

## D. Decisions for the owner

1. Should the note column be glass like the sidebar? I recommend no: Apple's own rule (rule 1, `APPLE`) keeps glass out of the content layer, and arbitrary text under translucency is where 2026 legibility complaints concentrate.
2. Is 1.55 line height staying? It is above the 1.2 to 1.45 convention (`CONV`) but meets WCAG AAA's 1.5 (`STD`). I recommend keeping it; it suits Helvetica Neue's large x-height at 65 characters.
3. Should a single blank line between paragraphs be a full line (26 pt, so paragraphs look double-spaced) or about three quarters of a line? I recommend leaving the default and pointing him to Blank Lines: Half if the page ever reads gappy.
4. The selection bar's Comment, Code, Highlight and Link buttons are icons only, while his rule is labeled buttons. Should the two non-standard ones (Comment, Highlight) carry words? I recommend yes for those two, and keeping B / I / S as glyphs.
5. Should headings get more room above (finding 7) and h3 one step larger (finding 8)? I recommend both, previewed together on a real journal before committing.

## E. Files each fix touches (for non-colliding branches)

| Branch | Findings | Files |
|---|---|---|
| side-panes | 1 | `Views/ProjectReadAllView.swift`, `Views/NoteHistoryPane.swift` (maybe `Model/ProjectSynthesis.swift` for link styling) |
| boxes | 2, 3, 10, 11 | `Editor/MarkdownLayoutManager.swift`, `Editor/MarkdownHighlighter.swift` (`styleExcerptBoxes`, picture skip), `Editor/EditorImages.swift`, `Editor/EditorTables.swift` (radius), `Theme/Theme.swift` (radius token); tests `ExcerptBox*Tests`, `EditorImageTests`, `PhoneHighlightTableTests` |
| type-scale | 4, 5, 7, 8, 12 | `Theme/TypographyPreferences.swift`, `Theme/Theme.swift` (`headingSpaceBefore`, `h3Size`, measure comment), `Editor/MarkdownHighlighter.swift` (`listParagraph`), `Views/TextSettings.swift` (slider range); tests `TypographyTests`, `HeadingSpacingTests` |
| footer | 9 | `Views/NotePane.swift` (`StatusBar`), possibly `Editor/EditorController.swift` to expose the content width |
| first-line | 6 | `Editor/EditorController.swift` (`updateInset`), `Model/AppModel.swift:1595-1598`; tests `OverscrollTests`, `PhoneNavigationSnapshotTests` |
| outline | 13 | `Views/NoteInspector.swift` |
| transcript-rule | 14 | `Editor/MarkdownLayoutManager.swift` (quote rule drawing) |

**Collisions:**
- **boxes** and **type-scale** both touch `MarkdownHighlighter.swift` and `Theme.swift`; land one, then rebase the other.
- **transcript-rule** and **boxes** both touch `MarkdownLayoutManager.swift`.
- **footer** and **first-line** may both touch `EditorController.swift`.

The other branches are independent.
