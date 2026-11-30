import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Open Beside on wide iOS (2026-11-12, "allow me to open two documents at once on duo and mac"):
/// at regular width (the iPhone Duo unfolded, the iPad) a second editable note shows to the right
/// of the first, two equal columns; at compact width (the Duo folded, an iPhone) it is never
/// offered, and folding with two open shows the first note only, its partner saved and kept for
/// the unfold. Real `ContentView` in the host app's scene with size-class trait overrides; temp
/// libraries only. Snapshots: `apple/build/snapshots/open-beside-duo-*`.
@MainActor
final class PhoneOpenBesideTests: XCTestCase {
    static let outer = CGSize(width: 466, height: 678)
    static let inner = CGSize(width: 669, height: 951)
    static let innerLandscape = CGSize(width: 951, height: 669)

    static let left = "# Left note\n\nThe source stays open and editable here.\n\n## What I am working through\n\nA calm split keeps both documents in view."
    static let right = "# Right note\n\nThis second note has its own editor, selection and undo history.\n\n## Beside the first\n\nChanges save back to this note without touching the left."

    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    // MARK: Model

    func testCompactNeverOpensBesideAndRegularHidesTheColumns() async throws {
        let shell = try await BesideShell(size: Self.inner, regular: true)
        defer { shell.close() }
        let model = shell.model

        model.layoutBecameCompact()
        XCTAssertFalse(model.canOpenBeside, "the Duo folded: no Open Beside")
        model.openBeside("right.md")
        XCTAssertNil(model.besidePath, "compact width never opens it")
        model.layoutBecameRegular()

        model.setDrawer(open: true)
        XCTAssertTrue(model.canOpenBeside)
        model.openBeside("right.md")
        XCTAssertEqual(model.besidePath, "right.md")
        XCTAssertEqual(model.openSheet?.path, "left.md", "the open note stays on the left")
        XCTAssertTrue(model.isBesidePaneVisible)
        XCTAssertFalse(model.drawerOpen, "the sidebar and list step aside for the two notes")
        XCTAssertEqual(model.besideEditor.text, Self.right)
        XCTAssertTrue(model.besideEditor.isEditable)

        model.openBeside("left.md")
        XCTAssertEqual(model.besidePath, "right.md", "a note is never beside itself")

        model.swapBeside()
        XCTAssertEqual(model.openSheet?.path, "right.md")
        XCTAssertEqual(model.besidePath, "left.md")
        XCTAssertEqual(model.editor.text, Self.right)
        XCTAssertEqual(model.besideEditor.text, Self.left)

        model.closeBeside()
        XCTAssertNil(model.besidePath)
        XCTAssertFalse(model.isBesidePaneVisible)
    }

    func testOpeningBesidePutsLiveAwayAndLiveTakesItsPlaceWithoutClosingIt() async throws {
        let shell = try await BesideShell(size: Self.inner, regular: true)
        defer { shell.close() }
        let model = shell.model
        model.openLiveVersion()
        XCTAssertTrue(model.live.isOpen)
        XCTAssertTrue(model.phoneShowsLiveVersion)

        model.openBeside("right.md")
        XCTAssertFalse(model.live.isOpen, "Live is put away (its session stays on disk)")
        XCTAssertFalse(model.phoneShowsLiveVersion, "the note's Note | Live page goes with it")
        XCTAssertTrue(model.isBesidePaneVisible)

        model.openLiveVersion()
        XCTAssertFalse(model.isBesidePaneVisible, "Live takes the side, as on the Mac")
        XCTAssertEqual(model.besidePath, "right.md", "Open Beside is kept for the next Open Beside")
        model.discardLiveVersion()
    }

    /// Folding mid-edit: the beside note's edit is on disk at once (not after the debounce), it
    /// stays open off screen, and unfolding shows it again with the text as typed.
    func testFoldingFlushesTheBesideSaveAndUnfoldingBringsItBack() async throws {
        let shell = try await BesideShell(size: Self.inner, regular: true)
        defer { shell.close() }
        let model = shell.model
        model.openBeside("right.md")
        try await settle(1)
        let besideView = try XCTUnwrap(model.besideEditor.textView)
        XCTAssertNotNil(besideView.window, "two editors on screen")

        let end = (model.besideEditor.text as NSString).length
        model.besideEditor.replace(NSRange(location: end, length: 0), with: "\n\nTyped beside.",
                                   selecting: NSRange(location: end + 15, length: 0), undoName: "Typing")
        XCTAssertNotNil(besideView.undoManager)
        XCTAssertTrue(besideView.undoManager?.canUndo == true, "the beside note's own undo")
        XCTAssertFalse(besideView.undoManager === model.editor.textView?.undoManager, "never the left note's stack")

        shell.display(Self.outer, .compact)
        try await settle(1.2)
        XCTAssertTrue(model.usesPhoneStack)
        let saved = try String(contentsOf: shell.root.appendingPathComponent("right.md"), encoding: .utf8)
        XCTAssertTrue(saved.hasSuffix("Typed beside."), "saved as the scene folded, not after the debounce")
        XCTAssertNil(model.besideEditor.textView?.window, "folded: the first note only")
        XCTAssertNotNil(model.editor.textView?.window, "the left note stays on screen")
        XCTAssertEqual(model.besidePath, "right.md", "kept for the unfold")

        shell.display(Self.inner, .regular)
        try await settle(1.2)
        XCTAssertNotNil(model.besideEditor.textView?.window, "unfolded: both again")
        XCTAssertNotNil(model.editor.textView?.window)
        XCTAssertTrue(model.besideEditor.text.hasSuffix("Typed beside."))
    }

