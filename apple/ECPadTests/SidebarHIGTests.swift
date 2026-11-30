import SwiftUI
import XCTest

/// The sidebar's HIG rules (2026-11-20), pure: which row is highlighted in every state, the fold
/// model and its persistence, counts (none at zero) and empty groups (no header).
@MainActor
final class SidebarHIGTests: XCTestCase {
    private func row(_ selection: AppModel.SidebarSelection, scope: NoteScope = .all, open: String? = nil,
                     projects: [String] = ["Projects/Harbor", "Projects/Garden"],
                     pinned: [String] = ["pinned.md", "both.md"], recent: [String] = ["recent.md", "both.md"]) -> SidebarRow {
        SidebarHighlight.row(selection: selection, scope: scope, openNotePath: open, projects: projects, pinned: pinned, recent: recent)
    }

    // MARK: Exactly one highlighted row

    func testHomeInsightsAndHighlightsAreTheirOwnRows() {
        XCTAssertEqual(row(.home), .home)
        XCTAssertEqual(row(.insights), .insights)
        XCTAssertEqual(row(.highlights), .highlights)
    }

    func testAllNotesIsHighlightedForAllAndEveryFilterOfIt() {
        XCTAssertEqual(row(.showAll), .allNotes)
        XCTAssertEqual(row(.scope(.all)), .allNotes)
        XCTAssertEqual(row(.scope(.folder("Work"))), .allNotes, "a folder filter keeps All Notes")
        XCTAssertEqual(row(.scope(.folder("Work/Clients"))), .allNotes)
    }

    func testAProjectHighlightsItsRowAndAMissingOneFallsBackToAllNotes() {
        XCTAssertEqual(row(.scope(.project("Projects/Harbor"))), .project("Projects/Harbor"))
        XCTAssertEqual(row(.scope(.project("Projects/Gone"))), .allNotes)
    }

    func testANoteHighlightsItsPinnedRowElseItsRecentRow() {
        XCTAssertEqual(row(.note("pinned.md")), .pinned("pinned.md"))
        XCTAssertEqual(row(.note("recent.md")), .recent("recent.md"))
        XCTAssertEqual(row(.note("elsewhere.md")), .allNotes, "a note in neither group")
    }

    /// The rule: a note in both groups is highlighted once, in Pinned (the upper group).
    func testANoteInBothPinnedAndRecentIsHighlightedOnceInPinned() {
        XCTAssertEqual(row(.note("both.md")), .pinned("both.md"))
        let rows: [SidebarRow] = [.pinned("both.md"), .recent("both.md")]
        XCTAssertEqual(rows.filter { $0 == row(.note("both.md")) }.count, 1)
    }

    func testTheJournalHighlightsItsNoteOrTheListsScope() {
        XCTAssertEqual(row(.journal, open: "recent.md"), .recent("recent.md"))
        XCTAssertEqual(row(.journal, scope: .project("Projects/Garden"), open: "journal/2026-11-20.md"), .project("Projects/Garden"))
        XCTAssertEqual(row(.journal, scope: .all, open: nil), .allNotes)
    }

    /// Only the rule's branch reads the lists (a view depends on what it reads).
    func testTheRuleReadsTheListsOnlyWhenItNeedsThem() {
        var reads = 0
        func count(_ list: [String]) -> [String] { reads += 1; return list }
        _ = SidebarHighlight.row(selection: .home, scope: .all, openNotePath: nil,
                                 projects: count([]), pinned: count([]), recent: count([]))
        _ = SidebarHighlight.row(selection: .scope(.folder("Work")), scope: .all, openNotePath: nil,
                                 projects: count([]), pinned: count([]), recent: count([]))
        XCTAssertEqual(reads, 0)
    }

    func testTheHighlightsRowShowsWhileItIsTheOpenPage() {
        XCTAssertFalse(SidebarView.showsHighlightsRow(count: 0))
        XCTAssertTrue(SidebarView.showsHighlightsRow(count: 0, selected: true))
        XCTAssertTrue(SidebarView.showsHighlightsRow(count: 3))
    }

    // MARK: Folding

    func testAFoldedGroupShowsOnlyItsHighlightedRow() {
        let rows = ["a", "b", "c"]
        XCTAssertEqual(SidebarGroup.visible(rows, collapsed: false) { $0 == "b" }, rows)
        XCTAssertEqual(SidebarGroup.visible(rows, collapsed: true) { $0 == "b" }, ["b"])
        XCTAssertEqual(SidebarGroup.visible(rows, collapsed: true) { _ in false }, [])
    }

    func testFoldsAreRememberedPerGroupAcrossLaunches() throws {
        let suite = "ec-sidebar-folds-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folds = SidebarFolds(defaults: defaults)
        XCTAssertTrue(SidebarGroup.allCases.allSatisfy { !folds.isCollapsed($0) }, "open by default")
        folds.toggle(.pinned)
        XCTAssertTrue(folds.isCollapsed(.pinned))
        XCTAssertFalse(folds.isCollapsed(.projects))
        XCTAssertEqual(SidebarFolds.key(.pinned), "ecpad.sidebar.collapsed.pinned")
        XCTAssertTrue(defaults.bool(forKey: "ecpad.sidebar.collapsed.pinned"))
        let relaunched = SidebarFolds(defaults: defaults)
        XCTAssertTrue(relaunched.isCollapsed(.pinned))
        XCTAssertFalse(relaunched.isCollapsed(.recent))
        relaunched.setCollapsed(.pinned, false)
        XCTAssertNil(defaults.object(forKey: SidebarFolds.key(.pinned)), "open is the default, nothing stored")
        XCTAssertFalse(SidebarFolds(defaults: defaults).isCollapsed(.pinned))
    }

    func testTheHeaderSaysItsState() {
        XCTAssertEqual(SidebarGroup.accessibilityValue(collapsed: true), "Collapsed")
        XCTAssertEqual(SidebarGroup.accessibilityValue(collapsed: false), "Expanded")
        XCTAssertEqual(SidebarGroup.allCases.map(\.title), ["Projects", "Pinned", "Last 7 Days"])
    }

    // MARK: Counts and empty groups

    func testCountsAreHiddenAtZero() {
        XCTAssertNil(SidebarCount.text(0))
        XCTAssertEqual(SidebarCount.text(1), "1")
        XCTAssertEqual(SidebarCount.text(1_284), "1284")
        XCTAssertNil(SidebarView.markupCount(0))
    }

    func testEmptyGroupsShowNothingButTheProjectsHeaderWhereItIsTheOnlyWayToAdd() {
        XCTAssertFalse(SidebarGroup.shows(.pinned, rows: 0))
        XCTAssertFalse(SidebarGroup.shows(.recent, rows: 0))
        XCTAssertTrue(SidebarGroup.shows(.recent, rows: 1))
        XCTAssertFalse(SidebarGroup.shows(.projects, rows: 0, headerIsOnlyWayToAdd: false), "the Mac has File › New Project…")
        XCTAssertTrue(SidebarGroup.shows(.projects, rows: 0, headerIsOnlyWayToAdd: true), "iOS: the header's + is the way in")
        XCTAssertFalse(SidebarGroup.addsOnlyFromHeader)
    }

    func testTheTopGroupNamesAllNotes() {
        XCTAssertEqual(SidebarView.primaryRowTitles(phone: false), ["Home", "Search", "All Notes", "Insights"])
        XCTAssertEqual(SidebarView.markupSymbol, "pencil.tip.crop.circle")
    }
}
