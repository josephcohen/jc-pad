import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Claude's one screen on iPhone and iPad (2026-11-12, Eddie: "why doesnt the duo have the claude
/// features … yes build it for the iphone and duo"): the Claude tab of the note's sheet reads the
/// open note only while it shows, a question is answered into the note, the field gets one answer
/// block, and Write It Up is a full-screen page whose draft becomes a note. Real `ContentView` in
/// the host's scene at the Duo's outer size, a temp library, stub transports (no network).
@MainActor
final class PhoneClaudeReadingTests: XCTestCase {
    private final class Stub {
        var readings = 0
        var streams = 0
        var replies = ["Because the walk comes first.", "# Garden, Clean\n\nThe walk decides the beds."]
        static let reading = #"{"reflection":"You keep circling the walk, as if the deciding happens on the way rather than at the desk.","questions":["What do you know on the walk that you do not know at the desk?","Which bed would you plant first if nobody asked?"],"connections":[{"path":"march.md","quote":"I only knew what I wanted once I was out of the house","why":"The same walk settles things in March."}]}"#

        var stream: ChatEngine.Stream {
            { [unowned self] _, _ in
                self.streams += 1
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

    func testTheClaudeTabReadsAnswersAndWritesItUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-claude-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data(Self.garden.utf8).write(to: library.appendingPathComponent("garden.md"))
        try Data(Self.march.utf8).write(to: library.appendingPathComponent("march.md"))
        let suite = "ec-phone-claude-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let stub = Stub()
        let ai = LibraryAIController(requestProvider: { role in
            role == .reading ? { _, _ in stub.readings += 1; return Stub.reading } : nil
        }, location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults, readingDelay: .milliseconds(10))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("connections.json") }, libraryAI: ai,
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        ai.exchange.streamProvider = { stub.stream }
        model.draft.streamProvider = { stub.stream }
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
            model.showPhoneWriteUp = false
            model.showNotePanelSheet = false
            ai.cancel(); ai.reading.cancel(); ai.exchange.cancel()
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
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertEqual(stub.readings, 0, "Nothing is read while the Claude tab is not showing")

        // The Claude tab: the reading is made once it shows.
        model.notePanelTab = .claude
        model.showNotePanelSheet = true
        try await until("the reading") { ai.reading.reading(for: "garden.md") != nil }
        XCTAssertEqual(stub.readings, 1)
        let reading = try XCTUnwrap(ai.reading.reading(for: "garden.md"))
        XCTAssertEqual(reading.connections.map(\.path), ["march.md"], "the quote verifies against the note on disk")
        try await Task.sleep(for: .seconds(0.8))
        try shot(window, "phone-claude-tab")

        // A question answered into the note.
        model.pickClaudeQuestion(reading.questions[0])
        model.questionAnswer = "The order of the beds."
        try await Task.sleep(for: .seconds(0.5))
        try shot(window, "phone-claude-answering")
        model.answerQuestionIntoNote()
        XCTAssertEqual(model.editor.text, Self.garden + "\n**" + reading.questions[0] + "**\n\nThe order of the beds.\n")

        // The field: one answer block.
        model.askClaude("Why the walk?")
        try await until("the answer") { ai.exchange.answer == "Because the walk comes first." }
        XCTAssertTrue(model.canAddClaudeAnswer)
        try await Task.sleep(for: .seconds(0.5))
        try shot(window, "phone-claude-answer")

        // Write It Up: a full-screen page; the draft becomes a note marked as Claude's.
        model.openPhoneWriteUp()
        XCTAssertTrue(model.showPhoneWriteUp)
        try await Task.sleep(for: .seconds(1))
        try shot(window, "phone-write-up-first")
        model.startDraft(brief: AppModel.writeUpBrief)
        try await until("the draft") { !model.draft.turns.isEmpty && !model.draft.isWorking }
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertEqual(model.draftEditor.text, "# Garden, Clean\n\nThe walk decides the beds.")
        try shot(window, "phone-write-up-draft")
        XCTAssertTrue(model.canKeepDraft)
        model.keepPhoneWriteUp()
        XCTAssertFalse(model.showPhoneWriteUp)
        XCTAssertFalse(model.showNotePanelSheet)
        try await until("the kept note") { model.openSheet.map { $0.path != "garden.md" } ?? false }
        let kept = try XCTUnwrap(model.openSheet?.path)
        XCTAssertTrue(model.isClaudeWritten(kept), "kept drafts are marked as Claude's")
        try await Task.sleep(for: .seconds(0.8))
    }
}
