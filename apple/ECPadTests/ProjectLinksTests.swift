import XCTest

/// Links in notes to notes elsewhere, Granola meetings and web pages (the migration reads a container note's with them).
final class ProjectLinksTests: XCTestCase {
    private let library: Set<String> = ["Deal/deal.md", "Deal/kickoff.md", "elsewhere.md", "Work/plan v2.md",
                                        "Granola/Team/2026-10-01-standup.md", "Work/[Draft] idea.md"]

    func testLinksFindNotesMeetingsAndPagesOutsideTheFolder() {
        let deal = """
        # Deal

        ## Material
        - [Elsewhere](../elsewhere.md)
        - [Standup](../Granola/Team/2026-10-01-standup.md)
        - [](https://example.com/report)
        - [Kickoff](kickoff.md)
        """
        let kickoff = """
        # Kickoff

        Again [the same note](../elsewhere.md), a [plan](<../Work/plan v2.md>), [gone](../missing.md),
        [the report again](https://example.com/report), [\\[Draft\\] idea](<../Work/[Draft] idea.md>) and [a site](http://example.org/a/b/).
        """
        let links = ProjectLinks.links(in: [(path: "Deal/deal.md", text: deal), (path: "Deal/kickoff.md", text: kickoff)],
                                       folder: "Deal", library: library)
        XCTAssertEqual(links.map(\.destination), ["elsewhere.md", "Granola/Team/2026-10-01-standup.md", "https://example.com/report",
                                                  "Work/plan v2.md", "Work/[Draft] idea.md", "http://example.org/a/b/"],
                       "relative paths resolved, notes inside the folder skipped, each destination once")
        XCTAssertEqual(links.map(\.kind), [.note, .meeting, .web, .note, .note, .web])
        XCTAssertEqual(links.map(\.title), ["Elsewhere", "Standup", "example.com/report", "plan", "[Draft] idea", "a site"],
                       "an empty label falls back to the page's host and path; escaped brackets read back")
        XCTAssertEqual(links[0].sourcePath, "Deal/deal.md")
        XCTAssertEqual(links[0].line, 3)
        XCTAssertEqual(links[3].sourcePath, "Deal/kickoff.md")
        XCTAssertEqual(Set(links.map(\.id)).count, links.count)
    }

    func testWebURLAndTitle() {
        XCTAssertEqual(ProjectLinks.webURL("  https://example.com/a?b=1 \n"), "https://example.com/a?b=1")
        XCTAssertEqual(ProjectLinks.webURL("http://example.com"), "http://example.com")
        for bad in ["example.com", "ftp://example.com/x", "javascript:alert(1)", "mailto:a@b.c", "file:///etc/hosts", "https://", ""] {
            XCTAssertNil(ProjectLinks.webURL(bad), bad)
        }
        XCTAssertEqual(ProjectLinks.webTitle("https://example.com/"), "example.com")
        XCTAssertEqual(ProjectLinks.webTitle("https://example.com/a/b/"), "example.com/a/b")
        XCTAssertEqual(ProjectLinks.webTitle("not a url"), "not a url")
    }
}
