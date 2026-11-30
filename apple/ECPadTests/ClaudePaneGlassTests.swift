import AppKit
import SwiftUI
import XCTest

/// The Claude pane on the sidebar's see-through glass (Eddie, 2026-11-12: "re transparent, i like
/// this" of the sidebar and list column, beside a solid black pane). Offscreen rendering cannot
/// draw the behind-window material, so the glass shots put the pane over a busy test backdrop
/// standing in for the desktop: what shows through is everything the pane leaves clear.
/// `claude-pane-glass-{draft,polish}-{light,dark}.png`, and the solid fallback beside them.
@MainActor
final class ClaudePaneGlassTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-claude-glass-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var support: URL { root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support") }

    func testTheClaudePaneIsOnTheSidebarsGlass() async throws {
        // Measured on macOS 27 (Liquid Glass pixels of the sidebar); macOS 26 lays it out differently (JC Pad NOTES.md, Toolchain).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27 layout") }
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("# Bulk Sales\n\nRetailers want case packs of twelve; we ship sixes.\n".utf8)
            .write(to: library.appendingPathComponent("bulk-sales.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("pins.json") },
                             journalURL: { _ in self.support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.draft.cancel() }
        defer { try? FileManager.default.removeItem(at: support) }
        await model.openLibrary(library, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "bulk-sales.md"
        model.openClaudePane(.draft)
        XCTAssertTrue(model.isClaudePaneVisible)
        // "Write" is enabled here: in `window-claude-pane-glass-*` its label lands on nothing because
        // offscreen rendering cannot draw an enabled glass prominent button (the 2026-11-14 review
        // read it as a disabled one). The disabled capsule is measured in `GlassTests`.
        XCTAssertTrue(model.canDraft)

        let theme = Theme.standard
        let size = NSSize(width: theme.draftPaneMinWidth + 100, height: 560)
        // The process's first hosting of the segmented picker lays it out too wide (seen in
        // whichever shot came first, glass or solid): a warm-up render is thrown away.
        _ = GlassSnapshot.hosted(ClaudePane().environment(model), size: size, dark: false, solid: true)
        for dark in [false, true] {
            for solid in [false, true] {
                // A wallpaper-like test backdrop, never app UI.
                let backdrop = LinearGradient(colors: [.orange, .purple, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
                let pane = ClaudePane()
                    .ecGlass(.chrome, in: Rectangle(), solid: theme.mainBg)
                    .background(backdrop)
                    .environment(model)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let data = try XCTUnwrap(GlassSnapshot.hosted(pane, size: size, dark: dark, solid: solid))
                let name = "claude-pane-\(solid ? "solid" : "glass")-draft-\(dark ? "dark" : "light")"
                print("snapshot: \(try EditorSnapshotTests.write(data, name: name).path)")
            }
        }

        // In the window: with glass the pane's empty area is the sidebar's surface, not the note's
        // solid black/white; without glass (Reduce Transparency) it keeps the solid mainBg.
        for dark in [false, true] {
            let glass = try XCTUnwrap(GlassSnapshot.window(model, dark: dark, solid: false))
            let solid = try XCTUnwrap(GlassSnapshot.window(model, dark: dark, solid: true))
            print("snapshot: \(try EditorSnapshotTests.write(glass, name: "window-claude-pane-glass-\(dark ? "dark" : "light")").path)")
            let sidebar = try Self.pixel(glass, x: theme.sidebarWidth / 2, y: 600)
            XCTAssertEqual(try Self.pixel(glass, x: 1280 - 60, y: 600), sidebar, "the pane is on the sidebar's glass")
            let main = try Self.pixel(solid, x: 1280 - 60, y: 600)
            let ink = dark ? theme.mainBg.dark : theme.mainBg.light
            let rgb = [UInt8((ink >> 16) & 0xFF), UInt8((ink >> 8) & 0xFF), UInt8(ink & 0xFF)]
            XCTAssertEqual(main, rgb, "solid fallback unchanged")
            XCTAssertEqual(try Self.pixel(solid, x: 1280 - 60, y: 10), rgb, "…up to the title-bar strip")
            XCTAssertNotEqual(sidebar, main)
        }
    }

    /// The RGB at a point (in window points from the top left) of a window PNG.
    private static func pixel(_ png: Data, x: CGFloat, y: CGFloat) throws -> [UInt8] {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        let scale = CGFloat(rep.pixelsWide) / 1280
        let color = try XCTUnwrap(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        return [color.redComponent, color.greenComponent, color.blueComponent].map { UInt8(($0 * 255).rounded()) }
    }
}
