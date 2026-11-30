import AppKit
import SwiftUI
import XCTest

/// The Import Transcript sheet, rendered offscreen with a synthetic paste.
@MainActor
final class TranscriptImportSheetSnapshotTests: XCTestCase {
    func testTranscriptImportSheetSnapshots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-import-sheet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let granola = GranolaController(clientProvider: {
            XCTFail("Rendering the sheet must not request a Granola client")
            return nil
        }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("test-connections.json") })
        XCTAssertEqual(TranscriptImportSheet.defaultTitle(for: [
            NoteHeading(level: 1, title: "Notes", location: 2),
            NoteHeading(level: 3, title: "Therapy", location: 20)
        ]), "Therapy")
        XCTAssertEqual(TranscriptImportSheet.defaultTitle(for: [NoteHeading(level: 2, title: "2025-01-01", location: 3)]), "Meeting")
        XCTAssertTrue(TranscriptImportSheet.isValidLink(""))
        XCTAssertTrue(TranscriptImportSheet.isValidLink("https://notes.granola.ai/d/abc"))
        XCTAssertFalse(TranscriptImportSheet.isValidLink("notes.granola.ai/d/abc"))
        XCTAssertFalse(TranscriptImportSheet.isValidLink("ftp://example.com/x"))

        let components = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2025, month: 9, day: 29, hour: 12)
        let sheet = TranscriptImportSheet(defaultTitle: "Therapy", date: try XCTUnwrap(components.date), transcript: """
        ## 2025-09-29 Therapy
        https://notes.granola.ai/d/example

        Me: A synthetic line for the layout check.

        Them: A synthetic reply that is long enough to wrap onto a second line inside the transcript box.
        """)
        for dark in [false, true] {
            let host = NSHostingView(rootView: sheet.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
            let size = host.fittingSize
            XCTAssertEqual(size.width, Theme.standard.transcriptImportWidth, accuracy: 1)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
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
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "transcript-import-sheet-\(dark ? "dark" : "light")")
        }
    }
}
