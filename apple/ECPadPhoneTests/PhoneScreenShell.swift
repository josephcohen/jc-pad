import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// The app's real `ContentView` in a window of the host's scene, drawn by iOS: the screens the
/// Mac-hosted "phone" snapshots only approximate (no `#if os(iOS)` value, no Dynamic Type, no real
/// navigation bar). A temp library like the Mac's card fixture: dated notes in folders, a pinned
/// note, a picture, a project tagging three notes. Renders go to `apple/build/snapshots/ios/`.
@MainActor
final class PhoneScreenShell {
    /// The sizes the owner uses: the iPhone 17 Pro, the Duo's outer display, the Duo unfolded.
    enum Display: String, CaseIterable {
        case iphone, duoOuter = "duo-outer", duoInner = "duo-inner", duoInnerLandscape = "duo-inner-landscape"

        var size: CGSize {
            switch self {
            case .iphone: CGSize(width: 402, height: 874)
            case .duoOuter: CGSize(width: 466, height: 678)
            case .duoInner: CGSize(width: 669, height: 951)
            case .duoInnerLandscape: CGSize(width: 951, height: 669)
            }
        }

        var regular: Bool { self == .duoInner || self == .duoInnerLandscape }
    }

    static let project = "Projects/Pivot"
    static let folder = "Apple Notes"
    static let note = "Apple Notes/pivot.md"

    let model: AppModel
    let recorder = SnapshotRecorder()
    let window: UIWindow
    let host: UIHostingController<AnyView>
    let root: URL

    /// The host app's preferences before this shell, put back on `close`: the model saves the
    /// drawer, the scope and the sidebar's space as the screens change, and a later test's model
    /// would start from this fixture's folder.
    private let savedDefaults = Bundle.main.bundleIdentifier.map { (domain: $0, values: UserDefaults.standard.persistentDomain(forName: $0) ?? [:]) }

    init(size: CGSize, regular: Bool, dark: Bool = false, textSize: UIContentSizeCategory? = nil) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-screens-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try Self.writeLibrary(library, support: support)
        let voice = VoiceMemoController(recorder: recorder, transcriber: SnapshotTranscriber(),
                                        directory: { support.appendingPathComponent("voice") })
        model = AppModel(lock: AppLock(enabled: false), voice: voice,
                         connectionURL: { _ in support.appendingPathComponent("c.json") },
                         pinsURL: { _ in support.appendingPathComponent("pins.json") },
                         journalURL: { _ in support.appendingPathComponent("journal.json") },
                         claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
                         sharedClaudeNotesURL: { _ in support.appendingPathComponent("shared-claude.json") },
                         draftsURL: { _ in support.appendingPathComponent("drafts") })
        model.isFocus = false
        model.setDrawer(open: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        host = UIHostingController(rootView: AnyView(ContentView().environment(model).environment(\.theme, .standard)
            .environment(\.lockAutoPrompt, false)))
        if let textSize { host.traitOverrides.preferredContentSizeCategory = textSize }
        display(size, regular ? .regular : .compact)
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(library, persist: false)
        for _ in 0..<500 where model.snapshot.sheets.count < Self.notes.count || model.project(Self.project) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(model.project(Self.project), "the fixture library loaded")
        let thumbnail = library.appendingPathComponent(Self.folder).appendingPathComponent("morning.png")
        _ = await NoteCardThumbnails.image(thumbnail, pixels: Int(Theme.standard.phoneNoteThumbnailSize * 3))
        try await settle(0.6)
    }

    convenience init(_ display: Display, dark: Bool = false, textSize: UIContentSizeCategory? = nil) async throws {
        try await self.init(size: display.size, regular: display.regular, dark: dark, textSize: textSize)
    }

    func settle(_ seconds: Double = 0.8) async throws { try await Task.sleep(for: .seconds(seconds)) }

    /// The Duo's displays: the scene's size and size class change together.
    func display(_ size: CGSize, _ sizeClass: UIUserInterfaceSizeClass) {
        window.frame = CGRect(origin: .zero, size: size)
        host.traitOverrides.horizontalSizeClass = sizeClass
        host.traitOverrides.verticalSizeClass = .regular
    }

    func close() {
        model.showNotePanelSheet = false
        model.showVoiceMemo = false
        model.closeBeside()
        model.libraryAI.cancel()
        host.dismiss(animated: false)
        window.isHidden = true
        try? FileManager.default.removeItem(at: root)
        if let savedDefaults { UserDefaults.standard.setPersistentDomain(savedDefaults.values, forName: savedDefaults.domain) }
    }

    // MARK: Screens

    /// Opens the iPhone's drawer (its state is the shell's own) the way a finished swipe from the
    /// left edge does: the edge pan's end handler with a full-width travel.
    func openPhoneDrawer() -> Bool {
        guard let pan = views(LeftEdgePan.Anchor.self).first, let ended = pan.ended else { return false }
        ended(window.bounds.width)
        return true
    }

    // MARK: Inspection

    func views<T: UIView>(_ type: T.Type, in view: UIView? = nil) -> [T] {
        let start = view ?? window
        var found: [T] = []
        var stack: [UIView] = [start]
        // Presented sheets and covers live in the window's other subviews (transition views).
        while let next = stack.popLast() {
            if let match = next as? T { found.append(match) }
            stack.append(contentsOf: next.subviews)
        }
        return found
    }

