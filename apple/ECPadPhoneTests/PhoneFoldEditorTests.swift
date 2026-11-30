import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// iPhone Duo (2026-11-06): folding or unfolding swaps `PhoneShell` for the split, and SwiftUI
/// makes a new `UITextView` on the same storage. The writer keeps the caret, the text on screen
/// and the keyboard. Real text views in the host app's scene; temp libraries only.
@MainActor
final class PhoneFoldEditorTests: XCTestCase {
    /// The outer display (compact) and the inner display (regular in every pose).
    static let outer = CGSize(width: 466, height: 678)
    static let inner = CGSize(width: 669, height: 951)

    private func settle(_ seconds: Double = 0.3) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    /// A new view of the same loaded note takes the old one's place; a fresh load still starts at the top.
    func testANewViewOfTheSameNoteKeepsTheCaretScrollAndKeyboard() async throws {
        let note = PhoneNotes.long()
        let editor = try PhoneEditorHarness(note)
        defer { editor.close() }
        editor.view.becomeFirstResponder()
        try await settle(0.6)   // the keyboard's insets land (its animation moves the content)
        editor.placeCaret((note as NSString).length * 2 / 3)
        try await settle()
        let selection = editor.view.selectedRange
        let offset = editor.view.contentOffset.y
        let before = editor.controller.place(of: editor.view)
        XCTAssertGreaterThan(offset, 1000, "scrolled deep into the note")
        XCTAssertTrue(editor.view.isFirstResponder)

        let host = try XCTUnwrap(editor.view.superview)
        let replacement = editor.controller.makeTextView()
        XCTAssertFalse(replacement === editor.view)
        replacement.frame = editor.view.frame
        host.addSubview(replacement)
        editor.view.removeFromSuperview()
        replacement.layoutIfNeeded()
        try await settle()
        XCTAssertEqual(replacement.selectedRange, selection, "the caret")
        // The place is restored by text (the same line at the top, at the same offset below its
        // top), not by raw content offset: the old view's layout above that line may still have
        // been estimated (non-contiguous layout), so the same line can sit at another y.
        let after = editor.controller.place(of: replacement)
        XCTAssertLessThan(abs(after.topCharacter - before.topCharacter), 200, "the same text at the top (\(after.topCharacter) vs \(before.topCharacter))")
        XCTAssertEqual(after.topOffset, before.topOffset, accuracy: 1, "the same offset below that line")
        XCTAssertGreaterThan(replacement.contentOffset.y, 1000, "still deep in the note")
        XCTAssertTrue(replacement.isFirstResponder, "the keyboard")

        // Another note: today's start (the caret after the hidden `# `, the first line at its padding).
        editor.controller.load("# Other\n\n" + PhoneNotes.long(), editable: true)
        replacement.layoutIfNeeded()
        let start = replacement.contentOffset.y
        let fresh = editor.controller.makeTextView()
        fresh.frame = replacement.frame
        host.addSubview(fresh)
        replacement.removeFromSuperview()
        fresh.layoutIfNeeded()
        try await settle()
        XCTAssertEqual(fresh.selectedRange, NSRange(location: 2, length: 0), "a loaded note starts at its title")
        XCTAssertEqual(fresh.contentOffset.y, start, accuracy: 1, "the first line at its padding, as a load leaves it")
    }

    /// Back, then the same note pushed again: the old view has left the window, so the new one
    /// opens at the note's start as before (only a swap on screen carries the place).
    func testTheSameNotePushedAgainAfterBackStartsAtTheTop() async throws {
        let note = PhoneNotes.long()
        let editor = try PhoneEditorHarness(note)
        defer { editor.close() }
        editor.placeCaret((note as NSString).length * 2 / 3)
        let host = try XCTUnwrap(editor.view.superview)
        editor.view.removeFromSuperview()
        let again = editor.controller.makeTextView()
        again.frame = editor.view.frame
        host.addSubview(again)
        again.layoutIfNeeded()
        try await settle()
        XCTAssertEqual(again.selectedRange, NSRange(location: 2, length: 0), "the title, after its hidden `# `")
        XCTAssertLessThan(again.contentOffset.y, 300, "the first line at its padding")
        XCTAssertFalse(again.isFirstResponder)
    }

    /// The real shell swap: `ContentView` from the outer display (compact: `PhoneShell`, the note
    /// pushed) to the inner display (regular: the split) and back, with the sidebar open beside the
    /// note and closed. Each sets the remembered sidebar state itself (`ecpad.drawerOpen`): it used
    /// to come from whichever test ran before, and with the sidebar open the split resized the note
    /// after its place was taken and UITextView threw it back near the top (2026-11-14).
    func testFoldingKeepsTheNoteCaretAndKeyboard() async throws {
        try await fold(sidebarOpen: true)
    }

    func testFoldingKeepsTheNoteCaretAndKeyboardWithTheSidebarClosed() async throws {
        try await fold(sidebarOpen: false)
    }

