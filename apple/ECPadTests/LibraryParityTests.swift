import XCTest

/// Parity with the web app. Expected values were produced by running the web
/// app's `src/lib/text.ts` in Node, so both apps name and title files identically.
final class LibraryParityTests: XCTestCase {
    func testSlugifyMatchesWeb() {
        let cases: [(String, String)] = [
            ("Harbor Notes", "harbor-notes"),
            ("Crème brûlée: a recipe!", "creme-brulee-a-recipe"),
            ("  --Hello--World--  ", "hello-world"),
            ("日本語", "untitled"),
            ("A very long title that goes on and on and on beyond sixty characters for sure",
             "a-very-long-title-that-goes-on-and-on-and-on-beyond-sixty-ch"),
            ("untitled", "untitled"),
        ]
        for (input, expected) in cases { XCTAssertEqual(MarkdownText.slugify(input), expected, input) }
    }

    func testTitleExcerptStatsMatchWeb() {
        let cases: [(String, String?, String, Int, Int)] = [
            ("# Welcome\n\nBody **bold** here.\n\n> quote", "Welcome", "Body bold here. quote", 5, 39),
            ("No heading line\nsecond *line*", "No heading line", "second line", 5, 29),
            ("\n\n## Sub `code`  ##\ntext [link](http://x.y) end", "Sub code", "text link end", 8, 47),
            ("", nil, "", 0, 0),
            ("```\ncode\n```\nafter", nil, "code after", 2, 18),
        ]
        for (doc, title, excerpt, words, chars) in cases {
            XCTAssertEqual(MarkdownText.titleFromContent(doc), title, doc)
            XCTAssertEqual(MarkdownText.excerpt(doc), excerpt, doc)
            let s = MarkdownText.stats(doc)
            XCTAssertEqual(s.words, words, doc)
            XCTAssertEqual(s.chars, chars, doc)
        }
    }

    func testSheetLifecycleOnDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ur-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        try store.seedIfEmpty()
        XCTAssertEqual(try store.read("Welcome/Welcome.md").content, LibraryStore.welcome)

        // New sheet is untitled.md; first titled save renames it to the slug.
        let path = try store.createSheet(in: GroupID.inbox)
        XCTAssertEqual(path, "untitled.md")
        let saved = try store.writeSheet(path, content: "# Harbor Notes\n\nFog.")
        XCTAssertEqual(saved, "harbor-notes.md")
        XCTAssertEqual(try store.read(saved).content, "# Harbor Notes\n\nFog.")

        // A second untitled gets -2; a clash on the slug gets -2 too.
        XCTAssertEqual(try store.createSheet(in: GroupID.inbox), "untitled.md")
        XCTAssertEqual(try store.writeSheet("untitled.md", content: "# Harbor Notes"), "harbor-notes-2.md")

        // Rename rewrites the heading and the filename.
        let renamed = try store.renameSheet(saved, to: "Lighthouse")
        XCTAssertEqual(renamed, "lighthouse.md")
        XCTAssertTrue(try store.read(renamed).content.hasPrefix("# Lighthouse\n"))

        // Trash, restore to Inbox, empty.
        let trashed = try store.trashSheet(renamed)
        XCTAssertEqual(trashed, ".trash/lighthouse.md")
        var snap = try store.scan()
        XCTAssertEqual(snap.trash.map(\.path), [".trash/lighthouse.md"])
        XCTAssertFalse(snap.sheets.contains { $0.path.hasPrefix(".trash") })
        XCTAssertEqual(try store.restoreSheet(trashed), "lighthouse.md")

        // Groups, counts, hidden + non-md files ignored.
        let group = try store.createGroup(in: GroupID.inbox, name: "Drafts")
        try store.createSheet(in: group, content: "# One")
        try Data("x".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try Data("x".utf8).write(to: root.appendingPathComponent(".hidden.md"))
        snap = try store.scan()
        XCTAssertEqual(snap.root.sheetCount, 2) // harbor-notes-2.md, lighthouse.md
        XCTAssertEqual(snap.root.groups.map(\.name), ["Drafts", "Welcome"])
        XCTAssertEqual(snap.sheets(in: "Drafts").map(\.path), ["Drafts/one.md"])
        XCTAssertFalse(snap.sheets.contains { $0.path.contains("hidden") || $0.path.hasSuffix(".txt") })

        _ = try store.trashGroup(group)
        try store.emptyTrash()
        XCTAssertTrue(try store.scan().trash.isEmpty)

        // Path guard.
        XCTAssertThrowsError(try store.read("../outside.md"))
        XCTAssertThrowsError(try store.read("/etc/passwd.md"))
    }
}
