import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Share Project… on iPhone and iPad, in the host app (2026-11-17): a shared project arrives as
/// iOS hands documents over, a copy in the app's Documents/Inbox, which goes after Add Project and
/// after Cancel; Add opens the new project's list; both sheets lay out at iPhone width
/// (`apple/build/snapshots/ios-project-{share,incoming}-sheet-<light|dark>.png`). Temp libraries
/// only; no share UI is shown.
@MainActor
final class PhoneProjectShareTests: XCTestCase {
    private var roots: [URL] = []
    private var windows: [UIWindow] = []

    override func tearDown() {
        windows.forEach { $0.isHidden = true }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private func library(_ files: [String: String]) async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-share-\(UUID().uuidString)")
        roots.append(root)
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        model.markupRevisionRequest = { nil }
        await model.openLibrary(root, persist: false)
        let projects = files.keys.filter { $0.hasSuffix("/" + ProjectFile.fileName) }.map { ($0 as NSString).deletingLastPathComponent }
        for _ in 0..<300 where !model.hasScannedLibrary || !projects.allSatisfy({ model.project($0) != nil }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        return model
    }

    /// A sender's one-note project “Deal”, shared: its package and summary.
    private func package() async throws -> (URL, ProjectShare.Summary, AppModel) {
        let path = ProjectFile.path(folder: "Projects/Deal")
        let project = ProjectFile.adding(title: "Kickoff", target: "Work/kickoff.md", section: .notes,
                                         to: ProjectFile.initial(name: "Deal") + "\nRaising the round.\n", path: path)
        let sender = try await library([path: project, "Work/kickoff.md": "# Kickoff\n\nFirst call.\n"])
        sender.shareProject("Projects/Deal")
        for _ in 0..<500 where sender.projectShare?.state == .preparing { try await Task.sleep(for: .milliseconds(10)) }
        guard case .ready(let url, let summary)? = sender.projectShare?.state else {
            XCTFail("not ready: \(String(describing: sender.projectShare?.state))")
            throw CocoaError(.fileReadUnknown)
        }
        return (url, summary, sender)
    }

    /// The package as iOS hands it to the app: a copy in Documents/Inbox.
    private func inboxCopy(of url: URL) throws -> URL {
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let copy = inbox.appendingPathComponent("Deal-\(UUID().uuidString).ecpadproject")
        try FileManager.default.copyItem(at: url, to: copy)
        roots.append(copy)
        return copy
    }

    private func arrive(_ copy: URL, in receiver: AppModel) async throws -> IncomingProjectPackage {
        receiver.receiveIncomingFile(copy)
        for _ in 0..<300 where receiver.incomingProjectPackage == nil && receiver.errorMessage == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let request = try XCTUnwrap(receiver.incomingProjectPackage, receiver.errorMessage ?? "")
        XCTAssertEqual(request.inboxCopy, copy, "iOS's inbox copy is ours to remove")
        XCTAssertTrue(receiver.showIncomingProjectPackage)
        XCTAssertNil(receiver.incomingProjectFile, "never “Add Deal.ecpadproject to…”")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "kept until Add or Cancel")
        return request
    }

    func testTheInboxCopyGoesAfterAddProjectAndTheProjectOpens() async throws {
        let (url, _, _) = try await package()
        let copy = try inboxCopy(of: url)
        let receiver = try await library(["Notes/.keep": ""])
        receiver.usesPhoneStack = true
        let request = try await arrive(copy, in: receiver)
        let folder = await receiver.addIncomingProject(request)
        XCTAssertEqual(folder, "Projects/Deal")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "the inbox copy goes after Add")
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.copy.path))
        XCTAssertEqual(receiver.project("Projects/Deal")?.entries.map(\.target), ["kickoff.md"])
        XCTAssertEqual(receiver.phonePath, [.list], "the new project's list")
        XCTAssertEqual(receiver.activeProjectFolder, "Projects/Deal")
    }

    func testTheInboxCopyGoesAfterCancelAndNothingIsWritten() async throws {
        let (url, _, _) = try await package()
        let copy = try inboxCopy(of: url)
        let receiver = try await library(["Notes/.keep": ""])
        let request = try await arrive(copy, in: receiver)
        receiver.cancelIncomingProject(request)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "the inbox copy goes after Cancel")
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.copy.path))
        XCTAssertNil(receiver.incomingProjectPackage)
        XCTAssertTrue(receiver.projects.isEmpty)
    }

    func testBothSheetsLayOutAtIPhoneWidth() async throws {
        let (url, summary, sender) = try await package()
        let receiver = try await library(["Notes/.keep": ""])
        let request = try await arrive(try inboxCopy(of: url), in: receiver)
        let share = ProjectShareRequest(folder: "Projects/Deal", name: "Deal", state: .ready(url, summary))
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try render(ProjectShareSheet(model: sender, request: share), name: "ios-project-share-sheet-\(suffix)", dark: dark)
            try render(IncomingProjectSheet(model: receiver, request: request), name: "ios-project-incoming-sheet-\(suffix)", dark: dark)
        }
        receiver.cancelIncomingProject(request)
    }

    /// The sheet in a window at iPhone width; its height fits and it draws.
    private func render(_ view: some View, name: String, dark: Bool) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: view)
        // The window's own safe area (the status bar) is not the sheet's: a sheet starts below it.
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: 430, height: 900))
        XCTAssertGreaterThan(size.height, 150, name)
        XCTAssertLessThan(size.height, 500, name)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.frame = CGRect(x: 0, y: 0, width: 430, height: size.height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        windows.append(window)
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let png = try XCTUnwrap(UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // .../apple/ECPadPhoneTests/PhoneProjectShareTests.swift -> .../apple/build/snapshots
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
