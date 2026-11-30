import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Pictures in the editor: an image paragraph hides its syntax, reserves the drawn height and is
/// drawn by the layout manager; the caret, arrows, deletes, clicks and VoiceOver treat it as one
/// thing. Temp folders only; offscreen windows; Quick Look is captured, never shown.
@MainActor
final class EditorImageTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ec-editor-images-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func picture(_ name: String, width: Int, height: Int) throws {
        try TestImage.data(width: width, height: height).write(to: dir.appendingPathComponent(name))
    }

    /// Storage → non-contiguous MarkdownLayoutManager (as every UITextView) → a 400 pt container.
    private func makeStack(_ text: String, width: CGFloat = 400) -> (MarkdownTextStorage, MarkdownLayoutManager, NSTextContainer) {
        let storage = MarkdownTextStorage()
        storage.images.folder = dir
        storage.images.columnWidth = width
        let lm = MarkdownLayoutManager(theme: .standard)
        lm.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)
        storage.load(text)
        lm.ensureLayout(for: container)
        return (storage, lm, container)
    }

    private func block(_ storage: MarkdownTextStorage, _ range: NSRange) -> ImageBlock? {
        storage.attribute(.mdImage, at: range.location, effectiveRange: nil) as? ImageBlock
    }

    func testImageParagraphsHideTheirSyntaxAndReserveTheScaledHeight() throws {
        try picture("wide.png", width: 1600, height: 400)
        try picture("small.png", width: 100, height: 50)
        try picture("tall.png", width: 300, height: 2000)
        let text = "# Pictures\n\n![](wide.png)\n\n![A small one](small.png)\n\n![](<tall.png>)\n\n![](gone.png)\n\nafter"
        let (storage, lm, _) = makeStack(text)
        let ranges = storage.imageRanges()
        XCTAssertEqual(ranges.count, 4)
        let spacing = Theme.standard.editorImageSpacing
        let expected: [(ImageBlock.Kind, CGSize)] = [
            (.image, CGSize(width: 400, height: 100)),   // wide: fits the column
            (.image, CGSize(width: 100, height: 50)),    // small: never upscaled
            (.image, CGSize(width: 63, height: 420)),    // tall: capped at 420 pt
            (.missing, CGSize(width: 400, height: Theme.standard.editorImagePlaceholderHeight)),
        ]
        for (range, (kind, size)) in zip(ranges, expected) {
            let b = try XCTUnwrap(block(storage, range))
            XCTAssertEqual(b.kind, kind, b.source)
            XCTAssertEqual(b.size, size, b.source)
            let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            XCTAssertEqual(line.height, size.height + 2 * spacing, accuracy: 0.01, "the line reserves the picture: \(b.source)")
            XCTAssertEqual(lm.imageRect(for: range, block: b), CGRect(x: 0, y: line.minY + spacing, width: size.width, height: size.height))
            // All of `![alt](path)` is hidden, as one run.
            let runs = HiddenMarkup.runs(in: storage, string: storage.nsString, near: range)
            XCTAssertTrue(runs.contains(HiddenRun(range.location, range.length, .image)), b.source)
            XCTAssertEqual(storage.attribute(.foregroundColor, at: range.location + 2, effectiveRange: nil) as? NSColor, .clear)
        }
        XCTAssertEqual(try XCTUnwrap(block(storage, ranges[3])).placeholderText, "Image not found · gone.png")
        XCTAssertEqual(try XCTUnwrap(block(storage, ranges[1])).spokenLabel, "Image, A small one")
        XCTAssertEqual(EditorAccessibility.spoken(storage, range: NSRange(location: 0, length: storage.length)),
                       "Pictures\n\nImage, wide.png\n\nImage, A small one\n\nImage, tall.png\n\nImage, gone.png\n\nafter")
        // Not an image paragraph: an image with text around it stays inline markup.
        let (inline, _, _) = makeStack("See ![](wide.png) here")
        XCTAssertTrue(inline.imageRanges().isEmpty)
        XCTAssertEqual(lm.numberOfGlyphs, storage.length)
    }

    func testANarrowerColumnRestylesOnlyThePictures() throws {
        try picture("wide.png", width: 1600, height: 400)
        let (storage, lm, container) = makeStack("Intro\n\n![](wide.png)\n\nafter")
        let range = try XCTUnwrap(storage.imageRanges().first)
        container.size = CGSize(width: 200, height: container.size.height)
        storage.images.columnWidth = 200
        XCTAssertTrue(storage.restyleImages())
        lm.ensureLayout(for: container)
        XCTAssertEqual(block(storage, range)?.size, CGSize(width: 200, height: 50))
        let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
        XCTAssertEqual(line.height, 50 + 2 * Theme.standard.editorImageSpacing, accuracy: 0.01)
        XCTAssertFalse(MarkdownTextStorage().restyleImages(), "no pictures, nothing restyled")
    }

    func testCaretArrowsAndDeletesTreatThePictureAsOneThing() throws {
        let text = "a\n\n![](x.png)\n\nb"
        let (storage, _, _) = makeStack(text)
        let ns = storage.nsString
        let image = try XCTUnwrap(storage.imageRanges().first)
        XCTAssertEqual(image, NSRange(location: 3, length: 10))
        let runs = HiddenMarkup.runs(in: storage, string: ns, near: NSRange(location: 0, length: ns.length))
        func caret(_ p: Int) -> NSRange { NSRange(location: p, length: 0) }
        // The caret rests before or after it, never inside.
        XCTAssertEqual(HiddenMarkup.snap(caret(5), from: caret(3), runs), caret(13))
        XCTAssertEqual(HiddenMarkup.snap(caret(5), from: caret(13), runs), caret(3))
        XCTAssertEqual(HiddenMarkup.snap(caret(3), from: caret(2), runs), caret(3), "before the picture is a place")
        // One arrow step crosses it.
        XCTAssertEqual(HiddenMarkup.step(from: 3, forward: true, in: ns, runs), 13)
        XCTAssertEqual(HiddenMarkup.step(from: 13, forward: false, in: ns, runs), 3)
        XCTAssertEqual(HiddenMarkup.step(from: 2, forward: true, in: ns, runs), 3)
        // Backspace after it / Delete before it take it whole; selected, it goes with its line.
        XCTAssertEqual(HiddenMarkup.deleteBackward(at: 13, in: ns, runs), HiddenMarkup.Edit(delete: image, caret: 3))
        XCTAssertEqual(HiddenMarkup.deleteForward(at: 3, in: ns, runs), HiddenMarkup.Edit(delete: image, caret: 3))
        let line = HiddenMarkup.deleteSelection(image, in: ns, runs)
        XCTAssertEqual(ns.replacingCharacters(in: line, with: ""), "a\n\nb")
        XCTAssertFalse(HiddenMarkup.isHidden(image, runs), "selecting it is a visible change")
        XCTAssertEqual(("![](x.png)\n\nb" as NSString).replacingCharacters(in: HiddenMarkup.imageLine(NSRange(location: 0, length: 10), in: "![](x.png)\n\nb"), with: ""), "b")
        XCTAssertEqual(("a\n\n![](x.png)" as NSString).replacingCharacters(in: HiddenMarkup.imageLine(NSRange(location: 3, length: 10), in: "a\n\n![](x.png)"), with: ""), "a")
    }

    /// Typing right after (or before) a picture starts a new paragraph instead of joining its line.
    func testTypingBesideAPictureStartsItsOwnParagraph() {
        let image = NSRange(location: 3, length: 10)   // "a\n\n![](x.png)\n\nb"
        let after = NoteImages.typingBeside(images: [image], caret: NSRange(location: 13, length: 0), typed: "H")
        XCTAssertEqual(after?.replacement, "\n\nH")
        XCTAssertEqual(after?.caret, 16)
        let before = NoteImages.typingBeside(images: [image], caret: NSRange(location: 3, length: 0), typed: "Hi")
        XCTAssertEqual(before?.replacement, "Hi\n\n")
        XCTAssertEqual(before?.caret, 5)
        XCTAssertNil(NoteImages.typingBeside(images: [image], caret: NSRange(location: 13, length: 0), typed: "\n"), "Return is native")
        XCTAssertNil(NoteImages.typingBeside(images: [image], caret: NSRange(location: 1, length: 0), typed: "x"), "elsewhere is native")
        XCTAssertNil(NoteImages.typingBeside(images: [image], caret: image, typed: "x"), "the picture selected: typing replaces it")
    }

    /// The real editor: a click selects the picture, Delete removes its line (one undo step), a
    /// double-click opens Quick Look; the caret beside it is as tall as the picture.
    func testClickSelectsDoubleClickOpensAndDeleteRemovesTheLine() throws {
        try picture("shot.png", width: 800, height: 400)
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        controller.imageFolder = dir
        let text = "Intro\n\n![](shot.png)\n\nafter"
        controller.load(text, editable: true)
        let tv = try XCTUnwrap(controller.textView as? EditorTextView)
        let lm = try XCTUnwrap(controller.markdownLayout)
        lm.ensureLayout(for: try XCTUnwrap(tv.textContainer))
        let range = try XCTUnwrap(controller.storage.imageRanges().first)
        let b = try XCTUnwrap(block(controller.storage, range))
        XCTAssertEqual(b.size, CGSize(width: 520, height: 260), "the default column")
        let rect = try XCTUnwrap(lm.imageRect(for: range, block: b))

        var opened: [URL] = []
        controller.onQuickLook = { opened.append($0) }
        XCTAssertFalse(controller.clickImage(atContainerPoint: CGPoint(x: rect.maxX + 20, y: rect.midY), open: false), "beside it is not on it")
        XCTAssertTrue(controller.clickImage(atContainerPoint: CGPoint(x: rect.midX, y: rect.midY), open: false))
        XCTAssertEqual(controller.selection, range)
        XCTAssertEqual(lm.selectedRange, range, "the picture draws selected")
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(controller.clickImage(atContainerPoint: CGPoint(x: rect.midX, y: rect.midY), open: true))
        XCTAssertEqual(opened.map(\.lastPathComponent), ["shot.png"])

        XCTAssertTrue(controller.deleteAroundHidden(forward: false))
        XCTAssertEqual(controller.text, "Intro\n\nafter")
        tv.undoManager?.undo()
        XCTAssertEqual(controller.text, text)

        // Typing right after the picture lands on its own paragraph; the picture stays a picture.
        controller.selection = NSRange(location: NSMaxRange(range), length: 0)
        XCTAssertTrue(controller.typeBesideImage(controller.selection, "N"))
        XCTAssertEqual(controller.text, "Intro\n\n![](shot.png)\n\nN\n\nafter")
        XCTAssertEqual(controller.storage.imageRanges().count, 1)
        tv.undoManager?.undo()
        XCTAssertEqual(controller.text, text)

        // The caret right after the picture stands beside it, as tall as it.
        controller.selection = NSRange(location: NSMaxRange(range), length: 0)
        let caret = tv.caretRect(near: NSRect(x: 0, y: 0, width: 1, height: 10))
        XCTAssertEqual(caret.minX, rect.maxX + Theme.standard.editorImageCaretGap + tv.textContainerOrigin.x, accuracy: 0.5)
        XCTAssertEqual(caret.height, rect.height, accuracy: 0.5)
        // A wider window does not upscale it; a narrow one shrinks it.
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 700)
        scroll.layoutSubtreeIfNeeded()
        let column = try XCTUnwrap(tv.textContainer).size.width
        XCTAssertLessThan(column, 520)
        XCTAssertEqual(try XCTUnwrap(block(controller.storage, range)).size.width, column.rounded(), "scaled to the narrower column")
        scroll.frame = NSRect(x: 0, y: 0, width: 1400, height: 700)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(block(controller.storage, range)?.size, CGSize(width: 520, height: 260), "back to the measure, never past it")
    }

    func testRemotePicturesShowTheirHostUntilLoaded() throws {
        EditorImages.resetRemote()
        defer { EditorImages.resetRemote() }
        var pending: [(URL, (Data?) -> Void)] = []
        let storage = MarkdownTextStorage()
        storage.images.fetch = { url, done in pending.append((url, done)) }
        var restyles = 0
        storage.images.onLoaded = { if $0 { restyles += 1; storage.restyleImages() } }
        storage.load("![](https://images.example.com/p/harbor.png)\n")
        let range = try XCTUnwrap(storage.imageRanges().first)
        XCTAssertEqual(block(storage, range)?.kind, .remote)
        XCTAssertEqual(block(storage, range)?.placeholderText, "images.example.com")
        XCTAssertEqual(pending.map(\.0.host), ["images.example.com"], "fetched once")
        storage.restyleImages()
        XCTAssertEqual(pending.count, 1, "never twice")
        pending[0].1(TestImage.data(width: 200, height: 100))
        let deadline = Date().addingTimeInterval(2)
        while restyles == 0, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(block(storage, range)?.kind, .image)
        XCTAssertEqual(block(storage, range)?.size, CGSize(width: 200, height: 100))
    }

    func testResolvingDestinations() {
        let folder = URL(fileURLWithPath: "/tmp/lib/Work")
        XCTAssertEqual(EditorImages.resolve("my%20pic.png", folder: folder)?.path, "/tmp/lib/Work/my pic.png")
        XCTAssertEqual(EditorImages.resolve("my pic.png", folder: folder)?.path, "/tmp/lib/Work/my pic.png")
        XCTAssertEqual(EditorImages.resolve("../a.png", folder: folder)?.path, "/tmp/lib/a.png")
        XCTAssertEqual(EditorImages.resolve("file:///tmp/x.png", folder: folder)?.path, "/tmp/x.png")
        XCTAssertEqual(EditorImages.resolve("https://e.com/x.png", folder: folder)?.host, "e.com")
        XCTAssertNil(EditorImages.resolve("data:image/png;base64,AAAA", folder: folder))
        XCTAssertNil(EditorImages.resolve("a.png", folder: nil))
        XCTAssertEqual(EditorImages.fit(CGSize(width: 1000, height: 500), width: 500, maxHeight: 420), CGSize(width: 500, height: 250))
    }

    // MARK: Snapshots

    static let sample = """
    # Harbor Notes

    A paragraph before the picture, long enough to wrap onto a second line so the measure \
    and the space above the image can be checked.

    ![The harbor at dusk](harbor-image-20261016-090507.png)

    The paragraph after the picture sits one blank line below it, and nothing overlaps.
    """

    func testSnapshotsWithAPicture() throws {
        try TestImage.data(width: 1600, height: 900).write(to: dir.appendingPathComponent("harbor-image-20261016-090507.png"))
        for dark in [false, true] {
            let data = try XCTUnwrap(EditorSnapshotTests.render(Self.sample, dark: dark, size: NSSize(width: 900, height: 900),
                                                                 imageFolder: dir))
            let url = try EditorSnapshotTests.write(data, name: dark ? "editor-image-dark" : "editor-image-light")
            print("snapshot: \(url.path)")
        }
        // Clicked: the whole picture selected, tinted with the selection color.
        let selected = try XCTUnwrap(EditorSnapshotTests.render(Self.sample, dark: false, size: NSSize(width: 900, height: 900),
                                                                     imageFolder: dir) { c in
            if let range = c.storage.imageRanges().first { c.selection = range }
        })
        print("snapshot: \(try EditorSnapshotTests.write(selected, name: "editor-image-selected-light").path)")
        let missing = Self.sample.replacingOccurrences(of: "harbor-image-20261016-090507.png", with: "harbor-image-gone.png")
        let data = try XCTUnwrap(EditorSnapshotTests.render(missing, dark: false, size: NSSize(width: 900, height: 700),
                                                             imageFolder: dir))
        print("snapshot: \(try EditorSnapshotTests.write(data, name: "editor-image-missing-light").path)")
    }
}
