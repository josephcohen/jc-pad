import AppKit
import XCTest

/// Margin notes offscreen, light and dark: `margins-{light,dark}.png` in `apple/build/snapshots/`,
/// a 1000 pt pane (the column moved left to make room), three boxes beside their paragraphs (the
/// second pushed down by the first), and the text column pixel-for-pixel the same as before the
/// notes arrived.
@MainActor
final class MarginsSnapshotTests: XCTestCase {
    static let text = """
    # Margins

    \(MarginParagraphsTests.first)

    \(MarginParagraphsTests.second)

    ## Later

    \(MarginParagraphsTests.third)
    """

    static let comments = [
        "You walk the long way when something is on your mind: the last three times you wrote about the harbor, a decision followed within a week.",
        "This question came up twice last month, both times after a hard day at work.",
        "Tiredness keeps appearing next to money.",
    ]

    static let size = NSSize(width: 1000, height: 700)

    /// The editor at `size`, with or without the notes, as a bitmap.
    private func render(dark: Bool, margins: Bool) throws -> NSBitmapImageRep {
        let stage = MarginOverlayTests.stage(Self.text, width: Self.size.width, height: Self.size.height, dark: dark)
        defer { stage.close() }
        // The margin is on in both: only the notes differ.
        stage.controller.setMarginNotes([], visible: true)
        stage.layout()
        if margins {
            stage.controller.setMarginNotes(MarginOverlayTests.notes(Self.text, Self.comments), visible: true)
            stage.layout()
            XCTAssertEqual(stage.overlay.boxes.count, 3)
            XCTAssertFalse(stage.overlay.isHidden)
            let notes = stage.controller.marginNotes
            let firstBox = try XCTUnwrap(stage.box(notes[0].id)), secondBox = try XCTUnwrap(stage.box(notes[1].id))
            let secondLine = try XCTUnwrap(stage.controller.firstLineRect(of: notes[1].range))
            XCTAssertGreaterThan(secondBox.frame.minY, secondLine.minY + 1, "The long first note pushes the second down")
            XCTAssertEqual(secondBox.frame.minY, firstBox.frame.maxY + Theme.standard.marginNoteStackGap, accuracy: 0.01)
        }
        var rep: NSBitmapImageRep?
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            rep = stage.scroll.bitmapImageRepForCachingDisplay(in: stage.scroll.bounds)
            if let rep { stage.scroll.cacheDisplay(in: stage.scroll.bounds, to: rep) }
        }
        return try XCTUnwrap(rep)
    }

    private func pixels(_ rep: NSBitmapImageRep, width: Int) -> [UInt32] {
        var out: [UInt32] = []
        for y in 0..<rep.pixelsHigh {
            for x in 0..<min(width, rep.pixelsWide) {
                var p = [Int](repeating: 0, count: 4)
                rep.getPixel(&p, atX: x, y: y)
                out.append(UInt32(p[0] << 24 | p[1] << 16 | p[2] << 8 | (p.count > 3 ? p[3] : 0)))
            }
        }
        return out
    }

    func testMarginsSnapshotLightAndDark() throws {
        for dark in [false, true] {
            let with = try render(dark: dark, margins: true)
            let without = try render(dark: dark, margins: false)
            let url = try EditorSnapshotTests.write(XCTUnwrap(with.representation(using: .png, properties: [:])),
                                                    name: "margins-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
            // Everything left of the margin column (the whole text column) is unchanged.
            let scale = CGFloat(with.pixelsWide) / Self.size.width
            let stage = MarginOverlayTests.stage(Self.text, width: Self.size.width, height: Self.size.height)
            stage.controller.setMarginNotes([], visible: true)
            let tv = stage.textView
            XCTAssertEqual(tv.textContainerOrigin.x, Theme.standard.editorColumnLeft(paneWidth: Self.size.width, margins: true))
            let column = tv.textContainerOrigin.x + tv.textContainer!.size.width + Theme.standard.marginNoteGap
            stage.close()
            let width = Int((column * scale).rounded(.down))
            XCTAssertEqual(pixels(with, width: width), pixels(without, width: width), "The text renders the same with margin notes")
        }
    }

    /// The note of the iPad UI test (`MarginNotesUITests`) at the iPad Pro 11's landscape pane
    /// (1210 pt, the note alone) with the same comments, to compare with its screenshots:
    /// `margins-ipad-width-{light,dark}.png`.
    func testMarginsSnapshotAtTheIPadsWidth() throws {
        let text = "# Margins\n\n" + [
            "The harbor was quiet this morning, and I walked the long way round to watch the boats come in.",
            "I keep coming back to the same question about work: what would I build if nobody were watching me?",
            "Dinner with Sam ran late. We talked about moving, about money, and about how tired we both are lately.",
        ].joined(separator: "\n\n")
        for dark in [false, true] {
            let stage = MarginOverlayTests.stage(text, width: 1210, height: 834, dark: dark)
            defer { stage.close() }
            stage.controller.setMarginNotes(MarginOverlayTests.notes(text, MarginNotesEngine.testComments), visible: true)
            stage.layout()
            XCTAssertEqual(stage.overlay.boxes.count, 3)
            XCTAssertEqual(stage.textView.textContainerOrigin.x, Theme.standard.editorColumnLeft(paneWidth: 1210, margins: true))
            var rep: NSBitmapImageRep?
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                rep = stage.scroll.bitmapImageRepForCachingDisplay(in: stage.scroll.bounds)
                if let rep { stage.scroll.cacheDisplay(in: stage.scroll.bounds, to: rep) }
            }
            let url = try EditorSnapshotTests.write(XCTUnwrap(XCTUnwrap(rep).representation(using: .png, properties: [:])),
                                                    name: "margins-ipad-width-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
    }

}
