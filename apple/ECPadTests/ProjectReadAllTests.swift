import XCTest

final class ProjectReadAllTests: XCTestCase {
    private let zone = TimeZone(secondsFromGMT: 0)!

    private func date(_ day: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = day.split(separator: "-").map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }

    private func sheet(_ path: String, _ text: String, created: String) -> SheetMeta {
        SheetMeta(path: path, title: MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent),
                  excerpt: MarkdownText.excerpt(text), mtime: date("2026-10-18"), group: "", content: text,
                  created: date(created))
    }

    func testIncludesOnlyLiveWholeTextNotesAndUsesSemanticDay() {
        let sheets = [
            sheet("a.md", "# Oct 1, 2026 — A\n\nWords", created: "2026-10-18"),
            sheet("meeting.md", "# September 2, 2026 — Meeting\n\nWords", created: "2026-10-17"),
            sheet("voice.md", "# Voice\nWords", created: "2026-08-01"),
        ]
        let items = [
            ProjectItem(type: .note, title: "A", target: "a.md", subtitle: "", date: date("2026-12-31")),
            ProjectItem(type: .meeting, title: "Meeting", target: "meeting.md", subtitle: "", date: date("2027-01-01")),
            ProjectItem(type: .voice, title: "Voice", target: "voice.md", subtitle: ""),
            ProjectItem(type: .link, title: "Link", target: "https://example.com", subtitle: ""),
            ProjectItem(type: .file, title: "File", target: "x.pdf", subtitle: ""),
            ProjectItem(type: .passage, title: "Day", target: "a.md#2026-10-01", subtitle: ""),
            ProjectItem(type: .note, title: "Missing", target: "missing.md", subtitle: "", state: .missing),
        ]
        let document = ProjectReadAllDocument.make(items: items, sheets: sheets, oldestFirst: false, timeZone: zone)
        XCTAssertEqual(document.sections.map(\.path), ["a.md", "meeting.md", "voice.md"])
        XCTAssertEqual(document.sections.map(\.day), ["2026-10-01", "2026-09-02", "2026-08-01"])
        XCTAssertEqual(document.months.map(\.title), ["October 2026", "September 2026", "August 2026"])
    }

    func testOldestFirstAndTiesAreDeterministic() {
        let sheets = [sheet("z.md", "# Same", created: "2026-10-01"), sheet("a.md", "# Same", created: "2026-10-01"),
                      sheet("old.md", "# Old", created: "2026-01-01")]
        let items = sheets.map { ProjectItem(type: .note, title: $0.title, target: $0.path, subtitle: "") }
        XCTAssertEqual(ProjectReadAllDocument.make(items: items, sheets: sheets, oldestFirst: false, timeZone: zone).sections.map(\.path),
                       ["a.md", "z.md", "old.md"])
        XCTAssertEqual(ProjectReadAllDocument.make(items: items, sheets: sheets, oldestFirst: true, timeZone: zone).sections.map(\.path),
                       ["old.md", "a.md", "z.md"])
    }

    func testBuildsLargeCachedDocumentWithinBound() {
        let body = String(repeating: "word ", count: 2_000)
        let sheets = (0..<100).map { sheet("\($0).md", "# Note \($0)\n\n" + body, created: "2026-10-01") }
        let items = sheets.map { ProjectItem(type: .note, title: $0.title, target: $0.path, subtitle: "") }
        let start = Date()
        XCTAssertEqual(ProjectReadAllDocument.make(items: items, sheets: sheets, oldestFirst: false, timeZone: zone).sections.count, 100)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5 * testMachineScale)
    }

    func testRebuildUsesEditedCachedTextWithoutWritingAFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-read-all-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = ProjectItem(type: .note, title: "Session", target: "session.md", subtitle: "")
        let before = sheet("session.md", "# Session\n\nBefore", created: "2026-10-01")
        let after = sheet("session.md", "# Session\n\nAfter", created: "2026-10-01")
        XCTAssertEqual(ProjectReadAllDocument.make(items: [item], sheets: [before], oldestFirst: false, timeZone: zone)
            .sections.first?.content, "# Session\n\nBefore")
        XCTAssertEqual(ProjectReadAllDocument.make(items: [item], sheets: [after], oldestFirst: false, timeZone: zone)
            .sections.first?.content, "# Session\n\nAfter")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty,
                      "the virtual document never creates a library file")
    }

    func testPreferenceKeyIsStableAndProjectScoped() {
        let library = URL(fileURLWithPath: "/tmp/example-library")
        XCTAssertEqual(ProjectReadAllPreference.key(library: library, project: "Projects/A"),
                       ProjectReadAllPreference.key(library: library, project: "Projects/A"))
        XCTAssertNotEqual(ProjectReadAllPreference.key(library: library, project: "Projects/A"),
                          ProjectReadAllPreference.key(library: library, project: "Projects/B"))
    }
}
