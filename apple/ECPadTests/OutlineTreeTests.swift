import XCTest

final class OutlineTreeTests: XCTestCase {
    /// Eddie's shape: a level-3 journal whose days hold peer topics, then a non-date heading.
    private let journal = "# Journal\n### 3.20.26\n### Dating Decision\n### Community Patterns\n### 3.16.26\n### Work\n### 3.9.26\n## Block\n### Inside block"

    private func entries(_ text: String) -> [NoteOutline.Entry] { NoteOutline.panelEntries(for: NoteOutline.headings(in: text)) }
    private func titles(_ rows: [OutlineTree.Row]) -> [String] { rows.map(\.entry.heading.title) }

    func testChildrenAndVisibleRows() {
        let all = entries(journal)
        XCTAssertEqual(OutlineTree.hasChildren(all), [true, false, false, true, false, false, true, false])
        let keys = OutlineTree.keys(for: all)
        XCTAssertEqual(titles(OutlineTree.rows(all, collapsed: [])), all.map(\.heading.title), "nothing collapsed shows every row")
        let rows = OutlineTree.rows(all, collapsed: [keys[0]])
        XCTAssertEqual(titles(rows), ["3.20.26", "3.16.26", "Work", "3.9.26", "Block", "Inside block"])
        XCTAssertTrue(rows[0].collapsed)
        // A collapsed key on a row without children does nothing.
        XCTAssertEqual(OutlineTree.rows(all, collapsed: [keys[1]]).count, all.count)
        XCTAssertFalse(OutlineTree.rows(all, collapsed: [keys[1]])[1].collapsed)
    }

    func testNestedCollapseHidesGrandchildrenAndStopsAtShallowerHeading() {
        let all = entries("# T\n## A\n### A1\n#### A1a\n### A2\n## B\n### B1")
        let keys = OutlineTree.keys(for: all)
        XCTAssertEqual(titles(OutlineTree.rows(all, collapsed: [keys[1]])), ["A", "A1", "A2", "B", "B1"])
        XCTAssertEqual(titles(OutlineTree.rows(all, collapsed: [keys[0], keys[1]])), ["A", "B", "B1"])
    }

    func testEverySectionStartsExpandedIncludingTheJournal() {
        let all = entries(journal)
        let keys = OutlineTree.keys(for: all)
        XCTAssertEqual(OutlineTree.collapsed(overrides: [:]), [])
        XCTAssertEqual(titles(OutlineTree.rows(all, collapsed: OutlineTree.collapsed(overrides: [:]))), all.map(\.heading.title))
        // The writer's choices fold rows; an expanded choice is not collapsed.
        XCTAssertEqual(OutlineTree.collapsed(overrides: [keys[0]: true, keys[3]: false]), [keys[0]])
    }

    func testKeysSurviveTypingAboveAndRepeatTitles() {
        let before = OutlineTree.keys(for: entries("# T\n## A\n### x\n## A\n### y"))
        let after = OutlineTree.keys(for: entries("# T\nNew words above.\n## A\n### x\n## A\n### y"))
        XCTAssertEqual(before, after)
        XCTAssertEqual(Set(before).count, before.count, "repeated titles get distinct keys")
    }

    func testSiblingsShareParentAndLevel() {
        let all = entries("# T\n## A\n### A1\n#### deep\n### A2\n#### deep2\n## B\n### B1\n## C")
        let keys = OutlineTree.keys(for: all)
        XCTAssertEqual(OutlineTree.siblings(of: keys[0], in: all), [keys[0], keys[5]], "A and B; C has no children")
        XCTAssertEqual(OutlineTree.siblings(of: keys[1], in: all), [keys[1], keys[3]], "A1 and A2, not B1")
        XCTAssertEqual(OutlineTree.siblings(of: "missing", in: all), [])
    }

    @MainActor
    func testModelKeepsCollapseStatePerNoteForTheSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-outline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# One\n## A\n### a\n## B\n### b".utf8).write(to: root.appendingPathComponent("one.md"))
        try Data("# Two\n## C\n### c".utf8).write(to: root.appendingPathComponent("two.md"))
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("ledger.json")),
                             connectionURL: { $0.appendingPathComponent("c.json") }, journalURL: { $0.appendingPathComponent("j.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < 2 { try? await Task.sleep(for: .milliseconds(50)) }
        model.selectedSheet = "one.md"
        for _ in 0..<50 where model.outline.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.outlineRows.count, 4)
        let a = model.outlineRows[0].key
        model.setOutline(a, collapsed: true, siblings: true)
        XCTAssertEqual(model.outlineRows.map(\.entry.heading.title), ["A", "B"], "Option-click folds every sibling")
        model.selectedSheet = "two.md"
        for _ in 0..<50 where model.outline.first?.title != "Two" { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.outlineRows.count, 2, "another note keeps its own state")
        model.selectedSheet = "one.md"
        for _ in 0..<50 where model.outline.first?.title != "One" { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.outlineRows.count, 2, "coming back keeps the choice")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("one.md"), encoding: .utf8), "# One\n## A\n### a\n## B\n### b", "never written to the file")
    }
}
