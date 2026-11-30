import AppKit
import XCTest

/// Offscreen renders of the real editor stack (EditorController -> NSTextView ->
/// MarkdownTextStorage -> MarkdownLayoutManager) at 900×1200, light and dark.
/// PNGs land in `apple/build/snapshots/` for eyeballing; nothing touches the desktop.
@MainActor
final class EditorSnapshotTests: XCTestCase {
    static let sample = """
    # Harbor Notes

    A plain paragraph with **bold**, *italic*, ***bold italic***, `inline code`, \
    and a [link](https://example.com) that reads like prose. It wraps onto a second \
    line so the measure and line height are visible.

    ## Second level

    > A blockquote that also runs long enough to wrap, so the rule and the indent \
    can be checked on both lines.

    ### Third level

    - First bullet item
    - Second bullet, long enough to wrap onto another line and show the hanging indent under the text.
      - Nested bullet
    1. Numbered one
    2. Numbered two
    - [ ] Open task
    - [x] Done task

    ```swift
    let greeting = "Hello"
    print(greeting)
    ```

    ---

    Closing paragraph after the rule.
    """

    static var snapshotDir: URL {
        // .../apple/ECPadTests/EditorSnapshotTests.swift -> .../apple/build/snapshots
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
    }

    /// Render `text` in the real editor view and return PNG data.
    /// `imageFolder`: where the note's pictures are; they are drawn once their thumbnails have
    /// decoded (≤ 2 s).
    static func render(_ text: String, dark: Bool, size: NSSize = NSSize(width: 900, height: 1200),
                       imageFolder: URL? = nil,
                       configure: (EditorController) -> Void = { _ in }) -> Data? {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        controller.imageFolder = imageFolder
        controller.load(text, editable: true)
        configure(controller)
        guard let tv = controller.textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        lm.ensureLayout(for: tc)
        scroll.layoutSubtreeIfNeeded()
        if !controller.storage.imageRanges().isEmpty, let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
            // The first draw starts the thumbnails decoding (off the main thread).
            appearance.performAsCurrentDrawingAppearance { scroll.cacheDisplay(in: scroll.bounds, to: rep) }
            let deadline = Date().addingTimeInterval(2)
            while controller.storage.images.isDecoding, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }

        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else { return }
            scroll.cacheDisplay(in: scroll.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }

    static func write(_ data: Data, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        let url = snapshotDir.appendingPathComponent("\(name).png")
        try data.write(to: url)
        return url
    }

    /// Renders every `apple/build/snapshot-inputs/*.md` (local, gitignored) to
    /// `apple/build/snapshots/<name>.png`, e.g. to eyeball imported sheets. No inputs: no-op.
    func testSnapshotInputs() throws {
        let inputs = Self.snapshotDir.deletingLastPathComponent().appendingPathComponent("snapshot-inputs", isDirectory: true)
        let files = ((try? FileManager.default.contentsOfDirectory(at: inputs, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let data = try XCTUnwrap(Self.render(text, dark: false))
            let url = try Self.write(data, name: file.deletingPathExtension().lastPathComponent)
            print("snapshot: \(url.path)")
        }
    }

    func testSnapshotLightAndDark() throws {
        for dark in [false, true] {
            let data = try XCTUnwrap(Self.render(Self.sample, dark: dark))
            XCTAssertGreaterThan(data.count, 1000)
            let url = try Self.write(data, name: dark ? "editor-dark" : "editor-light")
            print("snapshot: \(url.path)")
        }
    }
}