    /// Every item the navigation bars draw (each sits in a platter item view: a native glyph
    /// item is about 37–40 pt wide, a titled one wider), left to right, in window points. `widest`:
    /// only the widest bar's (the note's, under columns that slide over it).
    func barItems(widest: Bool = false) -> [CGRect] {
        let bars = views(UINavigationBar.self).filter { $0.window != nil && !$0.isHidden }
        let scope: [UIView] = widest ? Array(bars.max { $0.bounds.width < $1.bounds.width }.map { [$0] } ?? []) : [window]
        return scope.flatMap { views(UIView.self, in: $0) }
            .filter { NSStringFromClass(type(of: $0)).hasSuffix("PlatterItemView") && $0.window != nil && Self.drawn($0) }
            .map { $0.convert($0.bounds, to: window) }
            .sorted { $0.minX < $1.minX }
    }

    /// On screen: neither it nor any view above it hidden or transparent (items leaving the bar).
    static func drawn(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let next = current {
            if next.isHidden || next.alpha < 0.01 || next.layer.opacity < 0.01 { return false }
            current = next.superview
        }
        return true
    }

    func describeBar() -> String {
        barItems().map { "\(Int($0.minX))…\(Int($0.maxX)) (\(Int($0.width)) pt)" }.joined(separator: ", ")
    }

    // MARK: Rendering

    static var directory: URL {
        // .../apple/ECPadPhoneTests/PhoneScreenShell.swift -> .../apple/build/snapshots/ios
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots/ios", isDirectory: true)
    }

    @discardableResult
    func attach(_ test: XCTestCase, name: String) -> URL? {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let png = image.pngData() else { return nil }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let url = Self.directory.appendingPathComponent("\(name).png")
        try? png.write(to: url)
        return url
    }

    // MARK: Library

    static let notes: [(String, String, TimeInterval)] = [
        ("pinned.md", "# A decision to keep close\n\nThe smallest version is the one worth shipping.", -2 * 86_400),
        ("today-photo.md", "# Morning walk\n\n![](morning.png)\n\nThe air was cool and the city felt unusually quiet.", -3_600),
        ("today.md", "# What matters today\n\n10.16.26\n\n- [ ] Finish the thoughtful work\n- [x] Close the noisy channels", -7_200),
        ("pivot.md", "# Business pivot thoughts\n\nSunday, October 18, 2026 · 10:47 AM\n\n## Summary\n\nJoe reached out, which prompted this reflection on where the business goes next.\n\nThe quiet part of the work is deciding what not to do. Three paths are open, and only one of them keeps the evenings free.", -5_400),
        ("yesterday.md", "# Where we are\n\nThe launch is two weeks out and the onboarding copy still needs a pass.", -26 * 3_600),
        ("last-week.md", "# A useful conversation\n\nWe found the decision hiding underneath the list of options.", -3 * 86_400),
        ("empty-ish.md", "# Just a title\n\nSummary\n", -12 * 86_400),
        ("older.md", "# Notes from before\n\nA calm record of something I did not want to forget.", -45 * 86_400),
    ]

    private static func writeLibrary(_ library: URL, support: URL) throws {
        let folder = library.appendingPathComponent(Self.folder)
        for directory in [folder, support, library.appendingPathComponent("Work"), library.appendingPathComponent("Ideas")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let now = Date()
        for (name, text, age) in notes {
            let url = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(age)], ofItemAtPath: url.path)
        }
        for (path, text) in [("Work/launch.md", "# Launch notes\n\nA few first words."), ("Ideas/mornings.md", "# Quiet mornings\n\nWhat the first hour is for.")] {
            try Data(text.utf8).write(to: library.appendingPathComponent(path))
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60 * 86_400)],
                                                  ofItemAtPath: library.appendingPathComponent(path).path)
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 100)).pngData { context in
            UIColor(white: 0.7, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
            UIColor(white: 0.35, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 30, y: 30, width: 40, height: 40))
        }
        try image.write(to: folder.appendingPathComponent("morning.png"))
        try JSONEncoder().encode(["\(Self.folder)/pinned.md"]).write(to: support.appendingPathComponent("pins.json"))
        // A project tags three of the notes, so the lists show the chip row and card capsules.
        let path = ProjectFile.path(folder: Self.project)
        var text = ProjectFile.settingStatus(.active, in: ProjectFile.initial(name: "Pivot"))
        for name in ["pivot", "today", "yesterday"] {
            text = ProjectFile.adding(title: name.capitalized, target: "\(Self.folder)/\(name).md", section: .notes, to: text, path: path)
        }
        for (target, tags) in [("\(Self.folder)/pivot.md", ["Raw thoughts", "AI recap"]), ("\(Self.folder)/today.md", ["Raw thoughts"]),
                               ("\(Self.folder)/yesterday.md", ["Memo"])] {
            text = ProjectFile.settingTags(tags, target: target, in: text, path: path)
        }
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}

/// Never the microphone: a recorder the test speaks through.
@MainActor
final class SnapshotRecorder: VoiceRecording {
    var events = VoiceRecordingEvents()
    func start(to url: URL, events: VoiceRecordingEvents) async throws {
        self.events = events
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: url)
    }
    func pause() {}
    func resume() throws {}
    func stop() async -> String? { "" }

    func speak() {
        for level: Float in [0.1, 0.3, 0.6, 0.8, 0.5, 0.7, 0.9, 0.4, 0.2, 0.5, 0.75, 0.6, 0.35, 0.15, 0.4, 0.65, 0.85, 0.55] {
            events.level(level)
        }
        events.speech(" I walked down to the harbor this morning before anyone was up. The light was low and the water was completely still.",
                      " And I kept thinking about the pricing call")
    }
}

struct SnapshotTranscriber: VoiceTranscribing {
    func transcribe(_ url: URL) async throws -> String { "" }
}
