import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Generated test pictures: a gray gradient with a darker disc, encoded as `type`.
enum TestImage {
    static func cgImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let gradient = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0.86, alpha: 1), CGColor(gray: 0.55, alpha: 1)] as CFArray,
                                  locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(gray: 0.3, alpha: 1))
        let side = CGFloat(min(width, height)) * 0.4
        context.fillEllipse(in: CGRect(x: CGFloat(width) * 0.3 - side / 2, y: CGFloat(height) * 0.5 - side / 2, width: side, height: side))
        return context.makeImage()!
    }

    static func data(width: Int, height: Int, type: UTType = .png) -> Data {
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cgImage(width: width, height: height), nil)
        precondition(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static func uti(of data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }
}

/// Pasting and dropping pictures: the pure helpers, the store's file, and the app's one undo
/// step. Temp libraries only; pasteboards are private (never the general one).
@MainActor
final class NoteImagesTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-images-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: Pure

    func testImageLinesAreWholeParagraphsOfOneImage() {
        XCTAssertEqual(NoteImages.parse("![](a.png)"), NoteImages.Line(alt: "", source: "a.png"))
        XCTAssertEqual(NoteImages.parse("  ![A harbor](<my pic.jpg> \"Title\")  "), NoteImages.Line(alt: "A harbor", source: "my pic.jpg"))
        XCTAssertEqual(NoteImages.parse("![x](https://example.com/p.png)")?.source, "https://example.com/p.png")
        XCTAssertNil(NoteImages.parse("See ![](a.png)"), "text before")
        XCTAssertNil(NoteImages.parse("![](a.png) after"), "text after")
        XCTAssertNil(NoteImages.parse("![]()"), "no destination")
        XCTAssertNil(NoteImages.parse("[link](a.png)"), "a link, not an image")
        let text = "# T\n\n![](a.png)\n\n```\n![](code.png)\n```\nSee ![](b.png) inline.\n"
        XCTAssertEqual(NoteImages.lines(in: text).map(\.line.source), ["a.png"], "fences and inline images are not image paragraphs")
        XCTAssertEqual(NoteImages.promptText(text), "# T\n\n[image]\n\n```\n![](code.png)\n```\nSee ![](b.png) inline.\n")
        XCTAssertEqual(NoteImages.referencedNames(in: text + "![](sub/c.png) ![](https://x.y/d.png) ![](my%20pic.png)"),
                       ["a.png", "code.png", "b.png", "my pic.png"])
    }

    func testFileNamesAndMarkdown() {
        var comps = DateComponents()
        (comps.year, comps.month, comps.day, comps.hour, comps.minute, comps.second) = (2026, 10, 16, 9, 5, 7)
        let date = Calendar.current.date(from: comps)!
        XCTAssertEqual(NoteImages.fileName(stem: "harbor", date: date, ext: "png") { _ in false }, "harbor-image-20261016-090507.png")
        let taken: Set = ["harbor-image-20261016-090507.png", "harbor-image-20261016-090507-2.png"]
        XCTAssertEqual(NoteImages.fileName(stem: "harbor", date: date, ext: "png") { taken.contains($0) }, "harbor-image-20261016-090507-3.png")
        XCTAssertTrue(NoteImages.isPastedName("untitled-image-20261016-090507-2.jpg"))
        XCTAssertFalse(NoteImages.isPastedName("diagram.png"))
        XCTAssertEqual(NoteImages.markdown(forFile: "a.png"), "![](a.png)")
        XCTAssertEqual(NoteImages.markdown(forFile: "My Note-image-1.png"), "![](<My Note-image-1.png>)")
    }

    func testInsertionPutsTheImageOnItsOwnParagraph() {
        func apply(_ text: String, _ sel: NSRange) -> (String, Int) {
            let edit = NoteImages.insertion(of: ["![](a.png)"], in: text as NSString, replacing: sel)
            return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.caret)
        }
        let mid = apply("one two", NSRange(location: 3, length: 0))
        XCTAssertEqual(mid.0, "one\n\n![](a.png)\n\n two")
        XCTAssertEqual((mid.0 as NSString).substring(from: mid.1), " two", "the caret lands after the blank line below")
        XCTAssertEqual(apply("para\n\n", NSRange(location: 6, length: 0)).0, "para\n\n![](a.png)\n\n")
        XCTAssertEqual(apply("para\n", NSRange(location: 5, length: 0)).0, "para\n\n![](a.png)\n\n")
        XCTAssertEqual(apply("a\n\nb", NSRange(location: 2, length: 0)).0, "a\n\n![](a.png)\n\nb")
        let end = apply("", NSRange(location: 0, length: 0))
        XCTAssertEqual(end.0, "![](a.png)\n\n")
        XCTAssertEqual(end.1, 12)
        XCTAssertEqual(apply("x SELECTED y", NSRange(location: 2, length: 8)).0, "x \n\n![](a.png)\n\n y")
    }

    func testFormatsHeicBecomesJpegTiffBecomesPng() throws {
        let heic = TestImage.data(width: 40, height: 30, type: .heic)
        let jpg = try XCTUnwrap(NoteImages.normalized(IncomingImage(data: heic, ext: "heic")))
        XCTAssertEqual(jpg.ext, "jpg")
        XCTAssertEqual(TestImage.uti(of: jpg.data), UTType.jpeg.identifier)
        let tiff = try XCTUnwrap(NoteImages.normalized(IncomingImage(data: TestImage.data(width: 4, height: 4, type: .tiff), ext: "tiff")))
        XCTAssertEqual(tiff.ext, "png")
        XCTAssertEqual(TestImage.uti(of: tiff.data), UTType.png.identifier)
        let jpeg = TestImage.data(width: 4, height: 4, type: .jpeg)
        XCTAssertEqual(NoteImages.normalized(IncomingImage(data: jpeg, ext: "jpeg")), IncomingImage(data: jpeg, ext: "jpeg"), "a jpeg keeps its bytes and extension")
        XCTAssertNil(NoteImages.normalized(IncomingImage(data: Data("not an image".utf8), ext: "png")))
        XCTAssertNil(NoteImages.prepared([IncomingImage(data: Data(count: NoteImages.maxBytes + 1), ext: "png")]))
    }

    func testPasteboardsBringImagesButTextStaysText() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("ec-images-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let png = TestImage.data(width: 8, height: 8)
        board.clearContents()
        board.setData(png, forType: .png)
        XCTAssertEqual(EditorController.images(on: board, preferText: true), [IncomingImage(data: png, ext: "png")])
        XCTAssertTrue(EditorController.hasImages(on: board, preferText: true))

        // Text with a picture (a rich copy): a paste stays text, a drop brings the picture.
        board.clearContents()
        board.declareTypes([.string, .png], owner: nil)
        board.setString("words", forType: .string)
        board.setData(png, forType: .png)
        XCTAssertTrue(EditorController.images(on: board, preferText: true).isEmpty)
        XCTAssertFalse(EditorController.hasImages(on: board, preferText: true))
        XCTAssertEqual(EditorController.images(on: board, preferText: false).count, 1)

        // A Finder file keeps its extension; other files are not images.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let jpg = root.appendingPathComponent("photo.JPG")
        let jpeg = TestImage.data(width: 6, height: 4, type: .jpeg)
        try jpeg.write(to: jpg)
        let txt = root.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: txt)
        board.clearContents()
        board.writeObjects([jpg as NSURL, txt as NSURL])
        XCTAssertEqual(EditorController.images(on: board, preferText: true), [IncomingImage(data: jpeg, ext: "jpg")])
    }

    // MARK: Store

    func testWriteImageLandsBesideTheNoteAndNeverInTrash() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let path = try store.createSheet(in: "Work", content: "# Harbor")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let png = TestImage.data(width: 8, height: 8)
        let first = try store.writeImage(IncomingImage(data: png, ext: "png"), besideNote: path, date: date)
        let second = try store.writeImage(IncomingImage(data: png, ext: "png"), besideNote: path, date: date)
        XCTAssertEqual(first.deletingLastPathComponent().standardizedFileURL, root.appendingPathComponent("Work").standardizedFileURL)
        XCTAssertTrue(first.lastPathComponent.hasPrefix("harbor-image-") && first.lastPathComponent.hasSuffix(".png"))
        XCTAssertEqual(second.lastPathComponent, first.deletingPathExtension().lastPathComponent + "-2.png", "a taken name is never overwritten")
        XCTAssertEqual(try Data(contentsOf: first), png)
        XCTAssertEqual(try store.scan().sheets.map(\.path), [path], "images are never notes")
        XCTAssertEqual(try store.scan().root.groups.map(\.name), ["Work"], "and make no folders")
        XCTAssertThrowsError(try store.writeImage(IncomingImage(data: Data(count: NoteImages.maxBytes + 1), ext: "png"), besideNote: path))
        let trashed = try store.trashSheet(path)
        XCTAssertThrowsError(try store.writeImage(IncomingImage(data: png, ext: "png"), besideNote: trashed))
    }

    func testMovingANoteTakesItsOwnPastedImages() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let png = IncomingImage(data: TestImage.data(width: 8, height: 8), ext: "png")
        let path = try store.createSheet(in: "", content: "# Trip")
        let own = try store.writeImage(png, besideNote: path).lastPathComponent
        let shared = try store.writeImage(png, besideNote: path).lastPathComponent
        try Data("diagram".utf8).write(to: root.appendingPathComponent("diagram.png"))
        let note = "# Trip\n\n\(NoteImages.markdown(forFile: own))\n\n![](\(shared))\n\n![](diagram.png)\n"
        _ = try store.writeSheet(path, content: note)
        _ = try store.createSheet(in: "", content: "# Other\n\n![](\(shared))\n")

        var moved: [(URL, URL)] = []
        let target = try store.moveSheet(path, to: "Projects") { moved.append(($0, $1)) }
        XCTAssertEqual(target, "Projects/trip.md")
        XCTAssertEqual(moved.map(\.1.lastPathComponent), [own], "only the image no other note uses")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Projects/\(own)").path), "the link still resolves beside the note")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent(shared).path), "a shared image stays")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("diagram.png").path), "a file EC Pad did not paste stays")

        // Trash and Restore carry it too.
        let trashed = try store.trashSheet(target)
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent(".trash/\(own)").path))
        let restored = try store.restoreSheet(trashed)
        XCTAssertEqual(restored, "trip.md")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent(own).path))
        XCTAssertEqual(try store.scan().sheets.count, 2)
    }

    // MARK: App

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func makeModel(_ files: [String: String]) async throws -> (AppModel, NSWindow, URL) {
        let support = root.appendingPathComponent("support")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for (path, text) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.editor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        await model.openLibrary(library, persist: false)
        return (model, window, library)
    }

    func testPastingABitmapSavesTheFileAndInsertsOneUndoStep() async throws {
        let note = "# Harbor\n\nBefore the picture."
        let (model, window, library) = try await makeModel(["Work/harbor.md": note])
        defer { window.close() }
        try await until { model.snapshot.sheets.count == 1 }
        model.selectedSheet = "Work/harbor.md"
        try await until { model.editor.text == note }
        model.editor.selection = NSRange(location: (note as NSString).length, length: 0)

        let png = TestImage.data(width: 64, height: 32)
        XCTAssertTrue(model.editor.insertImages([IncomingImage(data: png, ext: "png")], undoName: "Paste Image"))
        let files = try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("Work").path).filter { $0.hasSuffix(".png") }
        let name = try XCTUnwrap(files.first)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(NoteImages.isPastedName(name) && name.hasPrefix("harbor-image-"), name)
        let expected = note + "\n\n![](\(name))\n\n"
        XCTAssertEqual(model.editor.text, expected, "the image is its own paragraph")
        XCTAssertEqual(model.editor.selection, NSRange(location: (expected as NSString).length, length: 0))
        XCTAssertTrue(model.ownWrites.hasRecord(library.appendingPathComponent("Work/\(name)")), "the watcher's echo is ours")

        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Paste Image")
        undo.undo()
        XCTAssertEqual(model.editor.text, note, "one undo removes the line")
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("Work/\(name)").path), "the file stays")
        undo.redo()
        XCTAssertEqual(model.editor.text, expected)
    }

    func testDroppingAJpegKeepsItsExtensionAndTooLargeOrTrashedIsRefused() async throws {
        let note = "# Trip\n\nOne.\n\nTwo."
        let (model, window, library) = try await makeModel(["trip.md": note, ".trash/old.md": "# Old\n"])
        defer { window.close() }
        try await until { model.snapshot.sheets.count == 1 && model.snapshot.trash.count == 1 }
        model.selectedSheet = "trip.md"
        try await until { model.editor.text == note }

        let jpeg = TestImage.data(width: 20, height: 10, type: .jpeg)
        let at = (note as NSString).range(of: "Two.").location
        XCTAssertTrue(model.editor.insertImages([IncomingImage(data: jpeg, ext: "jpg")], at: NSRange(location: at, length: 0), undoName: "Drop Image"))
        let name = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: library.path).first { $0.hasSuffix(".jpg") })
        XCTAssertEqual(model.editor.text, "# Trip\n\nOne.\n\n![](\(name))\n\nTwo.")
        XCTAssertEqual(model.editor.textView?.undoManager?.undoActionName, "Drop Image")

        // Over 20 MB: nothing written or inserted, a footer message.
        let before = model.editor.text
        XCTAssertTrue(model.editor.insertImages([IncomingImage(data: Data(count: NoteImages.maxBytes + 1), ext: "png")], undoName: "Paste Image"))
        XCTAssertEqual(model.editor.text, before)
        XCTAssertEqual(model.journalStatus, NoteImages.tooLargeMessage)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path).filter { $0.contains("-image-") }.count, 1)

        // A note in Trash is read-only: the paste is refused quietly.
        model.selectedSheet = ".trash/old.md"
        try await until { model.editor.text == "# Old\n" }
        XCTAssertFalse(model.editor.insertImages([IncomingImage(data: jpeg, ext: "jpg")], undoName: "Paste Image"))
        XCTAssertEqual(model.editor.text, "# Old\n")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent(".trash").path).contains { $0.contains("-image-") })
    }
}
