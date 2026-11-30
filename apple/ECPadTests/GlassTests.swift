import AppKit
import SwiftUI
import XCTest

/// The glass vocabulary (`Theme/ThemeGlass.swift`): Reduce Transparency and the snapshot switch
/// fall back to the solid fills from before the glass pass; the glass itself is never tinted.
@MainActor
final class GlassTests: XCTestCase {
    func testReduceTransparencyFallsBackToTheSolidFills() {
        for kind in GlassKind.allCases {
            XCTAssertEqual(Theme.glassFill(kind, reduceTransparency: true, solid: false), .solid(outlined: false), "\(kind)")
            XCTAssertEqual(Theme.glassFill(kind, reduceTransparency: false, solid: true), .solid(outlined: false), "\(kind)")
            XCTAssertEqual(Theme.glassFill(kind, floating: true, reduceTransparency: true, solid: false), .solid(outlined: true),
                           "a floating panel keeps an outline where its glass edge was")
        }
        // Glass: controls are interactive unless told otherwise; panels and chrome never are.
        XCTAssertEqual(Theme.glassFill(.control, reduceTransparency: false, solid: false), .glass(interactive: true))
        XCTAssertEqual(Theme.glassFill(.control, interactive: false, reduceTransparency: false, solid: false), .glass(interactive: false))
        XCTAssertEqual(Theme.glassFill(.panel, reduceTransparency: false, solid: false), .glass(interactive: false))
        XCTAssertEqual(Theme.glassFill(.chrome, floating: true, reduceTransparency: false, solid: false), .glass(interactive: false))

        // The solid fills are the surfaces from before the glass pass, light and dark.
        let t = Theme.standard
        let pairs: [(GlassKind, ThemeColor)] = [(.control, t.rowHighlight), (.panel, t.mainBg), (.chrome, t.drawerBg)]
        for (kind, color) in pairs {
            let fill = t.glassFallback(kind)
            XCTAssertEqual([fill.light, fill.dark, fill.highContrastLight, fill.highContrastDark],
                           [color.light, color.dark, color.highContrastLight, color.highContrastDark], "\(kind)")
        }
        XCTAssertEqual(t.glassPanelRadius, 16)
    }

