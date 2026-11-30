# EC Pad design review: the Mac window and getting around (build 153)

Evidence: the 2× PNGs in `apple/build/snapshots/` (1 pt = 2 px; measurements are taken from the pixels with PIL, not by eye), plus the code. Offscreen snapshots draw glass as its solid fallback or as a flat gray, so I could not see real translucency in any of them. Wherever glass behaviour matters I reasoned from the code and say so.

## A. Overall impression

1. The window looks calm and native: a monochrome three-column layout like Notes, a solid white or black writing column, and one labelled Claude button. Nothing shouts.
2. Up close, the craft is uneven. Three things a designer would spot at once: the sidebar's Projects | Folders switcher does not show which half is selected; Home's cards sit 8 pt further in than every other list; and the Settings row at the bottom of the sidebar sits out of line with the rows above it.
3. Hierarchy in the list column changes with what it shows. A folder's title is 13.5 pt and looks the same as its own "Today" header, while a project's title in the same column is 17.5 pt.
4. Several places say the same thing twice: "Not in a project" as both the title and the chip, "Yesterday" over a card dated "Fri", a link card that shows its URL three times, and each Settings pane repeating its tab name.
5. Most fixes are small, objective and touch only a few tokens or views. The bigger questions are taste or product calls: the duplicates on Mac Home, the length of the menu bar, and glass on glass.

## B. Findings (ranked by how noticeable the gain is, divided by risk and taste)

### 1. The Projects | Folders switcher and the filter chip draw "selected" in the same gray as "not selected"
- **Kind:** STATE / CONTRAST
- **Evidence:** A row of pixels sampled across the switcher:
  - `window-three-columns-light.png` (Folders is the selected space): both halves are (236,236,236).
  - `mac-home-dark.png`: both halves are (47,47,47).
  - `window-glass-light.png`: the selected half is 236 against a 240 capsule, about 1.07:1.
  - Both labels are 11.5 pt medium in the same ink, so the only cue is a fill that does not differ.
  - Cause: the capsule's glass falls back to `rowHighlight` (ThemeGlass.swift:39, applied at SidebarView.swift:552), and the selected segment is filled with that same `rowHighlight` (SidebarView.swift:573). In real glass, the selected half is a `rowHighlight` patch over translucent glass on the sidebar material. I could not measure that from a snapshot.
  - The same fault is in `MutedChip`: selected uses `rowHighlight` and unselected uses `fieldBg`, and both are gray150/gray800 (Theme.swift:397 and :401, ProjectChipViews.swift:23). In `not-in-project-mac-off-light.png` and `-on-light.png` the "Not in a project" chip changes only its text, from #6b6b6b regular to ink medium.