    /// A project's Claude Code note beside (editable, as it opens on the left): folding saves its
    /// typing in place at once, out of the library, and unfolding shows it again as typed.
    func testFoldingFlushesAClaudeCodeNoteBesideAndUnfoldingBringsItBack() async throws {
        let shell = try await BesideShell(size: Self.inner, regular: true, claudeCode: true)
        defer { shell.close() }
        let model = shell.model
        let path = BesideShell.claudeCodeNote
        model.openBeside(path)
        XCTAssertEqual(model.besidePath, path)
        XCTAssertTrue(model.besideEditor.isEditable)
        XCTAssertNil(model.besideDetail, "no read-only line")
        try await settle(1)
        XCTAssertNotNil(model.besideEditor.textView?.window, "two editors on screen")

        let end = (model.besideEditor.text as NSString).length
        model.besideEditor.replace(NSRange(location: end, length: 0), with: "\n\nTyped beside.",
                                   selecting: NSRange(location: end + 15, length: 0), undoName: "Typing")
        shell.display(Self.outer, .compact)
        try await settle(1.2)
        XCTAssertTrue(model.usesPhoneStack)
        let saved = try String(contentsOf: shell.root.appendingPathComponent(path), encoding: .utf8)
        XCTAssertTrue(saved.hasSuffix("Typed beside."), "saved in place as the scene folded")
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path }, "never a note of the library")
        XCTAssertEqual(model.besidePath, path, "kept for the unfold")

        shell.display(Self.inner, .regular)
        try await settle(1.2)
        XCTAssertNotNil(model.besideEditor.textView?.window, "unfolded: both again")
        XCTAssertTrue(model.besideEditor.text.hasSuffix("Typed beside."))
    }

    /// Edit focuses the left note; Done ends editing wherever the keyboard is, the beside note included.
    func testDoneEndsEditingInTheBesideNote() async throws {
        let shell = try await BesideShell(size: Self.inner, regular: true)
        defer { shell.close() }
        let model = shell.model
        model.openBeside("right.md")
        try await settle(1)
        let besideView = try XCTUnwrap(model.besideEditor.textView)
        besideView.becomeFirstResponder()
        try await settle(0.6)
        XCTAssertTrue(model.besideEditorIsFirstResponder)
        XCTAssertFalse(model.editorIsFirstResponder)
        XCTAssertTrue(model.anyEditorIsFirstResponder, "the toolbar shows Done")
        model.doneEditingNote()
        try await settle(0.6)
        XCTAssertFalse(besideView.isFirstResponder)
        XCTAssertFalse(model.anyEditorIsFirstResponder, "Done leaves the toolbar")
        model.doneEditingNote()
        try await settle(0.6)
        XCTAssertFalse(model.editorIsFirstResponder, "Done never starts editing (there is no Edit, 2026-11-20)")
    }

    func testMenusOfferOpenBesideOnlyAtRegularWidth() {
        var phone = EnvironmentValues()
        phone.phoneLayout = true
        XCTAssertFalse(phone.besideAvailable, "the iPhone stack (the Duo folded)")
        XCTAssertTrue(EnvironmentValues().besideAvailable, "the split (the Duo unfolded, the iPad)")
        XCTAssertFalse(AppShortcut.openBeside.macOnly, "⌥⌘O on an iPad's hardware keyboard")
    }

    // MARK: Layout and snapshots

    /// Two editors side by side at regular width, the same width each; one at compact width.
    func testTwoEqualEditorsAtRegularWidthAndOneAtCompact() async throws {
        for size in [Self.inner, Self.innerLandscape] {
            let shell = try await BesideShell(size: size, regular: true)
            defer { shell.close() }
            let model = shell.model
            model.openBeside("right.md")
            try await settle(1.2)
            let left = try XCTUnwrap(model.editor.textView)
            let right = try XCTUnwrap(model.besideEditor.textView)
            XCTAssertNotNil(left.window)
            XCTAssertNotNil(right.window)
            let l = left.convert(left.bounds, to: shell.window), r = right.convert(right.bounds, to: shell.window)
            XCTAssertLessThan(l.maxX, r.minX + 2, "the second note to the right of the first (\(l) | \(r))")
            XCTAssertEqual(l.width, r.width, accuracy: 2, "two equal columns at \(size)")
            XCTAssertEqual(l.minY, r.minY, accuracy: 1, "both texts start level under their titles")
            XCTAssertGreaterThan(r.width, 250)
            print("open beside \(size): left \(l), right \(r), safe area \(shell.window.safeAreaInsets)")

            shell.display(Self.outer, .compact)
            try await settle(1.2)
            XCTAssertNil(model.besideEditor.textView?.window, "compact: one editor")
            XCTAssertNotNil(model.editor.textView?.window)
        }
    }

    /// The two titled columns light and dark. The system's vertical toolbar (sidebar, compose, Edit,
    /// Mark Up, Claude, “…”) is drawn at x ≈ 399 pt in these images in every size: the Simulator's
    /// scene is the outer display (466 pt), whose right edge the bar follows, while this test only
    /// resizes its window. On the unfolded device it sits in the 84 pt right safe area.
    func testSnapshotsAtTheDuosUnfoldedSize() async throws {
        for (name, size) in [("portrait", Self.inner), ("landscape", Self.innerLandscape)] {
            for dark in [false, true] {
                let shell = try await BesideShell(size: size, regular: true, dark: dark)
                defer { shell.close() }
                shell.model.openBeside("right.md")
                try await settle(1.5)
                shell.attach(self, name: "open-beside-duo-\(name)-\(dark ? "dark" : "light")")
                // Both notes' first lines level across the fold. In portrait the left column narrows
                // to its compact padding as the beside note opens; its offset for the new room is set
                // after the new `textContainerInset` (`EditorTextView.layoutSubviews`), else UITextView
                // restored its own and the left note sat 26 pt lower (219 against 193 pt, 2026-11-14).
                let tops = try [shell.model.editor.textView, shell.model.besideEditor.textView].map { view in
                    let tv = try XCTUnwrap(view)
                    let line = tv.layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                    return tv.convert(CGPoint(x: 0, y: line.minY + tv.textContainerInset.top), to: shell.window).y
                }
                print("open beside \(name): first lines at \(tops)")
                XCTAssertEqual(tops[0], tops[1], accuracy: 1, "\(name): both first lines level")
            }
        }
    }
}