    /// The same surfaces with glass (through `ImageRenderer`, which draws Liquid Glass; `cacheDisplay`
    /// does not) and solid: `glass-tokens-{glass,solid}-{light,dark}.png`.
    func testTokenSnapshots() throws {
        let theme = Theme.standard
        let size = NSSize(width: 560, height: 150)
        for dark in [false, true] {
            for solid in [false, true] {
                let view = HStack(spacing: theme.space5) {
                    Text("Panel").padding(theme.space5).ecGlass(.panel, in: theme.panelShape, floating: true)
                    Image(systemName: "sidebar.left").foregroundStyle(theme.iconFg.color)
                        .frame(width: theme.titleIconSize, height: theme.titleIconSize).titleGlyphSurface(hovering: false)
                    Text("Selected row").padding(.horizontal, theme.drawerRowPadX).frame(height: theme.drawerRowHeight)
                        .ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius), interactive: false)
                    Button("Write Draft") {}.primaryAction(theme)
                    Button("Insert") {}.secondaryAction().controlSize(.small)
                }
                .font(theme.ui(theme.uiSize))
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: size.width, height: size.height)
                .background(theme.drawerBg.color)
                let data = try XCTUnwrap(GlassSnapshot.render(view, size: size, dark: dark, solid: solid))
                _ = try EditorSnapshotTests.write(data, name: "glass-tokens-\(solid ? "solid" : "glass")-\(dark ? "dark" : "light")")
            }
        }
    }

    /// A disabled primary button keeps a readable label (Eddie, 2026-11-12: the Draft pane's
    /// Write Draft was a dark pill with no visible text). Glass and solid, light and dark:
    /// `primary-action-{glass,solid}-{light,dark}.png`, enabled beside disabled, small and large.
    func testADisabledPrimaryActionKeepsAReadableLabel() throws {
        let t = Theme.standard
        // Enabling it never moves the layout: the disabled capsule is the glass button's size.
        for large in [false, true] {
            let sizes = [false, true].map { disabled in
                let host = NSHostingView(rootView: Button("Write Draft") {}.primaryAction(t, large: large).disabled(disabled)
                    .environment(\.theme, t))
                return host.fittingSize
            }
            XCTAssertEqual(sizes[0], sizes[1], "large: \(large)")
        }
        let size = NSSize(width: 420, height: 160)
        for dark in [false, true] {
            for solid in [false, true] {
                let view = VStack(alignment: .leading, spacing: t.space5) {
                    ForEach([false, true], id: \.self) { large in
                        HStack(spacing: t.space5) {
                            Button("Write Draft") {}.primaryAction(t, large: large)
                            Button("Write Draft") {}.primaryAction(t, large: large).disabled(true)
                            Text("⌘↩").font(t.ui(t.uiSizeSm)).foregroundStyle(t.textMuted.color)
                        }
                    }
                }
                .padding(t.space5)
                .font(t.ui(t.uiSize))
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(t.mainBg.color)
                // AppKit draws the buttons (`ImageRenderer` leaves NSButton-backed controls out).
                let data = try XCTUnwrap(GlassSnapshot.hosted(view, size: size, dark: dark, solid: solid))
                print("snapshot: \(try EditorSnapshotTests.write(data, name: "primary-action-\(solid ? "solid" : "glass")-\(dark ? "dark" : "light")").path)")
            }
        }
    }

    /// Measured on the render, not the tokens: a disabled primary, glass or solid, small or large,
    /// light or dark, is a visible capsule whose label reaches 4.5:1 on it (the Unlock button
    /// measured 1.9:1 without glass, 2026-11-14); enabled without glass it is an ink capsule, never
    /// the system accent. (Offscreen rendering cannot draw an enabled glass prominent button.)
    func testPrimaryActionContrastOnTheRender() throws {
        let t = Theme.standard
        for dark in [false, true] {
            for solid in [false, true] {
                for large in [false, true] {
                    for enabled in solid ? [false, true] : [false] {
                        let label = "dark \(dark) solid \(solid) large \(large) enabled \(enabled)"
                        let size = NSSize(width: 200, height: 60)
                        let view = Button("Unlock") {}.primaryAction(t, large: large).disabled(!enabled)
                            .frame(width: size.width, height: size.height)
                            .background(t.mainBg.color)
                        let data = try XCTUnwrap(GlassSnapshot.hosted(view, size: size, dark: dark, solid: solid))
                        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
                        let scale = CGFloat(rep.pixelsWide) / size.width
                        func luminance(_ x: Int, _ y: Int) -> Double {
                            // The bitmap's own samples (the window's sRGB values): converting them
                            // with `usingColorSpace` reads them through another gamma.
                            guard let c = rep.colorAt(x: x, y: y) else { return 0 }
                            func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                            return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
                        }
                        func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
                        let midY = Int(size.height / 2 * scale)
                        let page = luminance(2, midY)
                        // The capsule: the first pixel from the left that differs from the page.
                        let left = try XCTUnwrap((0..<rep.pixelsWide).first { abs(luminance($0, midY) - page) > 0.005 }, "no capsule: \(label)")
                        let fill = luminance(left + Int(4 * scale), midY)
                        let fillColor = try XCTUnwrap(rep.colorAt(x: left + Int(4 * scale), y: midY))
                        // The label: the pixel inside the capsule farthest from its fill.
                        let height = Int((large ? t.largeControlHeight : t.smallControlHeight) * scale)
                        var strongest = 0.0
                        for y in (midY - height / 3)...(midY + height / 3) {
                            for x in left..<(left + Int(120 * scale)) where x < rep.pixelsWide {
                                strongest = max(strongest, ratio(luminance(x, y), fill))
                            }
                        }
                        print("primary contrast \(label): \(String(format: "%.2f", strongest))")
                        XCTAssertGreaterThanOrEqual(strongest, 4.5, label)
                        let spread = max(fillColor.redComponent, fillColor.greenComponent, fillColor.blueComponent)
                            - min(fillColor.redComponent, fillColor.greenComponent, fillColor.blueComponent)
                        XCTAssertLessThan(spread, 0.02, "monochrome, never the system accent: \(label)")
                        if enabled {
                            let ink = dark ? t.accent.dark : t.accent.light
                            XCTAssertEqual(Int((fillColor.redComponent * 255).rounded()), Int((ink >> 16) & 0xFF), accuracy: 2, "an ink fill: \(label)")
                        } else {
                            let quiet = dark ? t.rowHighlight.dark : t.rowHighlight.light
                            XCTAssertEqual(Int((fillColor.redComponent * 255).rounded()), Int((quiet >> 16) & 0xFF), accuracy: 2, "a rowHighlight capsule: \(label)")
                        }
                    }
                }
            }
        }
    }
}

/// Offscreen rendering for the glass pass. `render` goes through `ImageRenderer`, which draws an
/// approximation of Liquid Glass (shadow, rim, the ink prominent buttons) but not AppKit-backed
/// views (the editor's NSTextView); `window` is the whole `ContentView` in an offscreen window via
/// `cacheDisplay`, which draws the editor but no glass (glass surfaces come out empty).
@MainActor
enum GlassSnapshot {
    static func render<V: View>(_ view: V, size: NSSize, dark: Bool, solid: Bool) -> Data? {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view
                .environment(\.theme, .standard)
                .environment(\.solidGlass, solid)
                .environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: size.width, height: size.height))
            renderer.scale = 2
            guard let image = renderer.cgImage else { return }
            data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
        return data
    }

    /// `view` in an offscreen borderless window via `cacheDisplay`: AppKit-backed controls (buttons,
    /// fields) draw, glass surfaces come out empty.
    static func hosted<V: View>(_ view: V, size: NSSize, dark: Bool, solid: Bool) -> Data? {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view
            .environment(\.theme, .standard)
            .environment(\.solidGlass, solid)
            .frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    static func window(_ model: AppModel, dark: Bool, solid: Bool, size: NSSize = NSSize(width: 1280, height: 800)) -> Data? {
        let root = ContentView()
            .environment(model)
            .environment(\.theme, .standard)
            .environment(\.solidGlass, solid)
            .environment(\.lockAutoPrompt, false)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentViewController = controller
        window.setContentSize(size)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
