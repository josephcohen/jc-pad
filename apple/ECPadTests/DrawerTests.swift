import AppKit
import SwiftUI
import XCTest

/// The drawer's pure logic: date buckets, folder filter, swipe decisions, moves,
/// and the palette's contrast.
final class DrawerTests: XCTestCase {
    @MainActor
    func testIPadPanelSwipesChangeSplitVisibility() {
        let model = AppModel(lock: AppLock(enabled: false))
        model.setDrawer(open: true)
        model.setDrawer(open: false)
        XCTAssertEqual(model.columnVisibility, .detailOnly)
        model.setDrawer(open: true)
        XCTAssertEqual(model.columnVisibility, .all)
    }
    /// Home, All, Insights, Highlights and the themes have no menu: no hover "…" that opens nothing.
    func testOnlyRowsWithAMenuShowTheHoverEllipsis() {
        XCTAssertFalse(DrawerRow<EmptyView>.hasMenu)
        XCTAssertTrue(DrawerRow<Button<Text>>.hasMenu)
        XCTAssertTrue(DrawerRow<TupleView<(Button<Text>, Button<Text>)>>.hasMenu)
    }

    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.locale = Locale(identifier: "en_US")
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func meta(_ path: String, _ mtime: Date, group: String = "") -> SheetMeta {
        SheetMeta(path: path, title: path, excerpt: "", mtime: mtime, group: group, content: "")
    }

