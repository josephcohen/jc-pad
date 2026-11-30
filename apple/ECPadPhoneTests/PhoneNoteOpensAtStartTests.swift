import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// A freshly opened note shows its first line at its designed top on the iPhone, in the app's
/// own shell (`ContentView`, the note pushed), with the room above it off screen: a short note,
/// a long one, Focus and Typewriter. Temp libraries only.
@MainActor
final class PhoneNoteOpensAtStartTests: XCTestCase {
    private static let long = (0..<80).map { "Paragraph \($0) with enough words to wrap once or twice in the column." }
        .joined(separator: "\n\n")
    private static let notes: [(String, String)] = [
        ("short.md", "# Short note\n\nOne line under the title."),
        ("long.md", "# A long note\n\n" + long),
    ]

    private func settle(_ seconds: Double = 0.4) async throws { try await Task.sleep(for: .seconds(seconds)) }

    /// The first line's used box below the visible top, and the offset against the resting start.
    private func measure(_ model: AppModel, _ name: String, rests: Bool = true) throws -> CGFloat {
        let view = try XCTUnwrap(model.editor.textView as? EditorTextView)
        XCTAssertNotNil(view.window, "\(name): the note is on screen")
        view.layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
        let line = view.layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        let top = view.textContainerInset.top + line.minY - (view.contentOffset.y + view.adjustedContentInset.top)
        let rest = view.topRoom - view.adjustedContentInset.top
        print("phone first line [\(name)]: \(top) pt below the visible top; offset \(view.contentOffset.y), resting start \(rest)")
        if rests { XCTAssertEqual(view.contentOffset.y, rest, accuracy: 1, "\(name): rests at its start") }
        return top
    }

    func testAFreshlyOpenedNoteStartsAtItsStart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in Self.notes { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let savedFocus = model.isFocus
        let savedTypewriter = model.typewriterScrolling
        defer { model.isFocus = savedFocus; model.typewriterScrolling = savedTypewriter }
        model.isFocus = false
        model.typewriterScrolling = false

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        window.frame = CGRect(origin: .zero, size: CGSize(width: 402, height: 874))
        host.traitOverrides.horizontalSizeClass = .compact
        window.rootViewController = host
        window.makeKeyAndVisible()

        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.count < Self.notes.count { try await settle(0.01) }
        model.selectedSheet = "short.md"
        for _ in 0..<300 where model.editor.text != Self.notes[0].1 { try await settle(0.01) }
        XCTAssertTrue(model.usesPhoneStack, "PhoneShell is up")
        model.phoneShowDetail()
        try await settle(1)
        let short = try measure(model, "short, pushed")
        XCTAssertLessThan(short, 80, "the short note's first line near the top")

        model.selectedSheet = "long.md"
        for _ in 0..<300 where model.editor.text != Self.notes[1].1 { try await settle(0.01) }
        try await settle()
        XCTAssertLessThan(try measure(model, "long, opened in the view"), 80)

        model.isFocus = true
        try await settle()
        model.selectedSheet = "short.md"
        for _ in 0..<300 where model.editor.text != Self.notes[0].1 { try await settle(0.01) }
        try await settle()
        XCTAssertLessThan(try measure(model, "short, Focus"), 80)
        model.isFocus = false

        // Typewriter: no room above; the caret's line (the title) at the writing position.
        model.typewriterScrolling = true
        model.selectedSheet = "long.md"
        for _ in 0..<300 where model.editor.text != Self.notes[1].1 { try await settle(0.01) }
        try await settle()
        let view = try XCTUnwrap(model.editor.textView as? EditorTextView)
        XCTAssertEqual(view.topRoom, 0)
        XCTAssertGreaterThan(try measure(model, "long, Typewriter", rests: false), 200, "the first line at the writing position, not at the top")
    }
}
