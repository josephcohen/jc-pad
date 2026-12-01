import AppKit
import PencilKit
import XCTest

/// Apple Pencil handwriting on a note (2026-11-13): anchoring (an empty note included), the ink
/// following its words through edits live, saving and reading it back after edits made elsewhere,
/// the file (versioned, never overwritten when unreadable), following the note through moves,
/// Trash and Empty Trash, "Handwritten" in the lists, iCloud downloads, and the Mac drawing it.
/// The editor's real TextKit stack in offscreen windows; temp libraries only.
@MainActor
final class HandwritingTests: XCTestCase {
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
        editor.setHandwriting(HandwritingInk(), editable: false)
        let layer = try XCTUnwrap(editor.handwriting)
        try XCTUnwrap(layer.layout).ensureLayout()
        return editor
    }

    private func stroke(_ points: [CGPoint], width: CGFloat = 3) -> PKStroke {
        let path = points.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.02, size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: path, creationDate: Date()))
    }

    /// A ring round `word` (column space) on `layout`.
    private func ring(around word: String, in text: String, layout: MarkupInkLayout) -> PKStroke {
        let range = (text as NSString).range(of: word)
        let line = layout.usedLine(of: range.location)
        let start = layout.x(of: range.location), end = layout.x(of: NSMaxRange(range) - 1) + 8
        let center = CGPoint(x: (start + end) / 2, y: line.midY)
        let points = (0...28).map { step -> CGPoint in
            let angle = Double(step) / 28 * 2 * .pi
            return CGPoint(x: center.x + (end - start) / 2 * cos(angle), y: center.y + line.height * 0.6 * sin(angle))
        }
        return stroke(points)
    }

    /// The word under the middle of `drawing`'s bounds on `layout`.
    private func word(under drawing: PKDrawing, text: String, layout: MarkupInkLayout) -> String {
        let center = CGPoint(x: drawing.bounds.midX, y: drawing.bounds.midY)
        let index = layout.character(nearest: center)
        let ns = text as NSString
        var start = index, end = index
        while start > 0, ns.character(at: start - 1) != 32, ns.character(at: start - 1) != 10 { start -= 1 }
        while end < ns.length, ns.character(at: end) != 32, ns.character(at: end) != 10, ns.character(at: end) != 44 { end += 1 }
        return ns.substring(with: NSRange(location: start, length: end - start))
    }

    private func type(_ text: String, at location: Int, in editor: EditorController) throws {
        let tv = try XCTUnwrap(editor.textView)
        tv.insertText(text, replacementRange: NSRange(location: location, length: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func temporaryDirectory(_ name: String = #function) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-handwriting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    // MARK: Anchoring

    /// The empty-note bug: Mark Up's anchoring dropped ink on a note with no paragraphs. Now it is
    /// kept where it was written; handwriting below the (empty) text follows the note's end.
    func testInkOnAnEmptyNoteIsKeptAndFollowsTheTextOnceThereIsSome() throws {
        let editor = try editor("# ")
        let layer = try XCTUnwrap(editor.handwriting)
        let layout = try XCTUnwrap(layer.layout)
        let drawing = PKDrawing(strokes: [stroke([CGPoint(x: 20, y: 120), CGPoint(x: 140, y: 160), CGPoint(x: 260, y: 130)])])
        let markUp = MarkupInkAnchoring.anchor(drawing, paragraphs: [], layout: layout)
        XCTAssertEqual(markUp.count, 1, "Mark Up keeps ink on an empty note")
        XCTAssertEqual(markUp.first?.paragraph, MarkupInkGroup.noteTop)
        let placedByMarkUp = MarkupInkAnchoring.place(markUp, paragraphs: [], layout: layout)
        XCTAssertEqual(placedByMarkUp.bounds.minY, drawing.bounds.minY, accuracy: 0.5, "where it was written")

        layer.replaceInk(drawing)
        XCTAssertEqual(layer.ink.groups.map(\.anchor), [.end], "below the (empty) text: it follows the end")
        XCTAssertEqual(layer.columnInk.bounds.minY, drawing.bounds.minY, accuracy: 0.5)
        let stored = HandwritingInk.freeze(layer.sources, text: editor.text)
        XCTAssertEqual(stored.map(\.paragraph), [MarkupInkGroup.noteEnd])

        // A title and a paragraph typed above: the ink moves down with the end of the text, never under it.
        let before = layer.columnInk.bounds
        try type("Groceries\n\nApples, pears and a loaf of bread for the weekend.", at: 2, in: editor)
        layer.placeNow()
        let after = layer.columnInk.bounds
        XCTAssertGreaterThan(after.minY, before.minY + 20, "pushed down by the new text")
        XCTAssertGreaterThanOrEqual(after.minY, try XCTUnwrap(layer.layout).endY - 1, "still below the last line")
        XCTAssertEqual(after.minX, before.minX, accuracy: 0.5)
    }

    /// Typing above the ink moves it with its paragraph, in the same turn; typing before its word
    /// on the same line moves it along the line; it stays on the same word.
    func testInkFollowsItsWordsWhenTextAboveOrBeforeItChanges() throws {
        let editor = try editor(Self.note)
        let layer = try XCTUnwrap(editor.handwriting)
        var layout = try XCTUnwrap(layer.layout)
        let margin = stroke([CGPoint(x: -30, y: layout.usedLine(of: (Self.note as NSString).range(of: "Pears").location).minY),
                             CGPoint(x: -18, y: layout.usedLine(of: (Self.note as NSString).range(of: "Pears").location).maxY)])
        layer.replaceInk(PKDrawing(strokes: [ring(around: "orchard", in: Self.note, layout: layout), margin]))
        XCTAssertEqual(layer.ink.groups.count, 2)
        XCTAssertEqual(Set(layer.ink.groups.map(\.side)), [.text, .leading])
        let ringBefore = PKDrawing(strokes: [layer.columnInk.strokes[0]])
        XCTAssertEqual(word(under: ringBefore, text: editor.text, layout: layout), "orchard")

        let opening = (Self.note as NSString).range(of: "The first paragraph").location
        try type("A new opening paragraph, typed above everything, long enough to wrap onto a second line in the column.\n\n", at: opening, in: editor)
        layout = try XCTUnwrap(layer.layout)
        let moved = layer.columnInk
        let ringAfter = PKDrawing(strokes: moved.strokes.filter { $0.renderBounds.midX > 0 })
        XCTAssertGreaterThan(ringAfter.bounds.minY, ringBefore.bounds.minY + 30, "down with its paragraph, in the same turn")
        XCTAssertEqual(word(under: ringAfter, text: editor.text, layout: layout), "orchard", "on the same word")
        let marginAfter = PKDrawing(strokes: moved.strokes.filter { $0.renderBounds.midX < 0 })
        XCTAssertEqual(marginAfter.bounds.minX, margin.renderBounds.minX, accuracy: 0.5, "a margin mark keeps its distance from the column")

        let line = (editor.text as NSString).range(of: "in the old orchard")
        try type("very ", at: line.location + 7, in: editor)
        layout = try XCTUnwrap(layer.layout)
        let along = PKDrawing(strokes: layer.columnInk.strokes.filter { $0.renderBounds.midX > 0 })
        XCTAssertGreaterThan(along.bounds.midX, ringAfter.bounds.midX + 10, "along the line with its word")
        XCTAssertEqual(word(under: along, text: editor.text, layout: layout), "orchard")
    }

    /// Ink whose paragraph is deleted is not lost: it goes to the paragraph that took its place.
    func testDeletingTheInkedParagraphMovesItsInkToTheNextParagraph() throws {
        let editor = try editor(Self.note)
        let layer = try XCTUnwrap(editor.handwriting)
        let layout = try XCTUnwrap(layer.layout)
        layer.replaceInk(PKDrawing(strokes: [ring(around: "orchard", in: Self.note, layout: layout)]))
        let shown = layer.columnInk.bounds
        let pears = (editor.text as NSString).range(of: "Pears ripen slowly in the old orchard behind the barn, and the pickers start in September.\n\n")
        let orchardTop = layout.line(of: (editor.text as NSString).range(of: "orchard").location).minY
        let tv = try XCTUnwrap(editor.textView)
        tv.insertText("", replacementRange: pears)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(layer.ink.groups.count, 1, "kept")
        let last = (editor.text as NSString).range(of: "The last paragraph")
        XCTAssertEqual(layer.ink.groups.first?.anchor, .character(last.location), "on the paragraph that took its place")
        XCTAssertEqual(layer.ink.groups.first?.side, .leading, "measured from the column's edge where it was")
        XCTAssertEqual(layer.columnInk.bounds.minX, shown.minX, accuracy: 0.5, "same place across the line")
        let lastTop = try XCTUnwrap(layer.layout).line(of: last.location).minY
        XCTAssertEqual(layer.columnInk.bounds.midY, lastTop + (shown.midY - orchardTop), accuracy: 2, "its distance from its line kept")
    }

    /// Saved and read back after edits made elsewhere (another device, Claude Code, any editor):
    /// a paragraph inserted above, the inked paragraph's own words edited, deleted, all text gone.
    func testSavedInkFindsItsParagraphAfterEditsMadeElsewhere() throws {
        let editor = try editor(Self.note)
        let layer = try XCTUnwrap(editor.handwriting)
        let layout = try XCTUnwrap(layer.layout)
        layer.replaceInk(PKDrawing(strokes: [ring(around: "orchard", in: Self.note, layout: layout)]))
        let stored = HandwritingInk.freeze(layer.sources, text: Self.note)
        let group = try XCTUnwrap(stored.first)
        let blocks = HandwritingInk.paragraphs(Self.note)
        XCTAssertEqual(group.paragraph, blocks[2].id)
        XCTAssertEqual(group.previous, blocks[1].id)
        XCTAssertEqual(group.next, blocks[3].id)
        XCTAssertFalse(group.paragraph.contains("orchard"), "a key, not the words")
        // The ring's anchor is the character nearest its middle: inside "orchard".
        let orchard = (Self.note as NSString).range(of: "orchard")
        let offset = group.character
        XCTAssertTrue(NSLocationInRange(blocks[2].location + offset, orchard))
        func anchor(_ text: String) -> HandwritingGroup.Anchor? { HandwritingInk.thaw(stored, text: text).groups.first?.anchor }

        let above = Self.note.replacingOccurrences(of: "# Orchard notes\n", with: "# Orchard notes\n\nA paragraph added on another device.\n")
        let pears = (above as NSString).range(of: "Pears ripen")
        XCTAssertEqual(anchor(above), .character(pears.location + offset), "the same paragraph by its words")

        let edited = Self.note.replacingOccurrences(of: "start in September", with: "start in late August")
        XCTAssertEqual(anchor(edited), .character((edited as NSString).range(of: "Pears ripen").location + offset), "between its neighbours")

        let deleted = Self.note.replacingOccurrences(of: "Pears ripen slowly in the old orchard behind the barn, and the pickers start in September.\n\n", with: "")
        XCTAssertEqual(anchor(deleted), .character((deleted as NSString).range(of: "The last paragraph").location), "what took its place")
        XCTAssertEqual(HandwritingInk.thaw(stored, text: deleted).groups.first?.side, .leading)

        XCTAssertEqual(anchor(""), .end, "nothing left: the end of the (empty) text")
        XCTAssertEqual(HandwritingInk.thaw(stored, text: Self.note), layer.ink, "unchanged text: the same groups")
    }

    /// Typing at the top of a long note with ink near its end costs little per keystroke.
    func testTypingAboveInkInALongNoteStaysCheap() throws {
        var note = Self.note
        while note.split(whereSeparator: \.isWhitespace).count < 10_000 { note += "\n\n" + Self.note.replacingOccurrences(of: "# Orchard notes\n\n", with: "") }
        // The same typing with no ink, for comparison.
        let plain = try editor(note)
        let plainView = try XCTUnwrap(plain.textView)
        var baseline: [Double] = []
        for index in 0..<40 {
            let start = ContinuousClock.now
            plainView.insertText(index % 10 == 9 ? "\n" : "x", replacementRange: NSRange(location: 20 + index, length: 0))
            plain.handwriting?.placeNow()
            baseline.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000)
        }
        let editor = try editor(note)
        let layer = try XCTUnwrap(editor.handwriting)
        let layout = try XCTUnwrap(layer.layout)
        let last = (note as NSString).range(of: "orchard", options: .backwards)
        let line = layout.usedLine(of: last.location)
        layer.replaceInk(PKDrawing(strokes: [stroke([CGPoint(x: 10, y: line.minY), CGPoint(x: 200, y: line.maxY)]),
                                             stroke([CGPoint(x: 10, y: layout.endY + 40), CGPoint(x: 200, y: layout.endY + 80)])]))
        XCTAssertEqual(layer.ink.groups.count, 2)
        XCTAssertTrue(layer.ink.groups.contains { $0.anchor == .end })
        let tv = try XCTUnwrap(editor.textView)
        var times: [Double] = []
        for index in 0..<40 {
            let start = ContinuousClock.now
            tv.insertText(index % 10 == 9 ? "\n" : "x", replacementRange: NSRange(location: 20 + index, length: 0))
            layer.placeNow()
            times.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000)
        }
        let mean = times.reduce(0, +) / Double(times.count)
        let plainMean = baseline.reduce(0, +) / Double(baseline.count)
        print(String(format: "handwriting-typing: %d words; with ink near the end mean %.2f ms worst %.2f ms, no ink mean %.2f ms worst %.2f ms per keystroke at the top",
                     note.split(whereSeparator: \.isWhitespace).count, mean, times.max() ?? 0, plainMean, baseline.max() ?? 0))
        XCTAssertLessThan(mean, plainMean + 2 * testMachineScale, "ink far below costs typing at the top next to nothing")
        // Scrolled to the end: the ink there is placed where its words are now.
        tv.scrollToEndOfDocument(nil)
        tv.layoutManager?.ensureLayout(for: try XCTUnwrap(tv.textContainer))
        layer.placeNow()
        let now = try XCTUnwrap(layer.layout)
        let lastNow = (editor.text as NSString).range(of: "orchard", options: .backwards)
        let marked = layer.ink.groups.first { if case .character = $0.anchor { return true } else { return false } }
        XCTAssertEqual(marked?.origin.y ?? -1, now.line(of: lastNow.location).minY, accuracy: 0.5, "placed once on screen")
        XCTAssertEqual(layer.ink.groups.first { $0.anchor == .end }?.origin.y ?? -1, now.endY, accuracy: 0.5)
    }

    // MARK: The file

    func testTheFileRoundTripsAndADamagedOrNewerFileIsNeverReadAsEmpty() throws {
        let root = HandwritingStore.root(in: try temporaryDirectory())
        let group = MarkupInkGroup(paragraph: "abc", index: 0, character: 3, side: .text, x: 10, y: 20,
                                   drawing: PKDrawing(strokes: [stroke([.zero, CGPoint(x: 5, y: 5)])]).dataRepresentation(),
                                   previous: nil, next: "def")
        let file = HandwritingFile(note: "Folder/Café.md", modified: Date(timeIntervalSince1970: 1_800_000_000), width: 520, groups: [group])
        try HandwritingStore.write(file, in: root)
        XCTAssertEqual(HandwritingStore.read(path: "Folder/Café.md", in: root), .ink(file))
        // NFD and NFC spellings of the path are one file.
        let decomposed = "Folder/Cafe\u{301}.md"
        XCTAssertNotEqual(Array(decomposed.utf8), Array("Folder/Café.md".utf8))
        XCTAssertEqual(HandwritingStore.read(path: decomposed, in: root), .ink(file))
        let json = try String(contentsOf: HandwritingStore.url(for: file.note, in: root), encoding: .utf8)
        XCTAssertTrue(json.contains("\"schema\":1"))
        XCTAssertFalse(json.contains("\"previous\""), "a nil key is not written")

        XCTAssertEqual(HandwritingStore.read(path: "missing.md", in: root), .none)
        let damaged = HandwritingStore.url(for: "damaged.md", in: root)
        try Data("{ not json".utf8).write(to: damaged)
        XCTAssertEqual(HandwritingStore.read(path: "damaged.md", in: root), .unreadable)
        var newer = try XCTUnwrap(String(data: HandwritingStore.encode(file), encoding: .utf8))
        newer = newer.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":2")
        try Data(newer.utf8).write(to: HandwritingStore.url(for: "newer.md", in: root))
        XCTAssertEqual(HandwritingStore.read(path: "newer.md", in: root), .unreadable, "a newer EC Pad's file is left alone")

        // Still in iCloud: asked for, never read as empty.
        var asked: [URL] = []
        XCTAssertEqual(HandwritingStore.read(path: "Folder/Café.md", in: root, isDataless: { _ in true }, requestDownload: { asked.append($0) }),
                       .downloading)
        XCTAssertEqual(asked.count, 1)

        // All ink erased: the file goes.
        try HandwritingStore.write(HandwritingFile(note: file.note, modified: Date(), width: 520, groups: []), in: root)
        XCTAssertEqual(HandwritingStore.read(path: file.note, in: root), .none)
    }

    func testMovingAndRemovingFollowTheNoteAndItsICloudPlaceholder() throws {
        let root = HandwritingStore.root(in: try temporaryDirectory())
        let file = HandwritingFile(note: "a.md", modified: Date(), width: 520, groups: [
            MarkupInkGroup(paragraph: MarkupInkGroup.noteEnd, index: -1, character: 0, side: .leading, x: 0, y: 0,
                           drawing: PKDrawing(strokes: [stroke([.zero, CGPoint(x: 5, y: 5)])]).dataRepresentation()),
        ])
        try HandwritingStore.write(file, in: root)
        // A stale file at the destination is replaced.
        try Data("stale".utf8).write(to: HandwritingStore.url(for: "Work/a.md", in: root))
        XCTAssertTrue(try HandwritingStore.move(from: "a.md", to: "Work/a.md", in: root))
        XCTAssertEqual(HandwritingStore.read(path: "a.md", in: root), .none)
        guard case .ink(let moved) = HandwritingStore.read(path: "Work/a.md", in: root) else { return XCTFail("moved") }
        XCTAssertEqual(moved.groups, file.groups)
        XCTAssertFalse(try HandwritingStore.move(from: "none.md", to: "b.md", in: root))
        // Still in iCloud (an old-style placeholder): the placeholder moves.
        let placeholder = MaterializedFile.placeholderURL(for: HandwritingStore.url(for: "cloud.md", in: root))
        try Data("placeholder".utf8).write(to: placeholder)
        XCTAssertTrue(try HandwritingStore.move(from: "cloud.md", to: ".trash/cloud.md", in: root))
        XCTAssertTrue(FileManager.default.fileExists(atPath: MaterializedFile.placeholderURL(for: HandwritingStore.url(for: ".trash/cloud.md", in: root)).path))
        XCTAssertEqual(HandwritingStore.paths(withInk: ["Work/a.md", ".trash/cloud.md", "other.md"], in: root), ["Work/a.md", ".trash/cloud.md"])
        try HandwritingStore.remove(path: ".trash/cloud.md", in: root)
        try HandwritingStore.remove(path: "Work/a.md", in: root)
        XCTAssertEqual(HandwritingStore.paths(withInk: ["Work/a.md", ".trash/cloud.md"], in: root), [])
    }

    // MARK: The app

    private func ink(_ note: String) -> HandwritingFile {
        HandwritingFile(note: note, modified: Date(), width: 520, groups: [
            MarkupInkGroup(paragraph: MarkupInkGroup.noteEnd, index: -1, character: 0, side: .leading, x: 0, y: 0,
                           drawing: PKDrawing(strokes: [stroke([CGPoint(x: 10, y: 30), CGPoint(x: 200, y: 60)])]).dataRepresentation()),
        ])
    }

    private func has(_ path: String, _ root: URL) -> Bool {
        if case .ink = HandwritingStore.read(path: path, in: HandwritingStore.root(in: root)) { return true }
        return false
    }

    /// Rename (the first titled save), move, Trash, restore, a folder to the Trash, Empty Trash:
    /// the handwriting follows each, and goes with Empty Trash.
    func testHandwritingFollowsTheNoteAndGoesWithEmptyTrash() async throws {
        let root = try temporaryDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Old"), withIntermediateDirectories: true)
        try Data("# ".utf8).write(to: root.appendingPathComponent("untitled.md"))
        try Data("# Kept\n\nInside a folder.".utf8).write(to: root.appendingPathComponent("Old/kept.md"))
        let handwriting = HandwritingStore.root(in: root)
        try HandwritingStore.write(ink("untitled.md"), in: handwriting)
        try HandwritingStore.write(ink("Old/kept.md"), in: handwriting)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        // The note's editor in an offscreen window, as the app shows it.
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count == 2 }
        await model.handwriting.waitForListing()
        XCTAssertTrue(model.hasHandwriting("untitled.md"))
        let untitled = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "untitled.md" })
        let card = model.noteCards(tag: nil).cards.sections.flatMap(\.items).first { $0.path == "untitled.md" }
        XCTAssertEqual(card?.preview, NoteRowText.handwritten, "an ink-only note reads Handwritten")
        XCTAssertEqual(model.noteCards(tag: nil).cards.sections.flatMap(\.items).first { $0.path == "Old/kept.md" }?.preview,
                       "Inside a folder.", "a note with words keeps them")

        // Opened (the Mac shows it, read-only), titled: the first save renames untitled.md.
        model.selectedSheet = untitled.path
        try await until { model.editor.handwriting?.hasInk == true }
        XCTAssertEqual(model.editor.handwriting?.editable, false, "the Mac never writes it")
        try XCTUnwrap(model.editor.textView).insertText("Market list", replacementRange: NSRange(location: 2, length: 0))
        model.flushSave()
        try await until { model.openSheet?.path == "market-list.md" }
        await model.handwriting.waitForWrites()
        XCTAssertTrue(has("market-list.md", root), "followed the first titled save's rename")
        XCTAssertFalse(has("untitled.md", root))
        XCTAssertTrue(model.hasHandwriting("market-list.md"))

        let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "market-list.md" } ?? model.liveNote("market-list.md"))
        model.move(sheet, to: "Work")
        try await until { model.snapshot.sheets.contains { $0.path == "Work/market-list.md" } }
        await model.handwriting.waitForWrites()
        XCTAssertTrue(has("Work/market-list.md", root), "followed the move")
        XCTAssertFalse(has("market-list.md", root))

        model.trash(try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Work/market-list.md" }))
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("market-list.md") } }
        await model.handwriting.waitForWrites()
        let trashed = try XCTUnwrap(model.snapshot.trash.first { $0.path.hasSuffix("market-list.md") })
        XCTAssertTrue(has(trashed.path, root), "into the Trash")

        model.restore(trashed)
        try await until { model.snapshot.sheets.contains { $0.path.hasSuffix("market-list.md") } }
        await model.handwriting.waitForWrites()
        let restored = try XCTUnwrap(model.snapshot.sheets.first { $0.path.hasSuffix("market-list.md") })
        XCTAssertTrue(has(restored.path, root), "back out of the Trash")

        // A folder to the Trash: every note's ink under it follows.
        let old = try XCTUnwrap(model.snapshot.root.groups.first { $0.path == "Old" })
        model.trash(group: old)
        try await until { model.snapshot.trash.contains { $0.path.hasSuffix("kept.md") } }
        await model.handwriting.waitForWrites()
        let keptInTrash = try XCTUnwrap(model.snapshot.trash.first { $0.path.hasSuffix("kept.md") })
        XCTAssertTrue(has(keptInTrash.path, root), "a folder's notes' ink follows it")

        model.trash(restored)
        try await until { model.snapshot.trash.count == 2 }
        await model.handwriting.waitForWrites()
        let trashedAgain = model.snapshot.trash.map(\.path)
        model.emptyTrash()
        try await until { model.snapshot.trash.isEmpty }
        await model.handwriting.waitForWrites()
        for path in trashedAgain { XCTAssertFalse(has(path, root), "gone with Empty Trash: \(path)") }
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: handwriting.path)) ?? [], [])
        model.libraryAI.cancel()
    }

    /// The note open beside shows its handwriting too, read-only; the open note's stays its own.
    func testTheNoteOpenBesideShowsItsHandwriting() async throws {
        let root = try temporaryDirectory()
        try Data("# Left\n\nThe note on the left has no ink.".utf8).write(to: root.appendingPathComponent("left.md"))
        try Data("# Right\n\nThe note beside it was written on with a Pencil.".utf8).write(to: root.appendingPathComponent("right.md"))
        try HandwritingStore.write(ink("right.md"), in: HandwritingStore.root(in: root))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        await model.openLibrary(root, persist: false)
        try await until { model.snapshot.sheets.count == 2 }
        model.selectedSheet = "left.md"
        try await until { model.openSheet?.path == "left.md" }
        model.openBeside("right.md")
        try await until { model.besideEditor.handwriting?.hasInk == true }
        XCTAssertEqual(model.besideEditor.handwriting?.editable, false, "read-only beside")
        XCTAssertNotEqual(model.editor.handwriting?.hasInk, true, "the open note shows none of it")
        model.closeBeside()
        XCTAssertNil(model.besideEditor.handwriting)
        model.libraryAI.cancel()
    }

    /// iCloud: handwriting files are downloaded like the rest of `.ecpad`; the old removed ink
    /// feature's files are still left alone.
    func testICloudDownloadsAskForHandwritingFiles() async throws {
        let root = URL(fileURLWithPath: "/tmp/ec-handwriting-cloud")
        let wanted = root.appendingPathComponent(".ecpad/handwriting/0123.json")
        let legacy = root.appendingPathComponent(".ecpad/ink/note.json")
        final class Box: @unchecked Sendable { var urls: [URL] = [] }
        let box = Box()
        let downloads = CloudLibraryDownloads(root: root, scan: { _ in
            [.init(url: wanted, isCurrent: false, isDownloading: false), .init(url: legacy, isCurrent: false, isDownloading: false)]
        }, request: { box.urls += $0 })
        await downloads.refresh()
        XCTAssertEqual(box.urls, [wanted])
    }

    // MARK: The Mac draws it

    func testTheMacDrawsHandwritingOverTheNoteLightAndDark() throws {
        let text = Self.note
        var stored: [MarkupInkGroup] = []
        // Anchored once on a Mac layout, then drawn by the snapshot's own editor from what was stored.
        let source = try editor(text)
        let layer = try XCTUnwrap(source.handwriting)
        let layout = try XCTUnwrap(layer.layout)
        let pears = layout.usedLine(of: (text as NSString).range(of: "Pears").location)
        let underline = stroke([CGPoint(x: 0, y: pears.maxY + 2), CGPoint(x: 160, y: pears.maxY + 4)])
        let note = stroke([CGPoint(x: layout.width + 12, y: pears.minY), CGPoint(x: layout.width + 30, y: pears.minY + 6),
                           CGPoint(x: layout.width + 18, y: pears.maxY + 10)])
        let below = stroke([CGPoint(x: 20, y: layout.endY + 40), CGPoint(x: 80, y: layout.endY + 70), CGPoint(x: 140, y: layout.endY + 40),
                            CGPoint(x: 200, y: layout.endY + 70)], width: 4)
        layer.replaceInk(PKDrawing(strokes: [ring(around: "orchard", in: text, layout: layout), underline, note, below]))
        stored = HandwritingInk.freeze(layer.sources, text: text)
        XCTAssertEqual(stored.count, 4)
        for dark in [false, true] {
            var drawn: PKDrawing?
            let data = try XCTUnwrap(EditorSnapshotTests.render(text, dark: dark, size: NSSize(width: 900, height: 620)) { editor in
                editor.setHandwriting(HandwritingInk.thaw(stored, text: text), editable: false)
                drawn = editor.handwriting?.columnInk
            })
            let url = try EditorSnapshotTests.write(data, name: "handwriting-mac-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
            XCTAssertEqual(drawn?.strokes.count, 4)
            // The ink is there: pixels near the ring are ink-colored for the appearance.
            let image = try XCTUnwrap(NSBitmapImageRep(data: data))
            let ringBounds = PKDrawing(strokes: [ring(around: "orchard", in: text, layout: layout)]).bounds
            XCTAssertGreaterThan(ringBounds.width, 10)
            var inked = 0
            let scale = CGFloat(image.pixelsWide) / 900
            for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                    if dark ? luminance > 0.8 : luminance < 0.2 { inked += 1 }
                }
            }
            XCTAssertGreaterThan(inked, Int(200 * scale), "text and ink drawn in \(dark ? "dark" : "light")")
        }
    }
}
