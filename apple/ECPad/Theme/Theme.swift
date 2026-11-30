//
// DESIGN TOKENS for the Apple app: the only place visual values live.
//
// Property names mirror the CSS variables in `src/styles/theme.css`
// (`--list-fg-muted` -> `listFgMuted`, `--h1-size` -> `h1Size`), so the web
// and native apps stay parallel. Change a value here and every view follows.
//
// Colors are light/dark pairs (`ThemeColor`) that resolve against the
// current appearance, so "System" mode just works; forced Light/Dark is
// applied by `ThemeMode.apply()` at the window/app level.
//
import CoreText
import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
#else
import UIKit
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
#endif

// MARK: - Color pair

/// A light/dark color pair, with an optional stronger pair for Increase Contrast. `platform`
/// is a dynamic NSColor/UIColor; `color` wraps it for SwiftUI.
struct ThemeColor: @unchecked Sendable {
    let platform: PlatformColor
    /// The raw values, for contrast checks in tests.
    let light: UInt32
    let dark: UInt32
    /// Increase Contrast values (the normal pair when nil).
    let highContrastLight: UInt32
    let highContrastDark: UInt32

    init(_ light: UInt32, _ dark: UInt32, highContrast: (light: UInt32, dark: UInt32)? = nil,
         alpha: CGFloat = 1, darkAlpha: CGFloat? = nil) {
        self.light = light
        self.dark = dark
        highContrastLight = highContrast?.light ?? light
        highContrastDark = highContrast?.dark ?? dark
        let l = ThemeColor.make(light, alpha)
        let d = ThemeColor.make(dark, darkAlpha ?? alpha)
        let hl = ThemeColor.make(highContrastLight, alpha)
        let hd = ThemeColor.make(highContrastDark, darkAlpha ?? alpha)
        #if os(macOS)
        platform = NSColor(name: nil) { appearance in
            let v = ThemeColor.variant(appearance.bestMatch(from: ThemeColor.appearances))
            return v.dark ? (v.highContrast ? hd : d) : (v.highContrast ? hl : l)
        }
        #else
        platform = UIColor { traits in
            let high = traits.accessibilityContrast == .high
            return traits.userInterfaceStyle == .dark ? (high ? hd : d) : (high ? hl : l)
        }
        #endif
    }

    /// Same value in both appearances.
    init(_ both: UInt32, alpha: CGFloat = 1) { self.init(both, both, alpha: alpha) }

