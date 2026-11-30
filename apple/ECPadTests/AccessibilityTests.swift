import AppKit
import SwiftUI
import XCTest

/// Reduce Motion, Increase Contrast and VoiceOver: the helpers, the palette's high-contrast
/// pairs, the editor's spoken text and rotor, and labels / traits in the rendered views.
@MainActor
final class AccessibilityTests: XCTestCase {
    // MARK: Reduce Motion

    func testReduceMotionStopsSlidesAndScrolls() {
        let slide = Animation.easeInOut(duration: Theme.standard.drawerAnimation)
        XCTAssertNotNil(Motion.animation(slide, reduced: false))
        XCTAssertNil(Motion.animation(slide, reduced: true), "Reduce Motion: the drawer and Focus change at once")
        XCTAssertEqual(Motion.transition(.move(.leading), reduced: false), .move(.leading))
        XCTAssertEqual(Motion.transition(.move(.leading), reduced: true), .opacity)
        XCTAssertEqual(Motion.scrollDuration(0.12, animated: true, reduced: false), 0.12)
        XCTAssertEqual(Motion.scrollDuration(0.12, animated: true, reduced: true), 0, "Typewriter re-centering jumps")
        XCTAssertEqual(Motion.scrollDuration(0.12, animated: false, reduced: false), 0)
    }

    // MARK: Text size floor

    /// No chrome text below the Mac's smallest size (10 pt): the conversation's "Claude" / "You",
    /// Mark Up's "¶N" and its page footer (once 9 and 8), metadata and chips. iOS's 11 pt floor is
    /// `PhoneTextFloorTests`.
    func testNoTextBelowTheMacsSmallestSize() {
        let t = Theme.standard
        for (name, size) in [("uiSizeXs", t.uiSizeXs), ("chipSize", t.chipSize), ("markupLabelSize", t.markupLabelSize),
                             ("marginThreadLabelSize", t.marginThreadLabelSize), ("uiSizeSm", t.uiSizeSm), ("marginNoteSize", t.marginNoteSize)] {
            XCTAssertGreaterThanOrEqual(size, 10, name)
        }
        let source = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ECPad/Model/MarkupEditorPage.swift"), encoding: .utf8)) ?? ""
        XCTAssertFalse(source.isEmpty)
        XCTAssertFalse(source.contains("markupLabelSize - "), "the footer is drawn at the label's size, not smaller")
    }

    // MARK: Hit areas

    /// The Mac's 20 pt floor (`TouchTarget`): the footer's text buttons (Undo, Edited …, Try Again),
    /// the conversation's × and … reach 20 pt to hit; the layout keeps the face's size.
    func testSmallMacControlsReachTwentyPointsWithoutGrowing() {
        let t = Theme.standard
        XCTAssertEqual(t.minimumHitTarget, 20)
        XCTAssertEqual(t.marginNoteHideHit, 20)
        let text = Text("Undo").font(t.ui(t.uiSizeSm))
        let face = NSHostingView(rootView: text.environment(\.theme, t)).fittingSize
        XCTAssertLessThan(face.height, 20, "a footer text button's face")
        let (_, dy) = TouchTarget.spill(face: face, minimum: t.minimumHitTarget)
        XCTAssertEqual(face.height + 2 * dy, 20, accuracy: 0.01)
        XCTAssertEqual(NSHostingView(rootView: text.touchTarget().environment(\.theme, t)).fittingSize, face, "the footer keeps its layout")
        let x = Image(systemName: "xmark").frame(width: t.marginNoteHideSize, height: t.marginNoteHideSize).touchTarget(widthInLayout: true)
        XCTAssertEqual(NSHostingView(rootView: x.environment(\.theme, t)).fittingSize.width, 20, accuracy: 0.5, "the conversation's ×: 20 wide")
    }

    // MARK: Increase Contrast

