# Design research brief: native Apple-platform writing and notes app (macOS 27 / iOS 27)

Compiled 2026-11-14 from web research. Primary sources were read directly where possible (Apple HIG pages as Markdown, Apple developer documentation JSON, W3C). WWDC session content was read through a summariser, so API spellings from sessions were cross-checked against documentation where a page existed; the ones that could not be cross-checked are listed in section C.

**Evidence tags used throughout**

| Tag | Meaning |
|---|---|
| `HARD` | Platform behaviour or API fact. The system does this whether you like it or not. |
| `APPLE` | Apple's recommendation (HIG or WWDC). Not enforced, but it is what "native" means. |
| `STD` | Formal standard (WCAG 2.2, a W3C Recommendation). |
| `RESEARCH` | Backed by a published study. Sample and limits noted in section B. |
| `EXPERT` | Guidance from a research-led body (NN/g, Baymard) that is partly evidence, partly judgement. |
| `CONV` | Convention or craft rule of thumb. No study behind the number. |
| `INFER` | My inference from the sources. Not stated by any of them. |

Source codes in square brackets resolve in section D.

---

## A. Reviewer's checklist

Each line is a pass/fail test. Thresholds are in bold.

### A1. Materials and layering (Liquid Glass)

1. No Liquid Glass in the content layer: note cards, list rows, the editor surface and pane backgrounds use standard materials or solid system backgrounds. Glass is only on controls and navigation that float above content. `APPLE` [HIG-Materials]
2. No glass stacked on glass. Elements sitting on a glass surface use fills, transparency and vibrancy. `APPLE` [WWDC25-219] [DOC-Adopt]
3. Custom `glassEffect` use is limited to the few most important functional elements, and every group of custom glass views sits inside one `GlassEffectContainer`. `APPLE` [HIG-Materials] [DOC-GlassCustom]
4. Anything carrying a significant amount of text (sidebar, popover, alert, assistant pane chrome) uses the **regular** variant. **Clear** appears only over media, with a **35% opacity** dark dimming layer when the content behind is bright. Regular and clear are never mixed. `APPLE` [HIG-Materials] [WWDC25-219]
5. Toolbars, tab bars and split-view bars have no custom background colour or tint behind them. Separation from scrolling content comes from a scroll edge effect. `APPLE` [HIG-Toolbars] [HIG-Layout]
6. Scroll edge effect uses the **automatic** style unless there is a tested reason; **one** effect per view; in a split view each pane's effect is the same height; no effect where nothing floats over a scroll view. `APPLE` [HIG-Scroll, updated 2026-06-08]
7. At most **one** tinted (prominent) action per toolbar, on the trailing side, with the colour on the button background and not on its label. At most **one or two** prominent buttons per view. `APPLE` [HIG-Toolbars] [HIG-Color] [HIG-Buttons]
8. At rest (scrolled to top, app just launched) no content sits under floating controls and no similar colours overlap between content and controls. `APPLE` [HIG-Color]
9. Every custom colour ships **four** variants: light, dark, and an increased-contrast version of each. `APPLE` [HIG-Color]
10. The UI has been checked at both ends of the system Liquid Glass slider, with Reduce Transparency, Increase Contrast and Reduce Motion each on, in light and dark. `APPLE` (the settings themselves are `HARD`) [DOC-Adopt] [HIG-Materials]
11. Nested rounded shapes are concentric with their container (inner radius = container radius minus padding). No hard-coded radius that fights its parent. `APPLE` [WWDC25-356] [HIG-Toolbars]
12. Quaternary label colour is not used on thin or ultra-thin material. `APPLE` [HIG-Materials]

### A2. Structure, navigation, windows

13. Sidebar shows **at most two** levels of hierarchy. Deeper structure moves to a content-list column. `APPLE` [HIG-Sidebars]
14. Sidebar can be hidden and shown by a toolbar button and by View menu commands, and is not hidden by default. `APPLE` [HIG-Sidebars]
15. Nothing critical is at the bottom of a Mac window or sidebar. `APPLE` [HIG-Layout] [HIG-Sidebars] [HIG-Windows]
16. Sidebar icons follow the user's system accent colour. Fixed icon colours are rare and each carries meaning. `APPLE` [HIG-Sidebars, updated 2026-06-08]
17. Every pane that leads to the detail view keeps a persistent selection highlight. `APPLE` [HIG-Split]
18. Split-view panes have minimum and maximum widths that keep the divider visible, and a hidden pane can be restored by toolbar button, menu command and keyboard shortcut. `APPLE` [HIG-Split]
19. Toolbar has **at most three** groups; window title is **under 15 characters** and is not the app name; symbols have no drawn borders; text-labelled items are separated from symbol items. `APPLE` [HIG-Toolbars]
20. On the Mac every toolbar item is also a menu-bar command. `APPLE` [HIG-Toolbars]
21. Toolbar items declare which ones survive when space is short (`visibilityPriority`, `ToolbarOverflowMenu`); the app does not build its own overflow menu. `APPLE` [HIG-Toolbars] [HIG-Duo] [WWDC26-269]
22. Layout decisions use size classes and container size, never device idiom or orientation. Functionality is identical at every size; only how much is visible changes. `APPLE` [HIG-Layout] [DOC-Duo]
23. Windows resize fluidly to any size; the app does not use custom window chrome. `APPLE` [HIG-Windows] [DOC-Adopt]
24. One sheet at a time. On iOS a single-view sheet has **Cancel leading, Done trailing**; Done is always paired with Cancel or Back; the three never appear together. `APPLE` [HIG-Sheets, updated 2026-03-24]
25. A resizable sheet shows a grabber, supports swipe-to-dismiss, and asks for confirmation if dismissing would lose unsaved changes. `APPLE` [HIG-Sheets]
26. Tab bars navigate only (no actions) and tabs are never hidden or disabled. `APPLE` [HIG-Tabs]

### A3. Folding phone and touch on Mac

27. Outer display is designed as compact width, inner display as regular width. No fixed widths or display-specific metrics. `APPLE` [HIG-Duo] [TT-Duo]
28. The same controls and content are reachable in every pose. Folding moves only what must move; nothing disappears or jumps. `APPLE` [HIG-Duo]
29. The system's vertical bar placement is not overridden. Each toolbar item has **both a title and a symbol** (a title-only item cannot go vertical). `APPLE` `HARD` [HIG-Duo] [DOC-Duo]
30. Interactive elements stay out of the folding region (`ReservedRegion`); grids use an **even** number of columns on the inner display. `APPLE` [HIG-Duo]
31. On a touch-capable Mac the layout and control sizes are the same as for pointer input; no feature is touch-only; controls that appear on hover can also be revealed by tap and are in a context menu. `APPLE` [HIG-Gestures, HIG-Pointing, HIG-macOS, all 2026-10-28]

### A4. Search, menus, settings, onboarding, empty states

32. Content is searchable from **one** place; results update as the user types; the current scope is visible. `APPLE` [HIG-Searching] [HIG-Search]
33. iPhone: search sits in the bottom toolbar when there is room. Mac and iPad split-view apps: search sits at the **trailing** end of the toolbar. `APPLE` [HIG-Search] [WWDC26-292]
34. No-results state uses the system content-unavailable view for search and echoes the query text. `APPLE` [WWDC26-292]
35. Menu-item icons are used sparingly; within a group either every item has an icon or none does. `APPLE` [HIG-Menus, updated 2026-06-08]
36. Context menus are short, hide (not dim) unavailable items, mark destructive items, and every item is also reachable in the main interface. Top context-menu actions match the row's swipe actions. `APPLE` [HIG-Context] [DOC-Adopt]
37. Settings are few, do not duplicate system settings (appearance, text size, motion), and on the Mac open with **Command-comma** from the app menu. There is no app-specific light/dark switch. `APPLE` [HIG-Settings] [HIG-Dark]
38. Onboarding is brief, skippable, teaches by doing, and defers non-essential setup. `APPLE` [HIG-Onboarding] [HIG-Principles]
39. An empty state says what the state is, teaches what belongs there, and offers a direct action. `EXPERT` [NNG-Empty]
40. Disclosure never goes deeper than **two** levels. `EXPERT` [NNG-Progressive]

### A5. Typography and reading

41. iOS body text defaults to **17 pt** and nothing is below **11 pt**. macOS body defaults to **13 pt** and nothing is below **10 pt**. `APPLE` [HIG-Type] [HIG-A11y]
42. No Ultralight, Thin or Light weights for text people must read. `APPLE` [HIG-Type]
43. iOS: all text follows Dynamic Type through the accessibility sizes (AX1 to AX5); at the largest size nothing important truncates and side-by-side elements restack. Text can be enlarged by at least **200%**. `APPLE` `STD` [HIG-Type] [HIG-A11y] [WCAG 1.4.4 AA]
44. macOS has no Dynamic Type, so the editor provides its own text-size control reaching **200%**. `HARD` (no Dynamic Type) + `STD` + `INFER` [HIG-Type] [WCAG 1.4.4]
45. Long-form line length is capped. Target **about 60 to 75 characters**; never above **80** (40 for CJK); the convention's outer bounds are **45 to 90**. `CONV` `EXPERT` `STD` [Butterick-LL] [Baymard-LL] [WCAG 1.4.8 AAA]
46. Body line height is **1.2 to 1.45 times** the font size by typographic convention; the layout must not break when a user forces **1.5 times**. `CONV` `STD` [Butterick-LS] [WCAG 1.4.12 AA]
47. Layout survives paragraph spacing of **2 times** font size, letter spacing **0.12 times**, word spacing **0.16 times**. `STD` [WCAG 1.4.12 AA]
48. Long-form text is not fully justified. `STD` [WCAG 1.4.8 AAA]

