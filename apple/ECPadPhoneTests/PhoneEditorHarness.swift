import UIKit
import XCTest
@testable import EC_Pad

/// The phone's editor in a window of the host app's scene: a real `UITextView` (TextKit 1,
/// non-contiguous layout, `MarkdownLayoutManager`) driven through `UITextInput` and the
/// delegate the way the software keyboard drives it (sequences recorded in the Simulator,
/// 2026-10-31). The view is as tall as the space above an open keyboard on an iPhone 17 Pro.
@MainActor
final class PhoneEditorHarness {
    let window: UIWindow
    let view: UITextView
    let controller: EditorController
    /// An `AppModel` on a temp library when the test needs autosave and the word count.
    private(set) var model: AppModel?
    private var root: URL?

    static let editorSize = CGSize(width: 402, height: 480)

    /// The editor alone, showing `text`.
    convenience init(_ text: String, loadBeforeView: Bool = false) throws {
        let controller = EditorController()
        if loadBeforeView { controller.load(text, editable: true) }
        try self.init(controller: controller)
        if !loadBeforeView { controller.load(text, editable: true) }
        settle()
    }

    /// A model on a temp library holding `text` at `path` (`note.md`; a project's Claude Code
    /// note opens from its project), its editor open on it.
    static func withModel(_ text: String, path: String = "note.md") async throws -> PhoneEditorHarness {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-\(UUID().uuidString)")
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        let project = path.split(separator: "/").prefix(2).joined(separator: "/")
        if ClaudeCodeNotes.isNotePath(path) {
            try Data(ProjectFile.initial(name: String(path.split(separator: "/")[1])).utf8)
                .write(to: root.appendingPathComponent(ProjectFile.path(folder: project)))
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        // Mark Up's Done hands pen marks to Claude: never a real request from a test (a test that
        // wants one gives a stand-in stream).
        model.markupRevisionRequest = { nil }
        let harness = try PhoneEditorHarness(controller: model.editor)
        harness.model = model
        harness.root = root
        await model.openLibrary(root, persist: false)
        if ClaudeCodeNotes.isNotePath(path) {
            for _ in 0..<200 where model.claudeCodeNote(path) == nil { try await Task.sleep(for: .milliseconds(10)) }
            model.openNote(path)
        } else {
            model.selectedSheet = path
        }
        for _ in 0..<200 where model.editor.text != text {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.editor.text, text, "the note opened")
        harness.settle()
        return harness
    }

    private init(controller: EditorController) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: scene.effectiveGeometry.coordinateSpace.bounds.size)
        self.controller = controller
        view = controller.makeTextView()
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        window.rootViewController = host
        view.frame = CGRect(origin: CGPoint(x: 0, y: 0), size: Self.editorSize)
        host.view.addSubview(view)
        window.makeKeyAndVisible()
    }

    func close() {
        view.resignFirstResponder()
        window.isHidden = true
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// Let layout, scrolling animations and the main queue run.
    func settle(_ seconds: TimeInterval = 0.05) {
        view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        view.layoutIfNeeded()
    }

    /// The caret at `location`, placed as a tap does (a selection change, no edit), with its line
    /// on screen as after the writer scrolled there (the text above it laid out on the way).
    func placeCaret(_ location: Int) {
        view.layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: location))
        let line = view.layoutManager.lineFragmentRect(
            forGlyphAt: view.layoutManager.glyphIndexForCharacter(at: max(0, location - 1)), effectiveRange: nil)
        let maxOffset = max(0, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
        view.contentOffset.y = min(maxOffset, max(0, line.midY + view.textContainerInset.top - view.bounds.height / 2))
        view.selectedRange = NSRange(location: location, length: 0)
        settle(0.3)
    }

    /// One key as the keyboard sends it: the delegate's `shouldChangeTextIn` decides (list Return,
    /// Tab), then UIKit inserts the text (programmatic `insertText` alone skips the delegate).
    func key(_ s: String) {
        if controller.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: s) {
            view.insertText(s)
        }
    }

    func type(_ s: String) {
        for ch in s { key(String(ch)) }
    }

    /// The vertical content offsets seen every frame for `seconds` (animations included).
    func offsets(for seconds: TimeInterval) -> [CGFloat] {
        var seen: [CGFloat] = [view.contentOffset.y]
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            seen.append(view.contentOffset.y)
        }
        return seen
    }

    /// The caret's rect in the view's visible coordinates (nil when there is no caret).
    var caretRectInViewport: CGRect? {
        guard let position = view.selectedTextRange?.end else { return nil }
        let rect = view.caretRect(for: position)
        return rect.offsetBy(dx: -view.contentOffset.x, dy: -view.contentOffset.y)
    }
}

/// A long note like the owner's: prose, headings, bullets and numbered lists (~46 KB).
enum PhoneNotes {
    static func long(endingWith tail: String = "") -> String {
        var parts = ["# Long note", ""]
        let words = "market plan team hire product launch meeting notes customer price model growth review idea journal week today"
            .split(separator: " ").map(String.init)
        var seed: UInt64 = 7
        func word() -> String {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return words[Int(seed >> 33) % words.count]
        }
        func sentence(_ n: Int) -> String { (0..<n).map { _ in word() }.joined(separator: " ") }
        var i = 0
        while parts.joined(separator: "\n").utf16.count < 46_000 {
            switch i % 6 {
            case 0: parts.append("## Section \(i)")
            case 1: parts += (0..<4).map { _ in "- " + sentence(8) }
            case 2: parts += (1...5).map { "\($0). " + sentence(7) }
            default: parts.append(sentence(70) + ".")
            }
            parts.append("")
            i += 1
        }
        return parts.joined(separator: "\n") + tail
    }
}
