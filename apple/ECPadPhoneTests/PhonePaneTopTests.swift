import UIKit
import XCTest
@testable import EC_Pad

/// Write It Up on the phone (`PhoneWriteUpView`'s `draftEditor`, `staysAtStart`): the document's
/// first line sits at the pane's top padding whatever it is, as it streams in and once finished.
@MainActor
final class PhonePaneTopTests: XCTestCase {
    private func host(_ controller: EditorController) throws -> (UIWindow, UITextView) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: scene.effectiveGeometry.coordinateSpace.bounds.size)
        let view = controller.makeTextView()
        let root = UIViewController()
        window.rootViewController = root
        view.frame = CGRect(origin: .zero, size: CGSize(width: 402, height: 600))
        root.view.addSubview(view)
        window.makeKeyAndVisible()
        // The scene's own window gets the keys back (later tests read the app's split view).
        addTeardownBlock { @MainActor in
            window.isHidden = true
            previous?.makeKeyAndVisible()
        }
        return (window, view)
    }

    private func settle(_ view: UITextView) {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        view.layoutIfNeeded()
    }

    /// The first line's used box below the visible top.
    private func firstLineTop(_ controller: EditorController, _ view: UITextView) -> CGFloat {
        view.layoutManager.ensureLayout(for: view.textContainer)
        let line = view.layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        return view.textContainerInset.top + line.minY - (view.contentOffset.y + view.adjustedContentInset.top)
    }

    func testTheWriteUpsFirstLineSitsAtTheTopWhateverItIs() throws {
        let model = AppModel(lock: AppLock(enabled: false))
        let editor = model.draftEditor
        XCTAssertTrue(editor.staysAtStart)
        let (_, view) = try host(editor)
        let pad = Theme.standard.draftPaneEditorPadTop
        for (name, text) in [("###", "### What this memo is about\n\nBody."), ("#", "# Board Memo\n\nBody."), ("plain", "Fundraising is slow.\n\nBody.")] {
            editor.load(text, editable: false)
            settle(view)
            let top = firstLineTop(editor, view)
            print("phone first line \(name): \(top) pt below the top")
            XCTAssertEqual(top, pad, accuracy: 2, name)
        }
        // Streaming in: the first piece is a heading; the finished document replaces the stream.
        let reply = "# Board Memo\n\n### Where we are\n\nFundraising is slow this quarter.\n\n## Next\n\nThe bridge round."
        editor.load("", editable: false)
        settle(view)
        var tops: [CGFloat] = []
        for end in stride(from: 3, through: (reply as NSString).length, by: 9) {
            editor.appendStreamed((reply as NSString).substring(to: end))
            settle(view)
            tops.append(firstLineTop(editor, view))
        }
        editor.appendStreamed(reply)
        editor.showStreamed(reply.trimmingCharacters(in: .whitespacesAndNewlines))
        settle(view)
        XCTAssertTrue(tops.allSatisfy { abs($0 - pad) <= 2 }, "while it streams: \(tops)")
        XCTAssertEqual(firstLineTop(editor, view), pad, accuracy: 2, "finished")
    }
}
