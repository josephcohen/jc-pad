import AppKit
import SwiftUI
import XCTest

/// Claude-made cards in Claude's orange (owner, 2026-11-16: "claude generated documents should be a
/// different color from human generated"), and in blue once he edited them (2026-11-17: "if i edit
/// a claude written note, it should mark that and be a different color"): one predicate
/// (`NoteProvenance.card`), one surface (`Theme.cardFill` / `cardStroke` / `cardGlyph`), text
/// contrast held on every wash, and offscreen snapshots of the writer's, Claude's and Claude's
/// edited cards side by side.
@MainActor
final class ClaudeCardTests: XCTestCase {
    private var root: URL?

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        super.tearDown()
    }

    // MARK: Predicate

    func testOnlyWhatClaudeWroteIsClaudeMade() {
        XCTAssertTrue(NoteProvenance.isClaudeMade(.claudeCode), "a project's Claude Code note")
        XCTAssertTrue(NoteProvenance.isClaudeMade(.synthesis), "the AI Doc")
        XCTAssertTrue(NoteProvenance.isClaudeMade(.note, writtenByClaude: true), "a note the ledger marks as Claude's")
        for type in [ProjectItem.ItemType.note, .meeting, .voice, .link, .file, .passage] {
            XCTAssertFalse(NoteProvenance.isClaudeMade(type), "the writer's \(type)")
        }
    }

    /// Edited is a fact about Claude's notes only: the writer's note never turns blue, the AI Doc
    /// (read-only, regenerated) never does; Claude Code's and the ledger's do.
    func testOnlyClaudesNotesTurnEdited() {
        XCTAssertEqual(NoteProvenance.card(.note), .writer)
        XCTAssertEqual(NoteProvenance.card(.note, editedByWriter: true), .writer, "his own note: the edited ledger is ignored")
        XCTAssertEqual(NoteProvenance.card(.note, writtenByClaude: true), .claude)
        XCTAssertEqual(NoteProvenance.card(.note, writtenByClaude: true, editedByWriter: true), .edited)
        XCTAssertEqual(NoteProvenance.card(.claudeCode), .claude)
        XCTAssertEqual(NoteProvenance.card(.claudeCode, editedByWriter: true), .edited)
        XCTAssertEqual(NoteProvenance.card(.synthesis, editedByWriter: true), .claude, "the AI Doc is never edited")
        XCTAssertEqual(NoteProvenance.card(.meeting, editedByWriter: true), .writer)
        XCTAssertTrue(CardProvenance.edited.isClaude)
        XCTAssertFalse(CardProvenance.writer.isClaude)
    }

    /// The card items carry it: the chip reads “Claude · edited” and VoiceOver “, written by
    /// Claude, edited by you”; an unedited one is unchanged; search's cards too.
    func testCardItemsCarryTheEditedStateTheirChipAndLabel() {
        let now = Date()
        let sheets = ["mine.md", "claude.md", "edited.md"].map {
            SheetMeta(path: $0, title: ($0 as NSString).deletingPathExtension, excerpt: "Words.", mtime: now, group: "",
                      content: "# T\n\nWords.")
        }
        let list = NoteCardList.make(sheets: sheets, grouped: false, metadata: [:], context: .allNotes,
                                     claudeWritten: ["claude.md", "edited.md"], claudeEdited: ["edited.md", "mine.md"], now: now)
        let items = Dictionary(uniqueKeysWithValues: list.sections.flatMap(\.items).map { ($0.path, $0) })
        XCTAssertEqual(items["mine.md"]?.provenance, .writer)
        XCTAssertEqual(items["claude.md"]?.provenance, .claude)
        XCTAssertEqual(items["edited.md"]?.provenance, .edited)
        XCTAssertEqual(DrawerAccessibility.tag(.claude), "Claude")
        XCTAssertEqual(DrawerAccessibility.tag(.edited), "Claude · edited")
        XCTAssertNil(DrawerAccessibility.tag(.writer))
        XCTAssertEqual(DrawerAccessibility.label("Kept", provenance: .edited), "Kept, written by Claude, edited by you")
        XCTAssertEqual(DrawerAccessibility.label("Kept", provenance: .claude), "Kept, written by Claude")
        XCTAssertEqual(DrawerAccessibility.label("Kept", claude: true), "Kept, written by Claude", "the row's label as before")
        XCTAssertEqual(DrawerAccessibility.label("Mine", provenance: .writer), "Mine")
        let hit = SearchHit(sheet: sheets[2], snippet: "Words.")
        XCTAssertEqual(SearchPanel.hitCard(hit, metadata: nil, claude: true, edited: true, recent: true).provenance, .edited)
        XCTAssertEqual(SearchPanel.hitCard(hit, metadata: nil, claude: true, recent: true).provenance, .claude)

        // The card cache: the same inputs but `edited` make the card again.
        let cache = NoteCardItemCache()
        _ = NoteCardList.make(sheets: sheets, grouped: false, metadata: [:], context: .allNotes, claudeWritten: ["claude.md"],
                              now: now, cache: cache)
        cache.finish()
        let again = NoteCardList.make(sheets: sheets, grouped: false, metadata: [:], context: .allNotes, claudeWritten: ["claude.md"],
                                      claudeEdited: ["claude.md"], now: now, cache: cache)
        XCTAssertEqual(again.sections.flatMap(\.items).first { $0.path == "claude.md" }?.provenance, .edited)
        XCTAssertEqual(cache.made, 4, "three cards, then only the edited one made again")
    }

    /// The date line: “Written by Claude, edited by you · Created … · Edited …”.
    func testTheDateLineSaysEditedByYou() {
        let now = Date()
        XCTAssertEqual(NoteDates.label(created: nil, edited: now, writtenByClaude: true, editedByWriter: true, now: now)
            .components(separatedBy: " · ").first, "Written by Claude, edited by you")
        XCTAssertEqual(NoteDates.label(created: nil, edited: now, writtenByClaude: true, now: now)
            .components(separatedBy: " · ").first, "Written by Claude")
        XCTAssertFalse(NoteDates.label(created: nil, edited: now, editedByWriter: true, now: now).contains("Claude"), "his own: nothing")
        XCTAssertEqual(NoteDates.footer(created: now, edited: now, writtenByClaude: true, editedByWriter: true, now: now),
                       "Written by Claude, edited by you")
        XCTAssertEqual(ClaudeCodeNoteHeader.source(edited: true), "Claude Code, edited by you")
        XCTAssertEqual(ClaudeCodeNoteHeader.source(edited: false), "Claude Code")
    }

    // MARK: Surface

    func testClaudeCardsTakeTheOrangeAndTheWritersKeepTheGrays() throws {
        let t = Theme.standard
        // The writer's card: no fill at rest, then rowHover / rowHighlight; cardBorder, iconFg when chosen.
        XCTAssertNil(t.cardFill(selected: false, hovering: false, claude: .writer))
        XCTAssertEqual(t.cardFill(selected: false, hovering: true, claude: .writer)?.light, t.rowHover.light)
        XCTAssertEqual(t.cardFill(selected: true, hovering: false, claude: .writer)?.light, t.rowHighlight.light)
        XCTAssertEqual(t.cardStroke(selected: false, claude: .writer).light, t.cardBorder.light)
        XCTAssertEqual(t.cardStroke(selected: true, claude: .writer).light, t.iconFg.light)
        XCTAssertEqual(t.cardGlyph(claude: .writer).light, t.iconFg.light)

        // Claude's: the margin notes' hue in every state, never a gray.
        for (selected, hovering) in [(false, false), (false, true), (true, false), (true, true)] {
            let fill = try XCTUnwrap(t.cardFill(selected: selected, hovering: hovering, claude: .claude), "a Claude card always has its wash")
            XCTAssertEqual(fill.light, Theme.claudeOrange)
            XCTAssertEqual(fill.dark, Theme.claudeOrangeDark)
            XCTAssertEqual(fill.light, t.marginNoteBg.light, "the same orange as Claude's margin notes")
        }
        XCTAssertEqual(t.cardStroke(selected: false, claude: .claude).light, Theme.claudeOrange)
        XCTAssertEqual(t.cardStroke(selected: false, claude: .claude).value(dark: false, highContrast: true), Theme.claudeInk,
                       "Increase Contrast: the hairline in Claude's ink")
        XCTAssertEqual(t.cardStroke(selected: true, claude: .claude).light, t.marginNoteFg.light)
        XCTAssertEqual(t.cardGlyph(claude: .claude).light, t.marginNoteFg.light)
        XCTAssertEqual(t.cardGlyph(claude: .claude).dark, t.marginNoteFg.dark)

        // Claude's, edited by him: the blue in every state, its ink for the glyph and chosen outline.
        for (selected, hovering) in [(false, false), (false, true), (true, false), (true, true)] {
            let fill = try XCTUnwrap(t.cardFill(selected: selected, hovering: hovering, claude: .edited))
            XCTAssertEqual(fill.light, Theme.editedBlue)
            XCTAssertEqual(fill.dark, Theme.editedBlueDark)
        }
        XCTAssertEqual(t.cardStroke(selected: false, claude: .edited).light, Theme.editedBlue)
        XCTAssertEqual(t.cardStroke(selected: false, claude: .edited).value(dark: false, highContrast: true), Theme.editedInk,
                       "Increase Contrast: the hairline in the blue's ink")
        XCTAssertEqual(t.cardStroke(selected: true, claude: .edited).light, Theme.editedInk)
        XCTAssertEqual(t.cardGlyph(claude: .edited).light, Theme.editedInk)
        XCTAssertEqual(t.cardGlyph(claude: .edited).dark, Theme.editedInkDark)
    }

    /// Blue and orange are told apart at a glance, in both appearances: hues far apart on the wheel
    /// (blue against orange, the pair color-blind readers tell apart best), and every wash's
    /// composite on the note surface differs from the orange's.
    func testTheEditedBlueIsNotTheOrange() {
        let t = Theme.standard
        func hue(_ hex: UInt32) -> Double {
            let r = Double((hex >> 16) & 0xff) / 255, g = Double((hex >> 8) & 0xff) / 255, b = Double(hex & 0xff) / 255
            let maxV = max(r, g, b), minV = min(r, g, b), d = maxV - minV
            guard d > 0 else { return 0 }
            let h: Double = maxV == r ? (g - b) / d : maxV == g ? (b - r) / d + 2 : (r - g) / d + 4
            return (h * 60 + 360).truncatingRemainder(dividingBy: 360)
        }
        for (blue, orange) in [(Theme.editedBlue, Theme.claudeOrange), (Theme.editedBlueDark, Theme.claudeOrangeDark),
                               (Theme.editedInk, Theme.claudeInk), (Theme.editedInkDark, Theme.claudeInkDark)] {
            let gap = abs(hue(blue) - hue(orange))
            XCTAssertGreaterThan(min(gap, 360 - gap), 150, String(format: "%06X vs %06X", blue, orange))
        }
        for dark in [false, true] {
            for (b, o) in [(t.claudeEditedCardBg, t.claudeCardBg), (t.claudeEditedCardHover, t.claudeCardHover),
                           (t.claudeEditedCardSelected, t.claudeCardSelected)] {
                let blue = Self.composite(b, over: t.mainBg, dark: dark, highContrast: false)
                let orange = Self.composite(o, over: t.mainBg, dark: dark, highContrast: false)
                XCTAssertGreaterThan(hue(blue) - hue(orange), 150, String(format: "%06X vs %06X", blue, orange))
            }
        }
    }

    /// Rest, hover and selected are told apart: each wash a step stronger than the one before.
    func testClaudeCardStatesStepUp() {
        let t = Theme.standard
        for dark in [false, true] {
            for surface in [t.mainBg, t.drawerBg] {
              for (bg, hov, sel) in [(t.claudeCardBg, t.claudeCardHover, t.claudeCardSelected),
                                     (t.claudeEditedCardBg, t.claudeEditedCardHover, t.claudeEditedCardSelected)] {
                let rest = Self.composite(bg, over: surface, dark: dark, highContrast: false)
                let hover = Self.composite(hov, over: surface, dark: dark, highContrast: false)
                let selected = Self.composite(sel, over: surface, dark: dark, highContrast: false)
                let base = surface.value(dark: dark, highContrast: false)
                let (l0, l1, l2, l3) = (Self.luminance(base), Self.luminance(rest), Self.luminance(hover), Self.luminance(selected))
                if dark {
                    XCTAssertLessThan(l0, l1); XCTAssertLessThan(l1, l2); XCTAssertLessThan(l2, l3)
                } else {
                    XCTAssertGreaterThan(l0, l1); XCTAssertGreaterThan(l1, l2); XCTAssertGreaterThan(l2, l3)
                }
              }
            }
        }
    }

    /// Title, preview and date keep AA (primary 7 : 1, muted 4.5 : 1) on every Claude wash over the
    /// note and sidebar surfaces, in both appearances and with Increase Contrast; the glyph and the
    /// chosen outline keep 3 : 1.
    func testTextOnClaudeCardsMeetsAA() {
        let t = Theme.standard
        var report: [String] = []
        for dark in [false, true] {
            for highContrast in [false, true] {
                for surface in [t.mainBg, t.drawerBg] {
                    for (state, wash, icon) in [("rest", t.claudeCardBg, t.claudeCardIcon), ("hover", t.claudeCardHover, t.claudeCardIcon),
                                                ("selected", t.claudeCardSelected, t.claudeCardIcon),
                                                ("edited rest", t.claudeEditedCardBg, t.claudeEditedCardIcon),
                                                ("edited hover", t.claudeEditedCardHover, t.claudeEditedCardIcon),
                                                ("edited selected", t.claudeEditedCardSelected, t.claudeEditedCardIcon)] {
                        let bg = Self.composite(wash, over: surface, dark: dark, highContrast: highContrast)
                        for (name, fg, minimum) in [("textPrimary", t.textPrimary, 7.0), ("textMuted", t.textMuted, 4.5),
                                                    ("icon", icon, 3.0)] {
                            let ratio = Self.contrast(fg.value(dark: dark, highContrast: highContrast), bg)
                            report.append(String(format: "%@ on %@ %@ %@%@: %.2f", name, state, String(format: "%06X", bg),
                                                 dark ? "dark" : "light", highContrast ? " IC" : "", ratio))
                            XCTAssertGreaterThanOrEqual(ratio, minimum, report.last ?? "")
                        }
                    }
                }
            }
        }
        print(report.joined(separator: "\n"))
    }

    // MARK: Snapshots

    /// A project's Items with the writer's note and two Claude Code notes, one edited by him
    /// (synthetic text), Mac two to a row and the iPhone's layout, light and dark; the nine card
    /// states side by side; and a folder list with his note, a note the ledger marks as Claude's
    /// and one he edited since. `apple/build/snapshots/claude-*.png`.
    func testClaudeCardSnapshots() async throws {
        let model = try await libraryModel()
        let folder = "Projects/Launch Plan"
        let items = model.projectListedItems(folder, hidesTrashed: true)
        XCTAssertEqual(items.filter { $0.type == .claudeCode }.count, 2)
        XCTAssertEqual(items.filter { $0.type == .note }.count, 1)
        XCTAssertEqual(items.map { NoteProvenance.card($0.type, writtenByClaude: model.isClaudeWritten($0.target),
                                                       editedByWriter: model.isClaudeEdited($0.target)) }.sorted { "\($0)" < "\($1)" },
                       [.claude, .edited, .writer])
        model.selectScope(.folder("Ideas"))
        let claude = model.noteCards(tag: nil).claude.sections.flatMap(\.items)
        XCTAssertEqual(Set(claude.map { "\($0.path) \($0.provenance)" }), ["Ideas/kept-draft.md claude", "Ideas/kept-edited.md edited"],
                       "both stay in the Written by Claude section")
        let mac = NSSize(width: 640, height: 420), phone = NSSize(width: 402, height: 640)
        for dark in [false, true] {
            let appearance = dark ? "dark" : "light"
            try write(render(ProjectArtifactGrid(folder: folder, items: items, open: { _ in }, columns: .constant(2))
                .environment(model).padding(16).frame(width: mac.width, height: mac.height, alignment: .top)
                .background(Theme.standard.mainBg.color), size: mac, dark: dark), "claude-cards-\(appearance)")
            try write(render(ProjectArtifactGrid(folder: folder, items: items, open: { _ in }, columns: .constant(1))
                .environment(model).environment(\.phoneLayout, true).padding(16)
                .frame(width: phone.width, height: phone.height, alignment: .top)
                .background(Theme.standard.mainBg.color), size: phone, dark: dark), "claude-cards-iphone-\(appearance)")
            try write(render(CardStates().padding(16).frame(width: 640, height: 430, alignment: .top)
                .background(Theme.standard.mainBg.color), size: NSSize(width: 640, height: 430), dark: dark),
                      "claude-card-states-\(appearance)")
            model.selectScope(.folder("Ideas"))
            model.claudeSectionOpen = true
            try write(render(NotesListView().environment(model).frame(width: 320, height: 520), size: NSSize(width: 320, height: 520), dark: dark),
                      "claude-list-cards-\(appearance)")
        }
    }

    /// The writer's, Claude's and Claude's edited cards at rest, hovered and chosen.
    private struct CardStates: View {
        @Environment(\.theme) private var theme

        var body: some View {
            VStack(alignment: .leading, spacing: theme.space3) {
                ForEach([CardProvenance.writer, .claude, .edited], id: \.self) { provenance in
                    HStack(alignment: .top, spacing: theme.space3) {
                        ForEach(["rest", "hover", "selected"], id: \.self) { state in
                            NoteCard(glyph: provenance.isClaude ? "terminal" : "doc.text",
                                     title: Self.name(provenance) + " · " + state,
                                     preview: "A few first words of the card's text.", meta: "Today",
                                     selected: state == "selected", hovering: state == "hover", claude: provenance) {
                                EmptyView()
                            } capsules: {
                                MutedChip(text: DrawerAccessibility.tag(provenance) ?? "Raw thoughts", small: true).fixedSize()
                            }
                        }
                    }
                }
            }
        }

        static func name(_ provenance: CardProvenance) -> String {
            switch provenance {
            case .writer: "Writer"
            case .claude: "Claude"
            case .edited: "Edited"
            }
        }
    }

    private func libraryModel() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-claude-cards-\(UUID().uuidString)")
        self.root = root
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let now = Date()
        let files: [(String, String, TimeInterval)] = [
            ("Ideas/launch-thoughts.md", "# Launch thoughts\n\nThe smallest version that still feels finished is the one to ship first.", -3_600),
            ("Ideas/kept-draft.md", "# A kept draft\n\nA tidy summary of the week, written from the notes above it.", -1_800),
            ("Ideas/kept-edited.md", "# Kept and reworked\n\nClaude's outline of the launch, with his own second paragraph.", -900),
            ("Projects/Launch Plan/Claude Code/pricing-research.md", "# Pricing research\n\nThree comparable tools charge between eight and twelve dollars a month.", -7_200),
            ("Projects/Launch Plan/Claude Code/onboarding-audit.md", "# Onboarding audit\n\nThe first screen asks for two choices before any writing can start.", -10_800),
        ]
        for (path, text, age) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(age)], ofItemAtPath: url.path)
        }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try PhoneFixtureLibrary.writeProject(library, name: "Launch Plan", status: .active, entries: [("Ideas/launch-thoughts.md", .notes)])
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        await model.openLibrary(library, persist: false)
        for _ in 0..<500 {
            if model.snapshot.sheets.count >= 2, model.projectListedItems("Projects/Launch Plan", hidesTrashed: true).count >= 3 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        model.markClaudeWritten("Ideas/kept-draft.md", true)
        model.markClaudeWritten("Ideas/kept-edited.md", true)
        XCTAssertTrue(model.isClaudeWritten("Ideas/kept-draft.md"))
        // His edits (as an editor save marks them, `ClaudeNoteEditedTests`).
        try model.claudeEdits?.set("Ideas/kept-edited.md", written: true)
        try model.claudeEdits?.set("Projects/Launch Plan/Claude Code/onboarding-audit.md", written: true)
        return model
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.4)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func write(_ data: Data?, _ name: String) throws {
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(data), name: name).path)")
    }

    // MARK: Color math

    /// `wash` (its own alpha, as `platform` resolves in that appearance) over an opaque `surface`.
    static func composite(_ wash: ThemeColor, over surface: ThemeColor, dark: Bool, highContrast: Bool) -> UInt32 {
        let name: NSAppearance.Name = dark ? (highContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
            : (highContrast ? .accessibilityHighContrastAqua : .aqua)
        var rgba: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            let c = wash.platform.usingColorSpace(.sRGB)!
            rgba = (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
        }
        let base = surface.value(dark: dark, highContrast: highContrast)
        func channel(_ fg: CGFloat, _ shift: UInt32) -> UInt32 {
            let bg = CGFloat((base >> shift) & 0xff) / 255
            return UInt32(((fg * rgba.3 + bg * (1 - rgba.3)) * 255).rounded())
        }
        return channel(rgba.0, 16) << 16 | channel(rgba.1, 8) << 8 | channel(rgba.2, 0)
    }

    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xff) + 0.7152 * channel((hex >> 8) & 0xff) + 0.0722 * channel(hex & 0xff)
    }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