    #if os(macOS)
    /// The appearances a color tells apart (Increase Contrast turns on the high-contrast ones).
    static let appearances: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]

    static func variant(_ name: NSAppearance.Name?) -> (dark: Bool, highContrast: Bool) {
        switch name {
        case .darkAqua?: (true, false)
        case .accessibilityHighContrastAqua?: (false, true)
        case .accessibilityHighContrastDarkAqua?: (true, true)
        default: (false, false)
        }
    }
    #endif

    /// The value for an appearance (what `platform` resolves to), for tests and drawing code.
    func value(dark: Bool, highContrast: Bool) -> UInt32 {
        dark ? (highContrast ? highContrastDark : self.dark) : (highContrast ? highContrastLight : light)
    }

    var color: Color { Color(platform) }

    /// The light appearance's value as a fixed color: PencilKit keeps ink in light-appearance
    /// colors and shows them adapted (black ink reads white in Dark Mode).
    var lightPlatform: PlatformColor { ThemeColor.make(light, 1) }

    private static func make(_ hex: UInt32, _ alpha: CGFloat) -> PlatformColor {
        PlatformColor(
            red: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Theme

struct Theme: @unchecked Sendable {
    // ---- Typography ----
    /// The writer's text preferences (Settings › Writing › Text): every editor size, spacing and
    /// face below derives from them. `standard` uses the defaults, which are these tokens' values.
    var typography = TypographyPreferences.default
    /// iOS Settings › Accessibility › Bold Text: chrome (`ui`) steps its weight up and the editor's
    /// face is bold (Helvetica Neue does not do it by itself). Set from the environment's
    /// `legibilityWeight` (`LegibilityWeightTheme`) and, for the editor, `EditorController.applyBoldText`.
    var boldText = false
    /// --font-editor fallback when the chosen face is missing: first installed family wins.
    let fontEditor = ["Helvetica Neue", "Helvetica"]
    /// --font-ui: Helvetica Neue for every piece of chrome (falls back to the system font).
    let fontUI = "Helvetica Neue"
    // --font-code is the system monospaced font (SF Mono).

    let uiSize: CGFloat = 13          // --ui-size
    let uiSizeSm: CGFloat = 11.5      // --ui-size-sm
    #if os(iOS)
    let uiSizeXs: CGFloat = 11        // quiet metadata: version number (iOS's smallest text size)
    #else
    let uiSizeXs: CGFloat = 10        // quiet metadata: version number (the Mac's smallest text size)
    #endif
    let uiSizeTitle: CGFloat = 13.5   // --ui-size-title
    let uiWeightStrong: Font.Weight = .medium  // --ui-weight-strong (500)

    var editorSize: CGFloat { typography.size }                // --editor-size (default 17)
    var editorLineHeight: CGFloat { typography.lineSpacing }   // --editor-line-height (default 1.55)
    /// Font-width–compensated measure: scales `typography.lineWidth.measure` by the active font
    /// family's average prose glyph width at the reference size (relative to Helvetica Neue 17 pt),
    /// so wider faces like SF Mono keep a comfortable character count without crowding out the
    /// Project Rail or margin notes when the writer enlarges text size.
    var editorMeasure: CGFloat {
        let base = typography.lineWidth.measure
        guard base.isFinite else { return base }
        if typography.font == .helveticaNeue { return base }
        let refSize = TypographyPreferences.default.size
        let sampleFont = Theme.font(typography.font, size: refSize) ?? editorFont(size: refSize)
        let ratio = Theme.proseCharWidth(sampleFont) / Theme.referenceCharWidth
        return (base * ratio).rounded()
    }
    var editorParagraphSpacing: CGFloat { typography.paragraphSpacing.em }  // after a paragraph (em; default 0)
    /// Every blank line at `blankRunScale` (Half), else only the second and later in a row (Full).
    var halvesEveryBlankLine: Bool { typography.blankLine == .half }
    let editorCompactWidth: CGFloat = 520 // iOS: narrower panes use the compact padding (whatever the measure)
    let editorPadTop: CGFloat = 96        // --editor-pad-top
    let editorPadTopBesideList: CGFloat = 34 // Mac, sidebar and list shown: the note's first line level with the list's title (TextKit lays no space above a first heading)
    let editorPadBottom: CGFloat = 0.5    // room below the last line: half the visible height, so it can scroll to the middle
    let editorPadX: CGFloat = 40          // --editor-pad-x
    let editorPadXCompact: CGFloat = 20   // iPhone-width variant of --editor-pad-x
    // A note copy's page for Mark Up (2026-11-10, `MarkupEditorPage`): the editor's text on the
    // editor's colors, a phone-width column so the page shown on an iPhone reads near editor size.
    let markupPageColumn: CGFloat = 380   // the text column (points)
    let markupPageGutter: CGFloat = 44    // left and right; "¶N" sits in the left one
    let markupPageMargin: CGFloat = 96    // Mark Up's pictures and PDFs: at most this much of the editor's margin each side
    let markupPageTop: CGFloat = 40
    let markupPageBottom: CGFloat = 48    // room for the quiet footer
    let markupPageAspect: CGFloat = 1.414 // height / width (A-series paper)
    let markupLabelSize: CGFloat = 10     // "¶N" and the page's footer, in textMuted
    let markupPageDisplayMax: CGFloat = 640 // an older Letter-sheet copy is shown at most this wide; an editor page is shown at its own width
    // Print… (2026-11-17, `NotePrint`): the note on the print system's paper, always light.
    let printMargin: CGFloat = 54         // at least this much paper around the text (¾ inch); more where the printer can't reach
    let printResolution: CGFloat = 300    // pictures and Pencil ink are drawn at least this many dots per inch

    var h1Size: CGFloat { 1.62 * typography.headingSize.scale }   // --h1-size (em)
    var h2Size: CGFloat { 1.30 * typography.headingSize.scale }   // --h2-size
    var h3Size: CGFloat { 1.12 * typography.headingSize.scale }   // --h3-size
    var h4Size: CGFloat { 1.0 * typography.headingSize.scale }    // --h4-size (also h5, h6)
    let headingLineHeight: CGFloat = 1.2  // --heading-line-height
    let headingSpaceBefore: CGFloat = 1.0 // above a heading (em): clearly more than below
    let headingSpaceAfter: CGFloat = 0.5  // below a heading (em): room under it (0.2 read as one more line of text, 2026-10-15)
    let blankRunScale: CGFloat = 0.5      // 2nd+ consecutive blank line, fraction of a body line
    let codeSize: CGFloat = 0.86          // .cm-md-code font-size (em)
    let codeLineHeight: CGFloat = 1.55    // .cm-codeblock line-height
    let inlineCodePadX: CGFloat = 2.5     // optical pill overhang on each side of an inline code span (pt)
    let inlineCodePadY: CGFloat = 1.5     // vertical breathing room above ascender / below descender (pt)
    let listIndent: CGFloat = 1.60        // .cm-li hanging indent (em), clear step per nesting level
    let listItemSpacing: CGFloat = 0.35   // minimum breathing room after each list item (em)
    let listMarkerCenter: CGFloat = 0.48  // bullet / task box center, as a fraction of the gutter left of the text
    let listBulletSize: CGFloat = 0.28    // drawn level-0 bullet diameter (em)
    let listBulletNestedSize: CGFloat = 0.27 // drawn level-1 hollow circle diameter (em)
    let listBulletDeepSize: CGFloat = 0.22   // drawn level-2+ small square side (em)
    let listBulletStroke: CGFloat = 1.1      // hollow nested bullet outline width (pt)
    let listBulletNestedAlpha: CGFloat = 0.78 // quieter nested hollow bullet so level-0 anchors hierarchy
    let listBulletDeepAlpha: CGFloat = 0.70   // quieter deep-level marker
    let darkModeProseTracking: CGFloat = 0.015 // positive tracking (em) on dark surfaces to counter OLED halation
    let taskBoxSize: CGFloat = 0.68       // drawn task box side (em)
    let taskBoxStroke: CGFloat = 1.25     // open task box outline width (pt)
    let taskBoxClickSlop: CGFloat = 3     // a click this close (pt) to a task box ticks it (Mac)
    let taskBoxTouchTarget: CGFloat = 44  // a tap's target around a task box, within the list gutter (iOS)
    let quoteRuleWidth: CGFloat = 2.5     // .cm-quote border-left width (rounded caps, trimmed to text bounds)
    /// Minimum clear left margin (pt) outside the text column before markers hang in the optical margin.
    var opticalMarginThreshold: CGFloat {
        (max(editorSize * listIndent, editorSize * 2.0) + space5).rounded()
    }
    let foldedLineHeight: CGFloat = 0.001 // a folded (collapsed) excerpts line: pt, min == max (0 would mean "no max"); a 600-line transcript adds < 1 pt
    let foldChevronSize: CGFloat = 0.4    // drawn fold chevron beside "Supporting excerpts" (em)
    let hrWidth: CGFloat = 1              // drawn thematic break (---) thickness
    let caretWidth: CGFloat = 2           // insertion point width (pt); drawn only, never changes layout
    let editorImageMaxHeight: CGFloat = 420     // a pasted picture's drawn height at most (pt); scaled to the column, never up
    let editorImageSpacing: CGFloat = 12        // above and below a picture's paragraph (pt)
    let editorImagePlaceholderHeight: CGFloat = 80  // a missing / not-yet-loaded picture's muted box (pt)
    let editorImageCaretGap: CGFloat = 4        // the caret beside a picture, from its edge (pt)
    let editorImageSelectedAlpha: CGFloat = 0.5 // `editorSelection` over a selected picture
    let tableSpacing: CGFloat = 12               // above and below a rendered table
    let tableTextScale: CGFloat = 0.90           // table cells set slightly smaller than body prose for crisp scanning
    var tableFontSize: CGFloat { (editorSize * tableTextScale * 2).rounded() / 2 }
    let tableLineHeight: CGFloat = 1.38          // tighter cell leading than long-form prose
    let tableCellPaddingX: CGFloat = 12          // cell inset on the 4-pt grid
    let tableCellPaddingY: CGFloat = 8
    let tableColumnMinWidth: CGFloat = 64
    #if os(macOS)
    let tableColumnMaxFraction: CGFloat = 0.5    // two long columns fit; a third can scroll the first fully away
    #else
    let tableColumnMaxFraction: CGFloat = 0.4
    #endif
    let tableRowMinHeight: CGFloat = 36
    let tableRadius: CGFloat = 8
    let tableDividerWidth: CGFloat = 0.5
    let tableHeaderDividerWidth: CGFloat = 1     // firmer rule beneath the header row (Bringhurst/Tufte: horizontal rules)
    let tableScrollbarHeight: CGFloat = 12
    let tableScrollbarInset: CGFloat = 4
    let tableScrollbarThickness: CGFloat = 4
    let tableScrollbarMinThumb: CGFloat = 24

    // ---- Typewriter (View > Typewriter Scrolling, View > Focus On) ----
    let typewriterMiddle: CGFloat = 0.45      // caret line position, fraction of the viewport height
    let typewriterUpperThird: CGFloat = 0.33
    let typewriterLowerThird: CGFloat = 0.67
    let typewriterScrollDuration: Double = 0.12  // ease-out re-centering after a keystroke (s)
    let focusChromeAlpha: CGFloat = 0.45      // code panel / quote rule / rule opacity outside the focused unit

    // ---- Spacing & shape ----
    let space1: CGFloat = 2
    let space2: CGFloat = 4
    let space3: CGFloat = 8
    let space4: CGFloat = 12
    let space5: CGFloat = 16
    let space6: CGFloat = 24
    let space7: CGFloat = 32
    let space8: CGFloat = 48

    let radiusSm: CGFloat = 4
    let radiusMd: CGFloat = 6
    let radiusLg: CGFloat = 10

    // ---- Window + drawer geometry (drawer + note, like a chat app's sidebar) ----
    let drawerWidth: CGFloat = 260
    let sidebarWidth: CGFloat = 220          // Mac: the sidebar (Search, Projects, Folders, Themes)
    let listWidth: CGFloat = 300             // Mac: the list column's default width…
    let listMinWidth: CGFloat = 240          // …dragged no narrower…
    let listMaxWidth: CGFloat = 440          // …and no wider
    let listResizeHandle: CGFloat = 6        // the hit area of its trailing edge
    let drawerMin: CGFloat = 220
    let drawerMax: CGFloat = 340
    let sidebarFooterFade: CGFloat = 24      // the sidebar's rows fade into its footer over this height (and end this far above it)
    let splitNoteMinWidth: CGFloat = 360     // iPad / the Duo unfolded: sidebar and list sit beside the note only while it keeps an iPhone's width; else they slide over it
    let drawerRowHeight: CGFloat = 30        // Mac row (HIG sidebar rows are 28–36pt)
    let drawerRowHeightPad: CGFloat = 34     // iPad row
    let drawerRowHeightTouch: CGFloat = 44   // iPhone: minimum touch target
    #if os(iOS)
    let minimumHitTarget: CGFloat = 44       // a small control's hit area at least (`TouchTarget`): iOS's 44 × 44 pt
    #else
    let minimumHitTarget: CGFloat = 20       // the Mac's floor (20 × 20 pt)
    #endif
    let drawerRowRadius: CGFloat = 8
    #if os(iOS)
    let selectionBarHeight: CGFloat = 44         // iOS: a touch row (2026-11-14; was the Mac's 34)…
    let selectionBarButtonWidth: CGFloat = 32    // …of 32 pt buttons…
    #else
    let selectionBarHeight: CGFloat = 34
    let selectionBarButtonWidth: CGFloat = 28
    #endif
    let selectionBarStyleWidth: CGFloat = 78
    let selectionBarListWidth: CGFloat = 38
    #if os(iOS)
    let selectionBarWidth: CGFloat = 380         // …every control on screen at 402 pt and the Duo's 466 pt outer display
    #else
    let selectionBarWidth: CGFloat = 350
    #endif
    let selectionBarSeparatorWidth: CGFloat = 0.5
    let selectionBarSeparatorHeight: CGFloat = 18
    let selectionBarSettleDelay: TimeInterval = 0.25
    let drawerInset: CGFloat = 8             // highlight inset from the drawer edges
    let drawerRowPadX: CGFloat = 10          // text inset inside a row
    let drawerIndent: CGFloat = 14           // per nesting level of folders
    let drawerSectionGap: CGFloat = 14       // space above a section header
    let drawerIconSize: CGFloat = 15         // folder / trash glyphs
    // ---- Sidebar rows (2026-11-20, the HIG pass; `SidebarMetrics`) ----
    // Mac: measured from a system `List { Label }.listStyle(.sidebar)` laid out offscreen under each
    // `sidebarRowSize` on macOS 27 (`SidebarMetricsTests`): row pitch 25 / 32 / 40 pt, title 11 / 13 /
    // 15 pt, symbol 14 / 16.5 / 19 pt, the title at x 26 / 30 / 32 (icon column + `sidebarIconGap`).
    let sidebarMetricsSmall = SidebarMetrics(rowHeight: 25, titleSize: 11, detailSize: 10, iconSize: 14, iconColumn: 20, chevronSize: 8)
    let sidebarMetricsMedium = SidebarMetrics(rowHeight: 32, titleSize: 13, detailSize: 11.5, iconSize: 16.5, iconColumn: 24, chevronSize: 9.5)
    let sidebarMetricsLarge = SidebarMetrics(rowHeight: 40, titleSize: 15, detailSize: 13, iconSize: 19, iconColumn: 26, chevronSize: 11)
    // iOS (the iPhone's drawer, iPad and the unfolded Duo): the Mac's medium set on 44 pt touch rows;
    // text, symbols and the icon column scale with Dynamic Type and the row grows with them.
    let sidebarMetricsTouch = SidebarMetrics(rowHeight: 44, titleSize: 13, detailSize: 11.5, iconSize: 16.5, iconColumn: 24, chevronSize: 9.5)
    let sidebarIconGap: CGFloat = 6          // icon column → title
    #if os(iOS)
    let sidebarGroupGap: CGFloat = 0         // iOS: the header's own 44 pt hit target (title at its foot) is the gap between groups
    #else
    let sidebarGroupGap: CGFloat = 14        // the one gap between groups (above each group header's 20 pt target); none inside a group
    #endif
    let sidebarHeaderGap: CGFloat = 4        // group header → its first row, every group
    let sidebarTopGap: CGFloat = 4           // above the top group
    let drawerPhoneWidthFraction: CGFloat = 0.84  // iPhone overlay drawer width
    let drawerPhoneMaxWidth: CGFloat = 360        // iPhone overlay drawer cap on wide phones / landscape
    let drawerAnimation: Double = 0.25       // slide duration (s); with typewriter re-centering, the only animations (none with Reduce Motion)
    let focusRingWidth: CGFloat = 2          // keyboard focus on a drawer row: textPrimary outline
    let highContrastRowStroke: CGFloat = 1   // Increase Contrast: iconFg outline on the selected row
    let dimOpacity: Double = 0.25            // scrim behind the iPhone drawer
    let pressedOpacity: Double = 0.8         // a primary button or a note card while pressed
    let smallControlHeight: CGFloat = 20     // a primary button, level with .small bordered buttons (Mac)
    let largeControlHeight: CGFloat = 28     // a screen's single primary button (.large glass capsule, Mac)
    let primaryCapsulePadX: CGFloat = 9      // label inset of the system's small glass capsule (Mac; a disabled primary matches it)
    let primaryCapsulePadXLarge: CGFloat = 15 // …and of its large one
    let floatingIconSize: CGFloat = 17
    let titleBarHeight: CGFloat = 32         // Mac: drawer top row, level with the traffic lights
    let trafficLightsWidth: CGFloat = 70     // Mac: room left of the title-bar buttons
    let titleIconSize: CGFloat = 28          // Mac: title-bar button hit area
    let besideHeaderHeight: CGFloat = 44     // iOS: Open Beside's title rows (the left note's and the right's, level)
    let drawerGlyphLong: CGFloat = 18        // iPhone drawer button: two lines, the lower shorter
    let drawerGlyphShort: CGFloat = 11
    let drawerGlyphGap: CGFloat = 5
    let drawerGlyphStroke: CGFloat = 2
    let statusbarHeight: CGFloat = 26
    let statusbarNoticeFade: Double = 0.25   // Claude's filing line in and out of the footer (s); none with Reduce Motion
    let homeCaptureHeight: CGFloat = 68      // Home: New Note / Record glass tiles (icon + title; 35% under the first 104)
    let homeCaptureGlyphSize: CGFloat = 22
    let homeCaptureRadius: CGFloat = 20
    let phoneNoteTitleSize: CGFloat = 16         // iPhone card title (Medium; stepped down from 17 Bold for calmer hierarchy)
    let phoneNotePreviewSize: CGFloat = 13       // iPhone card preview (Apple Footnote, up from 11.5 for mobile legibility)
    let pageGutter: CGFloat = 16                 // one leading/trailing inset for Home tiles, list headers and note cards
    let phoneNoteCardInsetY: CGFloat = 6         // adjacent rows leave 12 pt between cards
    let phoneNoteThumbnailSize: CGFloat = 40
    let phoneNoteThumbnailRadius: CGFloat = 6
    let windowDefaultWidth: CGFloat = 1180  // first-launch Mac window
    let windowDefaultHeight: CGFloat = 760
    let windowMinWidth: CGFloat = 640       // measure + padding stays readable
    let windowMinHeight: CGFloat = 420
    let searchWidth: CGFloat = 560          // ⌘K search panel
    let searchHeight: CGFloat = 440
    let lockGlyphSize: CGFloat = 40
    let lockFieldWidth: CGFloat = 220        // the lock screen's password field
    let settingsWidth: CGFloat = 560        // Mac Settings window minimum width
    let settingsMinHeight: CGFloat = 420
    let settingsFolderListMaxHeight: CGFloat = 320
    let shortcutsWidth: CGFloat = 360       // Help › EC Pad Keyboard Shortcuts window
    let notePanelWidth: CGFloat = 280
    let markupReviewPanelWidth: CGFloat = 360   // iPad / iPhone Duo inner display: the Markup review beside the note…
    let markupReviewMinNoteWidth: CGFloat = 360 // …only while the note keeps an iPhone's width; else the review is a sheet
    let draftPaneMinWidth: CGFloat = 420     // Mac Draft pane beside the note: the window's minimum grows by this
    let claudeInspectorWidth: CGFloat = 320  // Mac Claude reading/margins inspector: default width (keeps editor dominant)
    let claudeInspectorMinWidth: CGFloat = 280
    let claudeInspectorMaxWidth: CGFloat = 480
    let draftTurnsMaxHeight: CGFloat = 88    // the pane's list of instructions so far, scrolling past this
    let polishMeasure: CGFloat = 680         // Polish: centered interview reading width
    let polishAnswerMinHeight: CGFloat = 56  // Polish: a roomy two-line answer field
    let polishProgressWidth: CGFloat = 220   // Polish sticky footer's compact progress track
    let polishProgressHeight: CGFloat = 2    // Polish sticky footer's thin progress track
    let draftPaneEditorPadTop: CGFloat = 20  // the pane's editor starts just under its controls, not at `editorPadTop`
    let notePanelHeadingIndent: CGFloat = 12
    let outlineRowHeight: CGFloat = 28       // Contents tab rows (Mac; iOS keeps touch height)
    let aiWindowTitleSize: CGFloat = 17.5    // a page or column title (Insights, a project, the list column's scope), semibold
    let insightsMeasure: CGFloat = 640       // Insights page column (Mac, iPad); the iPhone uses its width
    // Project rail (2026-11-12): the open item's project, one line per item, in the detail's left margin.
    let projectRailWidth: CGFloat = 208      // the rail's rows
    let projectRailGutter: CGFloat = 24      // the detail's leading edge → the rail, and the rail → the text column (at least)
    let projectRailRowHeightMac: CGFloat = 26 // a row on the Mac (iPad: `drawerRowHeightPad`)
    let projectRailTopMac: CGFloat = 72      // Mac: under the floating title row and an item's header line
    let projectRailTopPad: CGFloat = 40      // iPad: under an item's header line, below the bar
    // Book reader (2026-11-11): a page per screen, the writing margin beside it.
    let bookTextSize: CGFloat = 18           // the book's type by default (the writer's font, Helvetica Neue)
    let bookTextSizeMin: CGFloat = 13
    let bookTextSizeMax: CGFloat = 30
    let bookPagePadX: CGFloat = 32           // the page's side margins (regular width)
    let bookPagePadXCompact: CGFloat = 20    // …on a phone's width
    let bookPagePadTop: CGFloat = 12
    let bookPagePadBottom: CGFloat = 16
    let bookPageMaxWidth: CGFloat = 720      // a wide window centres a page this wide (a readable line)
    let bookMarginWidth: CGFloat = 220       // the writing margin beside the page (regular width)
    let bookMarginWidthCompact: CGFloat = 150 // …shown on a phone's width (it narrows the page)
    let bookRegularMinWidth: CGFloat = 700   // Mac: the reader's width from which the margin shows by default
    let bookBarHeight: CGFloat = 44          // the reader's top bar and footer
    let bookMarginNoteLines = 6              // a typed margin note's lines before it is cut (tap to read it all)
    let insightsSectionGap: CGFloat = 40     // space above each Insights section title
    let insightsDateSize: CGFloat = 26       // the Insights page's date ("Monday, October 26"), semibold
    let insightsSectionSize: CGFloat = 15    // an Insights section title, semibold
    let insightsCardTitleSize: CGFloat = 14  // an Insights card's title, semibold
    let insightsPreviewWidth: CGFloat = 440  // a source's preview popover (Mac)
    let insightsPreviewHeight: CGFloat = 320 // its passage's most height before it scrolls
    let projectBoxHeight: CGFloat = 44       // the project page's box (ask, add a link, note or meeting): its minimum height
    let projectItemHeight: CGFloat = 40      // a project item row: title over its muted folder / host / file line
    #if os(iOS)
    let chipSize: CGFloat = 11               // a row's kind / person chip (the filter chips use uiSizeSm); iOS's smallest text size
    #else
    let chipSize: CGFloat = 10.5             // a row's kind / person chip (the filter chips use uiSizeSm)
    #endif
    let chipPadX: CGFloat = 6                // its capsule's side padding
    let chipSelectedStroke: CGFloat = 1      // a selected filter chip: an iconFg outline on its fieldBg fill
    let previousResultOpacity: Double = 0.6  // an earlier analysis while the new one has not started arriving (≥ 4.5:1 light and dark)
    let sparklineWidth: CGFloat = 96         // a theme's 12-month sparkline: textMuted line, textPrimary latest dot
    let sparklineHeight: CGFloat = 18
    let sparklineStroke: CGFloat = 1.5
    let sparklineDot: CGFloat = 4
    let notePanelDividerWidth: CGFloat = 1   // the Draft pane's rule between its controls and its editor

    // ---- Liquid Glass (Theme/ThemeGlass.swift: `ecGlass`, control / panel / chrome) ----
    let glassPanelRadius: CGFloat = 16       // floating panels: the drawer, note panel, Draft pane, ⌘K (continuous)
    let glassBorderWidth: CGFloat = 1        // the solid fallback's mdHr outline; Increase Contrast's iconFg outline
    let glassBlockRadius: CGFloat = 12       // answer blocks, quotes and fields inside a panel (continuous)
    let chatListHeight: CGFloat = 180        // Insights chat: every recent conversation (Show More), scrolling past this
    let selectionAskWidth: CGFloat = 380       // Ask About Selection popover
    let selectionAskAnswerHeight: CGFloat = 360
    let noteSettingsHeight: CGFloat = 620      // Mac Note Settings… sheet (settingsWidth wide)
    let voiceSheetHeight: CGFloat = 480        // Mac Record Voice Memo… sheet (settingsWidth wide): menu, the live words, meter, Record
    let voiceTranscriptSizeMac: CGFloat = 15   // Mac sheet: the live words
    let voiceTranscriptMacHeight: CGFloat = 150 // Mac sheet: the live words' scrolling area
    let voiceButtonSize: CGFloat = 64          // the record / stop circle
    let voiceRecordButtonSize: CGFloat = 76    // iPhone recording screen: the glass Record / Stop
    let voiceRecordGlyphSize: CGFloat = 28     // its mic.fill / stop.fill
    let voiceSideButtonSize: CGFloat = 52      // iPhone: Discard and Pause beside it (glass)
    let voiceFloatingMicSize: CGFloat = 64     // iPhone: the floating glass mic (one tap records)
    let projectMicSize: CGFloat = 52           // the project page's big mic beside its box (Mac, iPhone)
    let projectMicGlyphSize: CGFloat = 20      // its mic.fill (the “+” beside the box uses the same size)
    let artifactCardRadius: CGFloat = 8        // a project's artifact card: mainBg, a hairline mdHr border
    let artifactBorderWidth: CGFloat = 0.5     // its hairline
    let artifactCardMinHeight: CGFloat = 116   // its minimum height (cards in a row line up)
    let artifactTwoColumnsWidth: CGFloat = 340 // the list column's width from which cards sit two to a row (Mac, iPad)
    let artifactThumbHeight: CGFloat = 64      // a PDF card's first-page thumbnail
    let artifactDropZoneHeight: CGFloat = 88   // the dashed drop zone under few cards
    let artifactDropDash: CGFloat = 4          // its dash
    let voiceFloatingGlyphSize: CGFloat = 24   // its mic.fill
    let voiceTranscriptSize: CGFloat = 22      // iPhone: the live words, Helvetica Neue
    let voiceTranscriptLineSpacing: CGFloat = 0.25  // × size, between the live lines
    let voiceMenuSize: CGFloat = 15            // iPhone: “Save to: Journal ▾”, Done, the time
    let voiceMeterBar: CGFloat = 3             // the level meter: one bar's width (and a quiet bar's height)
    let voiceMeterGap: CGFloat = 3
    let voiceMeterHeight: CGFloat = 32         // a full-scale bar
    var voiceMeterWidth: CGFloat { CGFloat(VoiceLevels.count) * (voiceMeterBar + voiceMeterGap) - voiceMeterGap }
    let transcriptImportWidth: CGFloat = 560   // Note Settings > Import transcript… sheet
    let transcriptImportHeight: CGFloat = 220  // minimum height of its pasted-transcript editor
    let linkImportWidth: CGFloat = 440         // Mac: File > Import from Link… sheet
    let projectShareWidth: CGFloat = 420       // Mac: Share Project… and a shared project's “Add …?” sheets

    // ---- Neutral palette (pure grays, no tint) ----
    static let white: UInt32 = 0xffffff
    static let gray50: UInt32 = 0xf9f9f9     // drawer (light)
    static let gray100: UInt32 = 0xf3f3f3    // row hover (light)
    static let gray150: UInt32 = 0xececec    // row selection (light)
    static let gray200: UInt32 = 0xe3e3e3
    static let gray250: UInt32 = 0xd9d9d9    // editor selection (light)
    static let gray300: UInt32 = 0xcdcdcd
    static let gray400: UInt32 = 0xb4b4b4
    static let gray500: UInt32 = 0x9b9b9b
    static let gray520: UInt32 = 0x949494    // checked task text (dark, Increase Contrast)
    static let gray550: UInt32 = 0x8a8a8a    // checked task text (light); dimmed focus text (dark, Increase Contrast)
    static let gray580: UInt32 = 0x767676    // Increase Contrast: dimmed and checked text (light), 4.5:1 on white
    static let gray600: UInt32 = 0x6b6b6b
    static let gray650: UInt32 = 0x474747    // editor selection (dark)
    static let gray700: UInt32 = 0x5d5d5d
    static let gray720: UInt32 = 0x5a5a5a    // dimmed text outside the focused unit (dark)
    static let gray750: UInt32 = 0x3a3a3a
    static let gray800: UInt32 = 0x2f2f2f    // row selection (dark)
    static let gray850: UInt32 = 0x2a2a2a    // row hover (dark)
    static let gray900: UInt32 = 0x000000    // note surface (dark): true black (Eddie, 2026-10-20)
    static let gray950: UInt32 = 0x000000    // drawer (dark): black like the note; the divider separates them
    static let ink: UInt32 = 0x0d0d0d
    static let paper: UInt32 = 0xe4e4e4          // OLED-calibrated dark body ink (>16:1 on black, less halation than #ececec)
    static let paperBright: UInt32 = 0xf2f2f2    // dark headings, bold & links (crisp step above body without #ffffff bloom)
    // Claude's orange (owner-approved): margin notes (`marginNote*`) and Claude-made cards (`claudeCard*`);
    // the edited blue below it for a Claude-made card the writer edited (`claudeEditedCard*`).
    static let claudeOrange: UInt32 = 0xF4A24A      // washes (light)
    static let claudeOrangeDark: UInt32 = 0xE08A2E  // washes (dark)
    static let claudeInk: UInt32 = 0x8A4D05         // Claude's words and glyphs (light)
    static let claudeInkDark: UInt32 = 0xF3B96E     // (dark)
    // A Claude note the writer edited (owner-approved 2026-11-17): a soft blue (`claudeEditedCard*`).
    static let editedBlue: UInt32 = 0x5A9BE8        // washes (light)
    static let editedBlueDark: UInt32 = 0x3D7FD0    // washes (dark)
    static let editedInk: UInt32 = 0x1F4E8C         // glyph and chosen outline (light)
    static let editedInkDark: UInt32 = 0x9CC4F2     // (dark)

    // ---- Monochrome: the "accent" is just ink ----
    let accent = ThemeColor(Theme.ink, Theme.paper)
    let accentFg = ThemeColor(Theme.white, Theme.ink)

    // ---- Surfaces ----
    let drawerBg = ThemeColor(Theme.gray50, Theme.gray950)
    let mainBg = ThemeColor(Theme.white, Theme.gray900)
    let rowHighlight = ThemeColor(Theme.gray150, Theme.gray800, highContrast: (Theme.gray250, Theme.gray750))   // selection
    let rowHover = ThemeColor(Theme.gray100, Theme.gray850)       // hover (lighter than selection)
    let controlOn = ThemeColor(Theme.gray250, Theme.gray650)      // a control that is on: the ✦ Claude button while its pane shows
    let markupInsertion = ThemeColor(Theme.gray250, Theme.gray650) // inline redline addition wash
    let fieldBg = ThemeColor(Theme.gray150, Theme.gray800)        // quiet search field
    let answerBlockBg = ThemeColor(Theme.gray100, Theme.gray850)  // Claude tab: the answer block (a quiet surface, lighter than the field)
    let liveChanged = ThemeColor(Theme.gray200, Theme.gray750, alpha: 0.55) // Live Version: changed paragraphs, fading away
    let scrim = ThemeColor(0x000000, 0x000000)

    // ---- Text + icons ----
    let textPrimary = ThemeColor(Theme.ink, Theme.paper)
    let textMuted = ThemeColor(Theme.gray600, Theme.gray500, highContrast: (Theme.gray700, Theme.gray400))  // section headers, counts (AA on every surface)
    let iconFg = ThemeColor(Theme.gray700, Theme.gray400)         // toolbar / row glyphs
    let menuDanger = ThemeColor(0xc0392b, 0xff6b5b)

    let statusbarBg = ThemeColor(Theme.white, Theme.gray900)
    /// The footer's words: muted text, Increase Contrast included.
    var statusbarFg: ThemeColor { textMuted }

    // ---- Semantic: editor surface & markdown ----
    let editorBg = ThemeColor(Theme.white, Theme.gray900)
    let editorFg = ThemeColor(Theme.ink, Theme.paper)
    let editorCaret = ThemeColor(Theme.ink, Theme.paper)
    /// Apple Pencil handwriting on a note (2026-11-13): the pen's ink, the editor's own text color
    /// (PencilKit draws its light value adapted, so it reads as ink on paper in either appearance).
    let handwritingInk = ThemeColor(Theme.ink, Theme.paper)
    /// The handwriting pen's width (points), the tool picker's until the writer picks another.
    let handwritingPenWidth: CGFloat = 2.5
    /// Increase Contrast: a step darker (light) / lighter (dark), 2.07 / 3.19 against the page, text on it 9.4 / 5.6.
    let editorSelection = ThemeColor(Theme.gray250, Theme.gray650, highContrast: (Theme.gray400, Theme.gray700))

    let mdMarkup = ThemeColor(Theme.gray300, Theme.gray750)   // #, *, >, `, list marks
    let mdHeading = ThemeColor(Theme.ink, Theme.paperBright, highContrast: (Theme.ink, Theme.white))
    let mdStrong = ThemeColor(Theme.ink, Theme.paperBright, highContrast: (Theme.ink, Theme.white))
    let mdLink = ThemeColor(Theme.ink, Theme.paperBright, highContrast: (Theme.ink, Theme.white))
    /// Softened link underline: guides the eye without cutting harshly across descenders.
    let mdLinkUnderline = ThemeColor(Theme.ink, Theme.paperBright, highContrast: (Theme.ink, Theme.white), alpha: 0.36, darkAlpha: 0.42)
    let mdUrl = ThemeColor(Theme.gray300, Theme.gray750)
    let mdCodeFg = ThemeColor(Theme.gray750, Theme.gray300)
    let mdCodeBg = ThemeColor(Theme.gray100, Theme.gray850)
    /// Highlights (2026-11-12, Eddie: “make it yellow”): highlighter yellow, the one hue besides
    /// margin notes' orange. Light #FFE680 behind ink; dark #6B5600 (deep amber) behind paper text,
    /// 6.0 : 1. Every highlight: a selection's, `==text==`, Pencil and book highlights, tables and
    /// pictures, the Highlights page. (Was gray200 / gray750.)
    /// Increase Contrast: a deeper yellow in light (1.51 against white, ink on it 12.9); dark keeps
    /// #6B5600, where paper text stays above 4.5 : 1 (a brighter amber would drop it to 4.1).
    let mdHighlightBg = ThemeColor(0xFFE680, 0x6B5600, highContrast: (0xFFCC33, 0x6B5600))
    /// A quoted passage's match on Insights (monochrome: not a highlight; the old highlight gray).
    let passageMatchBg = ThemeColor(Theme.gray200, Theme.gray750)
    /// Search matches inside a PDF (always on white paper, monochrome so yellow stays for highlights).
    let pdfSearchMatch = ThemeColor(Theme.gray500, Theme.gray500, alpha: 0.24, darkAlpha: 0.24)
    let pdfSearchCurrentMatch = ThemeColor(Theme.ink, Theme.ink, alpha: 0.36, darkAlpha: 0.36)
    let pdfSearchBarMaxWidth: CGFloat = 420
    let mdCodeblockBg = ThemeColor(Theme.gray100, Theme.gray800)
    /// An excerpt box's panel (`ExcerptBox`: what Add to… and a project's Highlights page append).
    let excerptBg = ThemeColor(Theme.gray100, Theme.gray800)
    /// An excerpt box's inner padding (left, right; its hidden first line and its source line's spacing above and below).
    let excerptPad: CGFloat = 20
    let tableBg = ThemeColor(Theme.gray50, Theme.gray850, alpha: 0, darkAlpha: 0)       // tables are an outline only (Eddie, 2026-10-20): no fill
    let tableHeaderBg = ThemeColor(Theme.gray100, Theme.gray800, alpha: 0, darkAlpha: 0) // the header is bold text above a rule, no fill
    let tableScrollbarTrack = ThemeColor(Theme.gray200, Theme.gray700)
    let tableScrollbarThumb = ThemeColor(Theme.gray500, Theme.gray400)
    let mdImagePlaceholderBg = ThemeColor(Theme.gray100, Theme.gray800)  // missing / loading picture box
    var mdImagePlaceholderFg: ThemeColor { textMuted }  // its words (AA on the box)
    var mdQuoteFg: ThemeColor { textMuted }
    let mdQuoteRule = ThemeColor(Theme.gray200, Theme.gray750)
    let mdHr = ThemeColor(Theme.gray200, Theme.gray750, highContrast: (Theme.gray400, Theme.gray700))  // rules and the note panel divider
    let cardBorder = ThemeColor(Theme.gray200, Theme.gray700, highContrast: (Theme.gray400, Theme.gray600)) // note cards: a hairline one step lighter than rules on black (Eddie, 2026-10-20)
    var mdListMarker: ThemeColor { textMuted }  // bullets, numbers, task boxes (AA on editorBg)
    let mdTaskDoneFg = ThemeColor(Theme.gray550, Theme.gray600, highContrast: (Theme.gray580, Theme.gray520))  // text of a checked task
    /// Text outside the focused line / sentence / paragraph: clearly lighter than body, still readable.
    let focusDimFg = ThemeColor(Theme.gray400, Theme.gray720, highContrast: (Theme.gray580, Theme.gray550))

    // ---- Margin notes (Claude's comments beside the text, Mac and wide iOS panes): the app's one hue, a soft orange ----
    let marginNoteBg = ThemeColor(Theme.claudeOrange, Theme.claudeOrangeDark, alpha: 0.14, darkAlpha: 0.18)
    let marginNoteFg = ThemeColor(Theme.claudeInk, Theme.claudeInkDark)

    // ---- Claude-made cards (owner approval 2026-11-16: "Claude-made cards differ in color from the writer's") ----
    // The margin notes' orange, quieter: a card Claude wrote (`NoteProvenance.isClaudeMade`) takes an
    // orange wash per state instead of the grays (rest < hover < selected, as `rowHover` < `rowHighlight`),
    // an orange hairline and glyph, and its selected outline in `claudeCardIcon`. Title and preview keep
    // the text colors (AA on every wash, `ClaudeCardTests`).
    let claudeCardBg = ThemeColor(Theme.claudeOrange, Theme.claudeOrangeDark, alpha: 0.08, darkAlpha: 0.14)
    let claudeCardHover = ThemeColor(Theme.claudeOrange, Theme.claudeOrangeDark, alpha: 0.12, darkAlpha: 0.20)
    let claudeCardSelected = ThemeColor(Theme.claudeOrange, Theme.claudeOrangeDark, alpha: 0.16, darkAlpha: 0.26)
    let claudeCardBorder = ThemeColor(Theme.claudeOrange, Theme.claudeOrangeDark,
                                      highContrast: (Theme.claudeInk, Theme.claudeInkDark), alpha: 0.5, darkAlpha: 0.45)
    var claudeCardIcon: ThemeColor { marginNoteFg }

    // ---- A Claude-made card the writer edited (owner approval 2026-11-17: "if i edit a claude written
    // note, it should mark that and be a different color") ----
    // The app's second approved hue, for this one purpose: a soft blue, orange's clearest partner for
    // color-blind readers, as quiet as the orange (each wash darkens the surface by the same step as
    // the orange's: rest < hover < selected). Same five roles as `claudeCard*`; title and preview keep
    // the text colors (AA on every wash, `ClaudeCardTests`). Light washes lighter than the starting
    // 4A90E2 at the orange's alphas, which put muted text at 4.3 : 1 on a chosen card in the sidebar.
    let claudeEditedCardBg = ThemeColor(Theme.editedBlue, Theme.editedBlueDark, alpha: 0.06, darkAlpha: 0.14)
    let claudeEditedCardHover = ThemeColor(Theme.editedBlue, Theme.editedBlueDark, alpha: 0.09, darkAlpha: 0.20)
    let claudeEditedCardSelected = ThemeColor(Theme.editedBlue, Theme.editedBlueDark, alpha: 0.12, darkAlpha: 0.26)
    let claudeEditedCardBorder = ThemeColor(Theme.editedBlue, Theme.editedBlueDark,
                                            highContrast: (Theme.editedInk, Theme.editedInkDark), alpha: 0.5, darkAlpha: 0.45)
    let claudeEditedCardIcon = ThemeColor(Theme.editedInk, Theme.editedInkDark)
    let marginNoteRestOpacity: CGFloat = 0.5  // a box away from the pointer; 1 on hover and with Increase Contrast
    let marginNoteFade: Double = 0.15         // rest <-> hover (s); none with Reduce Motion
    let marginNoteWidth: CGFloat = 180
    let marginNoteMinWidth: CGFloat = 140     // narrower room right of the text column: no margin notes
    let marginNoteGap: CGFloat = 16           // text column -> box, and box -> the view's right edge
    let marginNoteStackGap: CGFloat = 6       // between boxes pushed down by the one above
    let marginNoteSize: CGFloat = 11.5
    let marginNotePad: CGFloat = 8
    let marginNoteHideSize: CGFloat = 16   // the × that hides a margin note (shown on hover), and a conversation's × and …
    let marginNoteHideHit: CGFloat = 20    // Mac: the margin note ×'s hit frame (its 9 pt glyph centred in it)
    let marginNoteTouchTarget: CGFloat = 44 // iOS: a box's tap target and its Reply / Hide row, at least this tall
    let marginThreadWidth: CGFloat = 220   // a conversation's card in the margin (narrower when the room is)
    let marginThreadRadius: CGFloat = 12
    let marginThreadRuleWidth: CGFloat = 2
    let marginThreadPassageRadius: CGFloat = 3
    let marginThreadLabelSize: CGFloat = 10   // "Claude" / "You" (the Mac's smallest text size)
    let marginThreadSendSize: CGFloat = 26
    let marginThreadShadowRadius: CGFloat = 10
    let marginThreadShadowY: CGFloat = 3
    let marginThreadSurface = ThemeColor(Theme.gray50, Theme.gray850)
    let marginThreadFieldBg = ThemeColor(Theme.gray150, Theme.gray800, alpha: 0.72, darkAlpha: 0.72)
    let marginThreadShadow = ThemeColor(0x000000, 0x000000, alpha: 0.08, darkAlpha: 0)
    let marginThreadPassage = ThemeColor(Theme.ink, Theme.paper, alpha: 0.07, darkAlpha: 0.10)
    let marginThreadSendBg = ThemeColor(Theme.ink, Theme.ink)
    let marginThreadSendFg = ThemeColor(Theme.white, Theme.white)

    /// A margin note's opacity away from the pointer.
    func marginNoteRestAlpha(increaseContrast: Bool) -> CGFloat {
        increaseContrast ? 1 : marginNoteRestOpacity
    }

    static let standard = Theme()

    /// This theme with the writer's text preferences.
    func with(_ typography: TypographyPreferences) -> Theme {
        var theme = self
        theme.typography = typography
        return theme
    }

    // MARK: Fonts

    /// The editor's heading scale for `level` (h4 to h6 are the body size).
    func headingScale(_ level: Int) -> CGFloat {
        [1: h1Size, 2: h2Size, 3: h3Size][level] ?? h4Size
    }

    /// The extra space between wrapped lines that gives `font` the editor's line height
    /// (`multiple` of its size), as the editor's own paragraphs get it (`MarkdownHighlighter`):
    /// for SwiftUI `Text.lineSpacing` and table cells.
    static func lineSpacing(_ font: PlatformFont, multiple: CGFloat) -> CGFloat {
        max(0, font.pointSize * multiple - naturalLineHeight(font))
    }

    /// A line of `font` without extra spacing (what TextKit and SwiftUI lay out by default).
    static func naturalLineHeight(_ font: PlatformFont) -> CGFloat {
        #if os(macOS)
        font.ascender - font.descender + font.leading
        #else
        font.lineHeight
        #endif
    }

    /// Editor face at `size`: the writer's choice (`typography.font`), else the first installed
    /// family in `fontEditor`, else the system font. iOS: the size scales with Dynamic Type.
    func editorFont(size: CGFloat) -> PlatformFont {
        #if os(iOS)
        let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: size)
        #endif
        let face = Theme.font(typography.font, size: size)
            ?? fontEditor.lazy.filter(Theme.isInstalled).compactMap { Theme.font(family: $0, size: size) }.first
            ?? PlatformFont.systemFont(ofSize: size)
        #if os(iOS)
        if boldText, let bold = face.fontDescriptor.withSymbolicTraits(face.fontDescriptor.symbolicTraits.union(.traitBold)) {
            return UIFont(descriptor: bold, size: size)
        }
        #endif
        return face
    }

    /// `choice` at `size` (nil when its family is not installed).
    static func font(_ choice: TypographyPreferences.EditorFont, size: CGFloat) -> PlatformFont? {
        if let family = choice.family { return isInstalled(family) ? font(family: family, size: size) : nil }
        let system = PlatformFont.systemFont(ofSize: size)
        #if os(macOS)
        let design: NSFontDescriptor.SystemDesign = switch choice {
        case .newYork: .serif
        case .sfMono: .monospaced
        default: .default
        }
        return system.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        #else
        let design: UIFontDescriptor.SystemDesign = switch choice {
        case .newYork: .serif
        case .sfMono: .monospaced
        default: .default
        }
        return system.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? system
        #endif
    }

    private static func font(family: String, size: CGFloat) -> PlatformFont? {
        #if os(macOS)
        NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size)
        #else
        UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: size)
        #endif
    }

    /// The editor faces this device has, for Settings › Writing › Text.
    static var availableEditorFonts: [TypographyPreferences.EditorFont] {
        TypographyPreferences.EditorFont.available(isInstalled: isInstalled)
    }

    /// Minimum breathing room shared by the prose column and wide table viewports.
    /// An excerpt box holding a wide table keeps the editor's gutters (it grows past the text
    /// column only on a pane wider than compact): iOS below `editorCompactWidth`, whose tables'
    /// room is the pane less `editorPadXCompact` each side.
    func boxKeepsGutters(tableAvailableWidth width: CGFloat) -> Bool {
        #if os(iOS)
        width + 2 * editorPadXCompact < editorCompactWidth
        #else
        false
        #endif
    }

    func editorHorizontalGutter(paneWidth width: CGFloat) -> CGFloat {
        #if os(iOS)
        width < editorCompactWidth ? editorPadXCompact : editorPadX
        #else
        editorPadX
        #endif
    }

    /// Left (and right) edge of the editor's text column; the footer aligns to it.
    /// Half-point rounding preserves the measure when legacy scrollbars leave an odd pane width.
    func editorColumnInset(paneWidth width: CGFloat) -> CGFloat {
        (max(editorHorizontalGutter(paneWidth: width), (width - editorMeasure) / 2) * 2).rounded() / 2
    }

    /// The narrowest pane where the text column and a full-width margin note fit side by side.
    var marginPaneMinimum: CGFloat { editorMeasure + marginNoteWidth + 2 * marginNoteGap + 2 * editorPadX }
    /// Narrower panes keep the margin by putting the column at the compact pad instead of centring (a 1000 pt
    /// window with the drawer open leaves ~740 pt); below this the margin hides and the column centres again.
    var marginPaneSqueezed: CGFloat { editorMeasure + marginNoteMinWidth + 2 * marginNoteGap + 2 * editorPadXCompact }

    /// Margin notes can show beside the text column in a pane `width` wide: at least
    /// `marginPaneSqueezed` (never with line width Full, whose measure has no end). Below it the
    /// column stays centred and the boxes hide, on the Mac and on iOS alike.
    func marginColumnFits(paneWidth width: CGFloat) -> Bool { width >= marginPaneSqueezed }

    /// The text column's left edge. With margin notes on (Mac) in a pane of at least
    /// `marginPaneMinimum`, the column and the margin are centred together; otherwise the column
    /// alone (`editorColumnInset`). Half points, like the inset.
    func editorColumnLeft(paneWidth width: CGFloat, margins: Bool) -> CGFloat {
        guard margins else { return editorColumnInset(paneWidth: width) }
        if width >= marginPaneMinimum { return (width - editorMeasure - marginNoteWidth - marginNoteGap).rounded() / 2 }
        if width >= marginPaneSqueezed { return editorPadXCompact }
        return editorColumnInset(paneWidth: width)
    }

    /// The Markup review sits beside the note in a regular-width detail column `width` wide only when
    /// the note keeps `markupReviewMinNoteWidth` (the iPhone Duo's 669 pt inner display, a narrow iPad window: a sheet).
    func markupReviewFitsBeside(detailWidth width: CGFloat) -> Bool {
        width - markupReviewPanelWidth - glassBorderWidth >= markupReviewMinNoteWidth
    }

    /// The regular-width split's open columns (the sidebar, plus the list when it shows) sit beside
    /// the note in a split `width` wide only when the note keeps `splitNoteMinWidth`; else they slide
    /// over it (the Duo's 669 pt inner display, an iPad in portrait).
    func splitColumnsFitBeside(width: CGFloat, withList: Bool) -> Bool {
        width - sidebarWidth - (withList ? listWidth : 0) >= splitNoteMinWidth
    }

    /// The project rail's row (the iPad row on iOS) and its top edge in the detail.
    var projectRailRowHeight: CGFloat {
        #if os(iOS)
        drawerRowHeightPad
        #else
        projectRailRowHeightMac
        #endif
    }

    var projectRailTop: CGFloat {
        #if os(iOS)
        projectRailTopPad
        #else
        projectRailTopMac
        #endif
    }

    /// Room the project rail leaves at the bottom of the detail: the footer and the suggestion line under it.
    var projectRailBottom: CGFloat { 2 * statusbarHeight + space5 }

    /// Drawer row height: touch height on iPhone, the iPad row on iPad, the Mac row.
    var drawerRowHeightForDevice: CGFloat {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone ? drawerRowHeightTouch : drawerRowHeightPad
        #else
        drawerRowHeight
        #endif
    }

    #if os(macOS)
    /// The sidebar's metrics for the system's sidebar size (System Settings › Appearance).
    func sidebarMetrics(_ size: SidebarRowSize) -> SidebarMetrics {
        switch size {
        case .small: sidebarMetricsSmall
        case .large: sidebarMetricsLarge
        default: sidebarMetricsMedium
        }
    }
    #endif

    /// --font-ui for SwiftUI chrome at `size`.
    func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        // Scales with Dynamic Type on iOS; fixed on the Mac. Bold Text: one weight heavier.
        Font.custom(fontUI, size: size, relativeTo: .body).weight(boldText ? Theme.bolder(weight) : weight)
    }

    /// The weight Bold Text draws `weight` at: regular becomes semibold (as the system font does),
    /// heavier weights one step up.
    static func bolder(_ weight: Font.Weight) -> Font.Weight {
        switch weight {
        case .ultraLight: .thin
        case .thin: .light
        case .light: .regular
        case .regular: .semibold
        case .medium: .semibold
        case .semibold: .bold
        case .bold: .heavy
        default: .black
        }
    }

    /// A symbol drawn beside chrome text at `size`: on iOS it scales with Dynamic Type (and Bold
    /// Text) as that text does (`ui`); the Mac draws the system font's symbol at a fixed size.
    func glyph(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        #if os(iOS)
        ui(size, weight)
        #else
        .system(size: size, weight: weight)
        #endif
    }

    /// --font-ui for AppKit / UIKit chrome at `size` (the system font when Helvetica Neue is missing).
    /// iOS: scaled for the current text size like `ui` (the views using it are re-styled when the
    /// size changes: the editor's restyle re-lays out its margin notes and boxes).
    func uiPlatformFont(_ size: CGFloat) -> PlatformFont {
        #if os(iOS)
        // The ratio, not `scaledValue(for: size)`, which rounds to the screen's pixels (11.5 → 11.67).
        let size = size * UIFontMetrics(forTextStyle: .body).scaledValue(for: 1000, compatibleWith: UITraitCollection.current) / 1000
        #endif
        return PlatformFont(name: fontUI, size: size) ?? PlatformFont.systemFont(ofSize: size)
    }

    /// --font-code at `size`.
    func codeFont(size: CGFloat) -> PlatformFont {
        PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Inline code sized to match `bodyFont`'s optical x-height (clamped gently so SF Mono
    /// doesn't tower over lower x-height serifs like New York or Georgia).
    func inlineCodeFont(matching bodyFont: PlatformFont) -> PlatformFont {
        let base = bodyFont.pointSize * codeSize
        let sample = codeFont(size: base)
        guard bodyFont.pointSize > 0, sample.xHeight > 0 else { return sample }
        let bodyRatio = bodyFont.xHeight / bodyFont.pointSize
        let codeRatio = sample.xHeight / sample.pointSize
        let adjust = min(max(bodyRatio / codeRatio, 0.92), 1.04)
        return codeFont(size: (base * adjust * 2).rounded() / 2)
    }

    /// Optical display tracking for headings (`NSAttributedString.Key.tracking`, preserving kerning
    /// pairs and ligatures). System fonts (SF Pro, New York, SF Mono) adjust optical tracking
    /// natively; named families without optical sizing tighten gently at display sizes (slightly
    /// relaxed on dark surfaces to prevent OLED halation from pinching strokes).
    func headingTracking(_ level: Int, font: PlatformFont, dark: Bool = false) -> CGFloat {
        guard typography.font.family != nil else { return 0 }
        let base: CGFloat = switch level {
        case 1: -0.024
        case 2: -0.018
        case 3: -0.010
        default: 0
        }
        guard base != 0 else { return 0 }
        let em = dark ? base + 0.005 : base
        return (font.pointSize * em * 100).rounded() / 100
    }

    /// Subtle positive tracking for prose on dark surfaces (`#000000`) to counteract OLED halation
    /// and open up tight apertures (especially Helvetica Neue). 0 in light mode.
    func proseTracking(dark: Bool, font: PlatformFont) -> CGFloat {
        guard dark else { return 0 }
        return (font.pointSize * darkModeProseTracking * 100).rounded() / 100
    }

    /// `font` with OpenType tabular lining figures (`tnum`) enabled so digits in tables and
    /// ordered lists align vertically across every font that supports them (SF Pro, New York, etc.).
    static func tabularDigits(_ font: PlatformFont) -> PlatformFont {
        #if os(macOS)
        let settings: [[NSFontDescriptor.FeatureKey: Any]] = [[
            .typeIdentifier: kNumberSpacingType,
            .selectorIdentifier: kMonospacedNumbersSelector,
        ]]
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: settings])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        #else
        let settings: [[UIFontDescriptor.FeatureKey: Any]] = [[
            .type: kNumberSpacingType,
            .selector: kMonospacedNumbersSelector,
        ]]
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: settings])
        return UIFont(descriptor: descriptor, size: font.pointSize)
        #endif
    }

    /// Average character advance of English prose in `font` (cached by font name & size).
    static func proseCharWidth(_ font: PlatformFont) -> CGFloat {
        let key = "\(font.fontName)|\(font.pointSize)"
        if let cached = proseWidthCache[key] { return cached }
        let sample = "The quick brown fox jumps over the lazy dog and reads on." as NSString
        let w = sample.size(withAttributes: [.font: font]).width / CGFloat(sample.length)
        proseWidthCache[key] = w
        return w
    }
    nonisolated(unsafe) private static var proseWidthCache: [String: CGFloat] = [:]
    private static let referenceCharWidth: CGFloat = {
        let font = Theme.font(.helveticaNeue, size: TypographyPreferences.default.size)
            ?? PlatformFont.systemFont(ofSize: TypographyPreferences.default.size)
        return proseCharWidth(font)
    }()

    private final class BundledFontsToken {}

    /// Registers static/variable fonts in `Resources/Fonts` once per process (covers unit tests and
    /// SwiftUI previews in addition to `ATSApplicationFontsPath` / `UIAppFonts` in the app bundle).
    private static let registerBundledFontsOnce: Void = {
        let bundles = [Bundle.main, Bundle(for: BundledFontsToken.self)]
        var seen = Set<URL>()
        for bundle in bundles {
            guard let dir = bundle.url(forResource: "Fonts", withExtension: nil),
                  let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for url in files where ["ttf", "otf"].contains(url.pathExtension.lowercased()) {
                if seen.insert(url.standardizedFileURL).inserted {
                    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                }
            }
        }
    }()

    static func isInstalled(_ family: String) -> Bool {
        _ = registerBundledFontsOnce
        #if os(macOS)
        return NSFontManager.shared.availableFontFamilies.contains(family)
        #else
        return UIFont.familyNames.contains(family)
        #endif
    }
}

