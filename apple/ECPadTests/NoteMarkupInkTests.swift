import AppKit
import PencilKit
import XCTest

/// A note's markup shown outside Mark Up (2026-11-17; Eddie, on the iPhone Duo with build 159:
/// “when i press done the markups disappear and only show up when i go back into mark up mode”):
/// the ink placed where Mark Up places it (unchanged text, text edited elsewhere, a renamed note at
/// another width), following typing, the Mac and Open Beside showing it read-only, a note without
/// markup paying nothing per keystroke, and the Mac's drawing light and dark. The editor's real
/// TextKit stack in offscreen windows; temp libraries only.
@MainActor
final class NoteMarkupInkTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var folders: [URL] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    static let note = """
    # Orchard notes

    The first paragraph talks about the weather in the valley this spring and the late frost.

    Pears ripen slowly in the old orchard behind the barn, and the pickers start in September.

    The last paragraph is about the cider press and the people who come to help each year.
    """

    // MARK: Helpers

    private func editor(_ text: String, width: CGFloat = 900) throws -> EditorController {
        let editor = EditorController()
        let scroll = editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        editor.load(text, editable: true)
        let layout = try XCTUnwrap(self.layout(editor))
        layout.ensureLayout()
        return editor
    }

    private func layout(_ editor: EditorController) -> MarkupInkLayout? {
        guard let manager = editor.markdownLayout, let container = manager.textContainers.first else { return nil }
        return MarkupInkLayout(layout: manager, container: container)
    }

    private func paragraphs(_ text: String, path: String = "note.md") -> [MarkupParagraph] {
        MarkupParagraph.numbered(MarginParagraphs.blocks(text, path: path))
    }

    /// Mark Up's ink on `text` as it saves it: the sample (a ring, a mark in each margin, a
    /// highlighter stroke) anchored on `editor`'s layout.
    private func markup(on editor: EditorController, path: String = "note.md") throws -> MarkupOverlay {
        let layout = try XCTUnwrap(self.layout(editor))
        let paragraphs = paragraphs(editor.text, path: path)
        let groups = MarkupInkAnchoring.anchor(MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout),
                                               paragraphs: paragraphs, layout: layout)
        XCTAssertGreaterThanOrEqual(groups.count, 3)
        return MarkupOverlay(width: layout.width, margin: 0, dark: false, tops: MarkupInkAnchoring.tops(paragraphs, layout: layout),
                             groups: groups)
    }

    /// Each stroke's bounds, in order.
    private func boxes(_ drawing: PKDrawing) -> [CGRect] { drawing.strokes.map(\.renderBounds) }

    private func assertSame(_ shown: PKDrawing, _ expected: PKDrawing, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let a = boxes(shown), b = boxes(expected)
        XCTAssertEqual(a.count, b.count, message, file: file, line: line)
        for (x, y) in zip(a, b) {
            XCTAssertEqual(x.minX, y.minX, accuracy: 0.5, message, file: file, line: line)
            XCTAssertEqual(x.minY, y.minY, accuracy: 0.5, message, file: file, line: line)
            XCTAssertEqual(x.width, y.width, accuracy: 0.5, message, file: file, line: line)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-markup-ink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    /// A note's markup as a device saves it, written into the library at `root`.
    @discardableResult
    private func writeMarkup(for path: String, text: String, in root: URL) throws -> MarkupPackage {
        let source = try editor(text)
        var package = MarkupPackage.overlay(notePath: path, text: text)
        package.paragraphs = paragraphs(text, path: path)
        package.overlay = try markup(on: source, path: path)
        package.modified = Date()
        try MarkupStore.saveOverlay(&package, in: MarkupStore.root(in: root))
        return package
    }

    // MARK: Where it shows

    /// The ink shows exactly where Mark Up shows it: on unchanged text; on text edited elsewhere
    /// (Mark Up's re-anchoring by words); on a renamed note in a wider column (the paragraphs'
    /// ids hash the path: the ink still finds its words instead of keeping its stored points).
    func testTheShownMarkupSitsWhereMarkUpPutsIt() throws {
        let text = Self.note
        let source = try editor(text)
        let overlay = try markup(on: source)
        let stored = paragraphs(text)
        let layout = try XCTUnwrap(self.layout(source))
        source.setMarkupInk(HandwritingInk.markup(overlay, stored: stored, on: stored), source: nil)
        let layer = try XCTUnwrap(source.markupInk)
        XCTAssertFalse(layer.editable, "read-only")
        assertSame(layer.columnInk, MarkupInkAnchoring.place(overlay.groups, paragraphs: stored, layout: layout), "unchanged text")

        // Edited elsewhere: a new paragraph above, a word changed in another.
        let edited = text.replacingOccurrences(of: "# Orchard notes\n\n", with: "# Orchard notes\n\nA new opening paragraph, written later on another device.\n\n")
            .replacingOccurrences(of: "cider press", with: "old cider press")
        let other = try editor(edited)
        let now = paragraphs(edited)
        other.setMarkupInk(HandwritingInk.markup(overlay, stored: stored, on: now), source: nil)
        let markUp = MarkupInkAnchoring.place(MarkupInkAnchoring.rebase(overlay, from: stored, to: now), paragraphs: now,
                                              layout: try XCTUnwrap(self.layout(other)))
        assertSame(try XCTUnwrap(other.markupInk).columnInk, markUp, "text edited elsewhere: where Mark Up re-anchors it")
        XCTAssertGreaterThan(try XCTUnwrap(other.markupInk).columnInk.bounds.minY, layer.columnInk.bounds.minY + 10, "moved down with its words")

        // Renamed, and shown in a narrower column: still on its words.
        let narrow = try editor(text, width: 420)
        let renamed = paragraphs(text, path: "Work/orchard.md")
        XCTAssertNotEqual(renamed.map(\.id), stored.map(\.id))
        let rebased = MarkupInkAnchoring.rebase(overlay, from: stored, to: renamed)
        XCTAssertEqual(Set(rebased.map(\.paragraph)).subtracting(renamed.map(\.id)), [], "re-anchored on the renamed note's paragraphs")
        narrow.setMarkupInk(HandwritingInk.markup(overlay, stored: stored, on: renamed), source: nil)
        let narrowLayout = try XCTUnwrap(self.layout(narrow))
        XCTAssertLessThan(narrowLayout.width, layout.width - 100)
        let onWords = MarkupInkAnchoring.place(MarkupInkAnchoring.rebase(overlay, from: stored, to: renamed), paragraphs: renamed, layout: narrowLayout)
        assertSame(try XCTUnwrap(narrow.markupInk).columnInk, onWords, "renamed: on its words at the new width")
        let trailing = try XCTUnwrap(narrow.markupInk).columnInk.strokes.map(\.renderBounds).filter { $0.minX > narrowLayout.width }
        XCTAssertEqual(trailing.count, 1, "the trailing-margin mark stays beside the narrower column's edge")
    }

    /// Typing above the marked words moves the ink with them (no Mark Up, no save).
    func testTypingMovesTheShownMarkupWithItsWords() throws {
        let text = Self.note
        let editor = try editor(text)
        let stored = paragraphs(text)
        editor.setMarkupInk(HandwritingInk.markup(try markup(on: editor), stored: stored, on: stored), source: nil)
        let layer = try XCTUnwrap(editor.markupInk)
        let before = layer.columnInk.bounds
        let tv = try XCTUnwrap(editor.textView)
        tv.insertText("A line typed above it.\n\n", replacementRange: NSRange(location: (text as NSString).range(of: "The first").location, length: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        layer.placeNow()
        XCTAssertGreaterThan(layer.columnInk.bounds.minY, before.minY + 10, "pushed down with its words")
        XCTAssertEqual(layer.columnInk.bounds.minX, before.minX, accuracy: 0.5)
        // The same place as Mark Up would open it on the edited text.
        let now = paragraphs(editor.text)
        let markUp = MarkupInkAnchoring.place(MarkupInkAnchoring.rebase(try markup(on: try self.editor(text)), from: stored, to: now),
                                              paragraphs: now, layout: try XCTUnwrap(self.layout(editor)))
        XCTAssertEqual(layer.columnInk.bounds.minY, markUp.bounds.minY, accuracy: 0.5)
    }

    // MARK: The app

    /// The Mac (no Mark Up mode) shows the open note's markup read-only; another note shows none
    /// (no layer at all: nothing runs per keystroke); a markup arriving from another device
    /// shows when the list is read again; the note open beside shows its own; moving the note
    /// keeps it; discarding the markup takes it away.
    func testTheMacShowsTheNotesMarkupAndFollowsItsChanges() async throws {
        let root = try temporaryDirectory()
        let other = "# Plain\n\nA note nobody marked up, with a sentence or two of its own words."
        try Data(Self.note.utf8).write(to: root.appendingPathComponent("note.md"))
        try Data(other.utf8).write(to: root.appendingPathComponent("plain.md"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try writeMarkup(for: "note.md", text: Self.note, in: root)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        // The note's editor in an offscreen window, as the app shows it.
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count == 2 }
        model.selectedSheet = "note.md"
        try await until { model.editor.markupInk != nil }
        let layer = try XCTUnwrap(model.editor.markupInk)
        XCTAssertFalse(layer.editable)
        XCTAssertTrue(layer.isShown)
        XCTAssertGreaterThanOrEqual(layer.ink.groups.count, 3)

        model.selectedSheet = "plain.md"
        try await until { model.openSheet?.path == "plain.md" }
        XCTAssertNil(model.editor.markupInk, "a note without markup has no layer")
        // Beside: the marked-up note shows its markup there; the open one still has none.
        model.openBeside("note.md")
        try await until { model.besideEditor.markupInk != nil }
        XCTAssertNil(model.editor.markupInk)
        model.closeBeside()

        // Another device marks up the plain note: shown once the list is read again.
        try writeMarkup(for: "plain.md", text: other, in: root)
        model.markup.reload()
        await model.markup.waitForReload()
        try await until { model.editor.markupInk != nil }

        // Moved to a folder: the markup follows and stays shown.
        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "plain.md" })
        model.move(sheet, to: "Work")
        try await until { model.snapshot.sheets.contains { $0.path == "Work/plain.md" } }
        try await until { model.openSheet?.path == "Work/plain.md" }
        try await until { model.editor.markupInk != nil }
        XCTAssertEqual(model.markup.noteMarkup(for: "Work/plain.md")?.overlay?.groups.isEmpty, false)

        // Discarded: gone.
        try model.markup.discard(try XCTUnwrap(model.markup.noteMarkup(for: "Work/plain.md")))
        try await until { model.editor.markupInk == nil }
    }

    /// Typing at the top of a long note: with its markup near the end it costs what a note with
    /// none costs; a note without markup has no layer to run.
    func testTypingAboveShownMarkupInALongNoteStaysCheap() throws {
        var note = Self.note
        while note.split(whereSeparator: \.isWhitespace).count < 10_000 { note += "\n\n" + Self.note.replacingOccurrences(of: "# Orchard notes\n\n", with: "") }
        let plain = try editor(note)
        XCTAssertNil(plain.markupInk, "a note without markup has no layer")
        let editor = try editor(note)
        let layout = try XCTUnwrap(self.layout(editor))
        let stored = paragraphs(note)
        // The sample's ring and margin marks on the last paragraph.
        let last = try XCTUnwrap(stored.last)
        let groups = MarkupInkAnchoring.anchor(MarkupInkAnchoring.sampleInk(paragraphs: [last], layout: layout), paragraphs: stored, layout: layout)
        let overlay = MarkupOverlay(width: layout.width, margin: 0, dark: false, tops: [], groups: groups)
        editor.setMarkupInk(HandwritingInk.markup(overlay, stored: stored, on: stored), source: nil)
        let layer = try XCTUnwrap(editor.markupInk)
        let plainView = try XCTUnwrap(plain.textView), tv = try XCTUnwrap(editor.textView)
        // Alternated keystroke by keystroke, so load on the machine falls on both alike; each
        // keystroke with the layout of what is on screen, which the next display does anyway.
        func laidOut(_ view: NSTextView) {
            guard let manager = view.layoutManager, let container = view.textContainer else { return }
            manager.ensureLayout(forBoundingRect: view.visibleRect, in: container)
        }
        var baseline: [Double] = [], times: [Double] = []
        func ms(_ since: ContinuousClock.Instant) -> Double { Double((ContinuousClock.now - since) / .microseconds(1)) / 1000 }
        for index in 0..<40 {
            let key = index % 10 == 9 ? "\n" : "x", at = NSRange(location: 20 + index, length: 0)
            var start = ContinuousClock.now
            plainView.insertText(key, replacementRange: at)
            laidOut(plainView)
            baseline.append(ms(start))
            start = ContinuousClock.now
            tv.insertText(key, replacementRange: at)
            layer.placeNow()
            laidOut(tv)
            times.append(ms(start))
        }
        XCTAssertEqual(plain.text, editor.text, "both typed the same")
        let mean = times.reduce(0, +) / Double(times.count)
        let plainMean = baseline.reduce(0, +) / Double(baseline.count)
        print(String(format: "markup-ink-typing: with markup near the end mean %.2f ms, none mean %.2f ms per keystroke at the top", mean, plainMean))
        // What it costs is handwriting's with ink (`HandwritingTests`): the layer lays out one
        // screen more than the display does (`visibleLimit`), about 2 ms on this 10,000-word note
        // in a Debug build; never the note's whole layout for the marks far below.
        XCTAssertLessThan(mean, plainMean + 3 * PerformanceTests.machineScale, "markup far below costs typing at the top next to nothing")
    }

    // MARK: Highlights of saved ink

    /// A markup whose ink was saved but whose highlights were never read (the app killed before
    /// Done; another device's): read when the list is read, recorded once (the package stamped,
    /// a second launch writes nothing), and a later save of the ink without its highlighter
    /// stroke takes the passage away, as Done does.
    func testSavedInkWhoseHighlightsWereNeverReadIsReadOnce() async throws {
        let root = try temporaryDirectory()
        try Data(Self.note.utf8).write(to: root.appendingPathComponent("note.md"))
        let saved = try writeMarkup(for: "note.md", text: Self.note, in: root)
        XCTAssertFalse(saved.highlightsRead, "saved as drawn: never read")
        let highlightsRoot = HighlightStore.root(in: root)
        XCTAssertNil(try HighlightStore.load(packageID: saved.id, in: highlightsRoot))

        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        await model.openLibrary(root, persist: false)
        try await until { model.highlights.items.contains { $0.packageID == saved.id } }
        let highlight = try XCTUnwrap(model.highlights.items.first { $0.packageID == saved.id })
        XCTAssertEqual(highlight.notePath, "note.md")
        XCTAssertTrue(Self.note.contains(highlight.quote), "“\(highlight.quote)” is the note's words")
        XCTAssertNotNil(highlight.paragraphLabel)
        try await until { MarkupStore.load(id: saved.id, in: MarkupStore.root(in: root))?.highlightsRead == true }
        let stamped = try XCTUnwrap(MarkupStore.load(id: saved.id, in: MarkupStore.root(in: root)))
        XCTAssertEqual(stamped.overlay, saved.overlay, "the ink untouched")
        let file = try XCTUnwrap(try HighlightStore.load(packageID: saved.id, in: highlightsRoot))
        model.libraryAI.cancel()

        // Another launch: nothing to read again, nothing written.
        let again = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        await again.openLibrary(root, persist: false)
        await again.markup.waitForReload()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(again.markup.unhighlighted.isEmpty)
        XCTAssertEqual(try HighlightStore.load(packageID: saved.id, in: highlightsRoot), file, "no second write")

        // The ink saved again elsewhere without its highlighter stroke: the passage goes.
        var erased = stamped
        erased.overlay?.groups.removeAll { group in
            (try? PKDrawing(data: group.drawing)).map { !HighlightStroke.markers(in: $0).isEmpty } == true
        }
        erased.modified = Date().addingTimeInterval(5)
        try MarkupStore.saveOverlay(&erased, in: MarkupStore.root(in: root))
        again.markup.reload()
        try await until { !again.highlights.items.contains { $0.packageID == saved.id } }
        try await until { MarkupStore.load(id: saved.id, in: MarkupStore.root(in: root))?.highlightsRead == true }
        again.libraryAI.cancel()
    }

    /// A markup whose stamp can't be written (its folder read-only, a file iCloud holds) is read
    /// once a launch, not again at every change of the list.
    func testSavedInkWhoseStampCantBeWrittenIsReadOnceALaunch() async throws {
        let root = try temporaryDirectory()
        try Data(Self.note.utf8).write(to: root.appendingPathComponent("note.md"))
        let saved = try writeMarkup(for: "note.md", text: Self.note, in: root)
        let folder = MarkupStore.folder(id: saved.id, in: MarkupStore.root(in: root))
        let fm = FileManager.default
        for item in try fm.contentsOfDirectory(atPath: folder.path) {
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: folder.appendingPathComponent(item).path)
        }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            for item in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: folder.appendingPathComponent(item).path)
            }
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        try await until { model.highlights.items.contains { $0.packageID == saved.id } }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(MarkupStore.load(id: saved.id, in: MarkupStore.root(in: root))?.highlightsRead, false, "the stamp couldn't be written")
        XCTAssertTrue(model.markup.unhighlighted.isEmpty, "read once this launch")
        model.markup.reload()
        await model.markup.waitForReload()
        XCTAssertTrue(model.markup.unhighlighted.isEmpty, "not again when the list changes")
    }

    // MARK: The Mac draws it

    func testTheMacDrawsTheNotesMarkupLightAndDark() throws {
        let text = Self.note
        let source = try editor(text)
        let overlay = try markup(on: source)
        let stored = paragraphs(text)
        for dark in [false, true] {
            var drawn: PKDrawing?
            let data = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: 900, height: 520)) { editor in
                editor.setMarkupInk(HandwritingInk.markup(overlay, stored: stored, on: stored), source: nil)
                drawn = editor.markupInk?.columnInk
            })
            let url = try EditorSnapshotTests.write(data, name: "markup-shown-mac-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
            XCTAssertEqual(drawn?.strokes.count, 4)
            let image = try XCTUnwrap(NSBitmapImageRep(data: data))
            // The highlighter's yellow is drawn over the note.
            var yellow = 0
            for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.5, color.greenComponent > 0.4, color.blueComponent < 0.35 { yellow += 1 }
                }
            }
            XCTAssertGreaterThan(yellow, 100, "the highlighter stroke drawn in \(dark ? "dark" : "light")")
        }
    }
}
