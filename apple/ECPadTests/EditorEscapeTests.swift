import AppKit
import XCTest

/// Escape in the Mac editor with nothing to dismiss (2026-11-17: the installed app logged
/// `NSInvalidArgumentException` under `EditorTextView.cancelOperation(_:)`): NSTextView and
/// NSResponder have no `cancelOperation:` of their own on this macOS, so the editor's override
/// must never call `super`; it passes Escape up the responder chain to whatever handles it.
@MainActor
final class EditorEscapeTests: XCTestCase {
    /// Something up the chain that handles Escape (a sheet, a panel).
    private final class EscapeCatcher: NSResponder {
        var escapes = 0
        override func cancelOperation(_ sender: Any?) { escapes += 1 }
    }

    func testTheSuperclassHasNoCancelOperation() {
        // Why `super.cancelOperation` raised: AppKit only declares it (NSStandardKeyBindingResponding).
        XCTAssertFalse(NSTextView.instancesRespond(to: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(NSResponder.instancesRespond(to: #selector(NSResponder.cancelOperation(_:))))
    }

    func testEscapeWithNothingToDismissDoesNotRaiseAndReachesTheChain() throws {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        controller.load("# Note\n\nWords.", editable: true)
        let textView = try XCTUnwrap(controller.textView as? EditorTextView)
        XCTAssertNil(controller.onEscape)
        XCTAssertFalse(controller.selectionBar.isVisible)

        // Nothing up the chain handles it: before the fix this raised (unrecognized selector).
        textView.cancelOperation(nil)
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        // Something up the chain does: it gets Escape, once per press.
        let catcher = EscapeCatcher()
        scroll.nextResponder = catcher
        textView.cancelOperation(nil)
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(catcher.escapes, 2)

        // The editor's own handler (Focus) takes it first and stops it there.
        var handled = 0
        controller.onEscape = { handled += 1; return true }
        textView.cancelOperation(nil)
        XCTAssertEqual(handled, 1)
        XCTAssertEqual(catcher.escapes, 2)
    }
}
