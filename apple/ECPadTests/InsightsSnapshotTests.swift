import AppKit
import SwiftUI
import XCTest

/// The Insights page from a seeded synthetic cache (no requests, no Keychain), offscreen:
/// `insights-page-<light|dark>.png` (the whole page), `window-insights-<light|dark>.png`
/// (in the window, drawer row selected), `insights-from-claude-<light|dark>.png` (the top of the
/// page: the library conversation, then From Claude) and `drawer-insights-light.png`.
@MainActor
final class InsightsSnapshotTests: XCTestCase {
    static let journal = """
    # Journal

    ## October 5, 2026

    Walked with Maya to the harbor. I will call the landlord about the lease.

    ## September 5, 2026

    Garden seedlings again. Maya visited and we planned the beds.

    ## October 5, 2025

    First real garden day. Too much sun on the tomatoes.
    """

    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func quote(_ text: String, _ day: String, path: String = "journal.md", title: String = "Journal") -> InsightQuote {
        XCTAssertTrue(Self.journal.contains(text) || path != "journal.md", "Fixture quotes are exact text")
        return InsightQuote(chunkID: "fixture", quote: text, day: day, path: path, title: title)
    }

    private func seededModel(root: URL, defaults: UserDefaults) async throws -> AppModel {
        try Data(Self.journal.utf8).write(to: root.appendingPathComponent("journal.md"))
        try Data("# Work review\n\nShipped the launch checklist.".utf8).write(to: root.appendingPathComponent("work.md"))
        let stateURL = root.appendingPathComponent("test-ai/index.json")
        let chunks = AICorpus.chunks(from: try LibraryStore(root: root).scan().sheets)
        var cache = AIIndexState()
        cache.summaries = Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: "Synthetic.", evidence: [])) })
        cache.folders = [AIFolder(name: "Garden", explanation: "Growing things", paths: ["journal.md"]),
                         AIFolder(name: "Work", explanation: "Work", paths: ["work.md"])]
        cache.fingerprint = LibraryAIEngine.fingerprint(chunks)
        try cache.save(stateURL)
        try Data(#"{"enabled":true}"#.utf8).write(to: stateURL.deletingLastPathComponent().appendingPathComponent("settings.json"))

        let month = WrittenDate.month(WrittenDate.day(Date()))
        let months = Insights.months(endingAt: month, count: 12)
        var insights = InsightsState()
        insights.updated = Date(timeIntervalSince1970: 1_791_216_000)
        insights.recent = [
            InsightItem(label: "This week", title: "Walks and the lease", body: "You wrote about walking with Maya and about the lease.",
                        quotes: [quote("Walked with Maya to the harbor.", "2026-10-05")]),
            InsightItem(label: "Open loop", title: "Call the landlord", body: "You said you would call the landlord; it has not come up since.",
                        quotes: [quote("I will call the landlord about the lease.", "2026-10-05")])
        ]
        insights.themes = [
            ThemeTrend(name: "Garden", explanation: "Growing things",
                       monthCounts: Dictionary(uniqueKeysWithValues: zip(months, [3, 1, 0, 0, 2, 4, 1, 0, 2, 5, 3, 2]).filter { $0.1 > 0 }),
                       first: "2025-10-05", latest: "2026-09-05", passages: 23,
                       change: "From a first day in too much sun to planning the beds with company.",
                       quotes: [quote("Too much sun on the tomatoes.", "2025-10-05"), quote("Maya visited and we planned the beds.", "2026-09-05")]),
            ThemeTrend(name: "Work", explanation: "Work", monthCounts: [months[10]: 1, months[11]: 1],
                       first: "2026-09-20", latest: "2026-10-01", passages: 2)
        ]
        insights.people = [PersonTrend(name: "Maya", mentions: 2, lastDay: "2026-10-05", change: "Maya moved from visits to shared plans.",
                                       quotes: [quote("Maya visited and we planned the beds.", "2026-09-05")])]
        insights.patterns = [InsightItem(label: InsightsEngine.hypothesis, title: "Company and the garden",
                                         body: "Garden days and time with Maya may go together.",
                                         quotes: [quote("Garden seedlings again.", "2026-09-05"), quote("Walked with Maya to the harbor.", "2026-10-05")])]
        insights.fromClaude = [
            ClaudeNote(kind: .question, title: "What would calling the landlord settle?",
                       body: "You wrote that you would call about the lease, then walked to the harbor instead. What answer are you putting off?",
                       quote: quote("I will call the landlord about the lease.", "2026-10-05")),
            ClaudeNote(kind: .reading, title: "Gilbert White, The Natural History of Selborne",
                       body: "Dated notes on one parish's garden kept for decades. It shows what a long record of small observations turns into."),
            ClaudeNote(kind: .provocation, title: "The garden is where you go to not decide",
                       body: "Seedlings return every September while the lease stays open. Planning beds may be a way of postponing choices that have deadlines.")
        ]
        insights.setPicks([
            DailyPick(kind: .learn, title: "How lease renewals are negotiated",
                      body: "You have meant to call the landlord since October 5. Knowing what a renewal can include makes the call shorter: start with your city's tenant guide.",
                      quote: quote("I will call the landlord about the lease.", "2026-10-05")),
            DailyPick(kind: .read, title: "Gilbert White, The Natural History of Selborne",
                      body: "Forty years of dated notes on one garden. Your September entries are the start of the same kind of record."),
            DailyPick(kind: .experiment, title: "Make the call before the walk",
                      body: "Ten minutes tomorrow morning, before the harbor. Write one line after about how it went."),
            DailyPick(kind: .idea, title: "A garden log with a photo a week",
                      body: "Your garden days come back every autumn. A weekly photo beside each entry would show what the words leave out.")
        ], day: WrittenDate.day(Date()))
        try insights.save(stateURL.deletingLastPathComponent().appendingPathComponent("insights.json"))
        // A library conversation from ten minutes ago, shown at the top of the page.
        let asked = Date().addingTimeInterval(-600)
        try ConversationStore(directory: stateURL.deletingLastPathComponent().appendingPathComponent("conversations")).save(Conversation(
            scope: .library, title: "What keeps me from calling the landlord?",
            messages: [ChatMessage(role: .user, text: "What keeps me from calling the landlord?", date: asked),
                       ChatMessage(role: .assistant, text: "You wrote «I will call the landlord about the lease» on October 5, then walked to the harbor with Maya. The call has not come up since; the garden has, twice.", date: asked)],
            created: asked, model: "m", personaHash: "h"))

        // Showing Insights requests nothing; an open note's margin notes are its only requests (none here).
        let ai = LibraryAIController(requestProvider: { { system, _ in
            XCTAssertTrue(system.contains(AIPrompts.marginRules), "Showing Insights must not request")
            return #"{"comments":[]}"#
        } },
                                     location: { _ in stateURL }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), libraryAI: ai,
                             journalURL: { $0.appendingPathComponent(".test-journal.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < 2 { spin(0.05) }
        // Passages load after Library AI's short start delay (complete cache: no request).
        for _ in 0..<100 where ai.chunks.isEmpty { spin(0.05) }
        return model
    }

    func testInsightsPageSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-insights-snap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ec-insights-snap-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try await seededModel(root: root, defaults: defaults)
        defer { model.libraryAI.cancel(); model.libraryAI.insights.cancel() }
        XCTAssertEqual(model.libraryAI.insights.state.people.first?.name, "Maya")
        XCTAssertTrue(model.libraryAI.enabled)
        XCTAssertEqual(model.libraryAI.insights.onThisDay.isEmpty, !Calendar.current.dateComponents([.day], from: Date()).day.map { $0 == 5 }!,
                       "On this day lists the journal's earlier 5ths on the 5th")

        // Navigation: the row opens the page; any note leaves it.
        model.selectedSheet = "journal.md"
        model.openInsights()
        XCTAssertTrue(model.showsInsights)
        model.openFromDrawer("journal.md")
        XCTAssertFalse(model.showsInsights, "Picking the open note's row returns to it")
        let scroll = model.editor.makeScrollView()
        let editorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        editorWindow.isReleasedWhenClosed = false
        editorWindow.contentView = scroll
        defer { editorWindow.close() }
        model.openInsights()
        model.openInsightQuote(model.libraryAI.insights.state.recent[1].quotes[0])
        XCTAssertFalse(model.showsInsights)
        XCTAssertEqual(model.openSheet?.path, "journal.md")
        XCTAssertEqual((model.editor.text as NSString).substring(with: model.editor.selection), "I will call the landlord about the lease.",
                       "A quote opens its exact passage")
        model.openInsights()

        // The library conversation on top, then From Claude: Discuss opens a conversation; Dismiss hides an item on this device.
        let insights = model.libraryAI.insights
        XCTAssertEqual(insights.fromClaude.map(\.kind), [.question, .reading, .provocation])
        XCTAssertNotNil(insights.onDiscuss, "Discuss is wired on the Mac")
        let talk = try XCTUnwrap(model.conversations.conversations.first)
        model.conversations.select(talk)
        for dark in [false, true] {
            let top = try XCTUnwrap(render(InsightsPage().environment(model), size: NSSize(width: 900, height: 1150), dark: dark))
            _ = try EditorSnapshotTests.write(top, name: "insights-from-claude-\(dark ? "dark" : "light")")
        }

        for dark in [false, true] {
            let page = try XCTUnwrap(render(InsightsPage().environment(model), size: NSSize(width: 900, height: 3000), dark: dark))
            _ = try EditorSnapshotTests.write(page, name: "insights-page-\(dark ? "dark" : "light")")
            _ = try EditorSnapshotTests.write(XCTUnwrap(renderWindow(model, dark: dark)), name: "window-insights-\(dark ? "dark" : "light")")
        }
        let sidebar = try XCTUnwrap(render(SidebarView().environment(model), size: NSSize(width: Theme.standard.sidebarWidth, height: 360), dark: false))
        _ = try EditorSnapshotTests.write(sidebar, name: "sidebar-insights-light")

        // For You Today, and a source's preview (the passage around the quote, the quote marked).
        XCTAssertEqual(insights.today.map(\.kind), [.learn, .read, .experiment, .idea])
        XCTAssertFalse(insights.picksAreFromEarlierDay)
        let source = try XCTUnwrap(insights.today.first?.quote)
        XCTAssertNotNil(model.insightContext(source))
        for dark in [false, true] {
            let preview = try XCTUnwrap(render(InsightSourcePreview(quote: source) {}.environment(model)
                .background(Theme.standard.mainBg.color), size: NSSize(width: Theme.standard.insightsPreviewWidth, height: 300), dark: dark))
            _ = try EditorSnapshotTests.write(preview, name: "insights-source-preview-\(dark ? "dark" : "light")")
        }
        insights.dismiss(insights.today[1])
        XCTAssertEqual(insights.today.map(\.kind), [.learn, .experiment, .idea])

        let dismissed = insights.fromClaude[1]
        insights.dismiss(dismissed)
        XCTAssertEqual(insights.fromClaude.map(\.kind), [.question, .provocation])
        XCTAssertEqual(insights.state.fromClaude.count, 3)
    }

    func testSparklineSeries() {
        let trend = ThemeTrend(name: "A", explanation: "", monthCounts: ["2026-10": 2, "2026-08": 1], first: "", latest: "", passages: 3)
        XCTAssertEqual(trend.series(endingAt: "2026-10", count: 3), [1, 0, 2])
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.4)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    private func renderWindow(_ model: AppModel, dark: Bool) -> Data? {
        let size = NSSize(width: 1280, height: 800)
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard).environment(\.solidGlass, true)
            .environment(\.snapshotBackToNoteVisible, true)
            .environment(\.lockAutoPrompt, false))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        spin(0.5)
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
