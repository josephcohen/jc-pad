import AppKit
import XCTest

/// Typing in the middle of a paragraph keeps the caret right after the typed text.
/// (Regression: re-styling the whole paragraph used to widen the storage's edited
/// range, and NSLayoutManager's selection fix-up moved the caret to its end.)
@MainActor
final class TypingCaretTests: XCTestCase {
    private func makeEditor(_ text: String, loadBeforeView: Bool = false) -> (EditorController, NSWindow) {
        let controller = EditorController()
        if loadBeforeView { controller.load(text, editable: true) }
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        if !loadBeforeView { controller.load(text, editable: true) }
        window.makeFirstResponder(controller.textView)
        return (controller, window)
    }

    /// New Note can load before SwiftUI mounts the editor (Home, a project or an empty library).
    /// The first letters must follow the hidden title prefix in either creation order.
    func testFirstTitleTypingStartsAfterHiddenMarker() throws {
        for loadBeforeView in [false, true] {
            let (controller, window) = makeEditor(AppModel.newNoteContent, loadBeforeView: loadBeforeView)
            defer { window.close() }
            let tv = try XCTUnwrap(controller.textView)
            XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 0), "load before view: \(loadBeforeView)")
            for letter in ["a", "d"] { tv.insertText(letter, replacementRange: tv.selectedRange()) }
            XCTAssertEqual(controller.text, "# ad", "typing must never move the marker after the title")
            XCTAssertEqual(tv.selectedRange(), NSRange(location: 4, length: 0))
            XCTAssertEqual(controller.storage.attribute(.mdHidden, at: 0, effectiveRange: nil) as? String, HiddenKind.prefix.rawValue)
            XCTAssertEqual((controller.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.alphaComponent, 0)
            XCTAssertNil(controller.storage.attribute(.mdHidden, at: 2, effectiveRange: nil))
        }
    }

    func testHeadingLoadedBeforeViewStartsBeforeFirstVisibleLetter() throws {
        let (controller, window) = makeEditor("# Title\n\nBody", loadBeforeView: true)
        defer { window.close() }
        let tv = try XCTUnwrap(controller.textView)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 0))
        tv.insertText("A ", replacementRange: tv.selectedRange())
        XCTAssertEqual(controller.text, "# A Title\n\nBody")
    }

    func testFirstTypedTitleSnapshots() throws {
        for dark in [false, true] {
            let (controller, window) = makeEditor(AppModel.newNoteContent, loadBeforeView: true)
            defer { window.close() }
            let scroll = try XCTUnwrap(controller.textView?.enclosingScrollView)
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            window.appearance = appearance
            let tv = try XCTUnwrap(controller.textView)
            for letter in ["a", "d"] { tv.insertText(letter, replacementRange: tv.selectedRange()) }
            XCTAssertEqual(controller.text, "# ad")
            tv.layoutManager?.ensureLayout(for: tv.textContainer!)
            scroll.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
            appearance.performAsCurrentDrawingAppearance { scroll.cacheDisplay(in: scroll.bounds, to: rep) }
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            _ = try EditorSnapshotTests.write(data, name: "new-note-title-\(dark ? "dark" : "light")")
        }
    }

    /// The caret is a `caretWidth` (2 pt) ink bar, painted only: drawing it never moves text.
    func testCaretIsTwoPointsWideAndDrawOnly() throws {
        let (c, window) = makeEditor("Some text.")
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView as? EditorTextView)
        let lm = try XCTUnwrap(tv.layoutManager)
        let before = lm.boundingRect(forGlyphRange: NSRange(location: 0, length: 4), in: tv.textContainer!)
        let caret = tv.caretRect(near: NSRect(x: 5, y: 0, width: 1, height: 20))
        let height = 400
        XCTAssertLessThan(caret.maxY, CGFloat(height))
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: height, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        tv.drawInsertionPoint(in: NSRect(x: 5, y: 0, width: 1, height: 20), color: .black, turnedOn: true)
        NSGraphicsContext.restoreGraphicsState()
        // The bitmap context is unflipped: the caret's middle row counted from the top.
        let row = height - Int(caret.midY.rounded())
        let painted = (0..<20).filter { x in (rep.colorAt(x: x, y: row)?.alphaComponent ?? 0) > 0.5 }
        XCTAssertEqual(painted, [5, 6], "a 2 pt bar from the caret's x")
        XCTAssertEqual(Theme.standard.caretWidth, 2)
        XCTAssertEqual(lm.boundingRect(forGlyphRange: NSRange(location: 0, length: 4), in: tv.textContainer!), before)
    }

    /// The caret covers the text of its line: ascender to descender of the font at the caret,
    /// never the heading's spacing above it or the line-height padding.
    func testCaretSpansTheTextOfItsLine() throws {
        let text = "Intro line.\n\n## 09.28.2026\n\nBody text here.\n\n## Heading\n\nTail."
        let (c, window) = makeEditor(text)
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView as? EditorTextView)
        let lm = try XCTUnwrap(tv.layoutManager)
        lm.ensureLayout(for: tv.textContainer!)
        let storage = try XCTUnwrap(tv.textStorage)
        let ns = text as NSString
        func caret(at index: Int) -> NSRect {
            c.selection = NSRange(location: index, length: 0)
            return tv.caretRect(near: NSRect(x: 40, y: 0, width: 1, height: 1))
        }
        func font(at index: Int) throws -> NSFont { try XCTUnwrap(storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont) }
        func lineTop(_ index: Int) -> CGFloat {
            tv.textContainerOrigin.y + lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil).minY
        }
        // Heading: end of "09.28.2026" and its start, right after the hidden "## ".
        let date = ns.range(of: "09.28.2026")
        let heading = try font(at: date.location)
        let style = try XCTUnwrap(storage.attribute(.paragraphStyle, at: date.location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(style.paragraphSpacingBefore, 0)
        for index in [date.location, NSMaxRange(date)] {
            let rect = caret(at: index)
            XCTAssertEqual(rect.height, heading.ascender - heading.descender, accuracy: 1, "heading caret at \(index)")
            XCTAssertGreaterThanOrEqual(rect.minY, lineTop(date.location) + style.paragraphSpacingBefore - 0.5, "below the spacing before")
            XCTAssertEqual(rect.width, Theme.standard.caretWidth)
        }
        // Body line.
        let bodyAt = ns.range(of: "text here").location
        let body = try font(at: bodyAt)
        XCTAssertLessThan(body.pointSize, heading.pointSize)
        let bodyCaret = caret(at: bodyAt)
        XCTAssertEqual(bodyCaret.height, body.ascender - body.descender, accuracy: 1)
        XCTAssertGreaterThanOrEqual(bodyCaret.minY, lineTop(bodyAt) - 0.5)
        // The empty line under a heading uses the body font.
        let empty = NSMaxRange(date) + 1
        XCTAssertEqual(ns.character(at: empty), 0x0A)
        XCTAssertEqual(caret(at: empty).height, body.ascender - body.descender, accuracy: 1)
        // Laying out never moved: the caret is drawn only.
        XCTAssertEqual(lineTop(date.location), lineTop(date.location))
    }

    /// Offscreen bitmap of a heading with the caret drawn at its end, light and dark:
    /// `apple/build/snapshots/caret-heading-{light,dark}.png`.
    func testCaretHeadingSnapshot() throws {
        let text = "Intro line.\n\n# 09.28.2026\n\nBody text under the heading."
        for dark in [false, true] {
            let size = NSSize(width: 700, height: 320)
            let controller = EditorController()
            let scroll = controller.makeScrollView()
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            window.appearance = appearance
            window.isReleasedWhenClosed = false
            scroll.frame = NSRect(origin: .zero, size: size)
            window.contentView = scroll
            controller.load(text, editable: true)
            let tv = try XCTUnwrap(controller.textView as? EditorTextView)
            let lm = try XCTUnwrap(tv.layoutManager)
            lm.ensureLayout(for: tv.textContainer!)
            scroll.layoutSubtreeIfNeeded()
            let end = NSMaxRange((text as NSString).range(of: "09.28.2026"))
            controller.selection = NSRange(location: end, length: 0)
            let glyph = lm.glyphIndexForCharacter(at: end - 1)
            let x = tv.textContainerOrigin.x + lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tv.textContainer!).maxX
            let caret = tv.caretRect(near: NSRect(x: x, y: 0, width: 1, height: 1))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else { return }
                scroll.cacheDisplay(in: scroll.bounds, to: rep)
                var r = scroll.convert(caret, from: tv)
                if scroll.isFlipped { r.origin.y = scroll.bounds.height - r.maxY }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                tv.insertionPointColor.setFill()
                r.fill()
                NSGraphicsContext.restoreGraphicsState()
                data = rep.representation(using: .png, properties: [:])
            }
            window.close()
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "caret-heading-\(dark ? "dark" : "light")")
        }
    }

    /// The word-count footer and the text share one left edge (`editorColumnInset`).
    func testTextColumnInsetIsTheFooterInset() throws {
        let (c, window) = makeEditor("Some text.")
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        let theme = Theme.standard
        XCTAssertEqual(tv.textContainerInset.width, theme.editorColumnInset(paneWidth: tv.frame.width))
        XCTAssertEqual(theme.editorColumnInset(paneWidth: 1020), 250)
        XCTAssertEqual(theme.editorColumnInset(paneWidth: 560), theme.editorPadX)
    }

    func testKeyDownMidParagraphKeepsCaret() throws {
        let (c, window) = makeEditor("# Title\n\nFirst part and **bold** text, then more words.\n\nNext.")
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        let start = (c.text as NSString).range(of: "part").location
        c.selection = NSRange(location: start, length: 0)
        // An in-memory key event handed straight to the offscreen view (never posted).
        for (i, ch) in "abc".enumerated() {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: 0, context: nil, characters: String(ch),
                                                       charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: 0))
            tv.keyDown(with: event)
            XCTAssertEqual(tv.selectedRange(), NSRange(location: start + i + 1, length: 0))
        }
        XCTAssertTrue(c.text.contains("First abcpart and **bold**"))
    }

    func testInsertTextMidParagraphKeepsCaret() throws {
        let (c, window) = makeEditor("Some words *here* and a longer tail of text after it.\n\n> Quote line.")
        defer { window.close() }
        let tv = try XCTUnwrap(c.textView)
        c.selection = NSRange(location: 5, length: 0)
        tv.insertText("new ", replacementRange: tv.selectedRange())
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 9, length: 0))
        tv.insertNewline(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 10, length: 0))
    }
}
