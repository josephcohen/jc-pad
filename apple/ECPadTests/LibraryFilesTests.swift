import XCTest

/// EC Pad's generated project Markdown is never a note, including when the phone opened the
/// actual library's parent. Synthetic temp library only.
final class LibraryFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-own-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ path: String, _ marker: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# \(marker)\n\nartifact-search-marker\n".utf8).write(to: url)
    }

    func testOwnProjectPathsAtAnyDepthIncludingConflictCopiesAndHistory() {
        let base = "Imported/Projects/Thinking/"
        for name in ["project.md", "project 2.md", "CLAUDE.md", "CLAUDE 2.md", "AI Doc.md", "AI Doc 2.md", "Synthesis.md", "Synthesis 2.md"] {
            XCTAssertTrue(LibraryFiles.isOwnProjectPath(base + name), name)
        }
        XCTAssertTrue(LibraryFiles.isOwnProjectPath(base + ".history/AI Doc-2026-10-17.md"))
        XCTAssertTrue(LibraryFiles.isOwnProjectPath("Projects/Thinking/.history/deeper/old.md"))
        XCTAssertFalse(LibraryFiles.isOwnProjectPath("Imported/CLAUDE.md"))
        XCTAssertFalse(LibraryFiles.isOwnProjectPath(base + "writer-note.md"))
        XCTAssertFalse(LibraryFiles.isOwnProjectPath("Imported/My Projects/Thinking/project.md"))
    }

    func testScanSearchAndAICorpusNeverSeeOwnFilesAtDepth() throws {
        let base = "Imported/Projects/Thinking/"
        for name in ["project.md", "project 2.md", "CLAUDE.md", "CLAUDE 2.md", "AI Doc.md", "AI Doc 2.md", "Synthesis.md", "Synthesis 2.md"] {
            try write(base + name, name)
        }
        try write(base + ".history/AI Doc-2026-10-17.md", "History")
        try write(base + ".history/AI Doc-2026-10-17 2.md", "History copy")
        try write(base + "writer-note.md", "Writer note")
        try write("Imported/CLAUDE.md", "Ordinary Claude file")

        let snapshot = try LibraryStore(root: root).scan()
        XCTAssertEqual(Set(snapshot.sheets.map(\.path)), [base + "writer-note.md", "Imported/CLAUDE.md"])
        XCTAssertTrue(snapshot.search("artifact-search-marker").allSatisfy {
            !LibraryFiles.isOwnProjectPath($0.sheet.path)
        })
        XCTAssertEqual(Set(AICorpus.chunks(from: snapshot.sheets).map(\.path)),
                       [base + "writer-note.md", "Imported/CLAUDE.md"])
    }
}
