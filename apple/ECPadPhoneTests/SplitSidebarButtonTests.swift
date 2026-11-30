import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The regular-width split (the iPhone Duo's inner display, 669 × 951, and its landscape, 951 × 669;
/// the iPad): exactly one sidebar button, the app's own, at the top leading corner, whether the
/// columns are open (the sidebar's bar) or away (the note's bar); Hide puts the columns away and Show
/// brings the sidebar itself back, not only the list (2026-11-11: “how do I hide the sidebar in
/// landscape mode on the Duo after I've expanded it”). Real `ContentView` in the host's scene.
@MainActor
final class SplitSidebarButtonTests: XCTestCase {
    static let portrait = CGSize(width: 669, height: 951)
    static let landscape = CGSize(width: 951, height: 669)
    /// The Duo's vertical bar on the right in landscape, safe area to the app (seen on the device).
    static let duoLandscapeBar: CGFloat = 84

    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    func testLandscapeThreeColumnsHideAndShowAgain() async throws {
        try await cycle(size: Self.landscape, withList: true)
    }

    func testPortraitThreeColumnsHideAndShowAgain() async throws {
        try await cycle(size: Self.portrait, withList: true)
    }

    func testLandscapeSidebarAndNoteHideAndShowAgain() async throws {
        try await cycle(size: Self.landscape, withList: false)
    }

    func testPortraitSidebarAndNoteHideAndShowAgain() async throws {
        try await cycle(size: Self.portrait, withList: false)
    }

    /// Mark Up keeps the note alone with no sidebar button (`PhoneMarkupOverlayTests`); ending it
    /// brings the sidebar back with its button, not the list alone.
    func testMarkUpHidesTheColumnsAndEndingItBringsTheSidebarBack() async throws {
        let shell = try await Shell(size: Self.landscape)
        defer { shell.close() }
        shell.model.setDrawer(open: true)
        try await settle(1)
        shell.model.markUpCurrentNote()
        try await settle(1)
        XCTAssertTrue(shell.model.isMarkingUp)
        XCTAssertEqual(shell.split.displayMode, .secondaryOnly)
        XCTAssertFalse(shell.leading(.secondary).contains { $0.contains("Sidebar") }, "no sidebar button while marking up")
        shell.model.doneMarkUp()
        try await settle(1)
        XCTAssertFalse(shell.model.isMarkingUp)
        XCTAssertTrue(shell.onScreen(.primary), "the sidebar is back")
        XCTAssertEqual(shell.leading(.primary), ["Hide Sidebar"])
    }

    // MARK: Sidebar and list side by side (2026-11-15)

    /// The plan: beside the note where the rule says it fits, over it otherwise or where the split
    /// could not tile; nothing while the columns are away.
    func testThePlanGoesOverTheNoteWhereTheSplitCannotTile() {
        let theme = Theme.standard
        XCTAssertNil(SplitColumnsPlan.plan(open: false, withList: true, width: 951, theme: theme))
        XCTAssertEqual(SplitColumnsPlan.plan(open: true, withList: true, width: 951, theme: theme),
                       SplitColumnsPlan(behavior: .tile, mode: .twoBesideSecondary))
        XCTAssertEqual(SplitColumnsPlan.plan(open: true, withList: true, width: 669, theme: theme),
                       SplitColumnsPlan(behavior: .overlay, mode: .twoOverSecondary))
        XCTAssertEqual(SplitColumnsPlan.plan(open: true, withList: false, width: 669, theme: theme),
                       SplitColumnsPlan(behavior: .tile, mode: .oneBesideSecondary))
        XCTAssertEqual(SplitColumnsPlan.plan(open: true, withList: true, width: 951, tileRefused: true, theme: theme),
                       SplitColumnsPlan(behavior: .overlay, mode: .twoOverSecondary))
        XCTAssertEqual(SplitColumnsPlan.plan(open: true, withList: false, width: 669, tileRefused: true, theme: theme),
                       SplitColumnsPlan(behavior: .overlay, mode: .oneOverSecondary))
        XCTAssertTrue(SplitColumnsPlan.isOver(.twoOverSecondary))
        XCTAssertTrue(SplitColumnsPlan.isOver(.oneOverSecondary))
        XCTAssertFalse(SplitColumnsPlan.isOver(.twoBesideSecondary))
        XCTAssertFalse(SplitColumnsPlan.isOver(.secondaryOnly))
    }

    /// UIKit tiles three columns only while the note keeps about 464 pt: between the rule's 880 pt
    /// and that, the split reports it could not and the columns go over the note, side by side,
    /// whether the drawer opens there or the window narrows to it while they are beside the note.
    func testWhereTheSplitCannotTileTheColumnsGoOverTheNoteSideBySide() async throws {
        let theme = Theme.standard
        let narrow = CGSize(width: theme.sidebarWidth + theme.listWidth + theme.splitNoteMinWidth + 20, height: Self.landscape.height)
        XCTAssertTrue(theme.splitColumnsFitBeside(width: narrow.width, withList: true), "the rule says beside")
        try await sideBySide(size: narrow, over: true)

        let shell = try await Shell(size: Self.landscape)
        defer { shell.close() }
        shell.model.setDrawer(open: true)
        try await settle(1.2)
        try assertSideBySide(shell, over: false, tag: "landscape")
        shell.resize(to: narrow)
        try await settle(1.2)
        try assertSideBySide(shell, over: true, tag: "narrowed to \(Int(narrow.width))")
        shell.resize(to: Self.landscape)
        try await settle(1.2)
        try assertSideBySide(shell, over: false, tag: "widened again")
    }

    /// The Duo unfolded in portrait: the columns go over the note, the sidebar first and the list
    /// after it, whole. Before, the list column sat at x = 0 under the floating sidebar and only
    /// the 10 pt past it showed (the split had fallen back from tile to “over” on its own).
    func testPortraitColumnsOverTheNoteSideBySide() async throws {
        for dark in [false, true] {
            try await sideBySide(size: Self.portrait, over: true, render: "ios-split-duo-inner-three-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    /// The Duo unfolded in landscape keeps an 84 pt vertical bar on the right as safe area (seen on
    /// the device, build 154): 867 pt for the columns and the note.
    func testLandscapeWithTheBarColumnsSideBySide() async throws {
        for dark in [false, true] {
            try await sideBySide(size: Self.landscape, rightInset: Self.duoLandscapeBar, over: nil,
                                 render: "ios-split-duo-inner-landscape-three-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    /// Where they fit, the columns stay beside the note, side by side as before.
    func testLandscapeTiledColumnsSideBySide() async throws {
        try await sideBySide(size: Self.landscape, over: false)
    }

    /// Closing and opening again puts the columns back the same way.
    func testPortraitColumnsOverTheNoteAfterHideAndShow() async throws {
        let shell = try await Shell(size: Self.portrait)
        defer { shell.close() }
        shell.model.setDrawer(open: true)
        try await settle(1.2)
        shell.model.setDrawer(open: false)
        try await settle(1)
        shell.model.setDrawer(open: true)
        try await settle(1.2)
        try assertSideBySide(shell, over: true, tag: "portrait reopened")
    }

    /// Unfolding or turning the device flips the plan between beside and over: the same split (the
    /// columns keep their state) shows the columns side by side either way.
    func testTurningKeepsTheSplitAndTheColumnsSideBySide() async throws {
        let shell = try await Shell(size: Self.landscape)
        defer { shell.close() }
        shell.model.setDrawer(open: true)
        try await settle(1.2)
        let split = shell.split
        try assertSideBySide(shell, over: false, tag: "landscape")
        shell.resize(to: Self.portrait)
        try await settle(1.2)
        XCTAssertTrue(shell.split === split, "the split survives the plan's flip")
        try assertSideBySide(shell, over: true, tag: "turned to portrait")
        shell.resize(to: Self.landscape)
        try await settle(1.2)
        XCTAssertTrue(shell.split === split, "the split survives the plan's flip back")
        try assertSideBySide(shell, over: false, tag: "turned back to landscape")
    }

    /// A sidebar longer than the screen fades into its footer (the iCloud and version lines)
    /// instead of stopping at a hard edge, where half a row showed as a stray mark
    /// (2026-11-15, the Duo). The band just above the footer is the sidebar's own surface.
    func testTheSidebarsRowsFadeIntoItsFooter() async throws {
        for dark in [false, true] {
            let shell = try await Shell(size: Self.portrait, dark: dark, folders: 24)
            defer { shell.close() }
            shell.model.setDrawer(open: true)
            try await settle(1.2)
            // The library's later scan of the fixture can rebuild the split: wait for its sidebar.
            for _ in 0..<50 where Shell.find(UISplitViewController.self, in: shell.host).map({ _ in !shell.onScreen(.primary) }) ?? true {
                try await settle(0.1)
            }
            let column = try XCTUnwrap(shell.split.viewController(for: .primary)?.view)
            let scroll = try XCTUnwrap(Shell.views(UIScrollView.self, in: column).max { $0.bounds.height < $1.bounds.height })
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height, "the fixture overflows the sidebar")
            let frame = scroll.convert(scroll.bounds, to: shell.window)
            // The last point above the footer, across the rows' text, with the rows scrolled
            // through a whole row's height (some offset puts a row's words right at the edge).
            let band = CGRect(x: frame.minX + Theme.standard.drawerInset + Theme.standard.drawerRowPadX, y: frame.maxY - 1.5,
                              width: frame.width / 2, height: 1)
            var spread: CGFloat = 0
            for offset in stride(from: CGFloat(0), through: Theme.standard.drawerRowHeightTouch, by: 4) {
                scroll.contentOffset.y = offset
                scroll.layoutIfNeeded()
                spread = max(spread, try shell.luminanceSpread(in: band))
            }
            // Faded: about 0.06 (a word at 6 % at the edge). Cut off: 0.72 light, 0.94 dark (2026-11-15).
            XCTAssertLessThan(spread, 0.1, "nothing but the sidebar's surface just above its footer (spread \(spread))")
            scroll.contentOffset.y = 0
            try shell.save(name: "ios-split-duo-inner-sidebar-bottom-\(dark ? "dark" : "light")")
        }
    }

    private func sideBySide(size: CGSize, rightInset: CGFloat = 0, over: Bool?, render: String? = nil, dark: Bool = false) async throws {
        let shell = try await Shell(size: size, dark: dark, rightInset: rightInset)
        defer { shell.close() }
        shell.model.setDrawer(open: true)
        try await settle(1.2)
        let tag = "\(Int(size.width))x\(Int(size.height)) right inset \(Int(rightInset))"
        try assertSideBySide(shell, over: over, tag: tag)
        if let render { try shell.save(name: render) }
    }

    /// The sidebar, then the list's visible content after it, at least `listMinWidth` wide and on
    /// screen. Over the note a tap on the note puts them away and a tap on either column doesn't;
    /// beside it the note is the note. `over` nil: whichever the split shows.
    private func assertSideBySide(_ shell: Shell, over: Bool?, tag: String) throws {
        let theme = Theme.standard
        let split = shell.split
        let state = shell.describe()
        XCTAssertTrue(shell.model.listColumnVisible, "\(tag): three columns")
        let showsOver = SplitColumnsPlan.isOver(split.displayMode)
        XCTAssertTrue(showsOver || split.displayMode == .twoBesideSecondary, "\(tag): the columns show (\(state))")
        if let over { XCTAssertEqual(showsOver, over, "\(tag): \(over ? "over" : "beside") the note (\(state))") }
        let sidebar = try XCTUnwrap(shell.frame(.primary), "\(tag): the sidebar is in the window (\(state))")
        let list = try XCTUnwrap(shell.visibleFrame(.supplementary), "\(tag): the list is in the window (\(state))")
        XCTAssertGreaterThanOrEqual(sidebar.minX, -0.5, "\(tag): the sidebar starts on screen (\(state))")
        XCTAssertGreaterThanOrEqual(list.minX, sidebar.maxX - 0.5, "\(tag): the list starts after the sidebar, not under it (\(state))")
        XCTAssertGreaterThanOrEqual(list.width, theme.listMinWidth - 0.5, "\(tag): the list keeps its width (\(state))")
        XCTAssertLessThanOrEqual(list.maxX, split.view.bounds.width - split.view.safeAreaInsets.right + 0.5, "\(tag): the list ends on screen (\(state))")
        let probe = try XCTUnwrap(shell.probe)
        XCTAssertFalse(probe.dismissesTap(at: CGPoint(x: sidebar.midX, y: sidebar.midY)), "\(tag): a tap on the sidebar stays")
        XCTAssertFalse(probe.dismissesTap(at: CGPoint(x: list.midX, y: list.midY)), "\(tag): a tap on the list stays")
        let onNote = CGPoint(x: (list.maxX + split.view.bounds.width - split.view.safeAreaInsets.right) / 2, y: list.midY)
        XCTAssertEqual(probe.dismissesTap(at: onNote), showsOver, "\(tag): a tap on the note \(showsOver ? "puts the columns away" : "is the note's")")
        if showsOver, shell.model.drawerOpen {
            probe.tappedOutside()
            XCTAssertFalse(shell.model.drawerOpen, "\(tag): the tap closed the drawer")
            shell.model.setDrawer(open: true)
        }
    }

    private func cycle(size: CGSize, withList: Bool) async throws {
        let shell = try await Shell(size: size)
        defer { shell.close() }
        if !withList, let path = shell.model.openSheet?.path { shell.model.openProjectSidebarNote(path) }
        shell.model.setDrawer(open: true)
        try await settle(1.2)
        XCTAssertEqual(shell.model.listColumnVisible, withList)
        let tag = "\(Int(size.width))x\(Int(size.height))-\(withList ? "three" : "two")"
        // The split is measured inside the safe area (this host has none at the sides; the Duo's
        // landscape bar is `testLandscapeWithTheBarColumnsSideBySide`'s).
        let usable = size.width - shell.window.safeAreaInsets.left - shell.window.safeAreaInsets.right
        let beside = Theme.standard.splitColumnsFitBeside(width: usable, withList: withList)

        // Open: the sidebar is on screen with the one button, the note's bar has none.
        func assertOpen(_ step: String) throws {
            XCTAssertTrue(shell.onScreen(.primary), "\(tag) \(step): the sidebar column is on screen")
            XCTAssertEqual(shell.leading(.primary), ["Hide Sidebar"], "\(tag) \(step): Hide Sidebar leads the sidebar's bar")
            XCTAssertEqual(shell.sidebarButtonCount, 1, "\(tag) \(step): one sidebar button on screen")
            let bar = try XCTUnwrap(shell.bar(.primary))
            let frame = bar.convert(bar.bounds, to: shell.window)
            XCTAssertTrue(shell.window.bounds.contains(CGPoint(x: frame.minX + 30, y: frame.midY)), "\(tag) \(step): its bar is on screen (\(frame))")
            XCTAssertLessThanOrEqual(frame.minX, shell.window.safeAreaInsets.left + 16, "\(tag) \(step): at the leading edge (\(frame))")
            if withList { XCTAssertTrue(shell.onScreen(.supplementary), "\(tag) \(step): the list too") }
            XCTAssertEqual(shell.split.displayMode,
                           withList ? (beside ? .twoBesideSecondary : .twoOverSecondary) : (beside ? .oneBesideSecondary : .oneOverSecondary),
                           "\(tag) \(step): beside the note when it keeps an iPhone's width, else over it")
        }
        try assertOpen("open")
        try shell.attach(self, name: "split-\(tag)-open")

        shell.model.toggleSidebar()   // what Hide Sidebar does
        try await settle(1.2)
        XCTAssertFalse(shell.model.drawerOpen)
        XCTAssertEqual(shell.split.displayMode, .secondaryOnly, "\(tag): the note alone")
        XCTAssertFalse(shell.onScreen(.primary), "\(tag): the sidebar is away")
        XCTAssertEqual(shell.leading(.secondary), ["Show Sidebar", "New Note"], "\(tag): Show Sidebar leads the note's bar")
        XCTAssertEqual(shell.sidebarButtonCount, 1, "\(tag): one sidebar button on screen")
        try shell.attach(self, name: "split-\(tag)-closed")

        shell.model.toggleSidebar()   // Show Sidebar: the sidebar itself comes back, not the list alone
        try await settle(1.2)
        try assertOpen("shown again")
        try shell.attach(self, name: "split-\(tag)-shown-again")

        // A left swipe over the sidebar hides the columns (`IPadPanelSwipeGesture`'s action).
        shell.model.setDrawer(open: false)
        try await settle(1.2)
        XCTAssertFalse(shell.onScreen(.primary))
    }
}

/// `ContentView` at regular width in a window of `size`, the note open.
@MainActor
private final class Shell {
    let model: AppModel
    let window: UIWindow
    let host: UIViewController
    private let root: URL

    /// `rightInset`: safe area on the right, as the Duo's vertical bar in landscape.
    /// `folders`: that many projects, each in its folder with a note (a sidebar longer than the
    /// screen; the sidebar lists projects only since 2026-11-20).
    init(size: CGSize, dark: Bool = false, rightInset: CGFloat = 0, folders: Int = 0) async throws {
        let note = "# Split\n\nA short note for the split.\n"
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-split-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        for index in 0..<folders {
            let folder = root.appendingPathComponent(String(format: "Folder %02d", index + 1))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("# Sample \(index + 1)\n\nFixture text.\n".utf8).write(to: folder.appendingPathComponent("sample.md"))
            let project = ProjectFile.folder + "/" + String(format: "Project %02d", index + 1)
            let file = root.appendingPathComponent(ProjectFile.path(folder: project))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(ProjectFile.initial(name: String(format: "Project %02d", index + 1)).utf8).write(to: file)
        }
        model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.isFocus = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        self.host = host
        window.frame = CGRect(origin: .zero, size: size)
        host.traitOverrides.horizontalSizeClass = .regular
        host.traitOverrides.verticalSizeClass = .regular
        host.additionalSafeAreaInsets.right = rightInset
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        // With fixture folders a sample may open first; any note will do for the sidebar.
        let opened = { [model] in folders == 0 ? model.editor.text == note : !model.editor.text.isEmpty }
        for _ in 0..<300 where !opened() { try await Task.sleep(for: .seconds(0.01)) }
        XCTAssertTrue(opened(), "a note is open")
        try await Task.sleep(for: .seconds(0.5))
    }

    func close() {
        model.libraryAI.cancel()
        window.isHidden = true
        try? FileManager.default.removeItem(at: root)
    }

    var split: UISplitViewController { Self.find(UISplitViewController.self, in: host)! }

    private func navigation(_ column: UISplitViewController.Column) -> UINavigationController? {
        split.viewController(for: column) as? UINavigationController
    }

    func onScreen(_ column: UISplitViewController.Column) -> Bool {
        guard let view = split.viewController(for: column)?.view, view.window != nil else { return false }
        return view.convert(view.bounds, to: window).intersects(window.bounds)
    }

    func bar(_ column: UISplitViewController.Column) -> UINavigationBar? {
        navigation(column).flatMap { $0.isNavigationBarHidden ? nil : $0.navigationBar }
    }

    private func items(_ column: UISplitViewController.Column, leading: Bool) -> [String] {
        guard let item = (navigation(column)?.topViewController ?? split.viewController(for: column))?.navigationItem else { return [] }
        let groups = leading ? item.leadingItemGroups : item.trailingItemGroups
        let extra = (leading ? item.leftBarButtonItems : item.rightBarButtonItems) ?? []
        return (groups.flatMap(\.barButtonItems) + extra).map { $0.accessibilityLabel ?? $0.title ?? "?" }
    }

    func leading(_ column: UISplitViewController.Column) -> [String] { items(column, leading: true) }

    /// Every bar item of the columns on screen.
    var allItems: [String] {
        [UISplitViewController.Column.primary, .supplementary, .secondary].filter(onScreen)
            .flatMap { items($0, leading: true) + items($0, leading: false) }
    }

    var sidebarButtonCount: Int {
        allItems.filter { $0 == "Hide Sidebar" || $0 == "Show Sidebar" }.count + (split.displayModeButtonVisibility == .never ? 0 : 1)
    }

    func attach(_ test: XCTestCase, name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }

    /// The column's frame in the split's coordinates (nil when its view is not in a window).
    func frame(_ column: UISplitViewController.Column) -> CGRect? {
        guard let view = split.viewController(for: column)?.view, view.window != nil else { return nil }
        return view.convert(view.bounds, to: split.view)
    }

    /// The part of the column its content uses: its frame inside its own safe area at the sides
    /// (UIKit insets the list's content past the floating sidebar that covers its leading part).
    func visibleFrame(_ column: UISplitViewController.Column) -> CGRect? {
        guard let view = split.viewController(for: column)?.view, let frame = frame(column) else { return nil }
        let insets = view.safeAreaInsets
        return CGRect(x: frame.minX + insets.left, y: frame.minY, width: frame.width - insets.left - insets.right, height: frame.height)
    }

    var probe: SplitColumnsBridge.Probe? { Self.views(SplitColumnsBridge.Probe.self, in: split.view).first }

    func resize(to size: CGSize) {
        window.frame = CGRect(origin: .zero, size: size)
        window.layoutIfNeeded()
    }

    /// Mode and column frames, for failure messages.
    func describe() -> String {
        let columns = [("sidebar", UISplitViewController.Column.primary), ("list", .supplementary), ("note", .secondary)]
            .map { "\($0.0)=\(frame($0.1).map { "\($0)" } ?? "nil")" }.joined(separator: " ")
        return "displayMode \(split.displayMode.rawValue) preferred \(split.preferredSplitBehavior.rawValue)/\(split.preferredDisplayMode.rawValue) \(columns) list content from \(visibleFrame(.supplementary).map { "\($0.minX)" } ?? "nil")"
    }

    /// Also writes the picture to `apple/build/snapshots/ios/<name>.png` (fixture text only).
    func save(name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        try FileManager.default.createDirectory(at: PhoneScreenShell.directory, withIntermediateDirectories: true)
        try png.write(to: PhoneScreenShell.directory.appendingPathComponent("\(name).png"))
    }

    /// The largest difference in luminance (0…1) between the window's pixels in `rect`.
    func luminanceSpread(in rect: CGRect) throws -> CGFloat {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let cg = try XCTUnwrap(image.cgImage)
        let scale = image.scale
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        let crop = try XCTUnwrap(cg.cropping(to: pixels))
        let width = crop.width, height = crop.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        var low: CGFloat = 1, high: CGFloat = 0
        for index in stride(from: 0, to: data.count, by: 4) {
            let value = (0.2126 * CGFloat(data[index]) + 0.7152 * CGFloat(data[index + 1]) + 0.0722 * CGFloat(data[index + 2])) / 255
            low = min(low, value); high = max(high, value)
        }
        return high - low
    }

    static func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    static func find<T: UIViewController>(_ type: T.Type, in controller: UIViewController) -> T? {
        if let match = controller as? T { return match }
        for child in controller.children { if let match = find(type, in: child) { return match } }
        return controller.presentedViewController.flatMap { find(type, in: $0) }
    }
}