/// Reduce Motion: the drawer, Focus and Typewriter re-centering stop sliding and scrolling;
/// they change at once, or fade where a transition must show.
enum Motion {
    enum Transition: Equatable {
        case move(Edge), opacity

        var any: AnyTransition {
            switch self {
            case .move(let edge): .move(edge: edge)
            case .opacity: .opacity
            }
        }
    }

    /// The system setting, for code outside a view (views read `accessibilityReduceMotion`).
    @MainActor static var systemReduced: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    static func animation(_ base: Animation, reduced: Bool) -> Animation? { reduced ? nil : base }
    static func transition(_ base: Transition, reduced: Bool) -> Transition { reduced ? .opacity : base }
    /// A scroll's duration: 0 (jump) when not animated or with Reduce Motion.
    static func scrollDuration(_ duration: Double, animated: Bool, reduced: Bool) -> Double {
        animated && !reduced ? duration : 0
    }
}

extension EnvironmentValues {
    @Entry var theme: Theme = .standard
}

/// One size of sidebar row (`Theme.sidebarMetrics*`): the row's height (a minimum on iOS), the
/// title, the muted detail (counts, group headers, ⌘K), the symbol and the fixed column every
/// symbol is centred in, and the group header's chevron.
struct SidebarMetrics: Equatable, Sendable {
    var rowHeight: CGFloat
    var titleSize: CGFloat
    var detailSize: CGFloat
    var iconSize: CGFloat
    var iconColumn: CGFloat
    var chevronSize: CGFloat
}

