import AppKit
import SwiftUI
import XCTest

/// Offscreen, temporary-library rendering; no real notes, credentials, or requests.
@MainActor
final class LibraryAISnapshotTests: XCTestCase {
    func testPopulatedCacheShowsStatusInSettingsWithoutRequests() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-populated-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtures = [
            ("morning.md", "# Synthetic morning notes\n\nA quiet walk gave me space to think."),
            ("project.md", "# Synthetic project review\n\nLeaving time between meetings helped me focus."),
            ("garden.md", "# Synthetic garden notes\n\nThe seedlings need water each morning.")
        ]
        for (path, body) in fixtures {
            try Data(body.utf8).write(to: root.appendingPathComponent(path))
        }
        let sheets = try LibraryStore(root: root).scan().sheets
        let chunks = AICorpus.chunks(from: sheets)
        let morning = try XCTUnwrap(chunks.first { $0.path == "morning.md" })
        let project = try XCTUnwrap(chunks.first { $0.path == "project.md" })
        let garden = try XCTUnwrap(chunks.first { $0.path == "garden.md" })
        let evidence = [
            AIEvidence(chunkID: morning.id, quote: "A quiet walk gave me space to think."),
            AIEvidence(chunkID: project.id, quote: "Leaving time between meetings helped me focus.")
        ]
        var cache = AIIndexState()
        cache.summaries = Dictionary(uniqueKeysWithValues: chunks.map { chunk in
            (chunk.id, AIChunkSummary(id: chunk.id, summary: "Synthetic snapshot fixture.",
                                     evidence: [AIEvidence(chunkID: chunk.id, quote: chunk.text)]))
        })
        cache.folders = [
            AIFolder(name: "Space to think", explanation: "Synthetic notes about attention and reflection.",
                     paths: [morning.path, project.path]),
            AIFolder(name: "Garden routines", explanation: "Synthetic notes about caring for seedlings.",
                     paths: [garden.path])
        ]
        cache.fingerprint = LibraryAIEngine.fingerprint(chunks)
        cache.updated = Date(timeIntervalSince1970: 1_790_510_400)
        let stateURL = root.appendingPathComponent("test-ai/index.json")
        try cache.save(stateURL)
        try Data(#"{"enabled":true}"#.utf8)
            .write(to: stateURL.deletingLastPathComponent().appendingPathComponent("settings.json"))
        let suite = "ec-ai-populated-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests = 0
        let ai = LibraryAIController(requestProvider: {
            { _, _ in
                requests += 1
                XCTFail("The complete synthetic cache must not make an AI request")
                return "{}"
            }
        }, location: { _ in stateURL }, defaults: defaults)
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: {
            XCTFail("Rendering Library AI must not request Granola")
            return nil
        }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("test-connections.json") },
                             libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < fixtures.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.snapshot.sheets.count, fixtures.count)
        XCTAssertTrue(ai.enabled)
        ai.refresh()
        for _ in 0..<50 where ai.chunks.count != chunks.count || ai.status != "Up to date" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(Set(ai.chunks.map(\.id)), Set(chunks.map(\.id)))
        XCTAssertEqual(ai.folders.map(\.name), ["Garden routines", "Space to think"])
        XCTAssertEqual(ai.analyzedPassages, chunks.count)
        XCTAssertTrue(ai.unsortedPaths.isEmpty)
        XCTAssertFalse(ai.isStale)
        XCTAssertNil(ai.error)
        XCTAssertEqual(ai.status, "Up to date")
        for source in evidence { XCTAssertNotNil(ai.source(for: source)) }
        for dark in [false, true] {
            // Settings › Claude: status, counts, Refresh / Pause / Reorganize Folders.
            try snapshot(settingsForm(model), dark: dark, name: "settings-ready")
        }
        // The sidebar's Themes group (Library AI's folders): open, then collapsed (none listed unless
        // one is selected).
        let saved = UserDefaults.standard.object(forKey: AppModel.themesExpandedKey)
        defer { UserDefaults.standard.set(saved, forKey: AppModel.themesExpandedKey) }
        model.themesExpanded = true
        XCTAssertTrue(model.showsAIFolders)
        try snapshot(SidebarView().environment(model).frame(width: Theme.standard.sidebarWidth), dark: false, name: "sidebar-themes-open")
        model.themesExpanded = false
        try snapshot(SidebarView().environment(model).frame(width: Theme.standard.sidebarWidth), dark: true, name: "sidebar-themes-collapsed")
        XCTAssertEqual(requests, 0)
    }

    func testDisabledInsightsAndSettingsDoNotRequestCredentials() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-view-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# Synthetic note\n\nA short fixture for the Library AI setup view.".utf8)
            .write(to: root.appendingPathComponent("synthetic.md"))
        let suite = "ec-ai-view-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests = 0
        let ai = LibraryAIController(requestProvider: {
            requests += 1
            XCTFail("Opening Library AI must not request credentials or a client")
            return nil
        }, location: { $0.appendingPathComponent("test-ai/index.json") }, defaults: defaults)
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: {
            XCTFail("Opening Library AI must not request a Granola client")
            return nil
        }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("test-connections.json") },
                             libraryAI: ai)
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.isEmpty { spin(0.05) }
        XCTAssertEqual(model.snapshot.sheets.count, 1)
        XCTAssertFalse(ai.enabled)
        for dark in [false, true] {
            try snapshot(settingsForm(model), dark: dark, name: "settings")
            try snapshot(InsightsPage().environment(model), dark: dark, name: "insights-off")
        }
        XCTAssertEqual(requests, 0)
        XCTAssertFalse(ai.enabled)
        XCTAssertNil(ai.insights.state.updated)
    }

    private func settingsForm(_ model: AppModel) -> some View {
        Form { AISettingsSection() }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Theme.standard.mainBg.color)
            .tint(Theme.standard.accent.color)
            .environment(model)
    }

    private func snapshot<Content: View>(_ content: Content, dark: Bool, name: String) throws {
        let host = NSHostingView(rootView: content.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 700)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        window.appearance = appearance
        window.contentView = host
        spin(0.3)
        host.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "library-ai-\(name)-\(dark ? "dark" : "light")")
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
