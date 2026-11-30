import AppKit
import SwiftUI
import XCTest

/// A parent folder accidentally opened as the library can point to its direct child library.
/// Synthetic folders and an offscreen view only; no real library or desktop interaction.
@MainActor
final class NestedLibraryTests: XCTestCase {
    private var root: URL!
    private var savedBookmark: Data?
    private var savedSubpath: String?

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-nested-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        savedBookmark = UserDefaults.standard.data(forKey: "ecpad.libraryBookmark")
        savedSubpath = UserDefaults.standard.string(forKey: "ecpad.librarySubpath")
        LibraryLocation.clear()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        LibraryLocation.clear()
        if let savedBookmark { UserDefaults.standard.set(savedBookmark, forKey: "ecpad.libraryBookmark") }
        if let savedSubpath { UserDefaults.standard.set(savedSubpath, forKey: "ecpad.librarySubpath") }
    }

    private func write(_ path: String, _ text: String = "# Note\n") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testDetectsAChildWithAProjectFile() throws {
        try write("Imported/Projects/Thinking/project.md")
        try write("Imported/note.md")
        XCTAssertEqual(try LibraryStore(root: root).scan().nestedLibraryCandidate, "Imported")
    }

    func testDetectsAChildWithItsOwnDotFolder() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Imported/.ecpad"), withIntermediateDirectories: true)
        XCTAssertEqual(try LibraryStore(root: root).scan().nestedLibraryCandidate, "Imported")
    }

    func testNoCandidateWithoutAMarkerOrWhenTheRootIsAlreadyALibrary() throws {
        try write("Imported/note.md")
        XCTAssertNil(try LibraryStore(root: root).scan().nestedLibraryCandidate)

        try write("Imported/Projects/Thinking/project.md")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        XCTAssertNil(try LibraryStore(root: root).scan().nestedLibraryCandidate, "the root's own .ecpad wins")
        try FileManager.default.removeItem(at: root.appendingPathComponent(".ecpad"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        XCTAssertNil(try LibraryStore(root: root).scan().nestedLibraryCandidate, "the root's own Projects folder wins")
    }

    func testSeveralCandidatesChooseTheOneWithTheMostNotes() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Few/.ecpad"), withIntermediateDirectories: true)
        try write("Few/one.md")
        try write("Most/Projects/X/project.md")
        try write("Most/one.md")
        try write("Most/Folder/two.md")
        XCTAssertEqual(try LibraryStore(root: root).scan().nestedLibraryCandidate, "Most")
    }

    func testBookmarkSubpathResolvesBelowThePickedFolderAndPlainSaveClearsIt() throws {
        let imported = root.appendingPathComponent("Imported", isDirectory: true)
        try FileManager.default.createDirectory(at: imported, withIntermediateDirectories: true)
        try LibraryLocation.save(root, subpath: "Imported", bookmarkOptions: [])
        let saved = try XCTUnwrap(LibraryLocation.resolveSavedLocation(options: []))
        XCTAssertEqual(saved.url, imported.standardizedFileURL)
        XCTAssertEqual(saved.accessURL, root.standardizedFileURL, "security scope stays on the picked parent")
        XCTAssertEqual(saved.subpath, "Imported")

        try LibraryLocation.save(root, bookmarkOptions: [])
        XCTAssertEqual(LibraryLocation.resolveSavedLocation(options: [])?.url, root.standardizedFileURL)
        XCTAssertNil(LibraryLocation.resolveSavedLocation(options: [])?.subpath, "Choose Folder clears a prior nested root")
    }

    func testUseNestedLibraryRerootsAndPersistsTheParentsBookmark() async throws {
        try write("Imported/Projects/X/project.md")
        try write("Imported/note.md")
        var remembered: (URL, String?)?
        let model = AppModel(lock: AppLock(enabled: false), saveLibraryLocation: { remembered = ($0, $1) })
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.nestedLibraryCandidate == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.nestedLibraryCandidate, "Imported")

        model.useNestedLibrary()
        for _ in 0..<300 where model.libraryURL != root.appendingPathComponent("Imported") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.libraryURL, root.appendingPathComponent("Imported").standardizedFileURL)
        XCTAssertEqual(remembered?.0, root.standardizedFileURL, "the picked parent keeps the security scope")
        XCTAssertEqual(remembered?.1, "Imported")
        XCTAssertNil(model.nestedLibraryCandidate)
        model.libraryAI.cancel()
    }

    func testExplicitLibrarySwitchUsesTheExactURLAndStartsWithoutANestedSubpath() async throws {
        try write("Imported/Projects/X/project.md")
        try write("Imported/note.md")
        var remembered: (URL, String?)?
        let model = AppModel(lock: AppLock(enabled: false), saveLibraryLocation: { remembered = ($0, $1) })
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.nestedLibraryCandidate == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.useNestedLibrary()
        for _ in 0..<300 where remembered?.1 != "Imported" { try await Task.sleep(for: .milliseconds(10)) }

        let away = root.appendingPathComponent("away")
        try write("away/Child/Projects/Y/project.md")
        await model.openLibrary(away, persist: false)
        for _ in 0..<300 where model.nestedLibraryCandidate == nil { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.libraryURL, away, "an explicit session opens the caller's exact URL")
        XCTAssertEqual(model.nestedLibraryCandidate, "Child")
        model.useNestedLibrary()
        for _ in 0..<300 where remembered?.1 != "Child" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(remembered?.0, away.standardizedFileURL)
        XCTAssertEqual(remembered?.1, "Child", "the earlier Imported subpath was cleared for this session")
        model.libraryAI.cancel()
    }

    /// `nested-library-banner-light.png`: one line and the compact glass-capsule action.
    func testBannerSnapshot() throws {
        let size = NSSize(width: 520, height: 76)
        let banner = NestedLibraryBanner(folder: "Imported") {}
            .frame(width: size.width, height: size.height)
            .background(Theme.standard.mainBg.color)
        let data = try XCTUnwrap(GlassSnapshot.render(banner, size: size, dark: false, solid: true))
        let url = try EditorSnapshotTests.write(data, name: "nested-library-banner-light")
        print("snapshot: \(url.path)")
    }
}