/// Bold Text (iOS): the theme below follows the environment's `legibilityWeight` (`Theme.boldText`).
struct LegibilityWeightTheme: ViewModifier {
    @Environment(\.legibilityWeight) private var legibility

    func body(content: Content) -> some View {
        content.transformEnvironment(\.theme) { $0.boldText = legibility == .bold }
    }
}

// MARK: - Theme mode (System / Light / Dark)

enum ThemeMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Force the appearance app-wide (nil = follow the OS).
    @MainActor func apply() {
        #if os(macOS)
        NSApp?.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        #else
        let style: UIUserInterfaceStyle = switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { window.overrideUserInterfaceStyle = style }
        }
        #endif
    }
}

// MARK: - Markup tools (2026-11-18, Eddie: “for marking up documents, i want them to be like clean shot”)

/// The nine-tool bar on PDFs and pictures (`Views/MarkupToolBar.swift`): its metrics, and the ink
/// colours and sizes its marks are drawn with. The swatches are the bar's only hue (owner-approved
/// with the feature); the bar itself stays monochrome. Sizes are in a page's Pencil space (its
/// longest side 1,600 px, `MarkupExport.pageLongSide`), so a mark is the same on every device.
extension Theme {
    // Ink colours (light-appearance values; a document's page is always drawn light).
    static let markupRed: UInt32 = 0xE5352B
    static let markupOrange: UInt32 = 0xF5871F
    static let markupYellow: UInt32 = 0xF7C600
    static let markupGreen: UInt32 = 0x2EA043
    static let markupBlue: UInt32 = 0x2F6FEB
    static let markupBlack: UInt32 = Theme.ink
    static let markupWhite: UInt32 = Theme.white
    /// The Highlighter: always the highlight yellow (`mdHighlightBg`'s light value), so its strokes
    /// stay highlights exactly as the Pencil's marker strokes always were.
    static let markupHighlighter: UInt32 = 0xFFE680
    /// A Number badge's digits: white on the badge's colour (black on Yellow and White).
    static let markupBadgeText: UInt32 = Theme.white

