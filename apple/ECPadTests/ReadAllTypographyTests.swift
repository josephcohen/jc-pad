import AppKit
import SwiftUI
import XCTest

/// Read All (and History) read in the editor's typography: its line height (1.55 of the size),
/// its bold heading ladder and an ink link, not system blue (2026-11-14 review: the spacing
/// computed `1.55 - 17`, so wrapped lines sat 20 pt apart, and headings were 20/19/18 semibold).
/// PNGs: `read-all-type-{mac,iphone}-{light,dark}.png`.
@MainActor
final class ReadAllTypographyTests: XCTestCase {
    private let theme = Theme.standard

    func testTheLineSpacingGivesTheEditorsLineHeight() {
        let body = theme.editorFont(size: theme.editorSize)
        let spacing = Theme.lineSpacing(body, multiple: theme.editorLineHeight)
        XCTAssertEqual(Theme.naturalLineHeight(body) + spacing, theme.editorSize * theme.editorLineHeight, accuracy: 0.01)
        XCTAssertGreaterThan(spacing, 4, "Helvetica Neue 17: about 20.8 pt natural, 26.35 pt with the spacing")
        XCTAssertEqual(theme.headingScale(1), theme.h1Size)
        XCTAssertEqual(theme.headingScale(3), theme.h3Size)
        XCTAssertEqual(theme.headingScale(5), theme.h4Size)
    }

    private static let document: ProjectReadAllDocument = {
        let day = Date(timeIntervalSince1970: 1_792_000_000)
        let long = "There was more choice in the pause than I expected, and the week had room to notice the pattern "
            + "before it set the tone again, which is the whole reason for writing it down at all."
        return ProjectReadAllDocument(sections: [
            .init(path: "october-12.md", title: "Looking ahead", day: "2026-10-12", date: day,
                  content: "## What came up\n\n\(long)\n\n[Granola](https://granola.ai/example) notes from the session.")
        ], months: [.init(key: "2026-10", title: "October 2026", firstPath: "october-12.md")])
    }()

    private func render(width: CGFloat, phone: Bool, dark: Bool) throws -> NSBitmapImageRep {
        let model = AppModel(lock: AppLock(enabled: false))
        let size = NSSize(width: width, height: 700)
        let view = ProjectReadAllView(folder: "Projects/Therapy", document: Self.document).environment(model)
            .environment(\.phoneLayout, phone).environment(\.theme, .standard).environment(\.solidGlass, true)
            .frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        var rep: NSBitmapImageRep?
        appearance.performAsCurrentDrawingAppearance {
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            rep = bitmap
        }
        window.close()
        let image = try XCTUnwrap(rep)
        let name = "read-all-type-\(phone ? "iphone" : "mac")-\(dark ? "dark" : "light")"
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(image.representation(using: .png, properties: [:])), name: name).path)")
        return image
    }

    /// Rows (in points, top down) holding ink, grouped into bands, inside `xs`.
    private func bands(_ image: NSBitmapImageRep, xs: ClosedRange<Int>) -> [(top: CGFloat, bottom: CGFloat)] {
        let scale = CGFloat(image.pixelsWide) / image.size.width
        let background = image.colorAt(x: 2, y: image.pixelsHigh - 2) ?? .white
        func ink(_ c: NSColor) -> Bool { abs(c.brightnessComponent - background.brightnessComponent) > 0.25 }
        var out: [(CGFloat, CGFloat)] = []
        var start: Int?
        for y in 0..<image.pixelsHigh {
            let hit = stride(from: Int(CGFloat(xs.lowerBound) * scale), to: Int(CGFloat(xs.upperBound) * scale), by: 1)
                .contains { image.colorAt(x: $0, y: y).map(ink) ?? false }
            if hit, start == nil { start = y }
            if !hit, let s = start { out.append((CGFloat(s) / scale, CGFloat(y) / scale)); start = nil }
        }
        return out
    }

    /// Wrapped body lines are the editor's 26.35 pt apart (they were 20), and the link is ink.
    func testReadAllUsesTheEditorsLineHeightHeadingsAndInkLinks() throws {
        for dark in [false, true] {
            for (width, phone) in [(CGFloat(900), false), (CGFloat(402), true)] {
                let image = try render(width: width, phone: phone, dark: dark)
                // The text column (centred on the Mac, inset on the phone).
                let left = phone ? Int(theme.editorPadX) + 4 : Int((width - theme.editorMeasure) / 2) + 4
                let lines = bands(image, xs: left...(left + 120)).filter { $0.bottom - $0.top >= 8 }
                // The paragraph's lines: equal steps after the heading.
                let steps = zip(lines.dropFirst(), lines).map { $0.top - $1.top }
                let body = steps.filter { abs($0 - theme.editorSize * theme.editorLineHeight) <= 1.5 }
                print("read all \(phone ? "iphone" : "mac") \(dark ? "dark" : "light"): line steps \(steps)")
                XCTAssertGreaterThanOrEqual(body.count, 2, "wrapped lines \(theme.editorSize * theme.editorLineHeight) pt apart: \(steps)")
                // No hue anywhere: the link is the page's ink.
                var hued = 0
                for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                    for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                        guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent) > 0.2 { hued += 1 }
                    }
                }
                XCTAssertEqual(hued, 0, "monochrome (\(phone ? "iphone" : "mac") \(dark ? "dark" : "light"))")
            }
        }
    }
}
