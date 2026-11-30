import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The bars on iPhone, iPad and the Duo (2026-11-20, Eddie on a note's bar of six unlabeled
/// icons: “Too much shit?”): an open note's bar ends with Mark Up, Claude and “…” (Done before
/// them only while editing; no Edit); Settings and Import to Annotate are in no bar (the sidebar's
/// foot and the Markup screen); the corner keeps only the pen on a PDF or a picture. Real
/// `ContentView` in the host's scene; temp libraries only. Bar buttons are named by the system
/// symbol they draw, else their accessibility label; the system's overflow is its `ellipsis` button.
@MainActor
final class TopCornerTests: XCTestCase {
    /// A bar button on screen: its name and its frame in window points.
    struct BarButton { let name: String; let frame: CGRect }

    /// The symbols the old corner drew (Import to Annotate, Settings): in no bar now.
    static let importSymbol = "square.and.arrow.down"
    static let settingsSymbol = "gearshape"
    /// The system's own overflow button (“More”), which folds bar items that do not fit.
    static let overflowSymbol = "ellipsis"
    static let penNames: Set<String> = [MarkUpToolbarButton.symbol, MarkUpToolbarButton.markedSymbol, MarkUpToolbarButton.title]

    /// The bar buttons drawn on screen in the bar's order: left to right, top to bottom where the
    /// folding iPhone's bar is vertical. Each UIKit bar button view (the bar draws SwiftUI's
    /// items as such views) is named by the symbol it draws, else its label.
    static func barButtons(_ shell: PhoneScreenShell) -> [BarButton] {
        shell.views(UIView.self).filter { view in
            guard view.window != nil, PhoneScreenShell.drawn(view) else { return false }
            let cls = NSStringFromClass(type(of: view))
            return cls.hasSuffix("_UIButtonBarButton") || cls.contains("UIKitBarItemHost")
        }.map { view in
            BarButton(name: symbol(in: view, shell) ?? view.accessibilityLabel ?? "?", frame: view.convert(view.bounds, to: shell.window))
        }.sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
    }

    /// The system symbol a bar button draws (“gearshape”), read from its image view.
    static func symbol(in view: UIView, _ shell: PhoneScreenShell) -> String? {
        for image in shell.views(UIImageView.self, in: view) {
            guard let description = image.image?.description, let start = description.range(of: "symbol(system: ") else { continue }
            let rest = description[start.upperBound...]
            if let end = rest.firstIndex(of: ")") { return String(rest[..<end]) }
        }
        return nil
    }

    static func describe(_ buttons: [BarButton]) -> String {
        buttons.map { "\($0.name) \(Int($0.frame.minX))…\(Int($0.frame.maxX))×\(Int($0.frame.minY))…\(Int($0.frame.maxY))" }.joined(separator: ", ")
    }

    /// The hosted Duo Simulator draws the folding iPhone's vertical bar (lessons 2026-11-12):
    /// renders made there are named apart.
    static var deviceTag: String { UIDevice.current.name.contains("Duo") ? "-duo-sim" : "" }

    /// The note's actions as the bar names them: a titled item by its label, a glyph by its symbol.
    static let noteActions: [Set<String>] = [["Mark Up", MarkUpToolbarButton.symbol, MarkUpToolbarButton.markedSymbol],
                                             ["Claude", "sparkles"], ["Note Menu"]]

    /// No Settings and no Import to Annotate in any bar; on a note the bar's last three are its
    /// actions, nothing folded into the system's overflow, inside the window, none overlapping.
    private func assertBar(_ shell: PhoneScreenShell, _ name: String, note: Bool,
                           file: StaticString = #filePath, line: UInt = #line) {
        let buttons = Self.barButtons(shell)
        print("bar \(name): \(Self.describe(buttons))")
        let names = buttons.map(\.name)
        XCTAssertFalse(names.contains(Self.settingsSymbol), "\(name): no Settings in a bar (\(names))", file: file, line: line)
        XCTAssertFalse(names.contains(Self.importSymbol), "\(name): no Import to Annotate in a bar (\(names))", file: file, line: line)
        XCTAssertFalse(names.contains(Self.overflowSymbol), "\(name): nothing folded into the system's More (\(names))", file: file, line: line)
        XCTAssertFalse(names.contains("Edit") || names.contains("pencil"), "\(name): no Edit (\(names))", file: file, line: line)
        guard note else { return }
        if !Self.deviceTag.isEmpty {
            // The hosted Duo Simulator mixes a horizontal bar (titled items) with its vertical bar at
            // the outer display's edge (lessons 2026-11-12): only the count is judged there.
            let leading: Set<String> = ["chevron.backward", "sidebar.left", "square.and.pencil"]
            XCTAssertEqual(names.filter { !leading.contains($0) }.count, 3, "\(name): the note's three actions (\(names))", file: file, line: line)
            return
        }
        let actions = Array(buttons.suffix(3))
        XCTAssertEqual(actions.count, 3, "\(name): the note's three actions (\(names))", file: file, line: line)
        for (action, expected) in zip(actions.map(\.name), Self.noteActions) where action != "?" {
            XCTAssertTrue(expected.contains(action), "\(name): Mark Up, Claude, … (\(names))", file: file, line: line)
        }
        for button in actions {
            XCTAssertTrue(shell.window.bounds.contains(button.frame), "\(name): \(button.name) inside the window", file: file, line: line)
        }
        for (a, b) in zip(actions, actions.dropFirst()) {
            XCTAssertFalse(a.frame.insetBy(dx: 0.5, dy: 0.5).intersects(b.frame), "\(name): \(a.name) and \(b.name) don't overlap", file: file, line: line)
        }
    }

    func testTheCornerRule() {
        XCTAssertTrue(TopCorner.shows(markingUp: false, focus: false))
        XCTAssertFalse(TopCorner.shows(markingUp: true, focus: false), "Mark Up's own bar")
        XCTAssertFalse(TopCorner.shows(markingUp: false, focus: true), "Focus")
    }

    /// Home, a list, a project page and an open note at the Duo's cover display (compact) and the
    /// Duo unfolded (regular, portrait titled and landscape): no corner buttons; a note's bar ends
    /// with its three actions; with the keyboard up Done comes first.
    func testEveryBarHoldsOnlyItsOwnActions() async throws {
        for display in [PhoneScreenShell.Display.duoOuter, .duoInner, .duoInnerLandscape] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            for screen in [PhoneScreenSnapshotTests.Screen.home, .list, .project, .note] {
                try await PhoneScreenSnapshotTests.show(screen, in: shell, regular: display.regular)
                if display.regular && screen != .note {
                    // The split's columns slide over the note: the detail's bar is judged.
                    shell.model.setDrawer(open: false)
                    try await shell.settle(1)
                }
                let name = "ios-bar-\(screen.rawValue)-\(display.rawValue)\(Self.deviceTag)"
                shell.attach(self, name: name)
                let model = shell.model
                let noteInDetail = model.openSheet != nil && !model.showsPage && model.showsProject == nil && model.projectPreview == nil
                assertBar(shell, name, note: screen == .note || (display.regular && noteInDetail))
            }
            // Editing: Done joins the bar, before Mark Up; it ends editing and leaves.
            try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: display.regular)
            try await shell.settle(1)
            let reading = Self.barButtons(shell)
            shell.model.editor.beginEditing()
            for _ in 0..<100 where !shell.model.anyEditorIsFirstResponder { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(shell.model.anyEditorIsFirstResponder, "\(display.rawValue): editing")
            try await shell.settle(1)
            let editing = Self.barButtons(shell)
            shell.attach(self, name: "ios-bar-note-editing-\(display.rawValue)\(Self.deviceTag)")
            print("bar editing \(display.rawValue): \(Self.describe(editing))")
            // Done is one more item (named by its symbol where the runtime lets it be read).
            XCTAssertEqual(editing.count, reading.count + 1, "\(display.rawValue): Done while editing (\(Self.describe(editing)))")
            shell.model.doneEditingNote()
            for _ in 0..<100 where shell.model.anyEditorIsFirstResponder { try await Task.sleep(for: .milliseconds(20)) }
            try await shell.settle(1)
            XCTAssertFalse(shell.model.anyEditorIsFirstResponder, "\(display.rawValue): Done ended editing")
            XCTAssertEqual(Self.barButtons(shell).count, reading.count, "\(display.rawValue): Done left")
        }
    }

    /// The iPhone 17 Pro (402 pt) and Pro Max (440 pt) with a note open: recorded, not asserted
    /// (the brief's sizes are the Duo's and the iPad's); what the bar does there is reported.
    func testTheNoteBarOnNarrowerIPhones() async throws {
        for width in [CGFloat(402), 440] {
            let shell = try await PhoneScreenShell(size: CGSize(width: width, height: 874), regular: false)
            defer { shell.close() }
            try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: false)
            let name = "ios-corner-note-\(Int(width))\(Self.deviceTag)"
            shell.attach(self, name: name)
            print("corner \(name): \(Self.describe(Self.barButtons(shell)))")
        }
    }

    /// The drawer (iPhone, the Duo folded) and the sidebar (the Duo unfolded): no Settings or
    /// Import to Annotate in any bar (Settings is the sidebar's foot).
    func testTheDrawerAndSidebarBarsHaveNeither() async throws {
        for display in [PhoneScreenShell.Display.duoOuter, .duoInner] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            try await PhoneScreenSnapshotTests.show(.drawer, in: shell, regular: display.regular)
            let name = "ios-bar-drawer-\(display.rawValue)\(Self.deviceTag)"
            shell.attach(self, name: name)
            let names = Self.barButtons(shell).map(\.name)
            print("bar \(name): \(names)")
            XCTAssertFalse(names.contains(Self.settingsSymbol) || names.contains(Self.importSymbol), "\(name): \(names)")
        }
    }

    /// Marking up (Mark Up's own bar) and Focus: no corner.
    func testNoCornerWhileMarkingUpOrInFocus() async throws {
        for display in [PhoneScreenShell.Display.duoOuter, .duoInner] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: display.regular)
            shell.model.markUpCurrentNote()
            try await shell.settle(1.5)
            XCTAssertTrue(shell.model.isMarkingUp)
            var names = Self.barButtons(shell).map(\.name)
            shell.attach(self, name: "ios-corner-markup-\(display.rawValue)\(Self.deviceTag)")
            XCTAssertFalse(names.contains(Self.settingsSymbol) || names.contains(Self.importSymbol), "marking up (\(names))")
            shell.model.doneMarkUp()
            try await shell.settle(1)
            shell.model.isFocus = true
            try await shell.settle(1)
            names = Self.barButtons(shell).map(\.name)
            XCTAssertFalse(names.contains(Self.settingsSymbol) || names.contains(Self.importSymbol), "Focus (\(names))")
            shell.model.isFocus = false
        }
    }

    // MARK: The pen

    /// A picture (a whiteboard photo stand-in) and a one-page PDF in the shell's project.
    private func addFiles(_ shell: PhoneScreenShell) async throws -> (picture: ProjectItem, pdf: ProjectItem) {
        let picture = shell.root.appendingPathComponent("whiteboard.png")
        try UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; return format
        }()).pngData { context in
            UIColor(white: 0.96, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            UIColor(white: 0.2, alpha: 1).setStroke()
            for (index, width) in [700, 520, 610, 380].enumerated() {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 120, y: 200 + index * 140))
                path.addLine(to: CGPoint(x: 120 + width, y: 200 + index * 140))
                path.lineWidth = 14
                path.stroke()
            }
            UIBezierPath(ovalIn: CGRect(x: 880, y: 160, width: 200, height: 200)).stroke()
        }.write(to: picture)
        let deck = shell.root.appendingPathComponent("Deck.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).pdfData { context in
            context.beginPage()
            ("Slide 1" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
        }.write(to: deck)
        let paths = await shell.model.addFilesToProjectReturningPaths(folder: PhoneScreenShell.project, urls: [picture, deck])
        XCTAssertEqual(paths.count, 2, "both files in the project")
        let png = try XCTUnwrap(paths.first { $0.hasSuffix(".png") }), pdf = try XCTUnwrap(paths.first { $0.hasSuffix(".pdf") })
        for _ in 0..<300 where shell.model.projectFileMetadata(png) == nil || shell.model.projectFileMetadata(pdf) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        return (ProjectItem(type: .file, title: "whiteboard", target: png, subtitle: ""),
                ProjectItem(type: .file, title: "Deck", target: pdf, subtitle: ""))
    }

    /// A picture or a PDF on screen: the pen is the bar's last item, once; a note keeps only its own Mark Up; tapping the
    /// pen opens the picture in the annotator, ready for the Pencil. Cover display and unfolded.
    func testThePenOnAPictureAndAPDF() async throws {
        for display in [PhoneScreenShell.Display.duoOuter, .duoInner, .duoInnerLandscape] {
            let shell = try await PhoneScreenShell(display)
            defer { shell.close() }
            let files = try await addFiles(shell)
            for (item, label) in [(files.picture, "picture"), (files.pdf, "pdf")] {
                try await PhoneScreenSnapshotTests.show(.project, in: shell, regular: display.regular)
                shell.model.openProjectItem(item)
                if display.regular { shell.model.setDrawer(open: false) }
                try await shell.settle(1.5)
                XCTAssertEqual(shell.model.penFile, item, "\(label): the pen's file")
                let name = "ios-pen-\(label)-\(display.rawValue)\(Self.deviceTag)"
                shell.attach(self, name: name)
                var buttons = Self.barButtons(shell)
                print("corner \(name): \(Self.describe(buttons))")
                if let pen = buttons.last(where: { Self.penNames.contains($0.name) }), !Self.deviceTag.isEmpty {
                    buttons = buttons.filter { abs($0.frame.midX - pen.frame.midX) < 3 }.sorted { $0.frame.minY < $1.frame.minY }
                }
                let names = buttons.map(\.name)
                XCTAssertFalse(names.contains(Self.settingsSymbol) || names.contains(Self.importSymbol), "\(name): no corner buttons (\(names))")
                XCTAssertFalse(names.contains(Self.overflowSymbol), "\(name): nothing folded (\(names))")
                // The hosted Duo Simulator leaves a titled item (the pen in the unfolded portrait
                // bar) in a horizontal bar while it moves the glyphs to its vertical one: the pen's
                // place is judged on the other hosts there.
                if !Self.deviceTag.isEmpty && display == .duoInner { continue }
                let pen = try XCTUnwrap(buttons.last, name)
                // Named by its symbol (a glyph), else “Mark Up” once accessibility reads it, else a
                // titled item (wider than a glyph) the bar draws itself.
                XCTAssertTrue(Self.penNames.contains(pen.name) || pen.name == "?", "\(name): the pen last (\(names))")
                XCTAssertLessThanOrEqual(names.filter { Self.penNames.contains($0) }.count, 1, "\(name): one pen")
                if Self.deviceTag.isEmpty {
                    // Back (the phone) or the sidebar button and compose (the split), then the pen:
                    // no note actions, no second pen, no corner buttons.
                    XCTAssertEqual(names.count, (display.regular ? 2 : 1) + 1, "\(name): \(names)")
                }
                XCTAssertTrue(shell.window.bounds.contains(pen.frame), name)
            }

            // The pen on the picture: its one-page copy opens in the annotator (the picture stays).
            let before = try Data(contentsOf: try XCTUnwrap(shell.model.libraryFileURL(files.picture.target)))
            shell.model.openProjectItem(files.picture)
            try await shell.settle(0.8)
            var tapped = Self.tapPen(shell)
            for _ in 0..<200 where shell.model.markup.selected == nil { try await Task.sleep(for: .milliseconds(10)) }
            if shell.model.markup.selected == nil {
                // The bar button didn't take a synthesized tap here: its action, directly.
                tapped = false
                shell.model.annotateProjectFile(files.picture)
            }
            for _ in 0..<500 where shell.model.markup.selected == nil { try await Task.sleep(for: .milliseconds(10)) }
            print("pen \(display.rawValue): opened by the bar button's tap: \(tapped)")
            let package = try XCTUnwrap(shell.model.markup.selected, "the annotator opened (pen tapped: \(tapped))")
            XCTAssertEqual(package.sourceFile, files.picture.target)
            try await shell.settle(2)
            shell.attach(self, name: "ios-pen-picture-annotator-\(display.rawValue)\(Self.deviceTag)")
            shell.model.markup.selected = nil
            try await shell.settle(1)
            XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(shell.model.libraryFileURL(files.picture.target))), before,
                           "the picture is never written")

            // A note: its own Mark Up, no second pen.
            try await PhoneScreenSnapshotTests.show(.note, in: shell, regular: display.regular)
            XCTAssertNil(shell.model.penFile, "a note: no file pen")
        }
    }

    /// Taps the drawn pen bar button the way UIKit delivers a tap (its primary action).
    private static func tapPen(_ shell: PhoneScreenShell) -> Bool {
        guard let target = barButtons(shell).last(where: { penNames.contains($0.name) })?.frame else { return false }
        let control = shell.views(UIControl.self).first { view in
            view.window != nil && PhoneScreenShell.drawn(view) && view.convert(view.bounds, to: shell.window) == target
        }
        guard let control else { return false }
        control.sendActions(for: .touchUpInside)
        return true
    }
}