### A6. Colour, contrast, targets

49. Text contrast is at least **4.5:1** for text up to 17 pt, and **3:1** for text 18 pt and larger or bold. `APPLE` `STD` [HIG-A11y] [WCAG 1.4.3 AA]
50. Custom small text aims for **7:1**. `APPLE` `STD` [HIG-Dark] [WCAG 1.4.6 AAA]
51. Icons, control boundaries and focus indicators have at least **3:1** against adjacent colours. `STD` [WCAG 1.4.11 AA]
52. If the default scheme misses a ratio, it must pass with Increase Contrast on. `APPLE` [HIG-A11y]
53. No state, status or category is conveyed by colour alone. `APPLE` `STD` [HIG-Color] [HIG-A11y]
54. iOS hit regions are at least **44 x 44 pt** (absolute floor **28 x 28 pt**). macOS controls default to **28 x 28 pt** (floor **20 x 20 pt**). `APPLE` [HIG-A11y] [HIG-Buttons]
55. About **12 pt** of padding around bezelled controls and about **24 pt** around bezel-less ones. `APPLE` [HIG-A11y]
56. Formal floor where WCAG applies: targets **24 x 24 CSS px** (AA), with **44 x 44** as the enhanced level. `STD` [WCAG 2.5.8] [WCAG 2.5.5]

### A7. Motion, haptics, responsiveness

