import AppKit
import SwiftUI
import XCTest

/// The footer (word count, dates) and Claude's filing line start on the text column's left edge
/// whatever the scroller setting (2026-11-14: with a legacy scroller the editor centred its column
/// in its narrower width and the footer sat 8.5 pt right of it). PNGs `footer-column-{legacy,overlay}.png`.
@MainActor
final class FooterColumnTests: XCTestCase {
    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// The leftmost ink at or right of `minX`, in points, in rows `rows` (points, top down).
    private func leftInk(_ image: NSBitmapImageRep, rows: ClosedRange<CGFloat>, from minX: CGFloat = 0) -> CGFloat? {
        let scale = CGFloat(image.pixelsWide) / image.size.width
        let background = image.colorAt(x: image.pixelsWide - 4, y: Int(rows.lowerBound * scale))?.usingColorSpace(.deviceGray)?.whiteComponent ?? 1
        for x in Int(minX * scale)..<image.pixelsWide {
            for y in Int(rows.lowerBound * scale)..<min(image.pixelsHigh, Int(rows.upperBound * scale)) {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray)?.whiteComponent else { continue }
                if abs(c - background) > 0.3 { return CGFloat(x) / scale }
            }
        }
        return nil
    }

    func testTheFooterStartsOnTheTextColumnWithEitherScroller() async throws {
        // Measured on macOS 27 (scroller widths); macOS 26 lays it out differently (JC Pad NOTES.md, Toolchain).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27 layout") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ec-footer-column-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("Words on the first line of a note.\n\nMore below it.".utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), journalURL: { $0.appendingPathComponent(".test-journal.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        model.selectedSheet = "note.md"
        for _ in 0..<50 where model.openSheetMeta == nil { try await Task.sleep(for: .milliseconds(50)) }

        let size = NSSize(width: 900, height: 300)
        let host = NSHostingView(rootView: NotePane().environment(model).environment(\.theme, .standard)
            .environment(\.solidGlass, true).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        spin(0.3)
        let tv = try XCTUnwrap(model.editor.textView as? EditorTextView)
        let scroll = try XCTUnwrap(tv.enclosingScrollView)
        let footer = Theme.standard.statusbarHeight

        for style in [NSScroller.Style.legacy, .overlay] {
            scroll.scrollerStyle = style
            scroll.tile()
            // The editor reports its scroller on the main queue's next turn: yield to it.
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            spin(0.1)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let name = "footer-column-\(style == .legacy ? "legacy" : "overlay")"
            print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(rep.representation(using: .png, properties: [:])), name: name).path)")
            let column = tv.convert(NSPoint(x: tv.textContainerOrigin.x, y: 0), to: nil).x
            let text = try XCTUnwrap(leftInk(rep, rows: 20...200), "the note's first line")
            let words = try XCTUnwrap(leftInk(rep, rows: (size.height - footer)...(size.height - 2)), "the word count")
            print("\(name): scroller \(scroll.bounds.width - tv.frame.width) pt, column \(column), text ink \(text), footer ink \(words)")
            XCTAssertEqual(model.editorScrollerWidth, scroll.bounds.width - tv.frame.width, accuracy: 0.5, "\(name): the model knows the scroller")
            XCTAssertEqual(words, text, accuracy: 1.5, "\(name): the footer starts on the text column")
        }
    }
}