/// `ContentView` in a window of the host's scene at `size`, `left.md` open, `right.md` beside it on
/// demand (with `claudeCode`, also a project's Claude Code note).
@MainActor
private final class BesideShell {
    static let claudeCodeNote = "Projects/Pricing/Claude Code/margin.md"
    let model: AppModel
    let window: UIWindow
    let host: UIHostingController<AnyView>
    let root: URL

    init(size: CGSize, regular: Bool, dark: Bool = false, claudeCode: Bool = false) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-beside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(PhoneOpenBesideTests.left.utf8).write(to: root.appendingPathComponent("left.md"))
        try Data(PhoneOpenBesideTests.right.utf8).write(to: root.appendingPathComponent("right.md"))
        if claudeCode {
            let note = root.appendingPathComponent(Self.claudeCodeNote)
            try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(ProjectFile.initial(name: "Pricing").utf8)
                .write(to: root.appendingPathComponent(ProjectFile.path(folder: "Projects/Pricing")))
            try Data("# Margin at 3995\n\nWhy it holds.".utf8).write(to: note)
        }
        model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.isFocus = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        host = UIHostingController(rootView: AnyView(ContentView().environment(model).environment(\.theme, .standard)))
        display(size, regular ? .regular : .compact)
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .seconds(0.01)) }
        for _ in 0..<300 where claudeCode && model.claudeCodeNote(Self.claudeCodeNote) == nil {
            try await Task.sleep(for: .seconds(0.01))
        }
        model.selectedSheet = "left.md"
        for _ in 0..<300 where model.editor.text != PhoneOpenBesideTests.left { try await Task.sleep(for: .seconds(0.01)) }
        XCTAssertEqual(model.editor.text, PhoneOpenBesideTests.left)
        try await Task.sleep(for: .seconds(0.5))
    }

    /// The Duo's displays: the scene's size and size class change together.
    func display(_ size: CGSize, _ sizeClass: UIUserInterfaceSizeClass) {
        window.frame = CGRect(origin: .zero, size: size)
        host.traitOverrides.horizontalSizeClass = sizeClass
        host.traitOverrides.verticalSizeClass = .regular
    }

    func close() {
        model.closeBeside()
        model.libraryAI.cancel()
        window.isHidden = true
        try? FileManager.default.removeItem(at: root)
    }

    func attach(_ test: XCTestCase, name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let png = image.pngData() else { return }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
