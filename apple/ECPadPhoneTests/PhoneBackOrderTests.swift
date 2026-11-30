import UIKit
import XCTest
@testable import EC_Pad

/// Back from a note just typed in (2026-11-14, B5): the note is saved as the detail leaves, so
/// Home's cards are in their new order on the pop's first frame instead of re-sorting under the
/// writer's eyes when the 600 ms autosave lands. Temp library only.
@MainActor
final class PhoneBackOrderTests: XCTestCase {
    private var root: URL!

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    func testTheNoteJustTypedInLeadsHomeTheMomentTheDetailLeaves() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-back-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Oldest first: c is the newest, a the oldest (Home's third card).
        for (index, name) in ["a", "b", "c"].enumerated() {
            let url = root.appendingPathComponent("\(name).md")
            try Data("# Note \(name)\n\nSome words.\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(index - 10) * 60)], ofItemAtPath: url.path)
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.usesPhoneStack = true
        // The note's text view, as on screen (typing marks the note unsaved through it).
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 600)
        let host = UIViewController()
        window.rootViewController = host
        let view = model.editor.makeTextView()
        view.frame = host.view.bounds
        host.view.addSubview(view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.homeRecentSheets.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.homeRecentSheets.map(\.path), ["c.md", "b.md", "a.md"])

        model.openFromDrawer("a.md")
        model.phoneShowDetail()
        for _ in 0..<300 where model.editor.text.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.phonePath, [.detail])
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "More", selecting: NSRange(location: end + 4, length: 0))

        model.phonePath = []   // Back, at once
        XCTAssertEqual(model.homeRecentSheets.first?.path, "a.md", "first on the pop's first frame")
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8).hasSuffix("More"), "saved")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(model.homeRecentSheets.first?.path, "a.md", "still first after the autosave would have landed")
        model.libraryAI.cancel()
    }
}
