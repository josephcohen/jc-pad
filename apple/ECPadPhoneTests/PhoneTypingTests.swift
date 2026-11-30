import UIKit
import XCTest
@testable import EC_Pad

/// Typing on the iPhone (2026-10-31, build 113: "pad writing is slow", "Cursor moving", a stray
/// `12.`). Each test drives the real text view the way the software keyboard does.
@MainActor
final class PhoneTypingTests: XCTestCase {
    func testHeadingLoadedBeforeViewStartsBeforeFirstVisibleLetter() throws {
        let editor = try PhoneEditorHarness("# Title\n\nBody", loadBeforeView: true)
        defer { editor.close() }
        editor.view.becomeFirstResponder()
        XCTAssertEqual(editor.view.selectedRange, NSRange(location: 2, length: 0))
        editor.type("A ")
        XCTAssertEqual(editor.controller.text, "# A Title\n\nBody")
    }

    func testFirstTitleTypingStartsAfterHiddenMarker() throws {
        for loadBeforeView in [false, true] {
            let editor = try PhoneEditorHarness(AppModel.newNoteContent, loadBeforeView: loadBeforeView)
            defer { editor.close() }
            editor.view.becomeFirstResponder()
            XCTAssertEqual(editor.view.selectedRange, NSRange(location: 2, length: 0), "load before view: \(loadBeforeView)")
            editor.type("ad")
            XCTAssertEqual(editor.controller.text, "# ad")
            XCTAssertEqual(editor.view.selectedRange, NSRange(location: 4, length: 0))
            XCTAssertEqual(editor.controller.storage.attribute(.mdHidden, at: 0, effectiveRange: nil) as? String, HiddenKind.prefix.rawValue)
        }
    }

    /// Return in a list at the end of a long note: the viewport stays with the caret. It flew to
    /// the title and back (contentOffset 10875 → 210 → 42841 on an iPhone Air, typing audit).
    func testReturnInAListKeepsTheViewportOnTheCaret() throws {
        let note = PhoneNotes.long(endingWith: "- first item")
        let editor = try PhoneEditorHarness(note)
        defer { editor.close() }
        editor.view.becomeFirstResponder()
        editor.placeCaret((note as NSString).length)
        let before = editor.view.contentOffset.y
        XCTAssertGreaterThan(before, 1000, "the end of the note is on screen")

        editor.key("\n")
        let afterReturn = editor.offsets(for: 0.8)
        XCTAssertTrue(editor.controller.text.hasSuffix("- first item\n- "), String(editor.controller.text.suffix(40)).debugDescription)
        let height = PhoneEditorHarness.editorSize.height
        XCTAssertGreaterThan(afterReturn.min() ?? 0, before - height, "Return scrolled away from the caret: \(afterReturn.min() ?? 0) from \(before)")
        let caret = try XCTUnwrap(editor.caretRectInViewport)
        XCTAssertTrue(caret.minY >= 0 && caret.maxY <= height, "the caret is visible after Return: \(caret)")

        editor.key("x")
        let afterKey = editor.offsets(for: 0.8)
        XCTAssertLessThan((afterKey.max() ?? 0) - (afterKey.min() ?? 0), height, "the next key did not fly the note back")
    }

    /// Return twice in a list mid-note, the item ending in bold: the second Return ends the list
    /// (the typing audit once saw an empty bullet left behind after `**bold`).
    func testReturnTwiceAfterBoldEndsTheListMidNote() throws {
        let head = PhoneNotes.long() + "\n- **bold"
        let editor = try PhoneEditorHarness(head + "\n\nAfter the list.")
        defer { editor.close() }
        editor.view.becomeFirstResponder()
        editor.placeCaret((head as NSString).length)
        editor.type("** text")
        editor.key("\n")
        XCTAssertTrue(editor.controller.text.hasSuffix("- **bold** text\n- \n\nAfter the list."))
        editor.key("\n")
        XCTAssertTrue(editor.controller.text.hasSuffix("- **bold** text\n\n\nAfter the list."),
                      String(editor.controller.text.suffix(40)).debugDescription)
        editor.type("Z")
        XCTAssertTrue(editor.controller.text.hasSuffix("- **bold** text\nZ\n\nAfter the list."),
                      String(editor.controller.text.suffix(40)).debugDescription)
    }

    /// The keyboard's gray inline prediction is marked text: never reported as the writer's edit.
    func testAnInlinePredictionIsNotAnEdit() throws {
        let editor = try PhoneEditorHarness("# Note\n\nThe weather is ")
        defer { editor.close() }
        editor.view.becomeFirstResponder()
        editor.placeCaret(editor.controller.storage.length)
        var changes = 0
        editor.controller.onChange = { changes += 1 }
        editor.type("beauti")
        XCTAssertEqual(changes, 6)
        // The prediction appears, then the next key replaces it (sequence seen in the Simulator).
        editor.view.setMarkedText("ful", selectedRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(changes, 6, "showing a prediction is not an edit")
        XCTAssertEqual(editor.controller.committedText, "# Note\n\nThe weather is beauti")
        editor.view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        editor.view.unmarkText()
        editor.key("f")
        XCTAssertEqual(editor.controller.committedText, "# Note\n\nThe weather is beautif")
        XCTAssertGreaterThan(changes, 6, "the typed key is reported")
    }

    /// The word count over the whole note waits for a pause instead of running on every key.
    func testTheWordCountWaitsForAPauseInTyping() async throws {
        let editor = try await PhoneEditorHarness.withModel(PhoneNotes.long())
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        editor.view.becomeFirstResponder()
        editor.placeCaret(editor.controller.storage.length)
        let words = model.stats.words
        XCTAssertGreaterThan(words, 5000)
        editor.type(" three more words")
        XCTAssertEqual(model.stats.words, words, "counted on a keystroke")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(model.stats.words, words + 3, "counted after the pause")
    }

    /// Main-thread time per keystroke (key, delegate, model, layout) in a 46 KB note with the model
    /// attached. Debug Simulator budget; the measured values are logged for the record.
    func testKeystrokeBudgetInALongNote() async throws {
        let editor = try await PhoneEditorHarness.withModel(PhoneNotes.long())
        defer { editor.close() }
        editor.view.becomeFirstResponder()
        let middle = (editor.controller.text as NSString).range(of: "## Section 30").location
        XCTAssertNotEqual(middle, NSNotFound)
        editor.placeCaret(middle - 1)
        var times: [Double] = []
        for ch in "the writer keeps typing a few sentences into the middle of a long note while the keyboard is up. " {
            let start = CFAbsoluteTimeGetCurrent()
            editor.key(String(ch))
            editor.view.layoutIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        let sorted = times.sorted()
        let median = sorted[sorted.count / 2], p95 = sorted[Int(Double(sorted.count) * 0.95)]
        print("PhoneTypingTests keystroke ms: median \(median) p95 \(p95) max \(sorted.last ?? 0)")
        XCTAssertLessThan(median, 4, "median keystroke \(median) ms")
        XCTAssertLessThan(p95, 12, "p95 keystroke \(p95) ms")
    }
}