    private func fold(sidebarOpen: Bool) async throws {
        let saved = UserDefaults.standard.object(forKey: AppModel.drawerKey)
        UserDefaults.standard.set(sidebarOpen, forKey: AppModel.drawerKey)
        defer { UserDefaults.standard.set(saved, forKey: AppModel.drawerKey) }
        let note = PhoneNotes.long()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-fold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        // The Duo's scene changes size class in UIKit, which SwiftUI's environment and
        // NavigationSplitView's UISplitViewController both follow.
        func display(_ size: CGSize, _ sizeClass: UIUserInterfaceSizeClass) {
            window.frame = CGRect(origin: .zero, size: size)
            host.traitOverrides.horizontalSizeClass = sizeClass
            host.traitOverrides.verticalSizeClass = .regular
        }
        display(Self.outer, .compact)
        window.rootViewController = host
        window.makeKeyAndVisible()

        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.editor.text != note { try await settle(0.01) }
        XCTAssertEqual(model.editor.text, note, "the note opened")
        try await settle()
        XCTAssertTrue(model.usesPhoneStack, "PhoneShell is up")
        model.phoneShowDetail()
        try await settle(1)
        let phoneView = try XCTUnwrap(model.editor.textView)
        XCTAssertNotNil(phoneView.window, "the note is pushed")

        phoneView.becomeFirstResponder()
        try await settle()   // the keyboard's insets
        // Scrolled to the middle of the note with the caret there, as the writer left it (UITextView
        // may put back its own recorded offset while it settles, so the scroll is repeated until it holds).
        let caret = (note as NSString).length / 2
        let lm = phoneView.layoutManager
        lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: caret))
        phoneView.selectedRange = NSRange(location: caret, length: 0)
        for _ in 0..<5 where model.editor.place(of: phoneView).topCharacter < 1000 {
            let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: caret), effectiveRange: nil)
            phoneView.contentOffset.y = line.midY + phoneView.textContainerInset.top - phoneView.bounds.height / 2
            try await settle()
        }
        let selection = phoneView.selectedRange
        let before = model.editor.place(of: phoneView)
        XCTAssertTrue(phoneView.isFirstResponder)
        XCTAssertTrue(model.editorIsFirstResponder, "Edit mode")
        XCTAssertGreaterThan(before.topCharacter, 1000)

        // Open the phone: the inner display is regular × regular.
        display(Self.inner, .regular)
        try await settle(1)
        let splitView = try XCTUnwrap(model.editor.textView)
        XCTAssertFalse(splitView === phoneView, "the split made its own view")
        XCTAssertNotNil(splitView.window)
        XCTAssertFalse(model.usesPhoneStack)
        XCTAssertEqual(splitView.selectedRange, selection, "the caret")
        XCTAssertTrue(splitView.isFirstResponder, "the keyboard")
        XCTAssertTrue(model.editorIsFirstResponder, "still in Edit mode")
        let opened = model.editor.place(of: splitView)
        XCTAssertLessThan(abs(opened.topCharacter - before.topCharacter), 200, "the same text at the top (\(opened.topCharacter) vs \(before.topCharacter))")
        let split = Self.find(UISplitViewController.self, in: host)
        XCTAssertEqual(split?.isCollapsed, false, "three columns on the inner display")
        XCTAssertTrue(splitView.layoutManager.textStorage === model.editor.storage, "the view on screen shows the note")
        print("fold: split collapsed=\(split?.isCollapsed.description ?? "none"), note column \(splitView.bounds.width) pt, top \(before.topCharacter) → \(opened.topCharacter)")

        // Close it again: the outer display, the note pushed over Home.
        display(Self.outer, .compact)
        try await settle(1)
        let phoneAgain = try XCTUnwrap(model.editor.textView)
        XCTAssertFalse(phoneAgain === splitView)
        XCTAssertTrue(model.usesPhoneStack)
        XCTAssertEqual(model.phonePath.last, .detail, "the note stays on screen")
        XCTAssertNotNil(phoneAgain.window)
        XCTAssertTrue(phoneAgain.layoutManager.textStorage === model.editor.storage)
        XCTAssertEqual(phoneAgain.selectedRange, selection, "the caret")
        XCTAssertTrue(phoneAgain.isFirstResponder, "the keyboard")
        let closed = model.editor.place(of: phoneAgain)
        XCTAssertLessThan(abs(closed.topCharacter - before.topCharacter), 200, "the same text at the top (\(closed.topCharacter) vs \(before.topCharacter))")
        phoneAgain.resignFirstResponder()
    }

    private static func find<T: UIViewController>(_ type: T.Type, in controller: UIViewController) -> T? {
        if let match = controller as? T { return match }
        for child in controller.children { if let match = find(type, in: child) { return match } }
        return controller.presentedViewController.flatMap { find(type, in: $0) }
    }
}
