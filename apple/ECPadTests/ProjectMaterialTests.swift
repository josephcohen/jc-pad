import XCTest

/// A project's list (`ProjectItems`): notes from any folder with their folder as the second line,
/// meetings dated by the meeting, links by host, files (listed or only on disk) by kind and size,
/// voice notes; Claude's notes as Drafts; each item's kind (default by type); trashed and missing
/// entries stay, muted. Pure.
final class ProjectMaterialTests: XCTestCase {
    func testDatedNotesAndMeetingsSortByTheirOwnDates() throws {
        let paths = ["Archive/2026-09-14-session.md", "Journal/2026-10-12.md"]
        let content = "# Session\n\n## Transcript\n\nMe: Synthetic greeting."
        let sheets = paths.map { path in
            SheetMeta(path: path, title: "Session", excerpt: MarkdownText.excerpt(content), mtime: Date(),
                      group: "Archive", content: content)
        }
        let projectPath = "Projects/Review/project.md"
        var text = ProjectFile.initial(name: "Review")
        for (index, path) in paths.enumerated() {
            text = ProjectFile.adding(title: "Session", target: path, section: index == 0 ? .meetings : .notes,
                                     to: text, path: projectPath)
        }
        let items = ProjectItems.items(Project(folder: "Projects/Review", text: text, files: []),
            library: .init(sheets: Dictionary(uniqueKeysWithValues: sheets.map { ($0.path, $0) }),
                           meetingDates: [paths[0]: Date()]))
        XCTAssertEqual(items.map(\.target), paths.reversed())
        let now = try XCTUnwrap(GranolaSync.date("2026-12-20T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        for item in items {
            let card = ProjectArtifact.text(item, sheet: sheets.first { $0.path == item.target }, now: now, calendar: calendar)
            XCTAssertEqual(card.preview, "")
            XCTAssertEqual(card.meta, item.target == paths[0] ? "Sep 14" : "Oct 12")
        }
    }

    private func sheet(_ path: String, _ content: String, age: TimeInterval) -> SheetMeta {
        SheetMeta(path: path, title: MarkdownText.titleFor(content, filename: (path as NSString).lastPathComponent), excerpt: "",
                  mtime: Date(timeIntervalSince1970: 1_792_000_000 - age), group: (path as NSString).deletingLastPathComponent, content: content)
    }

    func testOneListOfEverythingTheProjectHolds() {
        let path = "Projects/Deal/project.md"
        var text = ProjectFile.initial(name: "Deal")
        for (title, target, section) in [("Kickoff", "Work/Clients/kickoff.md", ProjectFile.Section.notes), ("Memo", "memo.md", .notes),
                                         ("Walk", "walk.md", .notes), ("Gone", ".trash/gone.md", .notes), ("Lost", "lost.md", .notes),
                                         ("Market sizing", "https://www.example.com/market", .links),
                                         ("Standup", "Granola/Team/standup.md", .meetings),
                                         ("report.pdf", "Projects/Deal/report.pdf", .files), ("old.pdf", "Projects/Deal/old.pdf", .files)] {
            text = ProjectFile.adding(title: title, target: target, section: section, to: text, path: path)
        }
        let files = [Project.File(path: "Projects/Deal/report.pdf", size: 1_200_000, modified: Date(timeIntervalSince1970: 1_791_999_000)),
                     Project.File(path: "Projects/Deal/photo.jpg", size: 2_000, modified: Date(timeIntervalSince1970: 1_790_000_000))]
        let project = Project(folder: "Projects/Deal", text: text, files: files)
        let kickoff = sheet("Work/Clients/kickoff.md", "# Kickoff\n\nFirst call.", age: 100)
        let memo = sheet("memo.md", "# Memo\n\nClaude's memo.", age: 10)
        let walk = sheet("walk.md", "# On the walk\n\nThe price is fine.", age: 50)
        let meeting = sheet("Granola/Team/standup.md", "# Standup\n\nNotes.", age: 2_000)
        let gone = sheet(".trash/gone.md", "# Gone for now\n", age: 3_000)
        let meetingDate = Date(timeIntervalSince1970: 1_791_500_000)
        let library = ProjectItems.Library(sheets: Dictionary(uniqueKeysWithValues: [kickoff, memo, walk, meeting].map { ($0.path, $0) }),
                                           trash: [gone.path: gone], claudeWritten: ["memo.md"], voiceNotes: ["walk.md"],
                                           meetingDates: ["Granola/Team/standup.md": meetingDate])
        let all = ProjectItems.items(project, library: library)
        let items = all
        XCTAssertEqual(items.first?.title, "Memo", "Claude's memo is an item of the kind Drafts")
        XCTAssertEqual(items.first?.kind, .drafts)
        let mine = Array(items.dropFirst())
        XCTAssertEqual(mine.map(\.title), ["On the walk", "Kickoff", "report.pdf", "Gone for now", "Standup", "photo.jpg",
                                           "Lost", "Market sizing", "old.pdf"],
                       "newest first; undated last in file order")
        XCTAssertEqual(mine.map(\.type), [.voice, .note, .file, .note, .meeting, .file, .note, .link, .file])
        XCTAssertEqual(mine.map(\.kind), [.thinking, .thinking, .research, .thinking, .conversations, .research, .thinking, .research, .research],
                       "the default kinds by type")
        XCTAssertEqual(mine[1].subtitle, "Work › Clients")
        XCTAssertEqual(mine[0].subtitle, "", "no folder: nothing said")
        XCTAssertTrue(mine[2].subtitle.hasPrefix("PDF · "), mine[2].subtitle)
        XCTAssertEqual(mine[4].date, meetingDate, "a meeting is dated by the meeting")
        XCTAssertEqual(mine[3].state, .inTrash)
        XCTAssertEqual(mine[3].subtitle, "In Trash")
        XCTAssertEqual(mine[5].target, "Projects/Deal/photo.jpg", "a file copied in by hand shows too")
        XCTAssertEqual(mine[6].state, .missing)
        XCTAssertEqual(mine[7].subtitle, "example.com")
        XCTAssertEqual(mine[8].state, .missing, "a listed file that is gone")
        XCTAssertTrue(mine[0].isNote && mine[4].isNote && !mine[2].isNote)
        XCTAssertEqual(ProjectItems.folderName(""), "")
    }
}
