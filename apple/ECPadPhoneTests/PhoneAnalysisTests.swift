import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Analyze and Synthesize on iPhone and iPad (2026-11-17, Eddie: "I miss the Claude analyze
/// feature. I think it should be Analyze and Synthesize as separate items."): the Claude tab shows
/// both items; each opens its page full screen, runs, and its result goes into the note or becomes
/// a note of Claude's. Real `ContentView` in the host's scene at the Duo's outer size, a temp
/// library, stub transports (no network); `phone-analyze-*` / `phone-synthesize-*` screenshots.
@MainActor
final class PhoneAnalysisTests: XCTestCase {
    private final class Stub {
        var readings = 0
        var requests: [AICachedRequest] = []
        var replies = [
            "### What it says\n\nYou plan the beds on the walk, not at the desk.\n\n### Assumptions\n\nThat the walk will keep deciding for you.",
            "### The through-line\n\nThe walk decides.\n\n### Key points\n\n- You plan on foot: “helped me plan the raised beds” ([Garden](garden.md)) and “once I was out of the house” ([March](march.md)).",
        ]
        static let reading = #"{"reflection":"You keep circling the walk, as if the deciding happens on the way rather than at the desk.","questions":["What do you know on the walk that you do not know at the desk?","Which bed would you plant first if nobody asked?"],"connections":[{"path":"march.md","quote":"I only knew what I wanted once I was out of the house","why":"The same walk settles things in March."}]}"#

        var analysis: NoteAnalysisController.Stream {
            { [unowned self] request in
                self.requests.append(request)
                let reply = self.replies.isEmpty ? "" : self.replies.removeFirst()
                return AsyncThrowingStream { continuation in
                    continuation.yield(reply)
                    continuation.finish()
                }
            }
        }
    }

    static let garden = "# Garden\n\nA long walk to the allotment helped me plan the raised beds for the tomatoes this spring.\n\nSee [March](march.md).\n"
    static let march = "# March\n\nI only knew what I wanted once I was out of the house, somewhere past the canal.\n"

    private func until(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out: \(what)", file: file, line: line)
    }

    private func shot(_ window: UIWindow, _ name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).png")
        try XCTUnwrap(image.pngData()).write(to: url)
        print("snapshot: \(url.path)")
    }

    func testTheClaudeTabAnalyzesAndSynthesizes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-analysis-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(Self.garden.utf8).write(to: library.appendingPathComponent("garden.md"))
        try Data(Self.march.utf8).write(to: library.appendingPathComponent("march.md"))
        let suite = "ec-phone-analysis-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let stub = Stub()
        let ai = LibraryAIController(requestProvider: { role in
            role == .reading ? { _, _ in stub.readings += 1; return Stub.reading } : nil
        }, location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults, readingDelay: .milliseconds(10))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("connections.json") }, libraryAI: ai,
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        ai.noteAnalysis.streamProvider = { stub.analysis }
        ai.noteSynthesis.streamProvider = { stub.analysis }
        let focus = UserDefaults.standard.object(forKey: AppModel.focusKey)
        UserDefaults.standard.set(false, forKey: AppModel.focusKey)
        model.isFocus = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(ContentView().environment(model).environment(\.theme, .standard)))
        window.frame = CGRect(origin: .zero, size: CGSize(width: 466, height: 678))
        host.traitOverrides.horizontalSizeClass = .compact
        host.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            model.showPhoneAnalysis = false
            model.showNotePanelSheet = false
            ai.cancel(); ai.reading.cancel(); ai.noteAnalysis.reset(); ai.noteSynthesis.reset()
            window.isHidden = true
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
            if let focus { UserDefaults.standard.set(focus, forKey: AppModel.focusKey) } else { UserDefaults.standard.removeObject(forKey: AppModel.focusKey) }
        }
        await model.openLibrary(library, persist: false)
        try await until("the library") { model.snapshot.sheets.count >= 2 }
        model.selectedSheet = "garden.md"
        try await until("the note") { model.editor.text == Self.garden }
        model.phoneShowDetail()

        // The Claude tab, with the reading and its two items.
        model.notePanelTab = .claude
        model.showNotePanelSheet = true
        try await until("the reading") { ai.reading.reading(for: "garden.md") != nil }
        try await Task.sleep(for: .seconds(0.8))
        try shot(window, "phone-analysis-tab")

        // Analyze: its page full screen, this note alone by default.
        model.openNoteAnalysis(.analyze)
        XCTAssertTrue(model.showPhoneAnalysis)
        XCTAssertEqual(model.analysisMode, .analyze)
        XCTAssertEqual(model.defaultAnalysisScope(.analyze), .note)
        try await Task.sleep(for: .seconds(1))
        try shot(window, "phone-analyze-page")
        model.analyzeOpenNote(scope: model.defaultAnalysisScope(.analyze), focus: "")
        await ai.noteAnalysis.finish()
        try await until("the analysis") { ai.noteAnalysis.analysis != nil }
        XCTAssertTrue(stub.requests.first?.system.contains("### Assumptions") ?? false)
        try await Task.sleep(for: .seconds(0.8))
        try shot(window, "phone-analyze-result")
        XCTAssertTrue(model.canAddAnalysisToNote)
        model.addAnalysisToNote()
        XCTAssertTrue(model.editor.text.contains("## Analysis (Claude)\n\n### What it says"), model.editor.text)

        // Close, then Synthesize: the related notes by default (no project), a quote checked.
        model.showPhoneAnalysis = false
        try await Task.sleep(for: .seconds(0.8))
        model.openNoteAnalysis(.synthesize)
        XCTAssertEqual(model.analysisMode, .synthesize)
        XCTAssertEqual(model.defaultAnalysisScope(.synthesize), .related)
        XCTAssertEqual(model.analysisRelatedPaths(), ["march.md"])
        model.analyzeOpenNote(scope: model.defaultAnalysisScope(.synthesize), focus: "")
        await ai.noteSynthesis.finish()
        try await until("the synthesis") { ai.noteSynthesis.analysis != nil }
        let synthesis = try XCTUnwrap(ai.noteSynthesis.analysis)
        XCTAssertEqual(SynthesisQuotes.notFoundCount(synthesis), 0, synthesis)
        XCTAssertTrue(stub.requests.last?.material.contains("somewhere past the canal") ?? false, "the related note, whole")
        try await Task.sleep(for: .seconds(0.8))
        try shot(window, "phone-synthesize-result-light")
        host.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .seconds(0.5))
        try shot(window, "phone-synthesize-result-dark")
        host.overrideUserInterfaceStyle = .unspecified

        // Keep as Note: a note of Claude's opens; the page and the sheet go.
        XCTAssertTrue(model.canKeepAnalysis)
        model.keepAnalysisAsNote()
        XCTAssertFalse(model.showPhoneAnalysis)
        XCTAssertFalse(model.showNotePanelSheet)
        try await until("the kept note") { model.openSheet.map { $0.path != "garden.md" } ?? false }
        let kept = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(model.isClaudeWritten(kept))
        XCTAssertEqual(stub.requests.count, 2, "the pages and renders sent nothing else")
        try await Task.sleep(for: .seconds(0.5))
    }
}
