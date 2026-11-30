import AppKit
import XCTest

/// Image paragraphs outside the editor: word counts, Claude's passages and prompts, search and
/// the outline leave them out; a moved note's pictures still resolve beside it.
@MainActor
final class ImageElsewhereTests: XCTestCase {
    static let note = "# Harbor\n\nThe boats came in.\n\n![](harbor-image-20261016-090507.png)\n\nThen it rained.\n"

    private func sheet(_ path: String, _ content: String) -> SheetMeta {
        SheetMeta(path: path, title: MarkdownText.titleFor(content, filename: path), excerpt: MarkdownText.excerpt(content),
                  mtime: Date(timeIntervalSince1970: 1_800_000_000), group: "", content: content)
    }

    func testWordCountsSkipImageLines() {
        XCTAssertEqual(MarkdownText.stats(Self.note).words, 8, "Harbor, The boats came in, Then it rained")
        XCTAssertEqual(MarkdownText.stats(Self.note.replacingOccurrences(of: "![](harbor-image-20261016-090507.png)", with: "")).words, 8)
        XCTAssertEqual(MarkdownText.stats("See ![a cat](cat.png) here").words, 6, "an inline image is not an image paragraph (counted as before)")
        XCTAssertEqual(MarkdownText.excerpt(Self.note), "The boats came in. Then it rained.")
    }

    func testClaudeNeverReadsTheImageSyntax() throws {
        let chunks = AICorpus.chunks(from: [sheet("harbor.md", Self.note)], maxCharacters: 6000)
        XCTAssertFalse(chunks.isEmpty)
        for chunk in chunks {
            XCTAssertFalse(chunk.text.contains("!["), chunk.text)
            XCTAssertEqual((Self.note as NSString).substring(with: NSRange(location: chunk.location, length: chunk.text.utf16.count)), chunk.text,
                           "passages stay verbatim at their location")
        }
        XCTAssertTrue(chunks.contains { $0.text.contains("The boats came in.") })
        XCTAssertTrue(chunks.contains { $0.text.contains("Then it rained.") })
        XCTAssertEqual(NoteImages.promptText(Self.note), "# Harbor\n\nThe boats came in.\n\n[image]\n\nThen it rained.\n")
    }

    func testSearchAndOutlineIgnoreImageLines() {
        var snapshot = LibrarySnapshot.empty
        snapshot.sheets = [sheet("harbor.md", Self.note), sheet("other.md", "# Other\n\nA png format note.\n")]
        XCTAssertEqual(snapshot.search("png").map(\.sheet.path), ["other.md"], "the file name in the syntax is not text")
        XCTAssertEqual(snapshot.search("image-2026").map(\.sheet.path), [])
        XCTAssertEqual(snapshot.search("rained").map(\.sheet.path), ["harbor.md"])
        XCTAssertEqual(NoteOutline.headings(in: Self.note).map(\.title), ["Harbor"])
    }

    func testAMovedNotesPictureStillResolvesBesideIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-image-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Trips"), withIntermediateDirectories: true)
        let store = LibraryStore(root: root)
        let path = try store.createSheet(in: "", content: "# Harbor")
        let image = try store.writeImage(IncomingImage(data: TestImage.data(width: 10, height: 10), ext: "png"), besideNote: path)
        _ = try store.writeSheet(path, content: "# Harbor\n\n\(NoteImages.markdown(forFile: image.lastPathComponent))\n")
        let moved = try store.moveSheet(path, to: "Trips")
        let folder = try XCTUnwrap(store.fileURL(moved)).deletingLastPathComponent()
        let line = try XCTUnwrap(NoteImages.lines(in: try store.read(moved).content).first?.line)
        let url = try XCTUnwrap(EditorImages.resolve(line.source, folder: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the link resolves in the note's new folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
    }
}
