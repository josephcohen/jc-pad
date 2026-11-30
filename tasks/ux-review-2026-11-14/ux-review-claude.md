# EC Pad design review: every place Claude shows up (build 153, read-only)

Evidence is the 453 snapshots in `apple/build/snapshots/` (2x scale; I converted pixels to points) and the code at main. Rule numbers refer to section A of `tasks/design-research-2026-11-14.md`. I did not build, run or edit anything.

## A. Overall impression

1. The Claude pane's home now does the job the owner chose. It shows the reflection, then the questions, then the connections with quoted lines, then one field. The answer block keeps his question, Claude's answer and the actions together, and nothing nags. This is the strongest AI surface in the app.
2. The weak point is vocabulary. One action can have three or four names, depending on which surface you are on (see the table). The same label can also do different things: "Add to Note" inserts at the caret in one place, appends to the end in another, and replaces a section in a third.
3. The pages Go Deeper and Write It Up open do not line up with their own controls. Their result text sits 24 pt to the right of the controls above it. On the glass background, the disabled "Write" button is unreadable, which breaks a rule he set on 2026-11-12.
4. Errors and waiting states are generic. "The AI service returned 500. … Try again later." offers no retry. "Claude is analyzing…" does not say what Claude is reading.
5. The Insights page still has a chat: a recents row, a "New" button, right-aligned bubbles and the field "Talk about your notes". That is the pattern he rejected on 2026-10-15. I list it as a decision, not a fix. One more surface ("Polish with Claude", `draft-polish-questions-*`) still renders in the snapshots, but I found no caller that opens it (`openClaudePane(.polish)` is never called). It looks like dead UI.

### Every name the app uses for an AI thing

| The thing | Names on screen | Where |
|---|---|---|
| The AI itself | "Claude"; "Library AI"; "The AI service" / "The AI response" / "The AI reply"; "Opus 5.5", "Sonnet 5.5"; "Claude Code" | Button, pane, iPhone tab, "Sort with Claude"; Insights setup text and the no-key error (`AIClient.swift:17`); every error string (`AIClient.swift:18-22`); Live title, Settings; project rail subtitle |
| Claude's read of the open note | No heading on the pane home; "Claude's reading" (VoiceOver only); "Claude's read" (Polish card, Back button tooltip); "Reading with “Deal”" (scope menu); "Reading model" (Settings) | `ClaudeReadingView.swift:133,391`, `ClaudePane.swift:62`, `AIModels.swift:10` |
| The same word, a different thing | "Read" and "Reading" are book suggestions on Insights cards | `insights-page-light.png` (For You Today, From Claude) |
| The long analysis | "Go Deeper" (button) → "Analysis" (page title, footer "Analysis · 24 words") → "Analyze" (button) → "Analysis (Claude)" / "Session analysis (Claude)" (heading written into the note); "Analyze Session with Claude" (menu) | `ClaudeReadingView.swift:153`, `AnalysisPane.swift:57,110,174`, `ECPadApp.swift:332` |
| A document written from the note | "Write It Up" (button, page title, iPhone); "Write" (button); "Draft with Claude…" (File menu); "Make a Draft" (answer block); "Open in Draft" (Live menu); "Draft 2 · 75 words" (footer); "the Draft pane" (tooltip); "Polish with Claude" (unreachable) | `ClaudeReadingView.swift:411`, `DraftPane.swift:82,169,407`, `ECPadApp.swift:155`, `ClaudeAnswerBlock.swift:95-97`, `LiveVersionPane.swift:82` |
| Live rewrite | "Live Version" (View menu, VoiceOver); "Live" (pane title, iPhone "Note | Live") | `ECPadApp.swift:189`, `LiveVersionPane.swift:49` |
| A project's AI document | "AI Doc"; "Written by Claude · read-only" (beside pane); "synthesis" only in code and file names | `ProjectMasterDocCards.swift:82`, `NotePane.swift:193` |
| Comments beside the text | "Margin Notes" (menu, iPhone tab); "Comment" (selection popover); "conversation" ("Delete Conversation") | `ECPadApp.swift:198`, `SelectionAskView.swift:21`, `MarginThreadCard.swift:104` |
| The ask field | "Ask or tell Claude"; "Ask about Deal…"; "Comment or ask Claude…"; "Talk about your notes"; "What does this mean for me?"; section "Ask Claude" | `ClaudeReadingView.swift:265`, `ProjectBox.swift:94`, `MarginThreadCard.swift:206`, `ChatView.swift:114`, `SelectionAskView.swift:37`, `InsightsPage.swift:203` |
| Put Claude's text into the note | "Add to Note" (answer: at the caret; question: at the end; analysis: its own section; iPhone Write It Up: at the caret); "Insert at Caret" (Mac Write It Up); "Replace", "Insert Below" (Enhance) | `ClaudeReadingView.swift:250,362`, `AnalysisPane.swift:183`, `PhoneWriteUpView.swift:52`, `DraftPane.swift:412` |
| Make Claude's text its own note | "Keep as Note" (Analysis, Write It Up, Live); "Save as Note" (project box); "Start Note" (Insights) | `AnalysisPane.swift:179`, `DraftPane.swift:416`, `ProjectBox.swift:246`, `InsightsPage.swift:345` |
| Try again | "Ask Again"; "Try Again"; "Read Again"; "Refresh Insights"; "Update AI Doc"; "Refresh" | answer block, Enhance, Polish, Insights, project page, Settings |
| Link to the key | "Configure Claude in Settings…"; "Claude Connection…"; "Open Claude Settings"; "Settings…" (iOS) | 4 places, 4 places, Markup, iOS |
| "Claude wrote this" marks | " (Claude)" suffix on headings; "Written by Claude (1) ›" list group; "Written by Claude · read-only"; "Claude Code" subtitle; "Mark as Mine"; **the filing line carries no mark** | note text, lists, beside pane, rail, pane, footer |