    func testRecentsBuckets() {
        let now = date(2026, 9, 26, 15)
        let sheets = [
            meta("today.md", date(2026, 9, 26, 1)),
            meta("yesterday.md", date(2026, 9, 25, 23)),
            meta("week.md", date(2026, 9, 19)),
            meta("month.md", date(2026, 8, 27)),
            meta("august.md", date(2026, 8, 20)),
            meta("march.md", date(2026, 3, 2)),
            meta("old.md", date(2024, 5, 1)),
            meta("older.md", date(2024, 1, 1)),
            meta("future.md", date(2026, 9, 27)),
        ]
        let sections = Recents.sections(sheets.shuffled(), now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.title), ["Today", "Yesterday", "Previous 7 Days", "Previous 30 Days",
                                               "August 2026", "March 2026", "May 2024", "January 2024"])
        XCTAssertEqual(sections[0].sheets.map(\.path), ["future.md", "today.md"])
        XCTAssertEqual(sections.last?.sheets.map(\.path), ["older.md"])
    }

    func testFolderFilterIncludesSubfolders() {
        var snap = LibrarySnapshot.empty
        let t = Date()
        snap.sheets = [meta("a.md", t), meta("W/b.md", t, group: "W"), meta("W/X/c.md", t, group: "W/X"), meta("Wx/d.md", t, group: "Wx")]
        snap.trash = [meta(".trash/e.md", t, group: ".trash")]
        XCTAssertEqual(Recents.sheets(in: snap, folder: GroupID.all).count, 4)
        XCTAssertEqual(Recents.sheets(in: snap, folder: GroupID.inbox).map(\.path), ["a.md"])
        XCTAssertEqual(Recents.sheets(in: snap, folder: "W").map(\.path), ["W/b.md", "W/X/c.md"])
        XCTAssertEqual(Recents.sheets(in: snap, folder: GroupID.trash).map(\.path), [".trash/e.md"])
    }

    // MARK: Swipe

    /// A trackpad scroll event built in memory (never posted to the system).
    private func scroll(dx: Int32, dy: Int32 = 0, phase: Int64, momentum: Int64 = 0) -> NSEvent {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(dy))
        cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(dx))
        return NSEvent(cgEvent: cg)!
    }

    private let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4

    func testSwipeFromRealEventsFiresOncePerGesture() {
        var d = SwipeDetector()
        let first = scroll(dx: 30, phase: began)
        XCTAssertTrue(first.hasPreciseScrollingDeltas)
        let fingerLeft = !first.isDirectionInvertedFromDevice  // content moves right = fingers left, unless inverted
        var results: [Bool?] = [d.feed(first)]
        for _ in 0..<5 { results.append(d.feed(scroll(dx: 30, phase: changed))) }
        results.append(d.feed(scroll(dx: 0, phase: ended)))
        XCTAssertEqual(results.compactMap { $0 }, [fingerLeft], "exactly one decision per gesture")
        // A new gesture in the other direction fires again, the other way.
        var back: [Bool?] = [d.feed(scroll(dx: -30, phase: began))]
        for _ in 0..<5 { back.append(d.feed(scroll(dx: -30, phase: changed))) }
        XCTAssertEqual(back.compactMap { $0 }, [!fingerLeft])
    }

    func testSwipeIgnoresVerticalMomentumAndMice() {
        var d = SwipeDetector()
        XCTAssertNil(d.feed(phase: .began, momentum: false, precise: true, fingerDX: 10, dy: 40))
        for _ in 0..<5 { XCTAssertNil(d.feed(phase: .changed, momentum: false, precise: true, fingerDX: 20, dy: 40)) }
        var m = SwipeDetector()
        for _ in 0..<10 { XCTAssertNil(m.feed(phase: .changed, momentum: true, precise: true, fingerDX: -50, dy: 0)) }
        var mouse = SwipeDetector()
        for _ in 0..<10 { XCTAssertNil(mouse.feed(phase: .other, momentum: false, precise: false, fingerDX: -50, dy: 0)) }
        var ok = SwipeDetector()
        _ = ok.feed(phase: .began, momentum: false, precise: true, fingerDX: -40, dy: 2)
        XCTAssertEqual(ok.feed(phase: .changed, momentum: false, precise: true, fingerDX: -40, dy: 2), true)
    }

    // MARK: Move to folder

    func testMoveSheetKeepsNameAndUniquifies() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let a = try store.createSheet(in: "", content: "# Plan")
        _ = try store.createSheet(in: "Work", content: "# Plan")
        XCTAssertEqual(try store.moveSheet(a, to: "Work"), "Work/plan-2.md")
        XCTAssertEqual(try store.moveSheet("Work/plan-2.md", to: ""), "plan-2.md")
        XCTAssertThrowsError(try store.moveSheet("plan-2.md", to: GroupID.trash))
    }

    // MARK: Contrast (WCAG 2.x relative luminance)

    private func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xff) + 0.7152 * channel((hex >> 8) & 0xff) + 0.0722 * channel(hex & 0xff)
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testTextContrastMeetsAA() {
        let t = Theme.standard
        let surfaces = [t.drawerBg, t.mainBg, t.rowHighlight, t.rowHover]
        var report: [String] = []
        for (name, fg, minimum) in [("textPrimary", t.textPrimary, 7.0), ("textMuted", t.textMuted, 4.5), ("statusbarFg", t.statusbarFg, 4.5)] {
            for bg in surfaces {
                let light = contrast(fg.light, bg.light), dark = contrast(fg.dark, bg.dark)
                report.append(String(format: "%@ on %06X/%06X: light %.2f, dark %.2f", name, bg.light, bg.dark, light, dark))
                XCTAssertGreaterThanOrEqual(light, minimum, "\(name) light")
                XCTAssertGreaterThanOrEqual(dark, minimum, "\(name) dark")
            }
        }
        // Editor pairs: list numbers / bullets, text on a selection and code on its panel.
        for (name, fg, bg) in [("mdListMarker", t.mdListMarker, t.editorBg), ("editorFg on selection", t.editorFg, t.editorSelection),
                               ("mdCodeFg on code block", t.mdCodeFg, t.mdCodeblockBg),
                               ("primary button", t.accentFg, t.accent), ("disabled primary", t.textMuted, t.rowHighlight)] {
            let light = contrast(fg.light, bg.light), dark = contrast(fg.dark, bg.dark)
            report.append(String(format: "%@: light %.2f, dark %.2f", name, light, dark))
            XCTAssertGreaterThanOrEqual(light, 4.5, "\(name) light")
            XCTAssertGreaterThanOrEqual(dark, 4.5, "\(name) dark")
        }
        print(report.joined(separator: "\n"))
    }

    /// Increase Contrast: every high-contrast pair is at least as strong as the normal one, and
    /// muted, dimmed and checked text reach AA on their surfaces (selection included).
    func testHighContrastMeetsAA() {
        let t = Theme.standard
        var report: [String] = []
        func check(_ name: String, _ fg: ThemeColor, on bgs: [ThemeColor], minimum: Double) {
            for bg in bgs {
                for dark in [false, true] {
                    let normal = contrast(fg.value(dark: dark, highContrast: false), bg.value(dark: dark, highContrast: false))
                    let high = contrast(fg.value(dark: dark, highContrast: true), bg.value(dark: dark, highContrast: true))
                    report.append(String(format: "HC %@ on %06X (%@): %.2f (normal %.2f)", name, bg.value(dark: dark, highContrast: true),
                                         dark ? "dark" : "light", high, normal))
                    XCTAssertGreaterThanOrEqual(high, minimum, "\(name) \(dark ? "dark" : "light")")
                    XCTAssertGreaterThanOrEqual(high + 0.01, min(normal, 7), "\(name) is no weaker with Increase Contrast")
                }
            }
        }
        check("textPrimary", t.textPrimary, on: [t.drawerBg, t.mainBg, t.rowHighlight, t.rowHover], minimum: 7)
        check("textMuted", t.textMuted, on: [t.drawerBg, t.mainBg, t.rowHighlight, t.rowHover], minimum: 4.5)
        check("focusDimFg", t.focusDimFg, on: [t.editorBg], minimum: 4.5)
        check("mdTaskDoneFg", t.mdTaskDoneFg, on: [t.editorBg], minimum: 4.5)
        // Dividers and the selected row stand out further from their surfaces.
        for (name, fg, bg) in [("mdHr", t.mdHr, t.mainBg), ("rowHighlight", t.rowHighlight, t.drawerBg)] {
            for dark in [false, true] {
                XCTAssertGreaterThan(contrast(fg.value(dark: dark, highContrast: true), bg.value(dark: dark, highContrast: true)),
                                     contrast(fg.value(dark: dark, highContrast: false), bg.value(dark: dark, highContrast: false)), name)
            }
        }
        // A checked task stays readable without Increase Contrast too (large-text AA).
        XCTAssertGreaterThanOrEqual(contrast(t.mdTaskDoneFg.light, t.editorBg.light), 3)
        XCTAssertGreaterThanOrEqual(contrast(t.mdTaskDoneFg.dark, t.editorBg.dark), 3)
        print(report.joined(separator: "\n"))
    }

    /// Every text token on every solid surface it is drawn on, light and dark, with and without
    /// Increase Contrast. Translucent surfaces (glass, margin notes' wash) are measured on renders
    /// (`GlassTests`), not here. Deliberate exceptions, by name: checked-task text and Focus-dimmed
    /// text pass only with Increase Contrast (rule 52), and stay at large-text AA (3 : 1) or above
    /// the page otherwise.
    func testEveryTextTokenOnEverySurfaceItIsDrawnOn() {
        let t = Theme.standard
        let chrome = [("drawerBg", t.drawerBg), ("mainBg", t.mainBg), ("rowHighlight", t.rowHighlight), ("rowHover", t.rowHover),
                      ("fieldBg", t.fieldBg), ("answerBlockBg", t.answerBlockBg), ("marginThreadSurface", t.marginThreadSurface)]
        let page = [("editorBg", t.editorBg)]
        let boxes = [("excerptBg", t.excerptBg), ("mdCodeblockBg", t.mdCodeblockBg)]
        let pairs: [(String, ThemeColor, [(String, ThemeColor)], Double)] = [
            ("textPrimary", t.textPrimary, chrome + [("controlOn", t.controlOn), ("excerptBg", t.excerptBg)], 7),
            ("textMuted", t.textMuted, chrome + boxes, 4.5),
            ("statusbarFg", t.statusbarFg, [("statusbarBg", t.statusbarBg), ("mainBg", t.mainBg)], 4.5),
            ("menuDanger", t.menuDanger, [("mainBg", t.mainBg), ("drawerBg", t.drawerBg)], 4.5),
            ("accentFg", t.accentFg, [("accent", t.accent)], 7),
            ("editorFg", t.editorFg, page + boxes + [("editorSelection", t.editorSelection), ("mdHighlightBg", t.mdHighlightBg)], 4.5),
            ("mdHeading", t.mdHeading, page + boxes, 7),
            ("mdLink", t.mdLink, page + boxes, 7),
            ("mdCodeFg", t.mdCodeFg, [("mdCodeBg", t.mdCodeBg), ("mdCodeblockBg", t.mdCodeblockBg)], 4.5),
            ("mdQuoteFg", t.mdQuoteFg, page + [("excerptBg", t.excerptBg)], 4.5),
            ("mdListMarker", t.mdListMarker, page + [("excerptBg", t.excerptBg)], 4.5),
            ("mdImagePlaceholderFg", t.mdImagePlaceholderFg, [("mdImagePlaceholderBg", t.mdImagePlaceholderBg)], 4.5),
        ]
        var report: [String] = []
        func ratio(_ fg: ThemeColor, _ bg: ThemeColor, dark: Bool, high: Bool) -> Double {
            contrast(fg.value(dark: dark, highContrast: high), bg.value(dark: dark, highContrast: high))
        }
        for (name, fg, surfaces, minimum) in pairs {
            for (surface, bg) in surfaces {
                for dark in [false, true] {
                    for high in [false, true] {
                        let r = ratio(fg, bg, dark: dark, high: high)
                        let mode = "\(dark ? "dark" : "light")\(high ? " +IC" : "")"
                        report.append(String(format: "%@ on %@ (%@): %.2f", name, surface, mode, r))
                        XCTAssertGreaterThanOrEqual(r, minimum, "\(name) on \(surface), \(mode)")
                    }
                }
            }
        }
        // The exceptions: AA only with Increase Contrast.
        for (name, fg, floor) in [("mdTaskDoneFg", t.mdTaskDoneFg, 3.0), ("focusDimFg", t.focusDimFg, 2.0)] {
            for dark in [false, true] {
                XCTAssertGreaterThanOrEqual(ratio(fg, t.editorBg, dark: dark, high: true), 4.5, "\(name) with Increase Contrast")
                XCTAssertGreaterThanOrEqual(ratio(fg, t.editorBg, dark: dark, high: false), floor, "\(name) without")
            }
        }
        // State fills against the page: the selection and highlights are at least as visible with Increase Contrast.
        for (name, fill) in [("editorSelection", t.editorSelection), ("mdHighlightBg", t.mdHighlightBg)] {
            for dark in [false, true] {
                XCTAssertGreaterThanOrEqual(ratio(fill, t.editorBg, dark: dark, high: true), ratio(fill, t.editorBg, dark: dark, high: false), name)
            }
            XCTAssertGreaterThan(ratio(fill, t.editorBg, dark: false, high: true), ratio(fill, t.editorBg, dark: false, high: false), name)
        }
        print(report.joined(separator: "\n"))
    }

    @MainActor
    func testOneScopePersistsAndFallsBackWhenItsProjectIsGone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-scope-\(UUID().uuidString)")
        let project = root.appendingPathComponent("Work")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("# Plan".utf8).write(to: project.appendingPathComponent("plan.md"))
        try ProjectPageTests.writeProject(root, name: "Work", entries: [("Work/plan.md", .notes)])
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "com.eddie.ecpad.tests.scope.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppModel(lock: AppLock(enabled: false), scopeDefaults: defaults)
        addTeardownBlock { @MainActor in first.libraryAI.cancel() }
        await first.openLibrary(root, persist: false)
        for _ in 0..<100 where first.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        first.openProject("Projects/Work")
        XCTAssertEqual(first.scope, .project("Projects/Work"))
        XCTAssertEqual(first.showsProject, "Projects/Work")
        XCTAssertEqual(first.recentSections().flatMap(\.sheets).map(\.path), ["Work/plan.md"])

        first.openFromDrawer("Work/plan.md")
        XCTAssertEqual(first.scope, .project("Projects/Work"), "a note click keeps its scope")
        XCTAssertNil(first.showsProject)
        first.openProject("Projects/Work")
        XCTAssertTrue(first.selectAllNotes(), "Esc selects All Notes")
        XCTAssertEqual(first.scope, .all)
        XCTAssertNil(first.showsProject)
        XCTAssertFalse(first.selectAllNotes(), "Esc at All Notes is not consumed")

        first.openProject("Projects/Work")
        let restored = AppModel(lock: AppLock(enabled: false), scopeDefaults: defaults)
        addTeardownBlock { @MainActor in restored.libraryAI.cancel() }
        await restored.openLibrary(root, persist: false)
        for _ in 0..<100 where restored.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(restored.scope, .project("Projects/Work"))

        try FileManager.default.removeItem(at: root.appendingPathComponent("Projects/Work"))
        let missing = AppModel(lock: AppLock(enabled: false), scopeDefaults: defaults)
        addTeardownBlock { @MainActor in missing.libraryAI.cancel() }
        await missing.openLibrary(root, persist: false)
        for _ in 0..<100 where missing.scope != .all { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(missing.scope, .all)
    }

    @MainActor
    func testSearchRevealWidensScopeAndAProjectsNewNoteGoesToTheInbox() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-scope-new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        try Data("# Plan".utf8).write(to: root.appendingPathComponent("Work/plan.md"))
        try Data("# Elsewhere".utf8).write(to: root.appendingPathComponent("elsewhere.md"))
        try ProjectPageTests.writeProject(root, name: "Work", entries: [("Work/plan.md", .notes)])
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "com.eddie.ecpad.tests.scope-new.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }

        model.openProject("Projects/Work")
        XCTAssertEqual(model.scope, .project("Projects/Work"))
        XCTAssertEqual(model.newSheetGroup(), GroupID.inbox, "a new note's file goes to the Inbox; the project lists it")

        let elsewhere = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "elsewhere.md" })
        model.reveal(elsewhere)
        XCTAssertEqual(model.scope, .all, "a search result outside the scope widens to All Notes")

        // Eddie's screenshot: the journal (open behind a project page) came back with the drawer
        // still scoped to the project, so two rows looked selected. Coming back to a note outside
        // the scope widens it, whether by the Journal row or Back to note.
        for _ in 0..<100 where model.openSheet?.path != "elsewhere.md" { try await Task.sleep(for: .milliseconds(10)) }
        model.openProject("Projects/Work")
        XCTAssertEqual(model.scope, .project("Projects/Work"))
        XCTAssertEqual(model.openSheet?.path, "elsewhere.md", "the note stays open behind the page")
        model.backToNote()
        XCTAssertNil(model.showsProject)
        XCTAssertEqual(model.scope, .all, "Back to note widens a scope that hides the note")
        model.setCurrentNoteAsJournal(true)
        defer { model.setCurrentNoteAsJournal(false) }
        XCTAssertEqual(model.journalPath, "elsewhere.md")
        model.openProject("Projects/Work")
        model.openTodaysJournalEntry()
        XCTAssertTrue(model.isCurrentDailyEntry)
        XCTAssertEqual(model.scope, .all, "the journal row widens a scope that hides the journal")
    }

    @MainActor
    func testThemesNeedLibraryAIAndFolders() {
        let model = AppModel(lock: AppLock(enabled: false))
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        XCTAssertFalse(model.showsAIFolders)
    }
}