    // Sizes (Pencil-space pixels): Small, Medium, Large.
    static let markupStrokeWidths: [CGFloat] = [5, 10, 18]       // Box, Circle, Line, Arrow outlines
    static let markupPenWidths: [CGFloat] = [4, 8, 14]           // Pen
    static let markupHighlighterWidths: [CGFloat] = [20, 32, 48] // Highlighter
    static let markupTextSizes: [CGFloat] = [32, 48, 72]         // Text (Helvetica Neue)
    static let markupBadgeDiameters: [CGFloat] = [56, 80, 112]   // Number
    static let markupBadgeTextScale: CGFloat = 0.5               // a badge's digits, of its diameter
    static let markupTextFont = "HelveticaNeue"
    static let markupBadgeFont = "HelveticaNeue-Bold"
    /// A drag shorter than this (Pencil-space pixels) is a click, not a shape.
    static let markupMinimumDrag: CGFloat = 8
    /// How far from a mark a click still selects it (Pencil-space pixels).
    static let markupHitSlop: CGFloat = 14

    // The bar.
    var markupToolBarHeight: CGFloat {
        #if os(iOS)
        56
        #else
        50
        #endif
    }
    var markupToolButtonWidth: CGFloat {
        #if os(iOS)
        58
        #else
        60
        #endif
    }
    var markupToolSymbolSize: CGFloat { 16 }
    var markupToolLabelSize: CGFloat { 10 }
    var markupSwatchSize: CGFloat { 16 }
    var markupToolGap: CGFloat { 2 }
    /// A selected mark's outline and handles on the Mac canvas (points on screen).
    var markupSelectionHandle: CGFloat { 8 }
    var markupSelectionStroke: CGFloat { 1 }
    var markupSelectionColor: ThemeColor { iconFg }
    /// The Mac's markup sheet and its pages (before a pinch's zoom).
    var markupMacMinSize: CGSize { CGSize(width: 760, height: 560) }
    var markupMacIdealSize: CGSize { CGSize(width: 1040, height: 860) }
    var markupMacPageMin: CGFloat { 240 }
    var markupMacPageMax: CGFloat { 880 }
}
