import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Nothing under an open note re-runs (2026-11-14, B6): with a note pushed over Home on the iPhone,
/// typing, the autosave and the keyboard coming up leave Home's body and the library drawer's
/// alone. The real `PhoneShell` (compact `ContentView`) on a temp library, in the host's scene.
@MainActor
final class PhoneQuietUnderNoteTests: XCTestCase {
    private var root: URL!
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func settle(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    func testTypingTheAutosaveAndTheKeyboardDontReRunHomeOrTheDrawer() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-quiet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] {
            try Data("# Note \(name)\n\nSome words.\n".utf8).write(to: root.appendingPathComponent("\(name).md"))
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        host.traitOverrides.horizontalSizeClass = .compact
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.homeCards().total < 3 { try await settle(0.01) }
        try await settle(0.5)
        XCTAssertTrue(model.usesPhoneStack, "the iPhone shell")
        XCTAssertGreaterThan(RenderCounter.home(model), 0, "Home drew")

        model.openFromDrawer("a.md")
        model.phoneShowDetail()
        for _ in 0..<300 where model.editor.text.isEmpty { try await settle(0.01) }
        try await settle(1)
        let home = RenderCounter.home(model), drawer = RenderCounter.phoneDrawer(model)

        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "Typed", selecting: NSRange(location: end + 5, length: 0))
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        try await settle(1)   // the 600 ms autosave lands
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8).hasSuffix("Typed"), "saved")
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        try await settle(0.3)
        XCTAssertEqual(RenderCounter.home(model), home, "Home's body under the note")
        XCTAssertEqual(RenderCounter.phoneDrawer(model), drawer, "the drawer's body under the note")

        // Back: Home shows the note first at once.
        model.phonePath = []
        try await settle(0.6)
        XCTAssertEqual(model.homeCards().paths.first, "a.md")
        XCTAssertGreaterThan(RenderCounter.home(model), home, "Home drew again on the pop")
        model.libraryAI.cancel()
    }
}