## B. Findings (ranked: how much he would notice ÷ risk and taste)

### 1. The disabled "Write" button is unreadable on glass
- **Kind:** CONTRAST / STATE
- **Evidence:** `window-claude-pane-glass-light.png`. I cropped and enlarged the button at (1020–1150, 175–210 pt). The label "Write" is near-white on the pane's ~#EFEFEF glass, and no capsule is visible; only the ⌘↩ hint can be read. The fix from 2026-11-12, `DisabledPrimaryCapsule` (`Theme/ThemeGlass.swift:157-160,179-193`: textMuted on a rowHighlight capsule), does not show in this render. The label looks like the enabled `.glassProminent` white label, dimmed. I could not tell from code why the disabled branch is not taken here. The button is `DraftPane.swift:169-175`. Nothing on the page says why it is disabled (`canDraft`, `AppModel.swift:3270`).
- **Rule:** the owner's 2026-11-12 rule ("a primary button's label must be readable when disabled"); rule 49 `STD`.
- **Change:** find why the disabled style is not reached in the glass pane. Then make a disabled primary render textMuted (#6b6b6b, 4.5:1 on #ececec) on a visible fill. Add a pixel-contrast assertion on this crop to `ClaudePaneGlassTests`.
- **Size:** S–M.
- **What could break:** `ClaudePaneGlassTests` and any snapshot with a disabled primary (`NoteInspectorSnapshotTests` "note-panel-buttons").
- **Verdict:** CLEAR FIX.

### 2. Result text sits 24 pt right of the controls above it (Analysis, Write It Up, Live)
- **Kind:** SPACING
- **Evidence:**
  - `analysis-pane-project-light.png`: "Analysis", "Material" and the field start at x≈1034 pt; "What this note is about" and the body start at x≈1058 pt.
  - `draft-pane-light.png`: controls at ≈1034 pt, "Board Memo…" at ≈1058 pt.
  - `live-split-light.png`: header "Live ·…" at ≈616 pt, text at ≈640 pt.
  - Cause: the result is a `MarkdownEditor` whose column inset is `editorPadX` = 40 (`Theme.swift:127,552-564`), while the pane pads its controls with `space5` = 16 (`AnalysisPane.swift:31`, `DraftPane.swift:44`, `LiveVersionPane.swift:112`). `EditorController` already has a per-pane `topPadding` (`EditorController.swift:129`) but nothing for the sides.
- **Rule:** judgement (a shared gutter; 2026-10-18 lesson: "every header … shares one gutter").
- **Change:** add `sidePadding: CGFloat?` beside `topPadding` and have the text view's inset use it. Set it to `Theme.space5` (16) for `analysisEditor` (`AppModel.swift:5985-5992`), `draftEditor` (`AppModel.swift:3236`) and the Live editor. Before → after: text at 40 pt → 16 pt from the pane edge, flush with "Analysis", the field and the footer's "Analysis · 24 words".
- **Size:** M.
- **What could break:** editor geometry tests (`MarginOverlayTests`, `ThreeColumnTests`, any test that reads `textContainerInset`) and the `analysis-pane-*`, `draft-pane-*` and `live-split*` snapshots.
- **Verdict:** CLEAR FIX.

### 3. One name per action, one verb per outcome
- **Kind:** CONSISTENCY / WORDING
- **Evidence:** see the table. The concrete collisions are:
  - The File menu says "Draft with Claude…" (`ECPadApp.swift:155`) but opens a page titled "Write It Up".
  - The answer block says "Make a Draft" with the tooltip "Opens the Draft pane" (`ClaudeAnswerBlock.swift:95-97`).
  - The Live menu says "Open in Draft" (`LiveVersionPane.swift:82`).
  - On the Mac, Write It Up's caret insert is "Insert at Caret" (`DraftPane.swift:412`); on iPhone the same action is "Add to Note" (`PhoneWriteUpView.swift:52`).
  - The project box says "Save as Note" (`ProjectBox.swift:246`) where everywhere else says "Keep as Note".
  - Four different labels link to the key settings: `ClaudeReadingView.swift:171`, `ClaudeAnswerBlock.swift:42`, `AnalysisPane.swift:138`, `InsightsPage.swift:216` ("Configure Claude in Settings…"); `DraftPane.swift:398`, `SelectionEnhanceView.swift:114`, `LiveVersionPane.swift:104,107`, `PhoneWriteUpView.swift:156` ("Claude Connection…"); `MarkupViews.swift:177,180` ("Open Claude Settings"); iOS "Settings…".
  - The pane button "Note Options" (`ClaudeReadingView.swift:422`) opens a screen titled "Note Settings" (`NoteSettings.swift:29`).
  - Capitalisation differs between "Open My Doc beside" (`ProjectSynthesisView.swift:86`) and "Open AI Doc Beside", and between "‹ Back to note" and "Back to Project".
- **Rule:** the owner's "say a thing once"; HAX G1 (`RESEARCH`, B3); judgement.
- **Change:** before → after:
  - "Draft with Claude…" → "Write It Up…"
  - "Make a Draft" → "Write It Up"
  - "Open in Draft" → "Write It Up"
  - Tooltip "Opens the Draft pane…" → "Opens Write It Up with your question as the brief"
  - iPhone "Add to Note" in Write It Up → "Insert at Caret"
  - "Save as Note" → "Keep as Note"
  - All four key links → "Configure Claude in Settings…" (iOS the same label)
  - "Note Options" → "Note Settings"
  - "Open My Doc beside" → "Open My Doc Beside"
  - "‹ Back to note" → "‹ Back to Note"
  - Leave "Draft 2 · 75 words" alone: it counts versions.
- **Size:** S (strings only).
- **What could break:** `ClaudeReadingTests` ("Make a Draft"), `ProjectBoxTests` ("Make a Draft", "Save as Note"), `DraftTests` and `PolishTests` ("Insert at Caret"), `PhoneSmokeTests` and ECPadPhoneUITests that tap labels. Grep each old string in `ECPadTests`, `ECPadPhoneTests` and `ECPadPhoneUITests` first.
- **Verdict:** CLEAR FIX.

### 4. Errors name "the AI service" and a status code, and give no way to retry
- **Kind:** WORDING / STATE
- **Evidence:**
  - `claude-home-no-reading-failed.png` shows "The AI service returned 500. Your notes were not changed. Try again later." in muted text, with no button. Only "Go Deeper" sits below it.
  - Source: `AIClient.swift:17-22`, which is used by every surface ("The AI response could not be read. Try refreshing." even where nothing is called Refresh; "Add an AI API key in Settings, then enable Library AI.").
  - The reading home shows the error as text only (`ClaudeReadingView.swift:176-179`). The answer block has no retry either: "Ask Again" appears only after an answer (`ClaudeAnswerBlock.swift:32-46`).
  - The no-key wording differs by surface: `ClaudeReadingView.swift:168`, `AnalysisPane.swift:123`, `LiveVersionPane.swift:124` ("Add the selected provider's API key in Settings.").
- **Rule:** 75 `APPLE` (plain language plus a next step), 74 `APPLE` (Retry next to the output), 85.
- **Change:** replace the strings as follows.
  - `http(401/403)`: "Claude didn't accept your key. Check it in Settings."
  - `http(429)`: "Claude is at its limit for now. Try again in a minute."
  - `http(5xx)`: "Claude couldn't answer just now. Your note is unchanged."
  - `.stream(overloaded)`: "Claude is busy. Try again in a moment."
  - `.invalidResponse`: "Claude's reply couldn't be read. Try again."
  - `.noKey`: "Add your Claude key in Settings."
  - Live: "Add your Claude key in Settings." (or "your Google AI key" for Google models)
  - Put a "Try Again" text button under the error on the reading home and in the answer block. It should re-run the reading or re-ask the question.
- **Size:** S for the wording, M for the buttons.
- **What could break:** grep tests for "AI service" and "Try refreshing" (I found no assertion on the 500 string); `ClaudeReadingTests` and `SessionAnalysisTests` ("Try Again").
- **Verdict:** CLEAR FIX.

### 5. Settings says "Files never change", but Claude moves notes into folders
- **Kind:** WORDING
- **Evidence:**
  - `library-ai-settings-light.png` and `settings-claude-light.png` say "Sends note text to Claude to sort folders, write Insights and answer questions. Billed to your API key. Files never change." (`AISettingsSection.swift:115`).
  - `library-ai-insights-off-light.png` says "…your files never change." (`InsightsPage.swift:212`).
  - Auto-filing is gated on the same switch (`AutoFileAppModel.swift:66`). It moves notes ("Moved to Work", `claude-line-filed-moved-mac-light.png`), and Analysis "Add to Note" writes into the note.
  - The model rows describe work in internal words: "summaries, folders, margin notes" and "conversations, patterns, From Claude" (`AIModels.swift:14-19`). Neither names Go Deeper, Write It Up, answers or the AI Doc, all of which use the thinking model (`LibraryAIController.swift:155-182`, `AppModel.swift:6905-7018`).
- **Rule:** 77 `APPLE` (say what is sent and what happens), 73 `APPLE`.
- **Change:** Settings → "Sends note text to Claude, billed to your API key. Claude never edits what you wrote; when it files a note into a project or folder it says so under the note, with Undo." Use the same sentence on the Insights setup. Model rows → "Claude's reading, margin notes, filing and tags" and "answers, Go Deeper, Write It Up, Live, the AI Doc, Insights".
- **Size:** S.
- **What could break:** `AIModelRoutingTests` (it references these strings), Settings snapshots.
- **Verdict:** CLEAR FIX.

### 6. "Go Deeper" looks like a section heading, not a button
- **Kind:** HIERARCHY / CONSISTENCY
- **Evidence:** `claude-home-light.png` and `claude-reading-light.png`. "Go Deeper" (11.5 pt medium, textMuted, `ClaudeReadingView.swift:152-158`) is set in exactly the style of the headers under it, "Questions for you" and "From your other notes" (`sectionLabel`, `ClaudeReadingView.swift:192-197`). It sits in the slot where a header would go. The only clue that it is clickable is the cursor.
- **Rule:** owner preference ("labeled buttons rather than mystery icons"); judgement.
- **Change:** "Go Deeper" → "Go Deeper ›" with the chevron as an `Image(systemName: "chevron.right")` at uiSizeSm − 2. That matches "Written by Claude (1) ›" and "‹ Claude". Keep its colour; give it the drawer's hover fill like the rows below it.
- **Size:** S.
- **What could break:** `ClaudeReadingTests` finds "Go Deeper" by label (keep the text label so it still matches); the `claude-home*` snapshots.
- **Verdict:** CLEAR FIX.

### 7. Write It Up is the loudest thing on the "think" screen
- **Kind:** HIERARCHY
- **Evidence:** `claude-home-light.png`. The only black, filled control on the page is "Write It Up", pinned bottom-left (`ClaudeReadingView.swift:411-415`, `.primaryAction`). With an answer open (`claude-reading-light.png`) there are two black buttons: "Add to Note" and "Write It Up". His 2026-11-12 rule says what makes him think comes before what writes for him. Right now the eye lands on the writing action first.
- **Rule:** rule 7 `APPLE` (one or two prominent per view; this passes), plus his ordering rule.
- **Change:** give "Write It Up" `.secondaryAction()` (glass or bordered capsule, ink label). That leaves black for the one action on Claude's output, the answer block's "Add to Note".
- **Size:** S.
- **What could break:** `claude-home*` and `window-claude-pane-glass*` snapshots only.
- **Verdict:** TASTE.

### 8. Write It Up says "From everything in “Garden”" for a single note
- **Kind:** WORDING
- **Evidence:** `claude-write-it-up-light.png` shows "From everything in “Garden”" above the placeholder "…Leave empty for a clean version of this note". `draft-pane-light.png` shows "From everything in “IM 2026 Thoughts”" for one note. The subtitle is built as `"From everything in " + materialLabel` whatever the scope is (`DraftPane.swift:86`, `materialLabel` at 134-139). It reads as if a project or folder called Garden were the source.
- **Rule:** judgement; 82 `APPLE` (state the scope).
- **Change:** note scope → "From “Garden”"; project scope → "From everything in “Deal” (2 notes)" (`draftProjectLabel` already gives the count).
- **Size:** S.
- **What could break:** `DraftTests` and `PolishTests` if they assert the subtitle (grep "From everything"; I found none).
- **Verdict:** CLEAR FIX.

### 9. Waiting text says that Claude works, not what it is working on
- **Kind:** WORDING / STATE
- **Evidence:**
  - `analysis-pane-streaming.png`: "Claude is analyzing…" under the controls, while the material is already known ("Project “Deal” (2 notes)").
  - Write It Up: "Claude is writing…" (`DraftPane.swift:388-393`).
  - Enhance: "Claude is rewriting…" (`SelectionEnhanceView.swift:101-102`).
  - The answer block shows a bare spinner with no words (`ClaudeAnswerBlock.swift:29-31`).
  - The good example to copy is already in the app: "Reading 3 linked pages…" (`DraftPane.swift:384`).
- **Rule:** 75 `APPLE` ("Summarizing key themes from your notes", not "Processing…").
- **Change:**
  - Analysis → "Reading “Pricing” with 2 notes from “Deal”…" / "…with all 3 notes…" / "Reading “Pricing”…" (from the scope in `AnalysisPane.swift:67-71`).
  - Write It Up → "Writing from “IM 2026 Thoughts”…"
  - Enhance → "Rewriting the selection…"
  - Answer block: a muted line "Answering from this note…" beside the spinner until the first words arrive.
- **Size:** S.
- **What could break:** `NoteAnalysisTests` and `DraftTests` if they look for the status line (I found no assertion on "Claude is analyzing" or "Claude is writing").
- **Verdict:** CLEAR FIX.

### 10. Live's header names the model twice and ticks every second
- **Kind:** WORDING / MOTION
- **Evidence:**
  - `live-split-light.png`: title "Live · Opus 5.5 · updating…" next to a picker reading "Opus 5.5 (add key)".
  - `phone-live-light.png`: "Opus 5.5 · updated 0s ago" wraps to three lines, squeezed by the same picker.
  - The title sits in a `TimelineView(.periodic(by: 1))` and counts seconds ("Updated \(seconds)s ago", `LiveVersionPane.swift:47-58,136-141`), so the header changes every second while he reads.
- **Rule:** "say a thing once"; 58 `APPLE` (no added motion); judgement.
- **Change:** Mac title "Live · Opus 5.5 · updated 7s ago" → "Live", with a muted line under it: "Updated just now" (under 60 s), then "Updated 2 min ago". Refresh it every 30 s, not every second. Drop the model name from the text; the picker shows it. Do the same on iPhone.
- **Size:** S.
- **What could break:** `PhoneNavigationSnapshotTests` and `live-*` snapshots; any test asserting "s ago" for Live (I found none).
- **Verdict:** CLEAR FIX.

### 11. Alignment sweep: answered questions, the ask field, the Docs card, the filing line
- **Kind:** SPACING
- **Evidence:**
  - In `claude-reading-light.png` the answered question's check pushes its text to x≈36 pt, while the unanswered ones start at 16 pt (`ClaudeReadingView.swift:330-338`: the check is an inline item in the `HStack`).
  - In `claude-home-light.png` the "Ask or tell Claude" placeholder sits about 6 pt below the field's centre. The 52 pt-tall box comes from `HStack(alignment: .bottom)` with the mic's height (`ClaudeReadingView.swift:264`).
  - In `project-synthesis-light.png` My Doc's time ends ≈22 pt left of AI Doc's time. The hidden My Doc menu keeps its width at opacity 0 (`ProjectMasterDocCards.swift:119-121`). `phone-project-synthesis-light.png` shows the same 21 pt offset.
  - In `auto-filed-mac-light.png` the filing line's glyph starts ≈10 pt right of the text column (column ≈670 pt, glyph ≈680 pt). I could not pin down the cause; the code aligns it to `editorColumnLeft` (`NotePane.swift:280-283`). The iPhone version is aligned.
- **Rule:** judgement (shared gutters, 2026-10-18 lesson).
- **Change:**
  - Put the check in the leading gutter with `.overlay(alignment: .leading)` and an offset of −(glyph + space2), so every question starts at 16 pt.
  - Use `.center` alignment while the field is one line (keep `.bottom` once it wraps), or `.firstTextBaseline` for the mic and Send.
  - Show the My Doc menu as an overlay on the trailing edge instead of a laid-out view.
  - Measure and fix the Mac filing line's leading inset.
- **Size:** S each.
- **What could break:** `ClaudeReadingTests`, `ProjectPageTests`, `AutoFileTests`; the `claude-*`, `project-synthesis*` and `auto-filed-*` snapshots.
- **Verdict:** CLEAR FIX.

### 12. Margin notes at rest are 2.2:1, and thread labels are 9.5 pt
- **Kind:** CONTRAST / TYPE
- **Evidence:**
  - `margins-light.png`: the resting boxes are tan text on cream. `marginNoteFg` #8A4D05 at `marginNoteRestOpacity` 0.5 over `marginNoteBg` (14% orange on white), `Theme.swift:461-463`, computes to 2.2:1 in light and 3.4:1 in dark at 11.5 pt. Increase Contrast restores full opacity.
  - `margin-thread-light.png`: the "Claude" and "You" labels use `marginThreadLabelSize` = 9.5 pt (`Theme.swift:476`).
- **Rule:** 49 `STD` (4.5:1); 41 `APPLE` (nothing below 10 pt on the Mac).
- **Change:** `marginThreadLabelSize` 9.5 → 10 (CLEAR FIX). Raise `marginNoteRestOpacity` from 0.5 to about 0.85 (≈4.5:1 light) while keeping the hover fade to 1 (TASTE: he may want them this faint on purpose).
- **Size:** S.
- **What could break:** `MarginOverlayTests` references `marginNoteRestOpacity`; `margins*` and `margin-thread*` snapshots.
- **Verdict:** CLEAR FIX for the label; TASTE for the opacity.

### 13. Enhance shows raw Markdown in a Markdown-hiding app
- **Kind:** CONSISTENCY
- **Evidence:** `selection-enhance-light.png`. Both the excerpt ("## Next steps / - call dana about budget…") and Claude's rewrite ("## Next steps / - Call Dana on Monday…") show the marks (`SelectionEnhanceView.swift:35,124`, `Text(verbatim:)`). The editor, the answer block and the Analysis and Write It Up results all hide Markdown, which is the product rule.
- **Rule:** product rule (hidden Markdown); judgement.
- **Change:** render both with the same inline styling the answer block uses (`ClaudeAnswerBlock.markdown`), plus a line-level pass that turns "## " into a semibold line and "- " into "• ". The Ask popover's excerpt (`SelectionAskView.swift:32`) needs the same treatment.
- **Size:** M.
- **What could break:** `EnhanceTests`; `selection-enhance*` and `selection-ask*` snapshots.
- **Verdict:** CLEAR FIX.

### 14. Insights states: a sent action looks like a button, and a disabled Refresh shows on an empty page
- **Kind:** STATE
- **Evidence:**
  - `open-loop-send-light.png` vs `open-loop-sent-light.png`: "Send to Personal OS" (a button) and "Sent to Personal OS" (a status) use the same 11.5 pt medium muted style in the same place (`InsightsPage.swift:428-443`). The two states can only be told apart by reading the tense.
  - `library-ai-insights-off-light.png`: with Library AI off, the page shows "Not written yet" next to a disabled "Refresh Insights" whose label is light grey on light grey (`InsightsPage.swift:134-138`), above the explanation and the switch.
  - `window-insights-light.png`: the page's big title is today's date, while the line under it says "Updated Oct 5, 2026". The large date implies freshness the content does not have.
- **Rule:** 53 `APPLE` (state not by one weak cue); owner rule "hide empty states"; 39 `EXPERT`.
- **Change:**
  - Sent state → regular weight with a leading checkmark: "✓ Sent to Personal OS".
  - Hide "Refresh Insights" and "Not written yet" while Library AI is off or nothing is written.
  - The date-as-title is TASTE: either make "Insights" the title with the date as the muted line, or keep it. My recommendation is to keep the title but drop it when the content is from an earlier day.
- **Size:** S.
- **What could break:** `PersonalOSCaptureTests` and `OpenLoopSendsTests` ("Sent to Personal OS"), `InsightsSnapshotTests`.
- **Verdict:** CLEAR FIX, except the date title (TASTE).

### 15. The filing line never says Claude did it
- **Kind:** WORDING / CONSISTENCY
- **Evidence:** `claude-line-filed-moved-mac-light.png`, `claude-line-filed-moved-phone-light.png`, `auto-filed-mac-light.png`. The footer reads "Filed in Deal · Moved to Work · Undo" next to the project glyph `square.stack` (`ProjectDrop.swift:357-369`). Only VoiceOver hears "Claude filed this note in Deal" (line 372). Everywhere else Claude's work is marked with "(Claude)", "Written by Claude", or the ✦ glyph with "Claude" ("Sort with Claude", the Claude button). Here a person who did not file the note sees an unexplained passive.
- **Rule:** 73 `APPLE` (say where AI is used); 76 (automation is visible).
- **Change:** "Filed in Deal · Moved to Work · Undo" → "Claude filed this in Deal · moved it to Work · Undo". Alternatively, keep the words and swap the glyph to the ✦ `sparkles` used on the Claude button.
- **Size:** S.
- **What could break:** `AutoFileTests`, `ClaudeSortsFoldersTests`, `PhoneFilingLineTests` (they assert "Filed in"); `claude-line-*` and `auto-filed-*` snapshots.
- **Verdict:** TASTE (he values the quiet line).

Not ranked, one line each:
- The connections' title, quote and reason are all 11.5–13 pt muted. Claude's claim (the "why") and the evidence (the quote) carry equal weight, and on iPhone there is no hover to show the rows are links. A trailing "›" on the note title would say "opens" (`ClaudeReadingView.swift:213-234`). TASTE.
- Outside my area: in the dark `analysis-pane-streaming.png` the window title "Pricing" draws under the sidebar toggle at the top left.

## C. Already good; leave it alone

- The home's order: reflection, questions, other notes, then one field. Questions open an inline field whose answer lands in his note, with a check afterwards. That is exactly "what makes him think before what writes for him".
- The answer block: his question on top, the answer, then one primary and two text actions, Markdown rendered, note links underlined, in a quiet grey block. The "‹ Claude" back row with nothing cancelled on the way back.
- Connections and Insights cards quote the exact line with its date and note name, beside the claim (rule 80).
- Marks on Claude's own text: "(Claude)" on headings it writes into a note, "Written by Claude (1) ›" folded at the end of lists, and "Mark as Mine". In margin threads, Claude's text is in the margin hue and his is ink.
- "Sort with Claude" (the ✦ with a label, rule 83) followed by "Filed 2 notes · Undo · Done", and the per-note Undo whose tooltip says exactly what it reverses.
- Write It Up never touches the source note, and its revision history is a short numbered list rather than a chat.
- The disabled "Revise" in `draft-pane-light.png` (non-glass) is readable; copy that look for finding 1.

## D. Decisions for the owner

1. **Insights still has a chat.** "Ask Claude" has a recents row ("10 min. ago"), a "New" button, right-aligned bubbles and "Talk about your notes" (`InsightsPage.swift:201-207`, `ChatView`). Should it become the pane's one-field answer block (no recents, no bubbles), as decided on 2026-10-15? **Recommend yes.**
2. **Margin threads are the one remaining thread.** They show "Claude / You" turns, "N earlier", Reopen and "Delete Conversation". Keep them as the only place a back-and-forth is allowed, because they are pinned to a passage? **Recommend keep, as they are.**
3. **Should text Claude inserts into his note stay marked until he accepts it (rule 86, `INFER`)?** Today only Analysis sections carry "(Claude)". Answers, Write It Up's Insert at Caret and Enhance's Replace land unmarked, with one Undo. **Recommend leave unmarked** (marks would clutter his own writing); make sure each insert is one Undo step and say "Added · Undo" for a few seconds.
4. **Pane results use the note's typography** (17 pt body, full heading sizes, ~57 pt from a heading to its paragraph in a ~580 pt pane), so the result reads larger than everything around it. Keep that as a preview of what will land, or use a pane size? **Recommend keep the note's size and fix only the indent (finding 2).**
5. **The iPhone note sheet's segmented control reads "Contents · Claude · Margin Notes"** (`NoteInspector.swift:30-35`). Two of its three choices are Claude, which is organised by mechanism. I found no snapshot of this sheet, so I have not seen the layout. Fold Margin Notes into the Claude tab, below the field? **Recommend yes, but look at it on the Simulator first.**

## E. Files each fix touches (for grouping into branches)

| Fix | Files |
|---|---|
| 1 Disabled primary on glass | `Theme/ThemeGlass.swift`; maybe `Views/DraftPane.swift`; `ECPadTests/ClaudePaneGlassTests.swift` |
| 2 Pane result indent | `Editor/EditorController.swift`, the text view's inset code (`EditorTextView.refreshInset`), `Model/AppModel.swift` (analysisEditor, draftEditor, Live editor setup), maybe `Theme/Theme.swift` |
| 3 Naming sweep | `App/ECPadApp.swift`, `Views/ClaudeAnswerBlock.swift`, `Views/LiveVersionPane.swift`, `Views/DraftPane.swift`, `Views/PhoneWriteUpView.swift`, `Views/ProjectBox.swift`, `Views/ClaudeReadingView.swift`, `Views/AnalysisPane.swift`, `Views/InsightsPage.swift`, `Views/SelectionEnhanceView.swift`, `Views/MarkupViews.swift`, `Views/ProjectSynthesisView.swift` (+ "Back to note" source), tests named in 3 |
| 4 Errors and retry | `Model/AIClient.swift`, `Views/ClaudeReadingView.swift`, `Views/ClaudeAnswerBlock.swift`, `Views/AnalysisPane.swift`, `Views/LiveVersionPane.swift` |
| 5 Settings wording | `Views/AISettingsSection.swift`, `Views/InsightsPage.swift`, `Model/AIModels.swift` |
| 6 Go Deeper › | `Views/ClaudeReadingView.swift` |
| 7 Write It Up secondary | `Views/ClaudeReadingView.swift` |
| 8 Write It Up subtitle | `Views/DraftPane.swift` |
| 9 Specific waiting text | `Views/AnalysisPane.swift`, `Views/DraftPane.swift`, `Views/SelectionEnhanceView.swift`, `Views/ClaudeAnswerBlock.swift` |
| 10 Live header | `Views/LiveVersionPane.swift` |
| 11 Alignment sweep | `Views/ClaudeReadingView.swift`, `Views/ProjectMasterDocCards.swift`, `Views/NotePane.swift` / `Views/ProjectDrop.swift` |
| 12 Margin contrast and label | `Theme/Theme.swift` |
| 13 Enhance Markdown | `Views/SelectionEnhanceView.swift`, `Views/SelectionAskView.swift`, maybe `Views/ClaudeAnswerBlock.swift` (shared renderer) |
| 14 Insights states | `Views/InsightsPage.swift` |
| 15 Filing line | `Views/ProjectDrop.swift` |

**Suggested branches that do not collide:**
- **A:** fixes 6, 7 and 11's ClaudeReadingView part (all in `ClaudeReadingView.swift`), then 4's view half.
- **B:** fixes 2 and 1 (editor and theme plumbing).
- **C:** fix 3, run alone because it touches many files. Rebase it after A, or fold A's strings into it.
- **D:** fixes 5, 14 and the Insights half of 3 (`InsightsPage.swift`, `AISettingsSection.swift`, `AIModels.swift`).
- **E:** fixes 8, 9 and 10 (`DraftPane.swift`, `AnalysisPane.swift`, `LiveVersionPane.swift`, `SelectionEnhanceView.swift`). This overlaps C on `DraftPane.swift` and `LiveVersionPane.swift`, so merge C first.
- **F:** fixes 12, 13 and 15.

`Model/AIClient.swift` (fix 4) collides with nothing else.
