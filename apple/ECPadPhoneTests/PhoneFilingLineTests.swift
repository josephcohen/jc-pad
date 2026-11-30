import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Claude's “Filed in … · Undo” on the iPhone (2026-11-14, B11): it shows in the footer's own row,
/// so the editor's frame and the caret stay where they were when it appears while he types, and
/// when it goes. The real `NotePane` in the host's scene, as tall as the space above the keyboard;
/// a temp library; `apple/build/snapshots/auto-filed-phone-hosted.png`.
@MainActor
final class PhoneFilingLineTests: XCTestCase {
    private var root: URL!

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    func testTheFilingLineNeverMovesTheEditorWithTheKeyboardUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-filing-line-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        let note = "# Buyer call\n\n" + (1...40).map { "Line \($0) of what the buyer said." }.joined(separator: "\n\n")
        try Data(note.utf8).write(to: root.appendingPathComponent("Work/call.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.isFocus = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; model.libraryAI.cancel() }
        // The space above the keyboard on an iPhone 17 Pro (the keyboard's avoidance gives the note this).
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 480)
        let host = UIHostingController(rootView: NotePane().environment(model).environment(\.phoneLayout, true)
            .environment(\.theme, .standard))
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        model.selectedSheet = "Work/call.md"
        // Opened here, after the library's opening: the editor's view comes with the next render.
        for _ in 0..<300 where model.editor.text != note || model.editor.textView == nil { try await Task.sleep(for: .milliseconds(10)) }
        let view = try XCTUnwrap(model.editor.textView)
        // Typing at the end, the caret on the last visible line.
        view.selectedRange = NSRange(location: (note as NSString).length, length: 0)
        try await Task.sleep(for: .milliseconds(300))
        view.layoutManager.ensureLayout(for: view.textContainer)
        view.contentOffset.y = max(0, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)

        func place() async throws -> (frame: CGRect, caret: CGRect) {
            try await Task.sleep(for: .milliseconds(500))
            host.view.layoutIfNeeded()
            let caret = view.caretRect(for: try XCTUnwrap(view.selectedTextRange).end)
            return (view.convert(view.bounds, to: window), view.convert(caret, to: window))
        }
        let before = try await place()
        model.autoFileNotices["Work/call.md"] = AutoFileNotice(key: "Work/call.md", from: "call.md", group: "Work")
        XCTAssertNotNil(model.autoFileNotice(for: "Work/call.md"), "the line shows (“Moved to Work · Undo”)")
        let shown = try await place()
        XCTAssertEqual(shown.frame, before.frame, "the editor's frame")
        XCTAssertEqual(shown.caret.minY, before.caret.minY, accuracy: 0.5, "the line being typed stays where it was")
        XCTAssertTrue(window.bounds.contains(CGPoint(x: shown.caret.midX, y: shown.caret.midY)), "the caret is on screen (\(shown.caret))")
        let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("auto-filed-phone-hosted.png"))
        model.autoFileNotices["Work/call.md"] = nil
        let gone = try await place()
        XCTAssertEqual(gone.frame, before.frame, "and when it goes")
    }
}