- **Rule:** 53 `APPLE`/`STD` (state not by colour alone); 51 `STD` (3:1 for control boundaries).
- **Change:**
  - Switcher, selected segment: fill gray150/gray800 → `mainBg` (white / #000) with a 0.5 pt `mdHr` hairline, and the label weight medium → semibold.
  - Switcher, unselected label: textPrimary → textMuted.
  - Chip, selected: add a 1 pt `iconFg` outline, or use an ink fill with `accentFg` text. The fill stays `fieldBg` either way.
- **Size:** S
- **Could break:** every Mac snapshot that shows the sidebar (`window-*`, `sidebar-*`, `mac-*`, `no-inbox-sidebar-*`), the iPhone drawer baselines, and `not-in-project-*` and `sort-*`.
- **Verdict:** CLEAR FIX

### 2. A disabled large primary button (Unlock) is unreadable without glass, and turns system-accent blue when enabled
- **Kind:** CONTRAST / CONSISTENCY
- **Evidence:**
  - `window-locked-password-light.png`: the disabled "Unlock" label is (182,182,182) on a (245,245,245) capsule, 1.9:1. The dark version is 2.3:1.
  - `primary-action-solid-light.png`, second row: the large solid primary is a gray system capsule whose disabled label nearly disappears. The small solid primary in the first row is an ink rounded rectangle, so the two do not match.
  - Cause: ThemeGlass.swift:169–170. Without glass, `large` falls through to `.borderedProminent`, which has no `.tint(theme.accent)`. So with Reduce Transparency the enabled Unlock and Choose Folder… buttons take the system accent colour (blue unless the user picked Graphite), and AppKit dims the disabled label to about a fifth. The 2026-11-12 fix (`DisabledPrimaryCapsule`) covers only the glass path (line 157).
- **Rule:** the owner's rule that a primary button's label stays readable when disabled; 49 `APPLE`/`STD` (4.5:1); monochrome.
- **Change:**
  - Whenever the button is disabled, use `DisabledPrimaryCapsule`, glass or not (textMuted on rowHighlight, 4.5:1).
  - The solid large enabled path becomes `PrimaryButtonStyle` at `largeControlHeight` in a capsule at `uiSize`: an ink fill with `accentFg`.
- **Size:** S
- **Could break:** `primary-action-solid-*`, `window-locked*` and `settings-*` baselines that show a large primary.
- **Verdict:** CLEAR FIX

### 3. Home never marks the open note
- **Kind:** STATE
- **Evidence:**
  - `window-open-light.png`: Home is selected in the sidebar and "Harbor Notes" is open in the editor, but its Home card is drawn exactly like the others.
  - In a folder list the open note's card gets the `rowHighlight` fill and the `iconFg` hairline (`window-three-columns-light.png`).
  - Cause: PhoneHomeView.swift:43 calls `NoteCardSections(cards:)` without `selectedPath`. ListColumn.swift:179 passes it.
- **Rule:** 17 `APPLE` (every pane that leads to the detail keeps a persistent selection).
- **Change:** on the Mac and iPad, pass `selectedPath: model.selectedSheet`, with the same guard as `NotesListView.selectedPath`. The iPhone, which pushes the note, stays as it is.
- **Size:** S
- **Could break:** `mac-home-*`, `window-open-*` and `window-glass-*` baselines.
- **Verdict:** CLEAR FIX

### 4. Hovering Home, All, Insights or a theme row shows a "…" that opens an empty menu
- **Kind:** STATE
- **Evidence:**
  - From code only; no snapshot shows hover.
  - `DrawerRow` draws the hover `Menu` whenever `hovering` is true (SidebarRows.swift:126–139) and adds 24 pt of trailing padding (:112).
  - Home, All, Insights, Highlights, Markup and the Themes rows pass `menu: { EmptyView() }` (SidebarView.swift:159–192 and :397).
  - Result: an unlabelled glyph that does nothing appears on hover, and a long title re-truncates as the pointer crosses it.
- **Rule:** judgement; the owner's "no mystery icons"; 36 `APPLE` (a menu holds real items).
- **Change:** draw the hover "…" and add the extra padding only when the row has a menu, for example `MenuContent.self != EmptyView.self`, or a `hasMenu` flag.
- **Size:** S
- **Could break:** nothing visible in the baselines; hover is not snapshotted.
- **Verdict:** CLEAR FIX

### 5. Home's cards sit 24 pt in from the column edge; every other list uses 16 pt
- **Kind:** SPACING
- **Evidence:**
  - From the list column's divider (x = 440 px): the card edge in a folder list (`window-three-columns-light.png`) is at 472 px, which is 16 pt.
  - Home's card edge (`window-open-light.png`, `mac-home-dark.png`) is at 488 px, which is 24 pt, and the right side matches.
  - Cause: Home is a plain `List` (PhoneHomeView.swift:26, :59). On macOS it adds about 8 pt of its own content margin on top of `HomeRow`'s `pageGutter` (:222). The Mac's folder lists use a `LazyVStack` padded by `pageGutter` (ListColumn.swift:192).
- **Rule:** judgement (one gutter token for one column; `pageGutter` says "one leading/trailing inset for Home tiles, list headers and note cards").
- **Change:**
  - Mac Home → render through the same ScrollView + LazyVStack path as `NotesCardStack`. The Mac needs neither swipes nor pull-to-refresh.
  - Fallback: zero the List's horizontal content margins on macOS.
  - Card inset: 24 → 16 pt.
- **Size:** S–M
- **Could break:** `mac-home-*`, `window-open-*`, `window-glass-*`, `home-*-scan` baselines; the Home UI tests if they query List rows.
- **Verdict:** CLEAR FIX

### 6. The sidebar footer and the folder counts are out of line with the rows above
- **Kind:** SPACING
- **Evidence:** measured in `window-three-columns-light.png`.
  - Footer:
    - Row icons start at 19 pt and row titles at 46 pt.
    - The Settings gear starts at 17 pt and its label at 40.5 pt, 5.5 pt left of every title above.
    - The version line starts at 17 pt.
    - Cause: SidebarView.swift:435 pads by `drawerInset + space3` (20 pt) and uses `Label`'s default spacing, not the row's icon frame (`drawerIconSize + space2`) and `space3` gap. The version line has the same padding at :533.
  - Folder counts:
    - "Personal 2" and "Work 3" put their counts at 180 pt, but "Clients 1" puts its count at 203.5 pt, because only rows with a disclosure chevron reserve `space6` (SidebarRows.swift:112).
    - Counts in one list therefore do not form a column.
- **Rule:** judgement (alignment).
- **Change:**
  - Settings row: lay it out with `DrawerRow`'s geometry (icon frame 19 pt, `space3` gap, leading `drawerInset + drawerRowPadX` = 18 pt).
  - Version line leading: 20 → 18 pt.
  - `FolderSidebarRow`: always reserve the chevron's 24 pt (a `reservesDisclosure` flag on `DrawerRow`).
- **Size:** S
- **Could break:** every baseline that shows the sidebar footer or nested folders.
- **Verdict:** CLEAR FIX

### 7. The list column's title and section headers change style with what it shows
- **Kind:** HIERARCHY / TYPE
- **Evidence:**
  - Folder or All title vs its own headers:
    - "Work" and "All Notes" are 13.5 pt semibold (`uiSizeTitle`, ListColumn.swift:349).
    - The date headers under them ("Today", "Yesterday") are 13 pt semibold in the same ink (NoteCard.swift:134, :158).
    - In `window-three-columns-light.png` and `not-in-project-mac-off-light.png` the column's title and its first section header look alike.
  - Project title: in the same column, "Deal" is 17.5 pt semibold (ProjectColumn.swift:188, `project-column-light.png`).
  - Project section headers:
    - "Docs" is 13 pt semibold (ProjectMasterDocCards.swift:21).
    - "Items" is 13.5 pt medium (`SectionTitle`, KeyboardShortcutsView.swift:59, used at ProjectColumn.swift:216).
    - Two sibling headers, two styles.
  - Overall, the 13 pt and 13.5 pt sizes cannot be told apart, but they are used as if they mark different levels.
- **Rule:** judgement (consistency, hierarchy); macOS type ramp (B1 Typography: Body 13, Title 3 15, Title 2 17).
- **Change:**
  - `NotesScopeHeader`: `uiSizeTitle` 13.5 semibold → `aiWindowTitleSize` 17.5 semibold, as the project title. Consider renaming the token to `columnTitleSize`.
  - "Items": use the "Docs" style (13 semibold).
  - Leave `uiSizeTitle` for the shortcuts sheet and Home's tiles only.
- **Size:** S
- **Could break:** every list-column baseline (`window-*`, `list-*`, `not-in-project-*`, `sort-*`, `folder-pdfs-*`, `project-*`); the sticky header gets about 5 pt taller.
- **Verdict:** CLEAR FIX for matching titles to titles and headers to headers. The 17.5 value is a mild TASTE call.

### 8. The project's Docs rows: the times do not line up, and the header is indented on the overview
- **Kind:** SPACING / WORDING
- **Evidence:**
  - Times:
    - In `project-column-light.png` My Doc's "2:33 PM" ends at 240 pt and AI Doc's at 262 pt.
    - In `window-project-columns-light.png` the gap is the same 22 pt.
    - Cause: My Doc's hover menu is always laid out and hidden with `opacity(0)` (ProjectMasterDocCards.swift:121), so it takes room in that row only.
  - Header: on the detail overview (`window-project-columns-light.png`, `sidebar-project-status-light.png`), "Docs" sits 4 pt right of the title "Deal" and of the card's edge (`.padding(.horizontal, space2)` at :22). In the project column both are padded, so they match there.
  - Status chip: `sidebar-project-status-light.png` shows a lowercase "active" chip beside the title. `ProjectStatus.title` is lowercase (ProjectFile.swift:526–531) and is also used to parse the file, while every other label in the app is capitalised.
- **Rule:** judgement.
- **Change:**
  - Times: put the hover "…" in an overlay that replaces the chevron on hover, or reserve its width in every row.
  - Header: drop the 4 pt padding where the page header has none.
  - Status chip: add a `displayTitle` ("Idea", "Active", "On hold", "Done") for the chip and menu, and keep `title` for parsing.
- **Size:** S
- **Could break:** `project-*` baselines (Mac and iPhone); the ProjectStatus parsing tests if `title` is touched by mistake.
- **Verdict:** CLEAR FIX

### 9. "Not in a project" is said twice, and so is its count
- **Kind:** WORDING
- **Evidence:**
  - `not-in-project-mac-on-light.png`: the header reads "Not in a project · 2 notes" and right under it the selected chip reads "Not in a project 2".
  - `sort-done-mac-light.png` does the same with 3.
  - The chip's text and number are 2 pt apart (`space1`, ProjectChipViews.swift:13), so they read as "project2".
  - Sources: header AppModel.swift:8495; chip ListColumn.swift:274.
- **Rule:** the owner's "say it once".
- **Change:**
  - While the filter is on, the chip drops its count. It is the off switch and the header already counts.
  - Chip text-to-count spacing: `space1` → `space2`.
- **Size:** S
- **Could break:** `not-in-project-*` and `sort-*` baselines (Mac and phone); a test that reads the chip's accessibility label "Not in a project, N" (keep that label).
- **Verdict:** CLEAR FIX

### 10. Cards and results that repeat themselves
- **Kind:** WORDING / HIERARCHY
- **Evidence:**
  - (a) Day:
    - Under "Yesterday" the card's date reads "Fri" (`mac-home-dark.png`, `window-three-columns-light.png`), so the day is said twice and the time is lost.
    - Cause: `NoteDates.card` gives today a time and the rest of the week a weekday (NoteDates.swift:111–116).
  - (b) Search:
    - The first result's preview begins with its own title: "Sleep log Insomnia notes: …" (`search-meaning-light.png`; SearchPanel.swift:135/164 flattens the raw snippet).
    - The "By meaning" card shows two dates, "Oct 3, 2026 · Insomnia…" in the preview and "2:31 PM" below it (:140).
  - (c) Link card:
    - In `project-column-light.png` the link card reads "example.com/report" / "https://example.com/report" / "example.com", plus a "Link" chip and a link glyph.
    - Cause: ProjectArtifacts.swift:60 uses the URL as the preview when there is no description.
- **Rule:** information scent, B4 `EXPERT` (summary text adds detail rather than repeating the title); the owner's "say it once".
- **Change:**
  - (a) Under Today and Yesterday the card shows its time; weekday only for older days this week.
  - (b) Strip a leading title from search snippets, as card previews already do. A meaning hit shows its passage day once, as its meta, not in the preview.
  - (c) No preview line when the link has no description; the meta shows the date added, as other cards do.
  - The "Link" and "Granola" kind chips repeat the glyph; dropping them is TASTE.
- **Size:** S each
- **Could break:** NoteDates unit tests; the Home, list and search baselines; the project baselines.
- **Verdict:** CLEAR FIX for (a), (b) and (c)'s preview. TASTE for the kind chip.

### 11. The mic and compose buttons swap places when the sidebar hides
- **Kind:** CONSISTENCY
- **Evidence:**
  - With the sidebar open the title row reads sidebar … mic, compose (`window-three-columns-light.png`).
  - With it closed it reads sidebar, compose, mic (`window-project-columns-light.png`, `window-project-rail-narrow-light.png`).
  - Cause: MacShell.swift:142–147.
- **Rule:** judgement (the same controls keep their order; rule 28's spirit, "nothing jumps").
- **Change:** closed order → sidebar, mic, compose.
- **Size:** S
- **Could break:** `window-project-*`, `window-closed-*`, `window-focus-*` and `title-row-*` baselines.
- **Verdict:** CLEAR FIX

### 12. Menus: grouping, names, and one note with two different menus
- **Kind:** CONSISTENCY / WORDING
- **Evidence (ECPadApp.swift and the menu code):**
  - File (:123–167) has about 20 app items before the system's Close and print items:
    - New Note, New Project…, Today's Journal Entry
    - Save, Import from Link…, Add Files to Project…
    - Rename…, Duplicate, Show History…, Add to Project ▸, Move to Folder ▸, Pin Note, Move to Trash, Send to Notion…, Analyze Session with Claude
    - Move Library to iCloud…, Draft with Claude…, Record Voice Memo…, Send to Personal OS
    - Change Library Folder…
    - "Draft with Claude…", "Record Voice Memo…" and "Send to Personal OS" sit between the two library commands, so neither group reads as a group.
  - View (:169–243) has 19 app items before the system's full-screen items.
  - Help has "Copy version" in sentence case (:304); every other item is Title Case.
  - The same command has three names:
    - "Show History…" in File
    - "History…" in a card's menu (NoteSettings.swift:331)
    - "Show History" on the shortcuts sheet
  - The same note has two menus:
    - A card's right-click menu has 10 items: Open Beside, Pin Note, Add to Project ▸, Move to Folder ▸, Rename…, Duplicate, Split into Notes…, Share ▸, History…, Move to Trash (NoteSettings.swift:322–333).
    - Its row under the sidebar's Pinned or Last 7 Days has 4, in a different order and with different words: "Pin" first, then Open Beside (SidebarRows.swift:184–199).
- **Rule:** 36 `APPLE` (short context menus; items also reachable in the main UI); 20 `APPLE` (the menu bar is the complete command list); the owner's limit of about 9 items.
- **Change:**
  - Regroup File with dividers:
    - New
    - Save, Import from Link…, Add Files to Project…
    - note commands
    - Draft with Claude…, Record Voice Memo…, Send to Personal OS, Analyze Session
    - Move Library to iCloud…, Change Library Folder…
  - Rename "Copy version" → "Copy Version".
  - One name for History everywhere: "Show History…".
  - The sidebar note row uses `NoteActionsMenu(rowExtras: true)`, so a note has one menu wherever it is.
  - How long the menu bar may be is in D2.
- **Size:** M
- **Could break:** menu tests that assert titles or order (`NoteMenuPolicy` tests), shortcut-sheet tests, the build-60 lesson (no `@Environment` in `AppCommands`).
- **Verdict:** CLEAR FIX for grouping and wording. Length is in D2.

### 13. Settings: each pane repeats its own name, labels mix two cases, and one link is blue
- **Kind:** WORDING / PLATFORM-FIT
- **Evidence:**
  - Repeated pane name: the General tab opens with a section header "General" (`settings-general-light.png`), Writing with "Writing", Privacy with "Privacy", Claude with "Claude" and Granola with "Granola" (SettingsView.swift:156, :178, :187, :195; AISettingsSection). The window's toolbar tab already says it.
  - Mixed case in one form:
    - "Require Password" / "Unlock with"
    - "Folders to Sync" / "Import style"
    - "Open at Login" / "Enable for this library"
    - "Claude API key" / "Reading model"
  - Blue link: "Get a key" is in system accent blue (AISettingsSection.swift:41, `settings-claude-light.png`).
  - Version, said three times: Settings › General shows the version as its first row, and so do the sidebar footer and Help › Copy version.
- **Rule:** the owner's "say it once"; monochrome; consistency (case is `CONV`).
- **Change:**
  - Mac panes: no section header when it equals the pane's title.
  - Case: pick one for row labels. I recommend sentence case, as System Settings uses, while keeping Title Case for buttons and menu items.
  - Link: `.tint(textPrimary)`.
  - Version: see D5.
- **Size:** S
- **Could break:** all `settings-*` baselines and any test matching label strings.
- **Verdict:** CLEAR FIX for the header, the link and consistent case. TASTE for which case.

### 14. Glass on glass, and fixed grays on a see-through sidebar
- **Kind:** PLATFORM-FIT / CONTRAST
- **Evidence:**
  - From code only; the snapshots render glass flat.
  - Glass on glass: the sidebar, list and Claude pane sit on the system sidebar material (`SidebarMaterial`, ThemeGlass.swift:95–98), and on top of it sit more `glassEffect` controls:
    - the switcher (SidebarView.swift:552)
    - Home's tiles (PhoneHomeView.swift:208)
    - the project box and its suggestions (ProjectBox.swift:142, :181)
    - the project "+" (ProjectColumn.swift:572)
    - and inside a sheet, search's highlighted row (SearchPanel.swift:274)
  - Fixed grays: all sidebar and list text uses fixed tokens (textPrimary #0d0d0d, textMuted #6b6b6b, iconFg #5d5d5d; SidebarRows.swift:69–81), not vibrant label styles.
    - textMuted passes on the flat fallback: 5.1:1 on gray50 and 7.6:1 dark on black.
    - At the system's "more clear" end over a mid-gray wallpaper it would be about 2.0:1 on #a0a0a0 in light. That is arithmetic on a guessed backdrop, not a measurement.
- **Rule:**
  - 2 `APPLE`: no glass stacked on glass.
  - 3 `APPLE`: custom glass limited to the few most important elements.
  - B2 pitfall 5, `APPLE`: vibrant labels on materials; a fixed gray is Apple's "incorrect" example.
  - 10 `APPLE`: test both ends of the slider.
- **Change:**
  - Controls on the sidebar or list material draw `ecGlass(.control)`'s solid fill (rowHighlight/fieldBg) instead of `glassEffect`, keeping glass for the title-bar Claude button.
  - Text on that material uses `.primary`/`.secondary` hierarchical styles, which take vibrancy, when `drawsGlass` is on, and the tokens otherwise.
  - Verify live at both slider ends, light and dark, before committing.
- **Size:** M
- **Could break:** the glass snapshots (`window-glass-*`, `glass-tokens-*`, `title-row-glass-*`) and the iPhone Home tiles, which share `CaptureTile`.
- **Verdict:** TASTE. The owner likes this glass; this change keeps the see-through columns and only removes glass layered on them.

### Outside my area (one line each)
- `window-glass-*` and `window-project-rail-narrow-light.png` show the note's title vertically centred, about 345 pt down a 556 pt column. It may be the snapshot's scroll position; the editor reviewer should check.
- In `window-glass-*` the Claude pane's disabled "Add to Note" and "Write It Up" labels are close to invisible, against the owner's rule on disabled labels (Claude-pane reviewer).

## C. Already good, leave alone

- Sidebar rows are 30 pt (inside the HIG's 28–36), with one outline icon family at 15 pt, a soft hover and a clear selected fill. The keyboard and drop rings are an ink 2 pt outline (`sidebar-project-drop-dark.png`), and Increase Contrast variants exist for the muted, rule and selection tokens.
- The writing column is solid white or true black with no glass, which matches research rule 1. The sidebar and list use the system's behind-window sidebar material, which follows the window's active state.
- Note cards have a clear selected state (fill plus a dark hairline), share one card everywhere, and the sticky list header carries the scope and count.
- Title-bar targets are 28 × 28 pt. The Claude button is the one labelled, prominent control. Search echoes the query when nothing matches. ⌘K is shown in the Search row.
- Settings are a standard grouped `Form` in a `TabView` with seven tabs, opened by ⌘, via `SettingsLink`.
- Context menus on project rows (6 items) and folder rows (4) are short and mark Move to Trash as destructive.
- The custom title row (traffic lights, then the sidebar, mic and compose glyphs) gives the Notes-like look. Moving to a system toolbar (rules 19–21, 23) would be a large change for a polish pass; I would not.

## D. Decisions for the owner

1. **Mac Home repeats the window.** The New Note and Record tiles do what the title bar's compose and mic do, about 250 pt away. "See All Notes" is the sidebar's All. On Home, the sidebar's Last 7 Days lists the same notes as Home's cards. Cut the Mac tiles and "See All Notes" (the iPhone keeps both)? Recommendation: yes. Keep Last 7 Days, which earns its place everywhere except Home.
2. **Apply the "about 9 per menu" rule to the menu bar?** Today File has about 20 app items and View 19. Apple treats the menu bar as the complete command list. Recommendation: keep every command and regroup so no group runs past about five (finding 12). Bring only the card context menu from 10 to 9 by dropping Duplicate, which stays in File with ⌘D.
3. **Empty Projects: hide or explain?** With no projects the sidebar shows "Collect notes, links and files from anywhere." (SidebarView.swift:243–249), against "hide empty states". But the "+" is hover-only, so hiding the sentence leaves no visible way to start a project. Recommendation: drop the sentence and keep the "+" visible while there are no projects.
4. **App-specific Appearance (System / Light / Dark).** It is in Settings › Writing and in the iPhone menu. Apple's rule 37 says not to offer one. Recommendation: cut it unless you actually switch it; true-black dark mode is a token and does not need the switch.
5. **The version is shown in three places:** the sidebar footer, Settings › General and Help. Recommendation: keep it in Settings › General and in Help › Copy Version, and drop the sidebar line. Your build checks still have Settings and the menu.

## E. Files each fix touches, grouped into branches that do not collide

- **Branch A, sidebar chrome (findings 1 switcher half, 4, 6, 11):** `Views/SidebarView.swift`, `Views/SidebarRows.swift`, `Views/MacShell.swift`.
- **Branch B, primary button (2):** `Theme/ThemeGlass.swift`, `Theme/Theme.swift` (`PrimaryButtonStyle` only).
- **Branch C, Mac Home (3, 5, and D1 if approved):** `Views/PhoneHomeView.swift`. It is shared with the iPhone, so run the phone baselines.
- **Branch D, list column (1 chip half, 7 list title, 9):** `Views/ListColumn.swift`, `Views/ProjectChipViews.swift`, `Views/NoteCard.swift` (header only), `Model/AppModel.swift` (scopeTitle line only).
- **Branch E, project pages (7 Items header, 8, 10c):** `Views/ProjectColumn.swift`, `Views/ProjectMasterDocCards.swift`, `Views/KeyboardShortcutsView.swift` (`SectionTitle`), `Views/ProjectArtifacts.swift`, `Model/ProjectFile.swift` (`displayTitle`).
- **Branch F, dates and search (10a, 10b):** `Model/NoteDates.swift`, `Views/SearchPanel.swift`.
- **Branch G, menus (12):** `App/ECPadApp.swift`, `Views/NoteSettings.swift`, and `Views/SidebarRows.swift` (`ProjectSidebarNoteMenu`), which overlaps Branch A. Land it after A, or fold that one change into A.
- **Branch H, Settings (13, D4, D5):** `Views/SettingsView.swift`, `Views/AISettingsSection.swift`, plus `SidebarView.swift`'s version row for D5, which overlaps A, so do it in A.
- **Branch I, glass (14), last:** it touches `SidebarView.swift`, `PhoneHomeView.swift`, `ProjectBox.swift`, `ProjectColumn.swift`, `SearchPanel.swift` and `SidebarRows.swift`, so rebase it after A, C, E and F.

Every branch changes snapshot baselines. Re-render and look at them, not only the test status.
