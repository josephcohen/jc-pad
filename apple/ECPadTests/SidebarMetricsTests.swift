import AppKit
import SwiftUI
import XCTest

/// The Mac sidebar's row metrics, measured (2026-11-20). The HIG gives no numbers for sidebar rows,
/// so this lays out a real system `List { Label … }.listStyle(.sidebar)` offscreen under each
/// `sidebarRowSize` and measures the row pitch, the title's font size (its width matched against
/// the system font) and the symbol's size (its frame matched against SF Symbols point sizes).
@MainActor
final class SidebarMetricsTests: XCTestCase {
    static let probeText = "Sidebar metrics probe title"
    static let symbol = "house"

    /// What one system sidebar row measured.
    struct Measured: CustomStringConvertible {
        var rowSize: SidebarRowSize
        var rowPitch: CGFloat
        var tableRowHeight: CGFloat
        var titleWidth: CGFloat
        var titleFontSize: CGFloat
        var iconFrame: CGRect
        var iconPointSize: CGFloat
        var titleMinX: CGFloat

        var description: String {
            "\(rowSize): row pitch \(rowPitch) pt (table row \(tableRowHeight) pt); title \(titleFontSize) pt (\(titleWidth) pt wide); "
                + "symbol \(iconPointSize) pt (\(iconFrame.width)×\(iconFrame.height) at x \(iconFrame.minX)); title x \(titleMinX)"
        }
    }

    final class Frames { var values: [String: CGRect] = [:] }

    private struct Probe: View {
        let size: SidebarRowSize
        let frames: Frames

        var body: some View {
            List {
                ForEach(0..<3, id: \.self) { row in
                    Label {
                        Text(verbatim: SidebarMetricsTests.probeText)
                            .fixedSize()
                            .background(GeometryReader { geo in
                                Color.clear.onAppear { frames.values["title\(row)"] = geo.frame(in: .named("row")) }
                            })
                    } icon: {
                        Image(systemName: SidebarMetricsTests.symbol)
                            .background(GeometryReader { geo in
                                Color.clear.onAppear { frames.values["icon\(row)"] = geo.frame(in: .named("row")) }
                            })
                    }
                    .coordinateSpace(name: "row")
                }
            }
            .listStyle(.sidebar)
            .environment(\.sidebarRowSize, size)
        }
    }

    private func tables(in view: NSView) -> [NSTableView] {
        var found: [NSTableView] = []
        var stack = [view]
        while let next = stack.popLast() {
            if let table = next as? NSTableView { found.append(table) }
            stack.append(contentsOf: next.subviews)
        }
        return found
    }

    /// The system font size whose width for `text` is closest to `width`.
    static func fontSize(matching width: CGFloat, text: String) -> CGFloat {
        let candidates = stride(from: CGFloat(8), through: 24, by: 0.5)
        return candidates.min { a, b in
            abs(textWidth(text, a) - width) < abs(textWidth(text, b) - width)
        } ?? 0
    }

    static func textWidth(_ text: String, _ size: CGFloat) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)]).size().width)
    }

    /// The SF Symbols point size (medium scale) whose image is closest to `frame`'s size.
    static func symbolPointSize(matching frame: CGRect, symbol: String) -> CGFloat {
        let candidates = stride(from: CGFloat(8), through: 24, by: 0.5)
        return candidates.min { a, b in
            symbolError(symbol, a, frame) < symbolError(symbol, b, frame)
        } ?? 0
    }

    private static func symbolError(_ symbol: String, _ size: CGFloat, _ frame: CGRect) -> CGFloat {
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular)) else { return .infinity }
        return abs(image.size.width - frame.width) + abs(image.size.height - frame.height)
    }

    func measure(_ size: SidebarRowSize) throws -> Measured {
        let frames = Frames()
        let host = NSHostingView(rootView: Probe(size: size, frames: frames))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        let table = try XCTUnwrap(tables(in: host).first, "a sidebar List is table-backed on the Mac")
        XCTAssertGreaterThanOrEqual(table.numberOfRows, 3)
        let pitch = table.rect(ofRow: 1).minY - table.rect(ofRow: 0).minY
        let title = try XCTUnwrap(frames.values["title1"], "the title was laid out")
        let icon = try XCTUnwrap(frames.values["icon1"], "the symbol was laid out")
        return Measured(rowSize: size, rowPitch: pitch, tableRowHeight: table.rect(ofRow: 1).height,
                        titleWidth: title.width, titleFontSize: Self.fontSize(matching: title.width, text: Self.probeText),
                        iconFrame: icon, iconPointSize: Self.symbolPointSize(matching: icon, symbol: Self.symbol),
                        titleMinX: title.minX)
    }

    /// Prints the three measurements (the record behind `Theme.sidebarMetrics`).
    func testMeasureTheSystemSidebarRowSizes() throws {
        // Measured on macOS 27 (system sidebar row and symbol sizes); macOS 26 lays it out differently (JC Pad NOTES.md, Toolchain).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27 layout") }
        var measured: [Measured] = []
        for size in [SidebarRowSize.small, .medium, .large] {
            let m = try measure(size)
            print("sidebar-metrics: \(m)")
            measured.append(m)
        }
        XCTAssertLessThan(measured[0].rowPitch, measured[2].rowPitch, "the row sizes differ")
        // The sidebar's token sets are these measurements.
        let theme = Theme.standard
        for (m, tokens) in zip(measured, [theme.sidebarMetricsSmall, theme.sidebarMetricsMedium, theme.sidebarMetricsLarge]) {
            XCTAssertEqual(tokens.rowHeight, m.rowPitch, accuracy: 0.5, "\(m.rowSize) row")
            XCTAssertEqual(tokens.titleSize, m.titleFontSize, accuracy: 0.5, "\(m.rowSize) title")
            XCTAssertEqual(tokens.iconSize, m.iconPointSize, accuracy: 0.5, "\(m.rowSize) symbol")
            XCTAssertEqual(tokens.iconColumn + theme.sidebarIconGap, m.titleMinX, accuracy: 1, "\(m.rowSize) title x")
            XCTAssertEqual(theme.sidebarMetrics(m.rowSize), tokens)
        }
        XCTAssertEqual(theme.sidebarMetricsTouch.rowHeight, 44, "iOS: touch rows")
    }
}