    private func resolved(_ color: ThemeColor, _ name: NSAppearance.Name) throws -> UInt32 {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var rgb: NSColor?
        appearance.performAsCurrentDrawingAppearance { rgb = color.platform.usingColorSpace(.sRGB) }
        let c = try XCTUnwrap(rgb)
        func byte(_ v: CGFloat) -> UInt32 { UInt32((v * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }

    func testHighContrastPairsResolveFromTheAppearance() throws {
        let t = Theme.standard
        let expected: [(String, ThemeColor, UInt32, UInt32)] = [
            ("textMuted", t.textMuted, 0x5d5d5d, 0xb4b4b4),
            ("focusDimFg", t.focusDimFg, 0x767676, 0x8a8a8a),
            ("mdTaskDoneFg", t.mdTaskDoneFg, 0x767676, 0x949494),
            ("rowHighlight", t.rowHighlight, 0xd9d9d9, 0x3a3a3a),
            ("mdHr (dividers)", t.mdHr, 0xb4b4b4, 0x5d5d5d),
            // The footer, quotes, bullets and the picture box's words are muted text itself.
            ("statusbarFg", t.statusbarFg, 0x5d5d5d, 0xb4b4b4),
            ("mdQuoteFg", t.mdQuoteFg, 0x5d5d5d, 0xb4b4b4),
            ("mdListMarker", t.mdListMarker, 0x5d5d5d, 0xb4b4b4),
            ("mdImagePlaceholderFg", t.mdImagePlaceholderFg, 0x5d5d5d, 0xb4b4b4),
            ("editorSelection", t.editorSelection, 0xb4b4b4, 0x5d5d5d),
            ("mdHighlightBg", t.mdHighlightBg, 0xffcc33, 0x6b5600),
        ]
        for (name, color, light, dark) in expected {
            XCTAssertEqual(color.value(dark: false, highContrast: true), light, name)
            XCTAssertEqual(color.value(dark: true, highContrast: true), dark, name)
            XCTAssertEqual(try resolved(color, .aqua), color.light, name)
            XCTAssertEqual(try resolved(color, .darkAqua), color.dark, name)
        }
        XCTAssertEqual(t.mdTaskDoneFg.light, 0x8a8a8a)
        // Without Increase Contrast nothing changed: the muted look-alikes, the selection, highlights.
        for (name, color, light, dark) in [("statusbarFg", t.statusbarFg, 0x6b6b6b, 0x9b9b9b), ("mdQuoteFg", t.mdQuoteFg, 0x6b6b6b, 0x9b9b9b),
                                           ("mdListMarker", t.mdListMarker, 0x6b6b6b, 0x9b9b9b),
                                           ("mdImagePlaceholderFg", t.mdImagePlaceholderFg, 0x6b6b6b, 0x9b9b9b),
                                           ("editorSelection", t.editorSelection, 0xd9d9d9, 0x474747),
                                           ("mdHighlightBg", t.mdHighlightBg, 0xffe680, 0x6b5600)] as [(String, ThemeColor, UInt32, UInt32)] {
            XCTAssertEqual(color.light, light, name)
            XCTAssertEqual(color.dark, dark, name)
            XCTAssertEqual(try resolved(color, .aqua), light, name)
            XCTAssertEqual(try resolved(color, .darkAqua), dark, name)
        }
        // Colors without a high-contrast pair keep their normal values.
        XCTAssertEqual(t.textPrimary.value(dark: false, highContrast: true), t.textPrimary.light)
        XCTAssertEqual(t.textPrimary.value(dark: true, highContrast: true), t.textPrimary.dark)
        // A test can't create a high-contrast NSAppearance (the names only match), so pin how the
        // dynamic color maps what `bestMatch` returns under Increase Contrast.
        XCTAssertTrue(ThemeColor.appearances.contains(.accessibilityHighContrastAqua))
        XCTAssertTrue(ThemeColor.appearances.contains(.accessibilityHighContrastDarkAqua))
        XCTAssertTrue(ThemeColor.variant(.accessibilityHighContrastAqua) == (false, true))
        XCTAssertTrue(ThemeColor.variant(.accessibilityHighContrastDarkAqua) == (true, true))
        XCTAssertTrue(ThemeColor.variant(.darkAqua) == (true, false))
        XCTAssertTrue(ThemeColor.variant(.aqua) == (false, false))
        XCTAssertTrue(ThemeColor.variant(nil) == (false, false))
    }

    // MARK: Editor (VoiceOver)

    private let note = "# Harbor plan\n\nWe **ship** on *Friday*.\n\n- [ ] Copy\n- Pricing\n\n## Risks\n\nWeather."

    func testHiddenMarkdownIsNotSpoken() {
        let storage = MarkdownTextStorage()
        storage.load(note)
        let all = NSRange(location: 0, length: storage.length)
        let spoken = EditorAccessibility.spoken(storage, range: all)
        XCTAssertEqual(spoken, "Harbor plan\n\nWe ship on Friday.\n\ncheckbox, not checked, Copy\nPricing\n\nRisks\n\nWeather.",
                       "a task says its state; a bullet says nothing")
        // The text view's own accessors read the same, in the text's coordinates.
        let editor = EditorController()
        editor.load(note, editable: true)
        let scroll = editor.makeScrollView()
        let tv = try! XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertEqual(tv.accessibilityString(for: all), spoken)
        XCTAssertEqual(tv.accessibilityAttributedString(for: NSRange(location: 0, length: 13))?.string, "Harbor plan")
    }

    /// VoiceOver says whether a task is checked (its box is only drawn): the hidden `- [ ]` and
    /// `- [x]` read "checkbox, not checked" / "checkbox, checked", in a quote's list too.
    func testATaskSaysWhetherItIsChecked() {
        let storage = MarkdownTextStorage()
        storage.load("- [ ] Copy\n- [x] Pricing\n  - [X] Nested\n> - [x] Quoted\n- Plain")
        let spoken = EditorAccessibility.spoken(storage, range: NSRange(location: 0, length: storage.length))
        XCTAssertEqual(spoken, "checkbox, not checked, Copy\ncheckbox, checked, Pricing\ncheckbox, checked, Nested\ncheckbox, checked, Quoted\nPlain")
    }

    func testEditorIsNamedAndHasAHeadingsRotor() throws {
        let editor = EditorController()
        editor.load(note, editable: true)
        let tv = try XCTUnwrap(editor.makeScrollView().documentView as? NSTextView)
        editor.accessibilityTitle = "Harbor plan"
        XCTAssertEqual(tv.accessibilityLabel(), "Harbor plan")
        XCTAssertEqual(tv.accessibilityCustomRotors().map(\.type), [.heading])

        let ns = note as NSString
        let first = try XCTUnwrap(editor.rotorHeading(from: nil, forward: true))
        XCTAssertEqual(ns.substring(with: first), "# Harbor plan")
        let second = try XCTUnwrap(editor.rotorHeading(from: first.location, forward: true))
        XCTAssertEqual(ns.substring(with: second), "## Risks")
        XCTAssertNil(editor.rotorHeading(from: second.location, forward: true))
        XCTAssertEqual(editor.rotorHeading(from: second.location, forward: false), first)
        XCTAssertEqual(editor.rotorHeading(from: nil, forward: false), second)
        XCTAssertEqual(EditorAccessibility.heading(from: 5, forward: true, in: [2, 9, 20]), 9)
        XCTAssertEqual(EditorAccessibility.heading(from: 5, forward: false, in: [2, 9, 20]), 2)
    }

    // MARK: Views

    /// SwiftUI builds no accessibility tree for an offscreen window in a test process, so the
    /// views take their names and traits from these (pinned here) and the model's editor title.
    func testViewsNameTheirParts() async throws {
        XCTAssertEqual(DrawerAccessibility.sidebar, "Sidebar")
        XCTAssertEqual(DrawerAccessibility.closeSidebar, "Close Sidebar")
        XCTAssertEqual(NoteInspector.accessibilityName, "Note Panel")
        XCTAssertEqual(SectionTitle.traits, .isHeader)
        XCTAssertEqual(DrawerAccessibility.traits(selected: true), .isSelected)
        XCTAssertEqual(DrawerAccessibility.traits(selected: false), [])
        XCTAssertEqual(DrawerAccessibility.value(disclosure: true), "Expanded")
        XCTAssertEqual(DrawerAccessibility.value(disclosure: false), "Collapsed")
        XCTAssertEqual(DrawerAccessibility.value(disclosure: nil), "")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-a11y-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(note.utf8).write(to: root.appendingPathComponent("harbor-plan.md"))
        let ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/index.json") })
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "harbor-plan.md"
        XCTAssertEqual(model.editor.accessibilityTitle, "Harbor plan", "The editor is named after the open note")
    }
}
