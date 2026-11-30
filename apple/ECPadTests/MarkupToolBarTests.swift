import AppKit
import SwiftUI
import XCTest

/// The markup bar (2026-11-18): nine labeled tools in order, then Colour and Size, Delete only
/// with marks selected; rendered offscreen in light and dark to `apple/build/snapshots/`.
@MainActor
final class MarkupToolBarTests: XCTestCase {
    static func render<V: View>(_ view: V, size: NSSize, dark: Bool) throws -> (png: Data, host: NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.theme, .standard).environment(\.solidGlass, true)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        window.close()
        return (png, host)
    }

    func testTheBarLightAndDark() throws {
        for dark in [false, true] {
            let bar = MarkupToolBar(settings: MarkupToolSettings(tool: .arrow, color: .red, size: .medium))
                .background(Theme.standard.drawerBg.color)
            let (png, _) = try Self.render(bar, size: NSSize(width: 760, height: 60), dark: dark)
            XCTAssertGreaterThan(png.count, 2_000)
            let url = try EditorSnapshotTests.write(png, name: "markup-toolbar-mac-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        let selected = MarkupToolBar(settings: MarkupToolSettings(tool: .select, color: .blue, size: .large), hasSelection: true, editText: {})
            .background(Theme.standard.drawerBg.color)
        let (png, _) = try Self.render(selected, size: NSSize(width: 820, height: 60), dark: false)
        print("snapshot: \(try EditorSnapshotTests.write(png, name: "markup-toolbar-mac-selection").path)")
    }
}
