import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Tap targets drawn by iOS (2026-11-14): the Mark Up review's Accept, Edit and Reject, and the
/// selection bar, at the iPhone's and the Duo's outer widths. Renders in `apple/build/snapshots/ios/`.
@MainActor
final class PhoneTapTargetTests: XCTestCase {
    private func height<V: View>(_ view: V) -> CGFloat {
        let host = UIHostingController(rootView: view.environment(\.theme, .standard))
        return host.sizeThatFits(in: CGSize(width: 400, height: CGFloat.greatestFiniteMagnitude)).height
    }

    /// Each review action is at least 44 pt tall on iOS, its face as well as its hit area.
    func testTheMarkupReviewActionsAreFullTapTargets() async throws {
        for title in ["Accept", "Edit", "Reject"] {
            XCTAssertGreaterThanOrEqual(height(Button(title) {}.markupReviewAction(primary: title == "Accept")), 44, title)
        }
        print("review action face: \(height(Button("Reject") {}.secondaryAction().controlSize(.large))) pt (bordered, large, no frame)")
        XCTAssertEqual(MarkupReviewAction.spacing(.standard), Theme.standard.space4, "12 pt apart")

        let model = AppModel(lock: AppLock(enabled: false))
        let note = "# Field notes\n\nThe first paragraph has enough words to stand on its own and receive a handwritten correction.\n\nThe second paragraph is deliberately short."
        model.markup.reviewPackage = MarkupPackage.make(id: "abc123", notePath: "Ideas/field-notes.md", text: note, created: Date(timeIntervalSince1970: 1_790_000_000))
        model.markup.summary = "I read the request to tighten the opening and expand why the short paragraph matters."
        model.markup.replaceProposals([
            MarkupEdit(paragraph: "¶2", understoodMark: "tighten this", original: "The first paragraph has enough words to stand on its own and receive a handwritten correction.",
                       revised: "The first paragraph stands on its own and is ready for correction.", kind: .edit, rationale: "Removes repetition."),
            MarkupEdit(paragraph: "¶3", understoodMark: "say more", original: "The second paragraph is deliberately short.",
                       revised: "The second paragraph is deliberately short so it can provide a clear contrast.", kind: .elaborate, rationale: "Explains the implied purpose."),
        ])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (name, size) in [("iphone", PhoneScreenShell.Display.iphone.size), ("duo-outer", PhoneScreenShell.Display.duoOuter.size)] {
            for dark in [false, true] {
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: size)
                window.overrideUserInterfaceStyle = dark ? .dark : .light
                let host = UIHostingController(rootView: MarkupReviewView().environment(model).environment(\.theme, .standard))
                host.traitOverrides.horizontalSizeClass = .compact
                window.rootViewController = host
                window.makeKeyAndVisible()
                try await Task.sleep(for: .seconds(1))
                Self.write(window, name: "ios-markup-review-\(name)-\(dark ? "dark" : "light")")
                window.isHidden = true
            }
        }
    }

    /// The selection bar on iOS: 44 pt tall with 32 pt buttons, every control on screen without
    /// scrolling at the iPhone's 402 pt and the Duo's 466 pt outer display, and never over the
    /// selected line (above it, or below the first line).
    func testTheSelectionBarIsATouchRowThatFitsAndClearsTheSelection() async throws {
        let text = "# Field notes\n\nThe first paragraph has enough words to stand on its own.\n\nA second paragraph sits lower down the page for a selection in the middle of the screen.\n\nThird."
        let harness = try await PhoneEditorHarness.withModel(text)
        defer { harness.close() }
        XCTAssertEqual(Theme.standard.selectionBarHeight, 44)
        XCTAssertEqual(Theme.standard.selectionBarButtonWidth, 32)
        for width in [PhoneScreenShell.Display.iphone.size.width, PhoneScreenShell.Display.duoOuter.size.width] {
            harness.view.frame = CGRect(x: 0, y: 0, width: width, height: PhoneEditorHarness.editorSize.height)
            harness.settle(0.2)
            for word in ["Field", "second"] {
                let range = (text as NSString).range(of: word)
                harness.view.becomeFirstResponder()
                harness.view.selectedRange = range
                harness.controller.selectionBar.selectionChanged()
                try await Task.sleep(for: .seconds(0.6))
                harness.settle()
                XCTAssertTrue(harness.controller.selectionBar.isVisible, "\(word) at \(width)")
                let bar = try XCTUnwrap(harness.view.subviews.first { NSStringFromClass(type(of: $0)).contains("HostingView") && !$0.isHidden })
                let anchor = try XCTUnwrap(harness.controller.selectionAnchorRect())
                let viewport = harness.view.bounds.inset(by: harness.view.adjustedContentInset)
                print("selection bar \(word) at \(width): \(bar.frame), anchor \(anchor), viewport \(viewport)")
                XCTAssertEqual(bar.frame.height, 44, accuracy: 0.5)
                XCTAssertLessThanOrEqual(bar.frame.width, viewport.width)
                XCTAssertGreaterThanOrEqual(bar.frame.minX, viewport.minX)
                XCTAssertFalse(bar.frame.intersects(anchor), "\(word) at \(width): the bar never covers the selected line")
                let scroll = PhoneScreenShellViews.all(bar).compactMap { $0 as? UIScrollView }.first
                print("selection bar row \(word) at \(width): content \(scroll?.contentSize.width ?? -1) in \(scroll?.bounds.width ?? -1)")
                if let scroll {
                    XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 0.5,
                                             "\(width): every control shows without scrolling (\(scroll.contentSize.width) in \(scroll.bounds.width))")
                }
                if word == "second" { Self.write(harness.window, name: "ios-selection-bar-\(Int(width))") }
                harness.view.selectedRange = NSRange(location: 0, length: 0)
                harness.settle(0.1)
            }
        }
    }

    static func write(_ window: UIWindow, name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? FileManager.default.createDirectory(at: PhoneScreenShell.directory, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: PhoneScreenShell.directory.appendingPathComponent("\(name).png"))
    }
}

enum PhoneScreenShellViews {
    static func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
}