57. With Reduce Motion on: slides and zooms become fades, springs lose their bounce, nothing animates into or out of blur, no z-axis depth animation. `APPLE` [HIG-A11y]
58. No animation blocks input; every animation can be interrupted. No added motion on interactions that happen many times a minute. `APPLE` [HIG-Motion]
59. Custom animation durations fall in **100 to 400 ms** (about 100 ms for small feedback, 200 to 300 ms for sheets and panels); nothing at or above **500 ms**. `EXPERT` [NNG-Anim]
60. Haptics use system patterns for their documented meaning, are short, mark discrete events, are not frequent, and can be turned off. `APPLE` [HIG-Haptics]
61. No important UI auto-dismisses on a timer. `APPLE` [HIG-A11y]
62. A discrete action shows its result in under **100 ms**. `APPLE` `RESEARCH` [DOC-Hangs] [NNG-Response]
63. No main-thread hang of **250 ms** or more (the point at which Apple's tools report it). `HARD` [DOC-Hangs]
64. Anything that takes longer than **1 s** shows that work is happening; anything over **10 s** shows determinate progress and can be cancelled. `RESEARCH` `APPLE` [NNG-Response] [HIG-Progress]
65. Scroll and animation hitch rate is at or below **10 ms/s** (good); above **25 ms/s** is a warning. Frame budget is **8.3 ms** at 120 Hz. `HARD` [DOC-Hitches]
66. No spinner or skeleton for waits under **1 s**. Skeletons only for whole-view loads of roughly **2 to 10 s**. `EXPERT` [NNG-Skeleton]
67. The app launches into its previous state and shows real structure immediately. `APPLE` [HIG-Launch] [HIG-Loading]

### A8. Accessibility

68. Every icon-only control has an accessibility label; decorative images are hidden from VoiceOver; headings are marked; VoiceOver is told when layout changes. `APPLE` [HIG-VoiceOver] [DOC-Adopt]
69. Everything works with Full Keyboard Access; no standard shortcut is repurposed; custom shortcuts exist only for the most frequent commands. `APPLE` [HIG-Keyboards]
70. Text and search fields show a focus ring; lists show a row highlight; focus never moves without a user action. `APPLE` [HIG-Focus]
71. Every drag-and-drop and every gesture has a non-drag, non-gesture alternative, and drops can be undone. `APPLE` `STD` [HIG-Drag] [HIG-A11y] [WCAG 2.5.7 AA]
72. Paragraphs of a long document are linked for VoiceOver line navigation (standard text views do this for free). `APPLE` [WWDC26-219]

### A9. AI assistant

73. The UI says where AI is used and never presents AI output as human-written. `APPLE` [HIG-GenAI]
74. Every AI change to the user's content has Undo, Revert or Retry next to the output, and the UI confirms when a correction has taken effect. `APPLE` [HIG-GenAI, added 2026-06-08]
75. Status text during generation is specific to the work ("Summarizing key themes from your notes"), not "Processing…". Errors say what happened in plain language and offer a next step. `APPLE` [HIG-GenAI, added 2026-06-08]
76. No destructive or hard-to-undo action is automated. Significant actions ask first. `APPLE` [HIG-GenAI]
77. The user can see whether processing is on-device or on a server and what is sent. `APPLE` [HIG-GenAI, updated 2026-06-08]
78. The app is fully usable with AI off or unavailable. `APPLE` [HIG-GenAI]
79. A visible statement that output can be wrong sits near the input, in plain words, paired with what to do about it. Not in a footer. `EXPERT` [NNG-XAI]
80. Claims drawn from the note or other sources carry a citation beside the claim that links to the specific passage, with a descriptive label. `EXPERT` [NNG-XAI]
81. The assistant does not show a "reasoning" trace presented as how it reached the answer. `EXPERT` [NNG-XAI]
82. The assistant's scope is stated, a few example requests are offered, and out-of-scope requests are declined clearly. `APPLE` `EXPERT` [HIG-GenAI] [NNG-Scope]
83. Any AI glyph (sparkles) has a text label. `EXPERT` [NNG-Sparkles]
84. Feedback on output is optional and never interrupts. `APPLE` [HIG-GenAI]
85. AI output is easy to dismiss and easy to correct, and the assistant can say why it produced what it did. `RESEARCH`-derived guideline [HAX G8, G9, G11]
86. The assistant never writes into the note without an explicit user action, and inserted AI text is distinguishable until the writer accepts it. `INFER` from [Dhillon-2024] [Jakesch-2023] [Lee-2025]

---

## B. Findings by topic

### B1. Apple's design language as of November 2026

#### What changed in 2026 (everything else is unchanged since 2025)

**The material was retuned, not replaced.** Apple's own wording for iOS 27 and macOS 27 is "Updates to Liquid Glass ensure exceptional readability with more uniform refraction and improved contrast," plus "a new slider lets you easily customize how Liquid Glass looks, from ultraclear to fully tinted" [Apple-iOS27] [Apple-macOS27]. Press coverage of the WWDC keynote (2026-06-08) describes the retune as stronger diffusion of complex content behind glass, a darkened edge around glass elements, and brighter specular highlights [MacRumors-LG27]. A long-form review reports that the new default is on average more tinted than iOS 26's Clear setting, and that the slider lives at Settings > Appearance > Liquid Glass with three marked stops: More Clear, Default, More Tinted [MacStories-iOS27]. The reviewer found iOS 27 more legible than iOS 26 at every setting, but still saw "severe legibility issues" at the clearest setting where content scrolls under tab bars and floating toolbars [MacStories-iOS27].

Design consequence: a user can now set glass anywhere on a continuum. An app cannot assume a particular translucency, so legibility must hold at both ends (checklist item 10). `HARD`

**macOS 27 walked back several macOS 26 decisions.** Apple lists "Uniform toolbars, edge-to-edge sidebars, and updated window shapes and menu bar icons" [Apple-macOS27]. In detail:

- Sidebars extend to the window edge again, and content still flows behind them [WWDC26-289]. Reviews describe a darker sidebar background for contrast and the return of coloured sidebar icons [SixColors-27] [9to5-Tahoe]. Sidebar selection uses a semibold text style [WWDC26-289].
- Window corner radius is the same across all apps, including apps not rebuilt for the new SDK [9to5-GG] [9to5-Tahoe].
- Bordered toolbar items over the sidebar adopt Liquid Glass; toolbar controls are reported as more legible [WWDC26-289] [SixColors-27].
- The automatic scroll edge effect now resolves to the **hard** style when free-floating text such as the window title sits in the title bar [WWDC26-289].
- Menus show a minimal set of icons by default on Mac and iPad. An app opts an item in with `.labelStyle(.titleAndIcon)` [WWDC26-269]. The HIG Menus page was updated the same day to say "Use menu item icons sparingly and with purpose" and "provide icons for all menu items in a group, or none of them" [HIG-Menus]. This followed criticism that macOS 26's blanket menu icons slowed scanning [TidBITS-Icons].
- Inactive windows dim automatically on Mac and iPad. Custom views read `@Environment(\.appearsActive)` to match [WWDC26-269].
- A new "interactive" glass response to clicks is tuned for the pointer. Apple says to use it on controls and containers of controls, not on all glass [WWDC26-289].

**iOS 27 changes that affect an app.** iPhone apps are resizable (for iPhone Mirroring, iPhone-on-iPad and the folding phone) [WWDC26-269]. New toolbar controls decide what survives in a narrow bar (see B2). A tab can take a `prominent` role at the bottom trailing edge [WWDC26-269] [DOC-API]. A review reports that the search button sits inside the tab bar again by default, with the separate-button style still available [MacStories-iOS27]; the HIG documents both as "standard tab" and "button appearance" [HIG-Search].

**HIG changes in 2026** [HIG-WhatsNew]:

| Date | Page | Change |
|---|---|---|
| 2026-03-24 | Sheets | Button placement guidance |
| 2026-06-08 | Design principles | Reintroduced: Purpose, Agency, Responsibility, Familiarity, Flexibility, Simplicity, Craft, Delight |
| 2026-06-08 | Generative AI | Refine and revert results, specific feedback during generation, choosing a model type |
| 2026-06-08 | Menus | Menu-item icons: sparing, uniform within a group |
| 2026-06-08 | Sidebars | Icon colours; adaptable sidebar style clarified |
| 2026-06-08 | Scroll views | Scroll edge effects: prefer automatic |
| 2026-06-08 | Search fields, Searching, Tab bars | Terminology; search as a tab |
| 2026-09-09 | Designing for iPhone Duo | New page |
| 2026-09-09 | Layout | "Updated to reflect current best practices" |
| 2026-10-28 | Designing for macOS, Gestures, Pointing devices | Touch input on Mac |

The reintroduced principles page is short and worth holding a design against. Three lines carry most of the weight for a writing app: "Stay out of the way", "Simplicity isn't minimalism", and "Don't mistake delight for decoration" [HIG-Principles]. The companion session adds that hiding everything in one menu looks minimal but adds friction, and that undo is the main form of forgiveness [WWDC26-250].

#### When to use glass and when not (unchanged since September 2025)

The rule is structural. Glass is "a distinct functional layer for controls and navigation elements" above content; "Don't use Liquid Glass in the content layer"; "Use Liquid Glass effects sparingly" on custom controls [HIG-Materials]. Content-layer separation uses the four standard materials (ultra-thin, thin, regular, thick) and vibrant label colours. Thicker material gives better contrast for text; thinner keeps more context [HIG-Materials].

Larger glass elements such as sidebars render more opaque "to preserve legibility over complex backgrounds", and small elements such as toolbars flip between light and dark with the content beneath them [HIG-Color] [WWDC25-219].

For a three-column Mac window this means: the sidebar and the toolbars are the glass layer; the note list, its cards, the editor and the body of a side pane are content. A translucent look for a side pane is achieved with a standard material, not with `glassEffect`. `INFER` from [HIG-Materials]

#### Accessibility settings and glass `HARD`

- Reduce Transparency makes glass "frostier" and obscures more of what is behind it.
- Increase Contrast makes elements predominantly black or white with a contrasting border.
- Reduce Motion lowers effect intensity and removes elastic behaviour.

Standard components do all three automatically; custom elements must be tested [WWDC25-219] [DOC-Adopt]. SwiftUI exposes the settings as `accessibilityReduceTransparency`, `colorSchemeContrast`, `accessibilityReduceMotion`, `accessibilityDifferentiateWithoutColor` and `legibilityWeight` [DOC-API].

#### Bars, sheets, sidebars

Toolbars: leading edge for back and sidebar toggle then title; centre for common controls (customisable on Mac and iPad, and the part that collapses into overflow); trailing edge for items that must stay, inspector toggles, search, the More menu and the one primary action [HIG-Toolbars]. Toolbars can hide temporarily for a distraction-free view provided there is a reliable way to bring them back [HIG-Toolbars] [HIG-FullScreen].

Sheets on iOS are inset from the display edge at half height and become more opaque at full height. A medium detent is recommended for progressive disclosure; a nonmodal sheet is the iOS pattern for supplementary controls that affect the main view. On Mac the equivalent is a panel or split-view pane, not a sheet [HIG-Sheets] [DOC-Adopt].

Lists and forms have larger row heights and padding since 2025, and section headers render in title case rather than all capitals [DOC-Adopt].

#### Concentric corners

Three shape types: fixed radius, capsule (radius is half the height), and concentric (parent radius minus padding). Nested containers should be concentric so the system computes the inner radius. On macOS, mini, small and medium controls stay rounded rectangles; large and extra-large controls are capsules [WWDC25-356]. APIs: `ConcentricRectangle` in SwiftUI (iOS 26, macOS 26) [DOC-API]; `NSViewCornerConfiguration` with `.containerConcentric` in AppKit [WWDC26-289].

#### Typography

iOS at the default Dynamic Type size: Body 17/22 regular, Headline 17/22 semibold, Callout 16/21, Subhead 15/20, Footnote 13/18, Caption 1 12/16, Caption 2 11/13, Title 3 20/25, Title 2 22/28, Title 1 28/34, Large Title 34/41 (size/leading in points) [HIG-Type].

macOS built-in styles: Body 13/16 regular, Headline 13/16 bold, Callout 12/15, Subheadline 11/14, Footnote 10/13, Title 3 15/20, Title 2 17/22, Title 1 22/26, Large Title 26/32 [HIG-Type].

"macOS doesn't support Dynamic Type" [HIG-Type]. Emphasised weights for each style were added to the tables on 2025-12-16. The system font adjusts tracking by size automatically; a custom font must supply its own Dynamic Type and Bold Text behaviour [HIG-Type].

Note that Apple's body sizes are tuned for interface text. The body leading ratios are about 1.29 on iOS (22/17) and 1.23 on macOS (16/13), which is inside the conventional 1.2 to 1.45 range but at the tight end for long-form reading (see B4). `INFER`

#### Colour, dark mode, contrast

Use semantic system colours and do not repurpose them. Do not hard-code their values, which change between releases. Supply light and dark variants even for a single-appearance app "to support Liquid Glass adaptivity" [HIG-Color]. Apple's Accessibility Inspector applies WCAG AA values: 4.5:1 up to 17 pt, 3:1 at 18 pt and above, 3:1 for bold at any size [HIG-A11y]. The Dark Mode page asks for no lower than 4.5:1 and 7:1 for custom small text, and says "Avoid offering an app-specific appearance setting" [HIG-Dark]. The HIG names both WCAG and APCA as accepted contrast measures [HIG-A11y].

#### Motion and haptics

The HIG gives **no durations and no spring parameters**. Its rules are qualitative: purposeful, optional, brief, cancellable, and not added to frequent interactions [HIG-Motion]. Glass motion is stronger under direct touch and more subdued under a trackpad [HIG-Motion]. Numbers for timing therefore come from outside Apple (B5).

Haptics on iPhone: three families (notification, impact, selection). Rules: documented meanings only, complement other feedback, short, discrete, sparing, optional [HIG-Haptics]. "Often, the best haptic experience is one that people may not be conscious of, but miss when it's turned off" [HIG-Haptics].

#### Search

Apple's 2026 session frames placement as a statement of scope [WWDC26-292]. iPhone: bottom toolbar preferred (the field rises over the keyboard); top toolbar when the bottom is occupied; inline under a title to scope search to one view. Mac and iPad: trailing toolbar for split-view apps so the selected detail stays visible; top of the sidebar when filtering the sidebar itself. Show recents on focus (swipe to delete, clear-all in the header). Tokens are less discoverable than visible filters and should not replace them.

#### Keyboard, focus, drag and drop on the Mac

Unchanged since 2025. Respect standard shortcuts; add custom ones only for the most frequent commands; list modifiers in the standard order [HIG-Keyboards]. Support drag and drop throughout, show a drag image after about **three points** of movement, show whether a destination accepts the drop, let drags start from an inactive window, and prefer making drops undoable [HIG-Drag]. Mac best practices still read: fewer nested levels, less modality, comfortable density, the menu bar as the complete command list, and personalisation of toolbars and window layout [HIG-macOS].

#### Folding phone and size classes

The folding iPhone (HIG page 2026-09-09) is designed for with size classes, not per-pose layouts: compact width outside, regular inside. Bars move to the trailing side on the outer display and on the inner display in landscape; the inner display in portrait keeps horizontal bars. In a split view, list-pane controls stay above the list while detail-pane controls go to the vertical edge. A split view becomes equal-width panes when partially folded. System sheets, alerts and menus avoid the fold on their own; custom views use `ReservedRegion`. `ArrangementView` (split or overlay style) places a primary and secondary view around the fold and must sit inside, not around, navigation containers [HIG-Duo] [DOC-Duo]. `ArrangementView` and `ReservedRegion` are listed as iOS 27.1 [DOC-API].

When space runs out the system either collapses toolbar items into overflow (default, for navigation-led screens) or minimises the tab bar (for task-led screens such as an editor) [HIG-Duo].

### B2. SwiftUI specifics for the current SDK

Availability below is from Apple's documentation data unless marked.

| Need | API | Since | Note |
|---|---|---|---|
| Glass on a custom view | `glassEffect(_:in:)`, `Glass.regular` / `.clear` / `.identity`, `.tint(_:)`, `.interactive(_:)` | 26 | Default shape is a capsule. Apply after other appearance modifiers. |
| Group and morph glass | `GlassEffectContainer(spacing:)`, `glassEffectID(_:in:)`, `glassEffectUnion(id:namespace:)`, `glassEffectTransition(_:)` | 26 | Apple: use a container "to achieve the best rendering performance". |
| Glass buttons | `.buttonStyle(.glass)`, `.glassProminent` | 26 | Prefer over hand-built glass buttons [DOC-Adopt]. |
| Scroll edge | `scrollEdgeEffectStyle(_:for:)`, `scrollEdgeEffectHidden(_:for:)`, `safeAreaBar(edge:…)` | 26 | `safeAreaBar` registers a custom bar for the effect. |
| Content under sidebar/inspector | `backgroundExtensionEffect()` | 26 | Mirrors and blurs; for imagery, not text. |
| Concentric shapes | `ConcentricRectangle` | 26 | |
| Toolbar grouping | `ToolbarSpacer`, `ToolbarItemGroup` | 26 | |
| Toolbar survival | `visibilityPriority(_:)`, `ToolbarOverflowMenu`, placement `.topBarPinnedTrailing` | 27 | `ToolbarItemVisibilityPriority` is listed as iOS 27.0, macOS 26.1. |
| Bar minimise on scroll | `tabBarMinimizeBehavior(_:)` (26); `toolbarMinimizeBehavior(_:for:)` (27, session only) | | |
| Vertical bars (folding phone) | `toolbarVerticalBehavior(_:)` | 27.1 | |
| Search placement | `searchable`, `searchToolbarBehavior(_:)`, `Tab(role: .search)`, `Tab(role: .prominent)` | 26 / 27 | |
| Inspector pane | `inspector(isPresented:content:)` | iOS 17, macOS 14 | The standard right-hand pane; bars inside stay horizontal on the folding phone. |
| Haptics | `sensoryFeedback(_:trigger:)` | iOS 17, macOS 14 | |
| Zoom navigation | `navigationTransition(_:)` with `.zoom`, `matchedTransitionSource(id:in:)` | iOS 18, macOS 15 | |
| Animation | `.smooth`, `.snappy`, `.bouncy` springs; `PhaseAnimator`, `KeyframeAnimator` | 17 | `.smooth` is "no bounce". |
| Text | `lineHeight(_:)` (26), `lineSpacing(_:)`, `textSelection(_:)`, `writingToolsBehavior(_:)` (18), `dynamicTypeSize(_:)`, `@ScaledMetric` | | |
| Empty states | `ContentUnavailableView` (and `.search`) | iOS 17, macOS 14 | |
| Inactive window | `@Environment(\.appearsActive)` | iOS 18, macOS 10.15 | Automatic dimming is new in 27. |
| Lists | `.reorderable()` + `reorderContainer(for:)`, `swipeActions` on any view + `swipeActionsContainer()` | 27 | |
| Dialogs | `confirmationDialog(_:item:)`, `alert(_:item:)` | 27 | Item binding, like sheets. |
| VoiceOver for long text | `accessibilityLinkedGroup(id:in:)` | API since iOS 14; the text-navigation use is described for iOS 27 | |

**TextKit in 27.** `UITextView` and `NSTextView` now publicly conform to `NSTextViewportLayoutControllerDelegate`, so a subclass can add line numbers or collapsible sections without a custom text stack. `NSTextViewportRenderingSurface` lets you supply the view or layer fragments draw into. Attachment view providers can be registered for reuse across paragraph edits and scrolling. `NSTextContentStorageDelegate.textContentManager(_:shouldEnumerate:)` can skip layout for collapsed paragraphs [WWDC26-370]. This is relevant to an editor that hides Markdown syntax and may want to fold sections.

**Other 27 changes worth knowing.** `@State` is now a macro that initialises stored classes lazily, once per view lifetime, back-deployed to iOS 17 and macOS 14; a `@State` with both a default value and an `init` assignment now fails to compile [WWDC26-269]. `ViewBuilder` is exposed as `ContentBuilder` with faster type-checking. A new document API (`ReadableDocument`, `WritableDocument`) reads and writes off the main actor and incrementally [WWDC26-269] [WWDC26-SwiftUI-Guide].

#### Pitfalls

1. **Glass cost.** Apple gives no figures. Its only statements are that a `GlassEffectContainer` gives "the best rendering performance" for multiple effects, that you should "combine custom Liquid Glass effects to improve rendering performance", and that you should profile [DOC-GlassCustom] [DOC-Adopt]. Community write-ups attribute the cost to offscreen render passes and backdrop layers per glass view; treat their numbers as unverified [Community-Glass]. Practical rule: few glass views, in containers, never inside scrolling rows. `INFER`
2. **Modifier order.** `glassEffect` captures the content it is applied to, so it goes after modifiers that change the view's appearance [DOC-GlassCustom].
3. **Custom bar backgrounds** interfere with the scroll edge effect and with glass. Remove them [DOC-Adopt].
4. **Hidden toolbar items.** Hiding the view inside a `ToolbarItem` leaves an empty glass capsule. Hide the item itself [DOC-Adopt].
5. **Materials and legibility.** Use vibrant label styles on materials; a fixed grey on a translucent background is Apple's own "incorrect" example [HIG-Materials].
6. **Lazy stacks.** Each `ForEach` element should resolve to exactly one subview; filter in the data, not with `if` in the row. Do not change a row's layout after it appears. Configure rows in `init`, since lazy stacks prefetch before `onAppear`. Scroll offsets in lazy stacks are estimates; use `ScrollPosition` and `onScrollTargetVisibilityChange` [WWDC26-321].
7. **Main-thread work.** Synchronous file writes and thumbnail rendering on the main actor were the hang causes in Apple's 2026 demo (one write took over 500 ms). Move them to `@concurrent` tasks and profile release builds [WWDC26-268].
8. **Soft scroll edge style** must be tested for legibility if chosen over automatic [HIG-Scroll].

### B3. AI features inside a productivity app

#### What Apple says (HIG Generative AI, updated 2026-06-08)

The page is the closest thing to a platform rulebook for an assistant pane. The points that bear on one:

- "Keep people in control… Give them the ability to dismiss new content they don't want, and revert or retry content transformations or other actions they don't agree with. Clearly identify when and where you use AI."
- New in 2026: "Make it easy for people to refine or revert generated results, and acknowledge when their corrections take effect", with Edit, Undo, Retry or Adjust "near generated content".
- New in 2026: "Consider giving specific, reassuring feedback during generation… instead of 'Processing…', say… 'Summarizing key themes from your notes.'" Errors: plain language and a clear next step.
- "Factor processing time into your design": a loading experience, or generate in the background while the person does something else.
- "Avoid requesting factual information unless you're confident the model has access to verified and up-to-date information." Communicate that output may contain errors.
- "Avoid automating destructive actions… Generally, ask for confirmation before performing a significant action."
- Model choice: on-device keeps data local, is fast and works offline; if a server is used, show what is shared and whether it is stored or used for training.
- Offer curated example inputs; consider multiple meaningfully different results; make feedback voluntary and out of the way; give a non-AI fallback.

The older Machine Learning page adds guidance on confidence that still applies: translate confidence into concepts people understand, prefer actionable phrasing over numbers, and when confidence is low and tracks quality, show nothing rather than a weak result [HIG-ML].

Apple's design-principles session uses AI as its example under Responsibility: anticipate inaccurate output, use previews, confirmations and disclaimers, and remove a feature whose risk outweighs its value [WWDC26-250].

#### Microsoft's Guidelines for Human-AI Interaction (Amershi et al., CHI 2019) `RESEARCH`

Eighteen guidelines validated against shipping products. They predate generative AI and I found no update on the guideline page, but they remain the standard checklist [HAX].

- Initially: G1 make clear what the system can do; G2 make clear how well it can do it.
- During interaction: G3 time services based on context; G4 show contextually relevant information; G5 match relevant social norms; G6 mitigate social biases.
- When wrong: G7 support efficient invocation; G8 efficient dismissal; G9 efficient correction; G10 scope services when in doubt; G11 make clear why the system did what it did.
- Over time: G12 remember recent interactions; G13 learn from user behaviour; G14 update and adapt cautiously; G15 encourage granular feedback; G16 convey the consequences of user actions; G17 provide global controls; G18 notify users about changes.

For an assistant that reads the open note, G3, G8, G9, G10 and G17 do the most work: do not volunteer analysis mid-sentence; make every suggestion one gesture to dismiss; make correction cheaper than redoing; narrow or ask when unsure; and provide one place to turn behaviours off.

#### Google's People + AI Guidebook `EXPERT`

Six chapters; the trust chapter's advice is to calibrate trust rather than maximise it ("Users shouldn't implicitly trust your AI system in all circumstances"), tie explanations to the user's action, and choose a confidence display deliberately: categorical levels with a defined action for each, n-best alternatives when confidence is low, and numeric scores only where users can interpret them. Skip confidence display when it would not change a decision [PAIR-Trust]. The chapter content appears to date from 2019; generative-AI revisions were announced in 2023 but I could not confirm what changed [PAIR-Update].

#### Nielsen Norman Group, 2024 to 2026 `EXPERT`

- **Explanations fall short** (2025-12-12). Citations are often wrong yet still raise trust; "people rarely click citation links". Guidance: place the citation beside the claim, link to the specific passage, label it descriptively, style it apart from the answer. Displayed step-by-step reasoning is often after-the-fact rationalisation, so avoid presenting it as transparency. Disclaimers work only in plain language, near the input, paired with an action. Avoid first-person, human-sounding phrasing that inflates perceived intelligence [NNG-XAI].
- **Chat is not the default answer** (2024-03-01). "AI does not have to be anthropomorphized, conversational, or even visible to the user to add value" [NNG-Chat].
- **Scope** (2025-02-28). Narrow features are easier to understand and adopt; use guided inputs, use-case suggestions and structured, editable outputs; decline unrelated requests politely [NNG-Scope].
- **Sparkles icon** (2024-09-20). Users read it as favourites, effects or "new"; always label it [NNG-Sparkles].
- **Agents** (2026-05-08). Ask a clarifying question with options for a broad request rather than guessing; show only the data the current step needs; let people review and adjust before anything is committed. "Agents that save users time while keeping them informed and in control will earn long-term trust" [NNG-Agents].
- **State of UX 2026** (2026-01-16). "2026 is shaping up to be the year of AI fatigue." "Trust will be a major design problem for AI experiences", resting on transparency, control, consistency and support on failure [NNG-State].

A widely used practitioner pattern catalogue names the controls an assistant pane usually needs: action plan (preview steps before execution), stream of thought (show tool use and decisions), controls (stop mid-request), citations, references (manage the sources used), variations, verification (approve before proceeding), caveat, disclosure (mark AI-produced content), footprints (trace from prompt to result) [ShapeOfAI]. This is a vocabulary, not evidence. `CONV`

#### Helping a writer think rather than taking over

The research here is consistent in direction and limited in strength.

- **More help, less ownership.** In a 131-person within-subjects study, paragraph-level suggestions improved quality and productivity where sentence-level suggestions did not, but "text ownership and satisfaction moderately declined" [Dhillon-2024]. `RESEARCH`
- **Suggestions move opinions.** With 1,506 participants, an assistant biased toward one side shifted what people wrote and then what they reported believing [Jakesch-2023]. `RESEARCH`
- **Confidence in the tool lowers scrutiny.** A survey of 319 knowledge workers (936 examples) found higher confidence in generative AI associated with less critical thinking and higher self-confidence with more; the work shifts toward verifying and integrating output [Lee-2025]. Self-report. `RESEARCH`
- **Forcing a pause works but is disliked.** Cognitive forcing functions (for example, asking for the person's answer first, or showing AI help only on request) reduced over-reliance more than explanations did, and were rated least favourably (N=199) [Bucinca-2021]. `RESEARCH`
- **Neural and memory effects** of essay-writing with an LLM were reported in a 54-person EEG preprint, including low ownership and difficulty quoting one's own essay. Not peer reviewed; only 18 completed the final session [Kosmyna-2025]. `RESEARCH` (weak)
- **A design stance:** AI as "provocateur" that challenges assumptions and offers alternatives rather than finishing the task, with the caution that constant criticism frustrates [Sarkar-2024]. Opinion piece in CACM.
- A CHI 2024 survey of 115 papers organises writing assistants by task, user, technology, interaction and ecosystem; useful as a map of options [Lee-DesignSpace-2024].

What this supports for an assistant pane, as inference rather than established rule:

1. Default output is commentary on the note (questions, gaps, structure, counter-arguments), not replacement prose.
2. Putting AI text into the note is always an explicit act by the writer, never automatic.
3. Help arrives on request. Unprompted analysis is rare and quiet.
4. Granularity is the writer's choice: a pointer, a suggestion, or a draft.
5. AI-originated text is marked until accepted, and one undo reverts it.
6. Observations point to the passage they are about, so the writer checks the note and not the assistant.

### B4. Writing and note apps

#### Line length

- Convention: 45 to 90 characters including spaces, or two to three lowercase alphabets per line. Stated as a rule of thumb with no study cited [Butterick-LL]. `CONV`
- Research-led practice: 50 to 75 characters for body text, with user fatigue observed at 100 or more in e-commerce testing; the range itself traces to typographic tradition [Baymard-LL]. `EXPERT`
- Standard: a mechanism to hold lines to **80 characters or fewer** (40 for CJK). This is WCAG 1.4.8 at level AAA, so it is aspirational rather than required [WCAG22]. `STD`
- Screen-reading studies are mixed. Secondary reports of Dyson and Haselgrove (2001) give best comprehension at about 55 characters per line with no reading-speed penalty between 55 and 100; a 2005 review is quoted as finding 50 to 70 easiest to read [LineLength-Secondary]. I did not read either paper. `RESEARCH` (unverified, see C)

Net: cap the editor's measure at roughly 60 to 75 characters at the default size and let the margins grow on wide windows. UIKit and AppKit layout guides exist "to restrict the width of text for optimal readability" [HIG-Layout].

#### Line height, size, paragraph spacing

- Convention: line spacing 120 to 145% of point size; faces that look small need less [Butterick-LS]. `CONV`
- Standard: content must tolerate a user override to 1.5 line height, 2x paragraph spacing, 0.12x letter spacing and 0.16x word spacing (1.4.12, AA). The AAA criterion asks for a mechanism giving at least 1.5 line spacing within paragraphs and paragraph spacing 1.5 times larger than the line spacing (1.4.8) [WCAG22]. `STD`
- Research: an eye-tracking study with 104 participants on Wikipedia found readability and comprehension improved with font size up to about 18 points and recommended default line spacing [Rello-2016]. Secondary sources only; a web study, not a native-app one. `RESEARCH` (unverified detail)

Net: line height around 1.4 to 1.5 and a body size at or above the platform default are both defensible; the size finding argues for letting writers go larger than 17 pt / 13 pt easily. Paragraph separation by space (not indent) fits the WCAG text-spacing model. `INFER`

#### Focus and typewriter modes `CONV`

The best-known implementation offers three settings: sentence focus (dim everything but the current sentence), paragraph focus, and typewriter (no dimming; the caret line stays vertically centred). Its maker recommends these for drafting and turning them off for editing, because centring makes the view jump when the caret moves [iA-Focus]. No controlled study was found for either mode. Apple's guidance supports the general idea: hide toolbars contextually for a distraction-free view and provide a reliable way back [HIG-Toolbars] [HIG-FullScreen].

#### Note lists: cards, density, information scent

- Cards suit browsing mixed content; lists suit searching, scanning for one attribute and comparing, because card layouts are less predictable, take more space and de-emphasise order [NNG-Cards]. `EXPERT` A note list is scanned and searched far more than browsed, so card styling should not cost rows per screen or break column alignment of title and date. `INFER`
- Information scent: each row needs a label that stands alone, with summary text that adds detail rather than repeating the title; avoid generic labels [NNG-Scent]. For notes that means title, a meaningful excerpt (not the title again), a date, and at most one or two other cues. `EXPERT` + `INFER`
- Apple: keep row text succinct, plan for truncation, give selection feedback [HIG-Lists]. Lists gained row height and padding in 2025 [DOC-Adopt].
- Tab or folder badges are for critical information only [HIG-Tabs].

#### Search as navigation, command palettes `CONV`

Apple's rules: one search location, search as you type, visible scope, recents and suggestions [HIG-Searching] [WWDC26-292]. Command palettes have no authoritative guideline; practitioner write-ups agree on: a standard opener (Command-K), recents and common actions when the field is empty, shortcuts shown beside commands, fuzzy matching with synonyms, a helpful no-match state, context-aware commands, and never making the palette the only route to an action [Superhuman-Palette] [Palette-Roundups]. The last point matches Apple's rule that every command lives in the menu bar [HIG-Toolbars].

#### Progressive disclosure and reducing chrome

Two conditions make disclosure work: the split between first-level and second-level features is right, and the path to the second level is obvious and well labelled. More than two levels usually fails [NNG-Progressive]. Apple says the same in different words: "Use progressive disclosure to make layouts cleaner" [HIG-Layout], and "Simplicity isn't minimalism… keeps the important things close by and lets the others fall away" [HIG-Principles].

### B5. General UX quality standards in 2026

#### Heuristics (unchanged)

Nielsen's ten, published 1994 and last reviewed 2024-01-30: visibility of system status; match between system and the real world; user control and freedom; consistency and standards; error prevention; recognition rather than recall; flexibility and efficiency of use; aesthetic and minimalist design; help users recognise, diagnose and recover from errors; help and documentation [NNG-Heuristics].

Laws of UX: Fitts (time to a target depends on distance and size, 1954); Hick (decision time grows with the number and complexity of choices, 1952); Jakob (people expect your product to work like the ones they already know) [LawsOfUX].

#### Response-time numbers

| Threshold | Meaning | Source |
|---|---|---|
| **100 ms** | Feels instantaneous; no feedback needed beyond the result | Nielsen 1993, citing Miller 1968 and Card et al. 1991 [NNG-Response]. Apple: under 100 ms "is rarely noticeable" [DOC-Hangs] |
| **250 ms** | Apple's tools start reporting a main-thread hang | [DOC-Hangs] |
| **400 ms** | Doherty threshold: interaction below this keeps people engaged | Doherty and Thadani, IBM Systems Journal 1982, via [LawsOfUX] |
| **1 s** | Limit for uninterrupted flow of thought; beyond it, show that work is under way | [NNG-Response] |
| **10 s** | Limit of attention; beyond it, percent-done, an estimate, and a way to cancel | [NNG-Response] |
| **8.3 ms / 16.7 ms** | Frame budget at 120 Hz / 60 Hz | [DOC-Hitches] |
| **10 / 25 / 50 ms per s** | Hitch rate: good / warning / critical | [DOC-Hitches] |

The 100 ms, 1 s and 10 s limits are research-derived but old and coarse. The 400 ms figure is from a 1982 productivity study of terminal response and is used today as a rule of thumb. Apple's 250 ms and hitch-rate figures are tool thresholds and therefore directly testable.

#### Perceived performance

- Show something immediately; placeholders are better than nothing; let people do other things while content loads [HIG-Loading].
- Prefer determinate progress; keep indicators moving; describe the task instead of saying "loading"; offer Cancel where safe [HIG-Progress].
- Under 1 s show nothing extra; 2 to 10 s use a spinner for a module or a skeleton for a whole view; over 10 s use a progress bar with an estimate. Skeletons that show only an empty frame read as broken; animated skeletons can distract [NNG-Skeleton, reviewed 2026-09-02]. `EXPERT`
- Animation timing: about 100 ms for small feedback, 200 to 300 ms for larger changes, up to 400 ms for big movements, 500 ms feels slow; entrances slightly longer than exits; ease-out in, ease-in out, never linear [NNG-Anim]. `EXPERT`
- Optimistic UI (showing the result before the work completes) has no primary source in this research. It follows from the 100 ms limit and Apple's hang guidance, and it needs a visible, undoable failure path. `INFER`

#### Accessibility standards

- **WCAG 2.2** is the current W3C Recommendation (published 2023-10-05; current edition dated 2024-12-12) [WCAG22].
- **WCAG 3** is a Working Draft with nothing normative. W3C says it is "not expected to be a completed W3C standard for a few more years" and recommends meeting WCAG 2.2 now. Drafts were published 2026-03-03 and again in September 2026 [WAI-WCAG3] [WCAG3-Draft]. Nothing has changed for a reviewer.
- WCAG is written for web content. On Apple platforms Apple's own numbers (44 pt targets, the contrast table) are the operative ones; WCAG is the fallback where Apple is silent (text spacing, line length, focus appearance) and the reference if a formal audit is ever needed. `INFER`
- Criteria most relevant here: 1.4.3 contrast 4.5:1 / 3:1 large (AA); 1.4.11 non-text 3:1 (AA); 1.4.4 resize to 200% (AA); 1.4.12 text spacing (AA); 2.4.7 focus visible (AA); 2.4.11 focus not obscured (AA, new in 2.2); 2.5.7 dragging alternatives (AA, new in 2.2); 2.5.8 target size 24 px (AA, new in 2.2); 2.2.1 adjustable timing (A); 2.3.3 animation from interactions can be disabled (AAA); 1.4.8 visual presentation (AAA) [WCAG22] [WCAG-Target].
- Apple: labels for all key elements, describe meaningful images, hide decorative ones, headings, grouping and order, notify on layout change, support the rotor [HIG-VoiceOver]; Dynamic Type; Reduce Motion substitutions; Increase Contrast; Differentiate Without Colour; Full Keyboard Access, Voice Control and Switch Control; Accessibility Nutrition Labels on the App Store [HIG-A11y].
- 2026 additions: linking paragraphs for line-by-line VoiceOver reading, `.causesPageTurn` for continuous reading, edit-rotor custom actions [WWDC26-219]; passthrough and direct-touch patterns and throttled announcements (no more often than every 0.3 s) for custom controls [WWDC26-220].

### B6. What is new or notable in 2026

**Substantive shifts**

1. **Apple pulled glass back toward legibility and gave users the dial.** The retune, the slider, edge-to-edge Mac sidebars, uniform window corners, sparse menu icons and "prefer automatic" scroll edges all move in the same direction: less spectacle, more consistency [Apple-macOS27] [HIG-WhatsNew] [SixColors-27]. One reviewer's summary: "Not only has Apple addressed most of the visual problems with last year's release" [SixColors-27]. Another: Apple "doesn't retreat from Liquid Glass… but it does tone down the effect in a few places while reverting to a more Big Sur-ish design in a couple of crucial areas" [Ars-via-MDN].
2. **Apple restated its principles.** The Design principles page returned to the HIG after years away, with Agency, Simplicity and Craft framed against decoration [HIG-Principles]. Apple's interface design leadership changed in December 2025 (Alan Dye left for Meta; Stephen Lemay succeeded him) [DF-Dye]; any link between that and the 2026 direction is speculation.
3. **AI guidance moved from "disclose it" to "let people steer it".** The 2026 HIG additions are about refinement, reverting and honest status [HIG-GenAI]. NN/g's 2026 theme is AI fatigue and trust [NNG-State]. Both argue for narrow, well-scoped, clearly bounded AI inside a product rather than a general chat box.
4. **Adaptivity is now a baseline requirement on iPhone.** Resizable iPhone apps and the folding phone make size-class-driven layout mandatory in practice [HIG-Duo] [WWDC26-269].
5. **The Mac accepts touch as a secondary input** without changing density [HIG-macOS].

**Trends that are fashion or unproven** `CONV`

Agency and vendor trend lists for 2026 talk about "calm" or "purposeful" interfaces, AI as "copilot not autopilot", generative interfaces and ambient personalisation. I found no neutral, data-backed survey behind them and they disagree with each other [Trends-Roundups]. NN/g notes a counter-trend toward visibly handmade design as a trust signal against AI polish [NNG-Handmade]. The parts that have independent support are the ones in the list above.

**Critiques of glass materials and Apple's responses**

| When | Critique | Response |
|---|---|---|
| June to July 2025 | Designers and press: transparency hurts legibility, distracts from content [Wikipedia-LG] | More frost and opacity during the iOS 26 betas [Wikipedia-LG] |
| 2025-10-10 | NN/g: "Apple is prioritizing spectacle over usability"; text over busy content, floating controls competing with content, crowded targets, unstable layouts, "Motion for motion's sake is not usability" [NNG-LG] | iOS 26.1 added a Clear / Tinted toggle (reported 2025-10-20) [Wikipedia-LG] |
| 2026-01-06 | Menu icons on macOS 26 are inconsistent and slow scanning, worst for low vision [TidBITS-Icons] | macOS 27: icons minimal by default; HIG says "sparingly" (2026-06-08) [WWDC26-269] [HIG-Menus] |
| Through 2025 to 2026 | Mac: inset floating sidebars, inconsistent window corners, illegible toolbar buttons [9to5-Tahoe] [SixColors-27] | macOS 27: edge-to-edge sidebars, uniform corners, uniform toolbars [Apple-macOS27] |
| 2026-06-08 | (Apple's own framing) | Retuned material, continuous slider [Apple-iOS27] |

Residual issues reviewers still report on 27: poor legibility at the clearest slider setting where content scrolls under bars [MacStories-iOS27]; inactive-window toolbars showing more contrast than active ones on Mac [SixColors-27]. I found no NN/g follow-up evaluation of iOS 27.

The lesson the critiques share, and Apple's fixes confirm: translucency is safe where the thing behind it is controlled, and risky where arbitrary user content scrolls beneath text. `INFER`

---

## C. Claims not verified from a primary source

Stated in the brief, but resting on press, secondary summaries, a session summary, or memory.

1. Slider location (Settings > Appearance > Liquid Glass) and labels (More Clear / Default / More Tinted). Source is a review and press; Apple's pages say only "from ultraclear to fully tinted". One outlet gives different label wording.
2. "The iOS 27 default is more tinted than iOS 26's Clear." One reviewer's observation.
3. The rendering details of the retune (darker edges, brighter speculars, stronger diffusion). Press paraphrase of the keynote; Apple's product pages say "more uniform refraction and improved contrast".
4. Uniform window corner radius on macOS 27 for un-updated apps, and its value. Press; Apple says "updated window shapes". No radius found.
5. Return of sidebar icon colour and "more prominent active window distinction" on macOS 27. Press and one review; consistent with the HIG Sidebars update and the WWDC note on automatic inactive dimming, but not stated in those words by Apple.
6. "Search returns inside the tab bar by default in iOS 27." One review. The HIG documents both styles without naming a default.
7. Whether apps get the retuned glass without rebuilding. A review and press say yes; the SwiftUI session summary says both "without code changes" and "build in Xcode 27 to get the updated look".
8. `toolbarMinimizeBehavior(_:for:)`, `reorderContainer(for:)`, `.reorderable()`, `confirmationDialog(_:item:)`, `alert(_:item:)`, `AsyncImage(request:)`: named in WWDC26 session 269 and the WWDC26 SwiftUI guide; I could not open a documentation page for them, so exact signatures are unconfirmed.
8a. `.buttonStyle(.glass)` / `.glassProminent`, `Tab(role: .search)`, and the `.snappy` and `.bouncy` spring presets are from memory of the 2023 to 2025 SDKs; only `.smooth` and the glass view modifiers were checked against documentation in this pass.
9. The AppKit and SwiftUI API name for macOS 27's "interactive" glass response. The session does not name it. `Glass.interactive(_:)` exists since 26; whether that is the same thing is my assumption.
10. "iPhone apps are resizable in iOS 27." From the session summary; mechanics not checked.
11. All WWDC session content (2025 and 2026) was read via an automated summary of the page, not the video. Quotes attributed to sessions may be paraphrases.
12. Any performance figure for Liquid Glass. Apple publishes none. The "fewer offscreen passes with a container" explanation and percentages are from community blogs.
13. Dyson and Haselgrove 2001 (55 characters per line) and the 2005 review (50 to 70). Secondary sources only.
14. Rello, Pielot and Marcos 2016 (18 pt, default line spacing). Abstract-level details via secondary sources; the line-spacing specifics are from the presenter's slides.
15. Miller 1968 and Card et al. 1991 as the origin of the 0.1 / 1 / 10 s limits, and Doherty and Thadani 1982 for 400 ms. Cited via NN/g and Laws of UX; originals not read.
16. WCAG 2.5.5 Target Size (Enhanced) being level AAA. The W3C page I read gave the 44 x 44 figure but not the level; the level is from memory.
17. The exact publication day of the September 2026 WCAG 3 draft. The WAI page says "September 2026" (page updated 2026-09-25).
18. People + AI Guidebook: current edition, date, and what the generative-AI updates changed. The chapter I read cites nothing later than 2019.
19. That Microsoft has not updated the HAX guidelines for generative AI. I saw no update on the two pages I read; I did not search the rest of the toolkit.
20. NN/g's "about 0.4 cm between targets" figure. It came through a summary of the Liquid Glass article as an inferred recommendation.
21. "Your Brain on ChatGPT" is an unreviewed preprint (n=54, 18 in the final session). Treat its findings as provisional.
22. Stephen Lemay's current title and whether his appointment is permanent.
23. SF Symbols 8: what is new beyond "over 7,000 symbols", and whether it is still in beta. The HIG log lists a beta on 2026-06-08; Apple's page offers a download named for OS 27 without a version number.
24. The Ars Technica verdict on macOS 27 is quoted from an aggregator's excerpt, not the review itself.
25. Absence claims: that the HIG gives no animation durations (true of the Motion page I read in full; other pages not exhaustively checked), and that no authoritative command-palette guideline or controlled study of focus/typewriter modes exists (not found in the searches run).
26. Bringhurst's 45 to 75 character range (66 ideal) is often cited alongside Butterick; I did not consult it and have left it out of the checklist.

---

## D. Sources

All accessed 2026-11-14. Date shown is publication or last-updated date where the source gives one.

### Apple: Human Interface Guidelines (read as Markdown; `https://developer.apple.com/design/human-interface-guidelines/<slug>`)

| Code | Page (slug) | Last change logged |
|---|---|---|
| HIG-WhatsNew | https://developer.apple.com/design/whats-new/ | 2026-11-06 |
| HIG-Principles | design-principles | 2026-06-08 |
| HIG-Materials | materials | 2025-09-09 |
| HIG-Color | color | 2025-12-16 |
| HIG-Type | typography | 2025-12-16 |
| HIG-Layout | layout | 2026-09-09 |
| HIG-Motion | motion | 2025-09-09 |
| HIG-A11y | accessibility | 2025-06-09 |
| HIG-VoiceOver | voiceover | 2025-03-07 |
| HIG-Dark | dark-mode | not in 2025 to 2026 log |
| HIG-Toolbars | toolbars | 2025-12-16 |
| HIG-Sidebars | sidebars | 2026-06-08 |
| HIG-Tabs | tab-bars | 2026-06-08 |
| HIG-Split | split-views | 2025-06-09 |
| HIG-Sheets | sheets | 2026-03-24 |
| HIG-Scroll | scroll-views | 2026-06-08 |
| HIG-Search | search-fields | 2026-06-08 |
| HIG-Searching | searching | 2026-06-08 |
| HIG-Menus | menus | 2026-06-08 |
| HIG-Context | context-menus | not in 2025 to 2026 log |
| HIG-Buttons | buttons | 2025-12-16 |
| HIG-Lists | lists-and-tables | not in 2025 to 2026 log |
| HIG-Windows | windows | 2025-06-09 |
| HIG-FullScreen | going-full-screen | 2025-06-09 |
| HIG-Keyboards | keyboards | not in 2025 to 2026 log |
| HIG-Focus | focus-and-selection | not in 2025 to 2026 log |
| HIG-Drag | drag-and-drop | not in 2025 to 2026 log |
| HIG-Haptics | playing-haptics | not in 2025 to 2026 log |
| HIG-Loading | loading | 2025-06-09 |
| HIG-Progress | progress-indicators | not checked |
| HIG-Launch | launching | not in 2025 to 2026 log |
| HIG-Onboarding | onboarding | not in 2025 to 2026 log |
| HIG-Settings | settings | not in 2025 to 2026 log |
| HIG-GenAI | generative-ai | 2026-06-08 |
| HIG-ML | machine-learning | 2026-06-08 (minor) |
| HIG-Duo | designing-for-iphone-duo | 2026-09-09 (new) |
| HIG-macOS | designing-for-macos | 2026-10-28 |
| HIG-Gestures | gestures | 2026-10-28 |
| HIG-Pointing | pointing-devices | 2026-10-28 |

### Apple: developer documentation, sessions, product pages

- DOC-Adopt: Adopting Liquid Glass. https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass
- DOC-GlassCustom: Applying Liquid Glass to custom views. https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views
- DOC-Duo: Preparing your app for iPhone Duo. https://developer.apple.com/documentation/TechnologyOverviews/preparing-your-app-for-iphone-duo
- DOC-Hangs: Understanding hangs in your app. https://developer.apple.com/documentation/xcode/understanding-hangs-in-your-app
- DOC-Hitches: Understanding hitches in your app. https://developer.apple.com/documentation/xcode/understanding-hitches-in-your-app
- DOC-API: SwiftUI symbol pages (availability checked individually), under https://developer.apple.com/documentation/swiftui/ : `Glass`, `GlassEffectContainer`, `glassEffect(_:in:)`, `scrollEdgeEffectStyle(_:for:)`, `scrollEdgeEffectHidden(_:for:)`, `safeAreaBar`, `backgroundExtensionEffect()`, `ConcentricRectangle`, `ToolbarSpacer`, `ToolbarOverflowMenu`, `ToolbarItemVisibilityPriority`, `toolbarVerticalBehavior(_:)`, `tabBarMinimizeBehavior(_:)`, `searchToolbarBehavior(_:)`, `TabRole.prominent`, `ArrangementView`, `ReservedRegion`, `sensoryFeedback(_:trigger:)`, `navigationTransition(_:)`, `matchedTransitionSource(id:in:)`, `lineHeight(_:)`, `writingToolsBehavior(_:)`, `ContentUnavailableView`, `inspector(isPresented:content:)`, `swipeActionsContainer()`, `accessibilityLinkedGroup(id:in:)`, `appearsActive`, `accessibilityReduceTransparency`, `accessibilityReduceMotion`, `colorSchemeContrast`, `accessibilityDifferentiateWithoutColor`, `legibilityWeight`, `ScaledMetric`.
- WWDC26-SwiftUI-Guide: https://developer.apple.com/wwdc26/guides/swiftui/
- WWDC26-269: What's new in SwiftUI. https://developer.apple.com/videos/play/wwdc2026/269/
- WWDC26-289: Modernize your AppKit app. https://developer.apple.com/videos/play/wwdc2026/289/
- WWDC26-250: Principles of great design. https://developer.apple.com/videos/play/wwdc2026/250/
- WWDC26-292: Design intuitive search experiences. https://developer.apple.com/videos/play/wwdc2026/292/
- WWDC26-370: Elevate your app's text experience with TextKit. https://developer.apple.com/videos/play/wwdc2026/370/
- WWDC26-219: Enhance the accessibility of your reading app. https://developer.apple.com/videos/play/wwdc2026/219/
- WWDC26-220: Refine accessibility for custom controls. https://developer.apple.com/videos/play/wwdc2026/220/
- WWDC26-321: Dive into lazy stacks and scrolling with SwiftUI. https://developer.apple.com/videos/play/wwdc2026/321/
- WWDC26-268: Profile, fix and verify: improve app responsiveness with Instruments. https://developer.apple.com/videos/play/wwdc2026/268/
- WWDC26-242: Build agentic app experiences with the Foundation Models framework (engineering only; no design guidance). https://developer.apple.com/videos/play/wwdc2026/242/
- TT-Duo: Design for iPhone Duo (Tech Talk, listed 2026-09-09). https://developer.apple.com/videos/play/tech-talks/111466/
- WWDC25-219: Meet Liquid Glass. https://developer.apple.com/videos/play/wwdc2025/219/
- WWDC25-356: Get to know the new design system. https://developer.apple.com/videos/play/wwdc2025/356/
- Apple-iOS27: https://www.apple.com/os/ios/
- Apple-macOS27: https://www.apple.com/os/macos/
- Apple SF Symbols: https://developer.apple.com/sf-symbols/
- WWDC26 design video index: https://developer.apple.com/videos/design

### Standards

- WCAG22: Web Content Accessibility Guidelines 2.2, W3C Recommendation, edition of 2024-12-12. https://www.w3.org/TR/WCAG22/
- WCAG-Target: Understanding SC 2.5.8. https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html
- WAI-WCAG3: WCAG 3 Introduction, updated 2026-09-25. https://www.w3.org/WAI/standards-guidelines/wcag/wcag3-intro/
- WCAG3-Draft: WCAG 3.0 Working Draft, 2026-03-03. https://www.w3.org/TR/2026/WD-wcag-3.0-20260303/

### Research

- HAX: Amershi et al., Guidelines for Human-AI Interaction, CHI 2019. https://www.microsoft.com/en-us/research/publication/guidelines-for-human-ai-interaction/ (guideline text read from the paper PDF); toolkit page https://www.microsoft.com/en-us/haxtoolkit/ai-guidelines/
- Dhillon-2024: Shaping Human-AI Collaboration: Varied Scaffolding Levels in Co-writing with Language Models, CHI 2024. https://arxiv.org/abs/2402.11723
- Jakesch-2023: Co-Writing with Opinionated Language Models Affects Users' Views, CHI 2023. https://arxiv.org/abs/2302.00560
- Lee-2025: The Impact of Generative AI on Critical Thinking, CHI 2025. https://www.microsoft.com/en-us/research/publication/the-impact-of-generative-ai-on-critical-thinking-self-reported-reductions-in-cognitive-effort-and-confidence-effects-from-a-survey-of-knowledge-workers/
- Bucinca-2021: To Trust or to Think: Cognitive Forcing Functions Can Reduce Overreliance on AI. https://arxiv.org/abs/2102.09692
- Kosmyna-2025: Your Brain on ChatGPT (preprint, v2 December 2025). https://arxiv.org/abs/2506.08872
- Lee-DesignSpace-2024: A Design Space for Intelligent and Interactive Writing Assistants, CHI 2024. https://arxiv.org/abs/2403.14117
- Sarkar-2024: AI Should Challenge, Not Obey, CACM 67(10), October 2024. https://arxiv.org/abs/2411.02263
- Rello-2016: Make It Big! The Effect of Font Size and Line Spacing on Online Readability, CHI 2016, DOI 10.1145/2858036.2858204 (via https://researchr.org/publication/RelloPM16 and secondary summaries)
- LineLength-Secondary: https://www.humanfactors.com/newsletters/optimal_line_length.asp and related secondary summaries of Dyson and Haselgrove 2001

### Nielsen Norman Group

- NNG-LG: Liquid Glass Is Cracked, and Usability Suffers in iOS 26, Raluca Budiu, 2025-10-10. https://www.nngroup.com/articles/liquid-glass/
- NNG-State: State of UX 2026, 2026-01-16. https://www.nngroup.com/articles/state-of-ux-2026/
- NNG-XAI: Explainable AI in Chat Interfaces, Megan Chan, 2025-12-12. https://www.nngroup.com/articles/explainable-ai/
- NNG-Chat: AI Chat Is Not (Always) the Answer, 2024-03-01. https://www.nngroup.com/articles/ai-chat-not-the-answer/
- NNG-Scope: Scope in Generative AI Features, Kate Moran, 2025-02-28. https://www.nngroup.com/articles/scope-ai-features/
- NNG-Sparkles: The Proliferation and Problem of the Sparkles Icon, Kate Kaplan, 2024-09-20. https://www.nngroup.com/articles/ai-sparkles-icon-problem/
- NNG-Agents: Designing AI Agents: 4 Lessons from China's Qwen Agent, 2026-05-08. https://www.nngroup.com/articles/designing-ai-agents/
- NNG-Handmade: Handmade Designs: The New Trust Signal, 2026-04-10. https://www.nngroup.com/articles/handmade-designs/
- NNG AI study guide (index), 2026-09-18. https://www.nngroup.com/articles/designing-ai-study-guide/
- NNG-Heuristics: 10 Usability Heuristics, 1994, reviewed 2024-01-30. https://www.nngroup.com/articles/ten-usability-heuristics/
- NNG-Response: Response Times: The 3 Important Limits, 1993, updated 2014. https://www.nngroup.com/articles/response-times-3-important-limits/
- NNG-Skeleton: Skeleton Screens 101, 2023-06-04, reviewed 2026-09-02. https://www.nngroup.com/articles/skeleton-screens/
- NNG-Anim: Executing UX Animations: Duration and Motion Characteristics, 2020-02-09. https://www.nngroup.com/articles/animation-duration/
- NNG-Scent: Information Scent, 2020-02-02. https://www.nngroup.com/articles/information-scent/
- NNG-Progressive: Progressive Disclosure, 2006-12-03. https://www.nngroup.com/articles/progressive-disclosure/
- NNG-Cards: Cards: UI-Component Definition, 2016-11-06. https://www.nngroup.com/articles/cards-component/
- NNG-Empty: Designing Empty States in Complex Applications, 2021-09-19. https://www.nngroup.com/articles/empty-state-interface-design/

### Other guidance and craft sources

- PAIR-Trust: People + AI Guidebook, Explainability + Trust. https://pair.withgoogle.com/chapter/explainability-trust/ ; chapter index https://pair.withgoogle.com/guidebook-v2/chapters
- PAIR-Update: Updating the People + AI Guidebook in the age of generative AI (2023). https://medium.com/people-ai-research/updating-the-people-ai-guidebook-in-the-age-of-generative-ai-cace6c846db4
- ShapeOfAI: https://www.shapeof.ai/
- Butterick-LL: Practical Typography, Line length. https://practicaltypography.com/line-length.html
- Butterick-LS: Practical Typography, Line spacing. https://practicaltypography.com/line-spacing.html
- Baymard-LL: Readability: The Optimal Line Length, 2022-05-10. https://baymard.com/blog/line-length-readability
- iA-Focus: iA Writer, Focus Mode. https://ia.net/writer/support/editor/focus-mode
- LawsOfUX: https://lawsofux.com/doherty-threshold/ , https://lawsofux.com/fittss-law/ , https://lawsofux.com/hicks-law/ , https://lawsofux.com/jakobs-law/
- Superhuman-Palette: How to build a remarkable command palette. https://blog.superhuman.com/how-to-build-a-remarkable-command-palette/ (seen via search summary)
- Palette-Roundups: practitioner articles surfaced by search, for example https://www.saasui.design/blog/saas-search-command-palette-ux-patterns

### Press, reviews, reference

- MacStories-iOS27: iOS and iPadOS 27: The MacStories Review, design section, September 2026. https://www.macstories.net/stories/ios-and-ipados-27-review/2/
- SixColors-27: macOS 27 Golden Gate Review, Jason Snell, 2026-09-14. https://sixcolors.com/post/2026/09/macos-27-golden-gate-review-bridging-the-tahoe-gap/
- 9to5-iOS27: 2026-06-08. https://9to5mac.com/2026/06/08/apple-updates-liquid-glass-ui-in-ios-27-with-new-slider-to-customize-how-it-looks/
- 9to5-GG: 2026-06-08. https://9to5mac.com/2026/06/08/apple-announces-macos-golden-gate-27/
- 9to5-Tahoe: 2026-06-09. https://9to5mac.com/2026/06/09/macos-27-golden-gate-includes-these-changes-that-tahoe-critics-will-appreciate/
- 9to5-Fixes: 2026-06-12. https://9to5mac.com/2026/06/12/ios-27-fixes-liquid-glass-and-not-just-with-a-slider/
- MacRumors-LG27: 2026-06-10. https://macrumors.com/2026/06/10/how-liquid-glass-is-changing-in-ios-27
- Ars-via-MDN: 2026-09-17 excerpt. https://macdailynews.com/2026/09/17/ars-technica-reviews-macos-27-golden-gate-a-major-leap-for-apple-intelligence/
- TidBITS-Icons: How Tahoe's Menu Icons Undermine Usability, Adam Engst, 2026-01-06. https://tidbits.com/2026/01/06/how-tahoes-menu-icons-undermine-usability/
- DF-Dye: 2025-12-03. https://daringfireball.net/linked/2025/12/03/alan-dye-leaves-apple-for-meta
- Wikipedia-LG: Liquid Glass (timeline and references). https://en.wikipedia.org/wiki/Liquid_Glass
- WWDC 2026 viewing guide (session index). https://useyourloaf.com/blog/wwdc-2026-viewing-guide/
- Community-Glass: https://juniperphoton.substack.com/p/adopting-liquid-glass-experiences and similar developer write-ups
- Trends-Roundups: agency and vendor 2026 trend lists surfaced by search (for example https://uxpin.com/studio/blog/ui-ux-design-trends/); used only to characterise the genre
