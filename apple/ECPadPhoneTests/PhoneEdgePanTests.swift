import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Home's drawer swipe is a real left screen-edge pan (2026-11-14, B7), at the iPhone 17 Pro's
/// size and the Duo's outer display: on the screen's root view, on while Home shows, off under a
/// pushed note (the stack's own back swipe) and while the drawer is open. Taps and scrolls beside the edge are covered by
/// `PhoneHomeEdgeUITests` on the Simulator.
@MainActor
final class PhoneEdgePanTests: XCTestCase {
    private var root: URL!

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func edgePans(in view: UIView) -> [UIScreenEdgePanGestureRecognizer] {
        ((view.gestureRecognizers ?? []).compactMap { $0 as? UIScreenEdgePanGestureRecognizer })
            + view.subviews.flatMap { edgePans(in: $0) }
    }

    func testTheEdgePanIsOnOnlyWhereTheDrawerCanOpen() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-edge-pan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("# Note\n\nWords.\n".utf8).write(to: root.appendingPathComponent("note.md"))
        for size in [CGSize(width: 402, height: 874), CGSize(width: 466, height: 1012)] {
            let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
            window.frame = CGRect(origin: .zero, size: size)
            host.traitOverrides.horizontalSizeClass = .compact
            window.rootViewController = host
            window.makeKeyAndVisible()
            await model.openLibrary(root, persist: false)
            try await Task.sleep(for: .seconds(0.6))
            let tag = "\(Int(size.width))x\(Int(size.height))"

            // Ours (the stack's own back swipe is a private subclass), on a view as wide as the screen.
            let pans = edgePans(in: window).filter { type(of: $0) == UIScreenEdgePanGestureRecognizer.self }
            XCTAssertEqual(pans.count, 1, "\(tag): one screen-edge pan")
            XCTAssertEqual(pans.first?.view?.convert(pans.first?.view?.bounds ?? .zero, to: window).minX, 0)
            XCTAssertEqual(pans.first?.view?.bounds.width ?? 0, size.width, accuracy: 1, "\(tag): the whole width")
            XCTAssertTrue(pans.allSatisfy { $0.edges == .left }, "\(tag): from the left edge")
            XCTAssertTrue(pans.contains { $0.isEnabled }, "\(tag): on at Home")

            model.openFromDrawer("note.md")
            model.phoneShowDetail()
            try await Task.sleep(for: .seconds(0.8))
            XCTAssertFalse(pans.contains { $0.isEnabled }, "\(tag): off under a pushed note")

            model.phonePath = []
            try await Task.sleep(for: .seconds(0.8))
            XCTAssertTrue(pans.contains { $0.isEnabled }, "\(tag): on again at Home")
            window.isHidden = true
            model.libraryAI.cancel()
        }
    }
}
