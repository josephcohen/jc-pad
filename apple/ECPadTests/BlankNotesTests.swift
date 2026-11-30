import AppKit
import XCTest

/// Home and the sidebar's Recent leave out notes with nothing to show (2026-11-20: Eddie's Home
/// showed four empty cards, three of them projects' untouched My Docs). Synthetic metadata and a
/// temp library only.
@MainActor
final class BlankNotesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func sheet(_ path: String, _ content: String, available: Bool = true, minutesAgo: Double = 1) -> SheetMeta {
        SheetMeta(path: path, title: path, excerpt: MarkdownText.excerpt(content), mtime: now.addingTimeInterval(-minutesAgo * 60),
                  group: (path as NSString).deletingLastPathComponent, content: content, contentAvailable: available)
    }

    // MARK: The predicate

    func testBlankAndWhitespaceOnlyNotesAreBlank() {
        XCTAssertTrue(BlankNotes.isBlank(sheet("untitled.md", "")))
        XCTAssertTrue(BlankNotes.isBlank(sheet("untitled-3.md", "\n\n")), "the screenshot's 2-byte note")
        XCTAssertTrue(BlankNotes.isBlank(sheet("Work/spaces.md", " \t\n  \r\n ")))
    }

    func testAnUntouchedMyDocIsBlank() {
        let path = ProjectMasterDocs.generatedPath(ProjectFile.folder + "/Read Later")
        XCTAssertEqual(path, "Projects/Read Later/My Doc.md")
        XCTAssertTrue(ProjectMasterDocs.isInitialMyDoc(ProjectMasterDocs.initialMyDoc(name: "Read Later"), name: "Read Later"))
        XCTAssertTrue(BlankNotes.isBlank(sheet(path, ProjectMasterDocs.initialMyDoc(name: "Read Later"))))
        XCTAssertTrue(BlankNotes.isBlank(sheet(path, "# Read Later")), "no final newline")
        XCTAssertTrue(BlankNotes.isBlank(sheet(path, "# Read Later\n\n\n  \n")), "trailing blank lines")
        XCTAssertTrue(BlankNotes.isBlank(sheet(path, "\n# Read Later  \r\n\t\n")), "space around the heading")
        XCTAssertTrue(BlankNotes.isBlank(sheet(path, "# Renamed since\n")), "any one heading line")
        XCTAssertTrue(BlankNotes.isBlank(sheet("Library/Projects/Table/My Doc.md", "# Table\n")), "Projects below the opened root")
    }

    func testAMyDocWithWritingIsShown() {
        let path = "Projects/IM Marketing Ideas/My Doc.md"
        XCTAssertFalse(BlankNotes.isBlank(sheet(path, "# IM Marketing Ideas\n\nA line of writing.\n")))
        XCTAssertFalse(BlankNotes.isBlank(sheet(path, "# IM Marketing Ideas\n- one\n")))
        XCTAssertFalse(BlankNotes.isBlank(sheet(path, "# IM Marketing Ideas\n## Second heading\n")), "two headings are writing")
        XCTAssertFalse(BlankNotes.isBlank(sheet(path, "## IM Marketing Ideas\n")), "not the starting heading")
        XCTAssertFalse(BlankNotes.isBlank(sheet(path, "#marketing\n")), "a tag, not a heading")
        XCTAssertFalse(BlankNotes.isBlank(sheet(path, "Just words\n")))
    }

    func testAnOrdinaryHeadingOnlyNoteIsShown() {
        XCTAssertFalse(BlankNotes.isBlank(sheet("Work/table.md", "# Table\n")), "a title someone wrote")
        XCTAssertFalse(BlankNotes.isBlank(sheet("Projects/Table/notes.md", "# Table\n")), "a project's other note")
        XCTAssertFalse(BlankNotes.isBlank(sheet("Work/My Doc.md", "# Work\n")), "a My Doc outside a project")
        XCTAssertFalse(BlankNotes.isBlank(sheet("Projects/My Doc.md", "# Projects\n")), "not inside a project folder")
    }

    func testANoteStillDownloadingIsNeverBlank() {
        XCTAssertFalse(BlankNotes.isBlank(sheet("untitled.md", "", available: false)))
        XCTAssertFalse(BlankNotes.isBlank(sheet("Projects/Read Later/My Doc.md", "", available: false)))
    }

    // MARK: Home

    /// The screenshot: three untouched My Docs and a blank untitled note edited today, among real
    /// notes; only the real notes are cards, and the hidden ones take no slot under the cap.
    func testHomeLeavesOutTheScreenshotsEmptyCardsBeforeTheCap() {
        let empties = [
            sheet("Projects/IM Marketing Ideas/My Doc.md", "# IM Marketing Ideas\n", minutesAgo: 0.1),
            sheet("untitled-3.md", "\n\n", minutesAgo: 0.2),
            sheet("Projects/Read Later/My Doc.md", "# Read Later\n", minutesAgo: 0.3),
            sheet("Projects/Table/My Doc.md", "# Table\n", minutesAgo: 0.4),
        ]
        let real = (0..<25).map { sheet("Work/note-\($0).md", "# Note \($0)\n\nWords \($0).", minutesAgo: Double($0 + 1)) }
        let pending = sheet("Work/arriving.md", "", available: false, minutesAgo: 30)

        let recent = PhoneHomeRecents.make((empties + real + [pending]).shuffled(), claudeWritten: [], now: now)

        XCTAssertEqual(recent.count, PhoneHomeRecents.limit, "the cap counts only shown cards")
        XCTAssertEqual(recent.map(\.path), (0..<20).map { "Work/note-\($0).md" })
        XCTAssertEqual(PhoneHomeRecents.make(empties + [pending], claudeWritten: [], now: now).map(\.path), [pending.path],
                       "a note still downloading keeps its card")
    }

    // MARK: The sidebar's Recent

    func testSidebarRecentLeavesOutBlankNotesButKeepsABlankPin() {
        let sheets = [
            sheet("Projects/Read Later/My Doc.md", "# Read Later\n", minutesAgo: 1),
            sheet("untitled.md", "", minutesAgo: 2),
            sheet("pinned-blank.md", " \n", minutesAgo: 3),
            sheet("mine.md", "# Mine\n\nWords.", minutesAgo: 4),
            sheet("heading-only.md", "# Just a title", minutesAgo: 5),
        ]
        let sections = SidebarProjectNotes.make(sheets: sheets, pinnedPaths: ["pinned-blank.md"], claudeWritten: [], now: now)
        XCTAssertEqual(sections.pinned.map(\.path), ["pinned-blank.md"], "a pinned note always shows")
        XCTAssertEqual(sections.recent.map(\.path), ["mine.md", "heading-only.md"])
    }

    func testSidebarRecentCapCountsOnlyShownNotes() {
        let blanks = (0..<5).map { sheet("untitled-\($0).md", "", minutesAgo: Double($0) / 10) }
        let real = (0..<10).map { sheet("note-\($0).md", "Words", minutesAgo: Double($0 + 1)) }
        let sections = SidebarProjectNotes.make(sheets: blanks + real, pinnedPaths: [], claudeWritten: [], now: now)
        XCTAssertEqual(sections.recent.map(\.path), (0..<SidebarProjectNotes.recentLimit).map { "note-\($0).md" })
    }

    // MARK: Home's memo

    /// Home's cards are memoized on the notes' snapshot: a blank note that gains text is a new
    /// snapshot, so the next Home shows it.
    func testABlankNoteThatGainsTextJoinsHome() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-blank-notes-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try ProjectPageTests.writeProject(library, name: "Harbor")
        let files = [("a.md", "# Note a\n\nWords.\n", -20.0), ("untitled.md", "", -10.0),
                     ("Projects/Harbor/My Doc.md", ProjectMasterDocs.initialMyDoc(name: "Harbor"), -5.0)]
        for (path, text, minutes) in files {
            let url = library.appendingPathComponent(path)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(minutes * 60)], ofItemAtPath: url.path)
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.contains { $0.path == "Projects/Harbor/My Doc.md" } && model.snapshot.sheets.count >= 3 }

        XCTAssertEqual(model.homeCards().paths, ["a.md"], "the blank note and the untouched My Doc are not cards")
        XCTAssertEqual(model.homeRecentSheets.map(\.path), ["a.md"])
        let built = model.homeCardBuilds

        model.openFromDrawer("untitled.md")
        try await until { model.openSheet?.path == "untitled.md" }
        model.editor.replace(NSRange(location: 0, length: 0), with: "Words.", selecting: NSRange(location: 6, length: 0))
        model.flushSave()
        try await until { model.snapshot.sheets.contains { $0.content == "Words." } }
        let paths = model.homeCards().paths
        XCTAssertEqual(model.homeCardBuilds, built + 1, "the save rebuilt the cards")
        XCTAssertEqual(paths.count, 2, "\(paths)")
        XCTAssertTrue(paths.last == "a.md" && paths.first != "Projects/Harbor/My Doc.md", "\(paths)")
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }
}
