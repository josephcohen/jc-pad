import AppKit
import SwiftUI
import XCTest

/// The project connection controls render only synthetic folders in temporary libraries.
/// Picker previews bypass credentials and requests; the renderer never shows its window.
@MainActor
final class ProjectGranolaFolderViewTests: XCTestCase {
    private let folder = "Projects/Forward"
    private let source = GranolaFolder(id: "folder-forward", name: "Forward Team")
    private var models: [AppModel] = []
    private var roots: [URL] = []

    override func tearDown() {
        for model in models {
            model.projectGranolaFolders.cancelAll()
            model.libraryAI.cancel()
        }
        models = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private func fixture() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ec-project-granola-view-\(UUID().uuidString)")
        roots.append(root)
        let library = root.appendingPathComponent("library")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library.appendingPathComponent(folder), withIntermediateDirectories: true)
        let connection = ProjectGranolaFolder(folderID: source.id, name: source.name)
        let text = try ProjectGranolaFolder.setting(connection, in: "# Forward\n\nSynthetic project.\n")
        try Data(text.utf8).write(to: library.appendingPathComponent(folder + "/project.md"))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("granola.json"))
        let model = meetingAppModel(support: support, granola: granola)
        models.append(model)
        await model.openLibrary(library, persist: false)
        await model.refresh()
        model.projectGranolaFolders.cancelAll()
        XCTAssertEqual(model.project(folder)?.granolaFolder?.folderID, source.id)
        return model
    }

    func testCandidatesSearchNamesWithoutCaseOrSurroundingWhitespace() {
        let folders = [
            GranolaFolder(id: "work", name: "Work"),
            GranolaFolder(id: "therapy-personal", name: "Personal"),
            GranolaFolder(id: "archive", name: "Therapy Archive"),
            GranolaFolder(id: "current", name: "Therapy")
        ]
        XCTAssertEqual(ProjectGranolaFolderPicker.candidates(folders, query: "  tHeRaPy \n").map(\.id),
                       ["current", "archive"])
        XCTAssertTrue(ProjectGranolaFolderPicker.candidates(folders, query: "Unlisted").isEmpty)
    }

    func testCandidatesUseNaturalNameOrderAndStableOrderingForMatchingNames() {
        let folders = [
            GranolaFolder(id: "ten", name: "Team 10"),
            GranolaFolder(id: "two-b", name: "Team 2"),
            GranolaFolder(id: "books", name: "Books"),
            GranolaFolder(id: "two-a", name: "Team 2")
        ]
        let expected = ["books", "two-a", "two-b", "ten"]
        XCTAssertEqual(ProjectGranolaFolderPicker.candidates(folders, query: "").map(\.id), expected)
        XCTAssertEqual(ProjectGranolaFolderPicker.candidates(Array(folders.reversed()), query: " \n ").map(\.id), expected)
        XCTAssertTrue(ProjectGranolaFolderPicker.candidates([], query: "").isEmpty)
    }

    /// The project's “…” always has the Granola folder: Link Granola Folder… until one is linked
    /// (and again after Unlink), the Granola Folder submenu while it is.
    func testTheMoreMenuOffersTheLinkUntilAFolderIsLinked() async throws {
        XCTAssertEqual(ProjectGranolaFolderMenu.linkTitle, "Link Granola Folder…")
        XCTAssertTrue(ProjectGranolaFolderMenu.offersLink(nil), "never linked")
        let model = try await fixture()
        XCTAssertFalse(ProjectGranolaFolderMenu.offersLink(model.project(folder)?.granolaFolder), "linked: its actions")
        model.unlinkProjectGranolaFolder(folder)
        XCTAssertTrue(ProjectGranolaFolderMenu.offersLink(model.project(folder)?.granolaFolder), "unlinked: the link again")
        model.requestLinkGranolaFolder(folder)
        XCTAssertTrue(model.showProjectGranolaFolderPicker)
        XCTAssertEqual(model.projectGranolaFolderPickerTarget, folder)
    }

    func testPickerReadyEmptyMissingKeyAndErrorInLightAndDark() async throws {
        let model = try await fixture()
        let theme = Theme.standard
        let size = NSSize(width: theme.searchWidth, height: theme.searchHeight)
        let states: [(name: String, state: ProjectGranolaFolderPicker.LoadState, folders: [GranolaFolder])] = [
            ("ready", .ready, [GranolaFolder(id: "books", name: "Books"), source,
                                GranolaFolder(id: "workshops", name: "Workshops")]),
            ("empty", .ready, []),
            ("no-key", .noKey, []),
            ("error", .failed("Granola is unavailable. Try again in a moment."), [])
        ]
        var readyAppearances: [Data] = []
        for dark in [false, true] {
            var rendered: [Data] = []
            for state in states {
                let view = ProjectGranolaFolderPicker(folder: folder, previewState: state.state,
                                                     previewFolders: state.folders)
                    .environment(model)
                let png = try XCTUnwrap(VoiceScreenTests.render(view, size: size, dark: dark))
                try assertImage(png, hasSize: size)
                let image = try XCTUnwrap(NSBitmapImageRep(data: png))
                XCTAssertGreaterThan(try XCTUnwrap(image.colorAt(x: 0, y: 0)).alphaComponent, 0.99,
                                     "the sheet supplies its own readable theme background")
                rendered.append(png)
                if state.name == "ready" { readyAppearances.append(png) }
                let url = try EditorSnapshotTests.write(png,
                    name: "project-granola-folder-picker-\(state.name)-\(dark ? "dark" : "light")")
                print("snapshot: \(url.path)")
            }
            XCTAssertEqual(Set(rendered).count, states.count,
                           "Ready, empty, missing-key and error states must produce distinct visible controls.")
        }
        XCTAssertNotEqual(readyAppearances.first, readyAppearances.last,
                          "The picker must follow the light and dark appearances.")
        XCTAssertFalse(model.granola.hasKey, "Rendering previews must not configure a real Granola connection.")
    }

    func testSourceStatusRendersInBothAppearancesAndDisappearsAfterUnlink() async throws {
        let model = try await fixture()
        let theme = Theme.standard
        let size = NSSize(width: theme.searchWidth, height: theme.drawerRowHeightTouch + theme.space7)
        let view = ProjectGranolaFolderStatus(folder: folder)
            .padding(theme.space5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(model)
        var connectedImages: [Bool: Data] = [:]
        for dark in [false, true] {
            let png = try XCTUnwrap(VoiceScreenTests.render(view, size: size, dark: dark))
            try assertImage(png, hasSize: size)
            connectedImages[dark] = png
            let url = try EditorSnapshotTests.write(png,
                name: "project-granola-folder-source-\(dark ? "dark" : "light")")
            print("snapshot: \(url.path)")
        }
        model.unlinkProjectGranolaFolder(folder)
        XCTAssertEqual(model.project(folder)?.granolaFolder?.enabled, false)
        for dark in [false, true] {
            let unlinked = try XCTUnwrap(VoiceScreenTests.render(view, size: size, dark: dark))
            XCTAssertNotEqual(connectedImages[dark], unlinked,
                              "An unlinked folder must no longer appear as an active project source.")
        }
    }

    private func assertImage(_ png: Data, hasSize size: NSSize) throws {
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertGreaterThanOrEqual(image.pixelsWide, Int(size.width))
        XCTAssertGreaterThanOrEqual(image.pixelsHigh, Int(size.height))
        XCTAssertEqual(Double(image.pixelsWide) / Double(image.pixelsHigh),
                       Double(size.width / size.height), accuracy: 0.01)
    }
}
