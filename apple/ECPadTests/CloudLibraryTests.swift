import Foundation
import Security
import XCTest

@MainActor
final class CloudLibraryTests: XCTestCase {
    private final class FakeOfferMonitor: CloudLibraryOfferMonitoring {
        private let callback: () -> Void
        private(set) var started = false
        private(set) var stopped = false
        init(_ callback: @escaping () -> Void) { self.callback = callback }
        func start() { started = true }
        func stop() { stopped = true }
        func deliver() { callback() }
    }
    private func temporaryDirectory(_ name: String = #function) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ecpad-cloud-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testResolverCreatesDocumentsAndRunsOffMainThread() async throws {
        let container = try temporaryDirectory()
        let cloud = CloudLibrary(containerURL: {
            XCTAssertFalse(Thread.isMainThread)
            return container
        })

        let documents = await cloud.resolve()

        XCTAssertEqual(documents, container.appendingPathComponent("Documents", isDirectory: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(documents).path))
    }

    func testLaunchChoiceMatrix() throws {
        let cloud = try temporaryDirectory()
        XCTAssertEqual(CloudLibrary.launchChoice(savedFolderAvailable: false, cloudDocuments: cloud), .iCloud(cloud))
        try Data("# Note".utf8).write(to: cloud.appendingPathComponent("note.md"))
        XCTAssertTrue(CloudLibrary.holdsLibrary(cloud))
        XCTAssertEqual(CloudLibrary.launchChoice(savedFolderAvailable: true, cloudDocuments: cloud), .savedFolder(showCloudBanner: true))
        XCTAssertEqual(CloudLibrary.launchChoice(savedFolderAvailable: true, cloudDocuments: nil), .savedFolder(showCloudBanner: false))
        XCTAssertEqual(CloudLibrary.launchChoice(savedFolderAvailable: false, cloudDocuments: nil), .unavailable)
    }

    func testLibraryMarkerRecognizesDotFolderWithoutReadingNotes() throws {
        let cloud = try temporaryDirectory()
        try FileManager.default.createDirectory(at: cloud.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        XCTAssertTrue(CloudLibrary.holdsLibrary(cloud))
    }

    func testFreshLaunchUsesExistingOrEmptyCloudLibrary() async throws {
        for existing in [false, true] {
            let container = try temporaryDirectory("launch-\(existing)")
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            if existing {
                try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
                try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
            }
            let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { nil },
                                 cloudLibrary: CloudLibrary(containerURL: { container }))
            model.bootstrap()
            for _ in 0..<200 where model.libraryURL == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.libraryLocationKind, .iCloud)
            XCTAssertEqual(model.libraryURL?.standardizedFileURL, documents.standardizedFileURL)
            XCTAssertFalse(model.showCloudLibraryBanner)
            // A new device's iCloud library is never seeded: the welcome note would reach every device.
            XCTAssertFalse(FileManager.default.fileExists(atPath: documents.appendingPathComponent("Welcome").path))
        }
    }

    /// iCloud's container lookup, held until released (it can take seconds at launch).
    private final class SlowContainer: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: URL??
        func answer(_ url: URL?) { lock.withLock { answer = .some(url) } }
        func wait() -> URL? {
            while true {
                if let answer = lock.withLock({ answer }) { return answer }
                usleep(2_000)
            }
        }
    }

    private final class Remembered: @unchecked Sendable { var url: URL?; var writes: [URL?] = [] }

    /// The iCloud library opens from the folder iCloud gave last time without waiting for iCloud
    /// (2026-11-14: the window stayed blank for the whole lookup); iCloud's answer is remembered,
    /// the same answer changes nothing, another opens that one, none is "iCloud unavailable". Not
    /// signed in, or the folder gone: launch waits for iCloud as before.
    func testARememberedICloudFolderOpensWithoutWaitingForICloud() async throws {
        let container = try temporaryDirectory("remembered")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        func launch(remembered: URL?, signedIn: Bool = true, answer: SlowContainer, store: Remembered) -> AppModel {
            store.url = remembered
            let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { nil },
                                 cloudLibrary: CloudLibrary(containerURL: { answer.wait() }),
                                 rememberedCloudDocuments: { store.url },
                                 rememberCloudDocuments: { store.url = $0; store.writes.append($0) },
                                 cloudSignedIn: { signedIn })
            model.bootstrap()
            return model
        }

        // Remembered, signed in: open at once, iCloud still being asked.
        var answer = SlowContainer(), store = Remembered()
        var model = launch(remembered: documents, answer: answer, store: store)
        for _ in 0..<300 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.isResolvingLibrary, "no blank window")
        XCTAssertEqual(model.libraryURL?.standardizedFileURL, documents.standardizedFileURL)
        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertEqual(model.snapshot.sheets.map(\.path), ["cloud.md"])
        XCTAssertTrue(store.writes.isEmpty, "iCloud has not answered yet")
        answer.answer(container)
        for _ in 0..<300 where store.writes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.writes.map { $0?.standardizedFileURL }, [documents.standardizedFileURL])
        XCTAssertEqual(model.libraryURL?.standardizedFileURL, documents.standardizedFileURL, "the same answer changes nothing")
        XCTAssertFalse(model.cloudLibraryUnavailable)

        // iCloud answers another folder: that one opens.
        let other = try temporaryDirectory("other-container")
        answer = SlowContainer(); store = Remembered()
        model = launch(remembered: documents, answer: answer, store: store)
        for _ in 0..<300 where model.libraryURL == nil { try await Task.sleep(for: .milliseconds(10)) }
        answer.answer(other)
        let otherDocuments = other.appendingPathComponent("Documents", isDirectory: true).standardizedFileURL
        for _ in 0..<300 where model.libraryURL?.standardizedFileURL != otherDocuments { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.libraryURL?.standardizedFileURL, otherDocuments)
        XCTAssertEqual(store.url?.standardizedFileURL, otherDocuments, "remembered for the next launch")

        // iCloud answers none: "iCloud unavailable", and nothing is remembered.
        answer = SlowContainer(); store = Remembered()
        model = launch(remembered: documents, answer: answer, store: store)
        for _ in 0..<300 where model.libraryURL == nil { try await Task.sleep(for: .milliseconds(10)) }
        answer.answer(nil)
        for _ in 0..<300 where !model.cloudLibraryUnavailable { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.cloudLibraryUnavailable)
        XCTAssertNil(store.url)

        // Not signed in, or nothing remembered: launch waits for iCloud, then remembers its answer.
        for (remembered, signedIn) in [(documents as URL?, false), (nil, true)] {
            answer = SlowContainer(); store = Remembered()
            model = launch(remembered: remembered, signedIn: signedIn, answer: answer, store: store)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(model.isResolvingLibrary)
            XCTAssertNil(model.libraryURL)
            answer.answer(container)
            for _ in 0..<300 where model.libraryURL == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.libraryURL?.standardizedFileURL, documents.standardizedFileURL)
            XCTAssertEqual(store.url?.standardizedFileURL, documents.standardizedFileURL)
        }
    }

    func testSavedFolderWithEmptyCloudShowsNoBanner() async throws {
        let root = try temporaryDirectory("saved-empty")
        let container = try temporaryDirectory("container-empty")
        let saved = LibraryLocation.Saved(url: root, accessURL: root, subpath: nil)
        let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { saved },
                             cloudLibrary: CloudLibrary(containerURL: { container }))

        model.bootstrap()
        for _ in 0..<200 where model.cloudDocumentsURL == nil { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertFalse(model.showCloudLibraryBanner)
        XCTAssertFalse(model.cloudLibraryUnavailable)
    }

    func testUntouchedWelcomeIsTheOnlyFolderSafeToReplaceAutomatically() throws {
        let root = try temporaryDirectory("untouched-welcome")
        let welcome = root.appendingPathComponent("Welcome/Welcome.md")
        try FileManager.default.createDirectory(at: welcome.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(LibraryStore.welcome.utf8).write(to: welcome)
        XCTAssertTrue(CloudLibrary.isUntouchedSeed(root))

        try Data((LibraryStore.welcome + "Mine").utf8).write(to: welcome)
        XCTAssertFalse(CloudLibrary.isUntouchedSeed(root))
        try Data(LibraryStore.welcome.utf8).write(to: welcome)
        try Data("# Real note".utf8).write(to: root.appendingPathComponent("mine.md"))
        XCTAssertFalse(CloudLibrary.isUntouchedSeed(root))
    }

    func testOnDeviceSummaryOffersRealNotesButNotTheUntouchedWelcome() async throws {
        let root = try temporaryDirectory("local-summary")
        let welcome = root.appendingPathComponent("Welcome/Welcome.md")
        try FileManager.default.createDirectory(at: welcome.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(LibraryStore.welcome.utf8).write(to: welcome)

        XCTAssertEqual(try OnDeviceLibraryTransfer.summary(of: root).noteCount, 0)
        let seededHasNotes = try await OnDeviceLibraryTransfer.hasNotesDetached(in: root)
        XCTAssertFalse(seededHasNotes)

        try Data("# Yesterday".utf8).write(to: root.appendingPathComponent("yesterday.md"))
        let projectFile = root.appendingPathComponent("Projects/Work/project.md")
        try FileManager.default.createDirectory(at: projectFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Work".utf8).write(to: projectFile)
        XCTAssertEqual(try OnDeviceLibraryTransfer.summary(of: root).noteCount, 1)
        let realHasNotes = try await OnDeviceLibraryTransfer.hasNotesDetached(in: root)
        XCTAssertTrue(realHasNotes)

        try Data((LibraryStore.welcome + "Changed").utf8).write(to: welcome)
        XCTAssertEqual(try OnDeviceLibraryTransfer.summary(of: root).noteCount, 2)
    }

    func testOnDeviceCopyPreservesFoldersAndMarkupSidecarsByteForByte() async throws {
        let source = try temporaryDirectory("local-copy-source")
        let destination = try temporaryDirectory("local-copy-destination")
        let note = source.appendingPathComponent("Ideas/Nested/yesterday.md")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Ideas/Empty"), withIntermediateDirectories: true)
        let welcome = source.appendingPathComponent("Welcome/Welcome.md")
        try FileManager.default.createDirectory(at: welcome.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(LibraryStore.welcome.utf8).write(to: welcome)
        let noteData = Data("# Yesterday\n\nAn idea.".utf8)
        try noteData.write(to: note)
        let package = MarkupPackage.make(id: "marked-note", notePath: "Ideas/Nested/yesterday.md", text: String(decoding: noteData, as: UTF8.self))
        let markupRoot = MarkupStore.root(in: source)
        let packageFolder = MarkupStore.folder(id: package.id, in: markupRoot)
        try FileManager.default.createDirectory(at: packageFolder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(package).write(to: packageFolder.appendingPathComponent(MarkupStore.sidecarName))
        try Data("pdf".utf8).write(to: packageFolder.appendingPathComponent(MarkupStore.pdfName))
        let drawing = Data([0, 1, 2, 3, 255])
        try drawing.write(to: packageFolder.appendingPathComponent("page-1.drawing"))
        let ink = source.appendingPathComponent(".ecpad/ink/yesterday.ink")
        try FileManager.default.createDirectory(at: ink.deletingLastPathComponent(), withIntermediateDirectories: true)
        let inkData = Data([9, 8, 7])
        try inkData.write(to: ink)

        let result = try await OnDeviceLibraryTransfer.copy(from: source, to: destination, deviceName: "iPad")

        XCTAssertEqual(result.noteCount, 1)
        XCTAssertEqual(result.folderName, "From iPad")
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("From iPad/Ideas/Nested/yesterday.md")), noteData)
        var emptyIsDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("From iPad/Ideas/Empty").path,
                                                     isDirectory: &emptyIsDirectory) && emptyIsDirectory.boolValue)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("From iPad/Welcome").path))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(".ecpad/markup/marked-note/page-1.drawing")), drawing)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(".ecpad/ink/yesterday.ink")), inkData)
        XCTAssertEqual(MarkupStore.load(id: package.id, in: MarkupStore.root(in: destination))?.notePath,
                       "From iPad/Ideas/Nested/yesterday.md")
        XCTAssertEqual(try Data(contentsOf: note), noteData, "bringing notes is copy-only")
    }

    func testOnDeviceCopySuffixesCollisionsAndIsIdempotentByChecksum() async throws {
        let source = try temporaryDirectory("local-collision-source")
        let destination = try temporaryDirectory("local-collision-destination")
        try Data("mine".utf8).write(to: source.appendingPathComponent("note.md"))
        let folder = destination.appendingPathComponent("From iPad", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("cloud".utf8).write(to: folder.appendingPathComponent("note.md"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let sourcePackage = MarkupPackage.make(id: "same", notePath: "note.md", text: "mine")
        let sourcePackageFolder = MarkupStore.folder(id: "same", in: MarkupStore.root(in: source))
        try FileManager.default.createDirectory(at: sourcePackageFolder, withIntermediateDirectories: true)
        try encoder.encode(sourcePackage).write(to: sourcePackageFolder.appendingPathComponent(MarkupStore.sidecarName))
        let cloudPackage = MarkupPackage.make(id: "same", notePath: "cloud.md", text: "cloud")
        let cloudPackageFolder = MarkupStore.folder(id: "same", in: MarkupStore.root(in: destination))
        try FileManager.default.createDirectory(at: cloudPackageFolder, withIntermediateDirectories: true)
        try encoder.encode(cloudPackage).write(to: cloudPackageFolder.appendingPathComponent(MarkupStore.sidecarName))

        let first = try await OnDeviceLibraryTransfer.copy(from: source, to: destination, deviceName: "iPad")
        let second = try await OnDeviceLibraryTransfer.copy(from: source, to: destination, deviceName: "iPad")

        XCTAssertEqual(first.noteCount, 1)
        XCTAssertEqual(first.copiedNoteCount, 1)
        XCTAssertEqual(second.copiedNoteCount, 0)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("note 2.md"), encoding: .utf8), "mine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("note 3.md").path))
        XCTAssertEqual(MarkupStore.load(id: "same 2", in: MarkupStore.root(in: destination))?.notePath,
                       "From iPad/note 2.md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: MarkupStore.folder(id: "same 3", in: MarkupStore.root(in: destination)).path))
    }

    func testUseICloudOffersToBringOnDeviceNotesBeforeSwitching() async throws {
        let local = try temporaryDirectory("local-use-offer")
        try Data("# Mine".utf8).write(to: local.appendingPathComponent("mine.md"))
        let container = try temporaryDirectory("local-use-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             onDeviceLibraryURL: local, onDeviceName: "iPad")
        await model.openLibrary(local, persist: false)

        model.useICloudLibrary()
        for _ in 0..<200 where !model.showOnDeviceLibraryOffer { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertTrue(model.showOnDeviceLibraryOffer)
        XCTAssertEqual(model.onDeviceLibraryNoteCount, 1)
        XCTAssertEqual(model.libraryLocationKind, .folder)
    }

    func testNotNowSwitchesToICloudAndKeepsTheSettingsRecoveryRow() async throws {
        let local = try temporaryDirectory("local-defer-source")
        try Data("# Mine".utf8).write(to: local.appendingPathComponent("mine.md"))
        let container = try temporaryDirectory("local-defer-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        var savedICloudSelection = false
        let restoreSelection = { savedICloudSelection }
        let saveSelection = { savedICloudSelection = $0 }
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             onDeviceLibraryURL: local, onDeviceName: "iPad",
                             restoreICloudLibrarySelection: restoreSelection,
                             saveICloudLibrarySelection: saveSelection)
        await model.openLibrary(local, persist: false)

        model.useICloudLibrary()
        for _ in 0..<200 where !model.showOnDeviceLibraryOffer { try await Task.sleep(for: .milliseconds(10)) }
        model.deferOnDeviceLibraryTransferAndUseICloud()
        for _ in 0..<200 where model.libraryLocationKind != .iCloud { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertTrue(model.showsOnDeviceLibraryRecovery)
        XCTAssertTrue(savedICloudSelection)
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("mine.md"), encoding: .utf8), "# Mine")

        let relaunched = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                                  onDeviceLibraryURL: local, onDeviceName: "iPad",
                                  restoreICloudLibrarySelection: restoreSelection,
                                  saveICloudLibrarySelection: saveSelection)
        relaunched.bootstrap()
        for _ in 0..<200 where relaunched.libraryLocationKind == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(relaunched.libraryLocationKind, .iCloud)
        XCTAssertEqual(try OnDeviceLibraryTransfer.summary(of: local).noteCount, 1)
        for _ in 0..<200 where !relaunched.showsOnDeviceLibraryRecovery { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(relaunched.showsOnDeviceLibraryRecovery)
    }

    func testAutomaticSwitchBecomesBringOfferWhenLocalNotesExist() async throws {
        let local = try temporaryDirectory("local-auto-offer")
        try Data("# Mine".utf8).write(to: local.appendingPathComponent("mine.md"))
        let container = try temporaryDirectory("local-auto-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             automaticCloudLibrarySource: local, onDeviceLibraryURL: local, onDeviceName: "iPad")
        await model.openLibrary(local, persist: false)

        await model.recheckCloudLibraryOffer()

        XCTAssertTrue(model.showOnDeviceLibraryOffer)
        XCTAssertFalse(model.showCloudLibraryBanner)
        XCTAssertEqual(model.libraryLocationKind, .folder)
    }

    func testBringSwitchesShowsResultAndKeepsSettingsRecoveryAvailable() async throws {
        let local = try temporaryDirectory("local-bring")
        try FileManager.default.createDirectory(at: local.appendingPathComponent("Ideas"), withIntermediateDirectories: true)
        try Data("# One".utf8).write(to: local.appendingPathComponent("one.md"))
        try Data("# Two".utf8).write(to: local.appendingPathComponent("Ideas/two.md"))
        let container = try temporaryDirectory("local-bring-container")
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             onDeviceLibraryURL: local, onDeviceName: "iPad")
        await model.openLibrary(local, persist: false)

        model.useICloudLibrary()
        for _ in 0..<200 where !model.showOnDeviceLibraryOffer { try await Task.sleep(for: .milliseconds(10)) }
        model.bringOnDeviceLibraryIntoICloud()
        for _ in 0..<400 where model.libraryLocationKind != .iCloud { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.onDeviceLibraryTransferResult?.noteCount, 2)
        XCTAssertEqual(model.onDeviceLibraryTransferResult?.folderName, "From iPad")
        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertEqual(model.onDeviceLibraryNoteCount, 2)
        XCTAssertTrue(model.showsOnDeviceLibraryRecovery)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent("one.md").path))
        model.openBroughtOnDeviceFolder()
        XCTAssertEqual(model.scope, .folder("From iPad"))
    }

    func testDeleteOnDeviceNotesRequiresConfirmationAndMovesThemToTrash() async throws {
        let local = try temporaryDirectory("local-delete")
        try Data("# Keep until confirmed".utf8).write(to: local.appendingPathComponent("keep.md"))
        try FileManager.default.createDirectory(at: local.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: local.appendingPathComponent("keep-image.png"))
        let model = AppModel(lock: AppLock(enabled: false), onDeviceLibraryURL: local, onDeviceName: "iPad")

        await model.refreshOnDeviceLibraryStatus()
        model.deleteOnDeviceLibraryNotes()
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent("keep.md").path))
        model.requestDeleteOnDeviceLibrary()
        XCTAssertTrue(model.confirmDeleteOnDeviceLibrary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent("keep.md").path))

        model.deleteOnDeviceLibraryNotes()
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("keep.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent(".trash/keep.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent(".trash/keep-image.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent(".trash/Empty").path))
        XCTAssertEqual(model.onDeviceLibraryNoteCount, 0)
    }

    func testMetadataDeliveryAutoSwitchesOnlyTheAppSeed() async throws {
        let local = try temporaryDirectory("late-local")
        let welcome = local.appendingPathComponent("Welcome/Welcome.md")
        try FileManager.default.createDirectory(at: welcome.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(LibraryStore.welcome.utf8).write(to: welcome)
        let container = try temporaryDirectory("late-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        var monitor: FakeOfferMonitor?
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             automaticCloudLibrarySource: local, startsCloudOfferMonitor: true,
                             cloudOfferMonitor: { _, callback in
                                 let made = FakeOfferMonitor(callback)
                                 monitor = made
                                 return made
                             })
        await model.openLibrary(local, persist: false)
        await model.recheckCloudLibraryOffer()
        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertTrue(monitor?.started == true)

        try Data("# Arrived".utf8).write(to: documents.appendingPathComponent("arrived.md"))
        monitor?.deliver()
        for _ in 0..<200 where model.libraryLocationKind != .iCloud { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertFalse(model.showCloudLibraryBanner)
        XCTAssertTrue(monitor?.stopped == true)
    }

    func testLaterCloudDeliveryOffersInsteadOfReplacingRealWriting() async throws {
        let local = try temporaryDirectory("late-real-local")
        try Data("# Mine".utf8).write(to: local.appendingPathComponent("mine.md"))
        let container = try temporaryDirectory("late-real-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        var monitor: FakeOfferMonitor?
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             automaticCloudLibrarySource: local, startsCloudOfferMonitor: true,
                             cloudOfferMonitor: { _, callback in
                                 let made = FakeOfferMonitor(callback)
                                 monitor = made
                                 return made
                             })
        await model.openLibrary(local, persist: false)
        await model.recheckCloudLibraryOffer()
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))

        monitor?.deliver()
        for _ in 0..<200 where !model.showCloudLibraryBanner { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertTrue(model.showCloudLibraryBanner)
        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertFalse(monitor?.stopped == true)
    }

    func testForegroundRecheckFindsALaterCloudLibrary() async throws {
        let local = try temporaryDirectory("foreground-local")
        try Data("# Mine".utf8).write(to: local.appendingPathComponent("mine.md"))
        let container = try temporaryDirectory("foreground-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }))
        await model.openLibrary(local, persist: false)
        await model.recheckCloudLibraryOffer()
        XCTAssertFalse(model.showCloudLibraryBanner)

        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        await model.recheckCloudLibraryOffer()

        XCTAssertTrue(model.showCloudLibraryBanner)
        XCTAssertEqual(model.libraryLocationKind, .folder)
    }

    func testForegroundNeverAutoSwitchesARealOrPickedFolder() async throws {
        let local = try temporaryDirectory("real-local")
        try Data("# Mine".utf8).write(to: local.appendingPathComponent("mine.md"))
        let container = try temporaryDirectory("real-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        let saved = LibraryLocation.Saved(url: local, accessURL: local, subpath: nil)
        let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { saved },
                             cloudLibrary: CloudLibrary(containerURL: { container }))
        model.bootstrap()
        for _ in 0..<200 where !model.showCloudLibraryBanner { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertTrue(model.showCloudLibraryBanner)
    }

    func testPickedFolderNeverAutoSwitchesEvenWhenItMatchesTheWelcomeSeed() async throws {
        let local = try temporaryDirectory("picked-seed")
        let welcome = local.appendingPathComponent("Welcome/Welcome.md")
        try FileManager.default.createDirectory(at: welcome.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(LibraryStore.welcome.utf8).write(to: welcome)
        let container = try temporaryDirectory("picked-seed-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        let model = AppModel(lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
                             automaticCloudLibrarySource: nil)
        await model.openLibrary(local, persist: false)

        await model.recheckCloudLibraryOffer()

        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertTrue(model.showCloudLibraryBanner)
    }

    func testUseItSwitchesFromSavedFolderAndForgetsTheBookmark() async throws {
        let root = try temporaryDirectory("saved-use")
        let container = try temporaryDirectory("container-use")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try Data("# Cloud".utf8).write(to: documents.appendingPathComponent("cloud.md"))
        let saved = LibraryLocation.Saved(url: root, accessURL: root, subpath: nil)
        var cleared = false
        let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { saved },
                             clearLibraryLocation: { cleared = true },
                             cloudLibrary: CloudLibrary(containerURL: { container }))
        model.bootstrap()
        for _ in 0..<200 where !model.showCloudLibraryBanner { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.showCloudLibraryBanner)

        model.useICloudLibrary()
        for _ in 0..<200 where model.libraryLocationKind != .iCloud { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertEqual(model.libraryURL?.standardizedFileURL, documents.standardizedFileURL)
        XCTAssertFalse(model.showCloudLibraryBanner)
        XCTAssertTrue(cleared)
        XCTAssertEqual(model.libraryLocationLabel, "iCloud Drive › EC Pad")
    }

    func testSavedFolderWinsAndOffersExistingCloudLibrary() async throws {
        let root = try temporaryDirectory("saved")
        let container = try temporaryDirectory("container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        let saved = LibraryLocation.Saved(url: root, accessURL: root, subpath: nil)
        let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { saved },
                             cloudLibrary: CloudLibrary(containerURL: { container }))

        model.bootstrap()
        for _ in 0..<200 where !model.showCloudLibraryBanner { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertEqual(model.libraryURL?.standardizedFileURL, root.standardizedFileURL)
        XCTAssertTrue(model.showCloudLibraryBanner)
    }

    func testUnavailableCloudLeavesLaunchWithoutLibrary() async throws {
        let model = AppModel(lock: AppLock(enabled: false), restoreLibraryLocation: { nil },
                             cloudLibrary: CloudLibrary(containerURL: { nil }))
        model.bootstrap()
        for _ in 0..<200 where !model.cloudLibraryUnavailable { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.hasLibrary)
        XCTAssertTrue(model.cloudLibraryUnavailable)
    }

    func testCopyVerifiesNestedFilesAndLeavesSourceUntouched() async throws {
        let source = try temporaryDirectory("source")
        let destination = try temporaryDirectory("destination")
        try FileManager.default.createDirectory(at: source.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Folder/Nested"), withIntermediateDirectories: true)
        try Data("settings".utf8).write(to: source.appendingPathComponent(".ecpad/settings.json"))
        try Data("# Note".utf8).write(to: source.appendingPathComponent("Folder/Nested/note.md"))

        let result = try await CloudLibraryMigration.copy(from: source, to: destination)

        XCTAssertEqual(result.fileCount, 2)
        XCTAssertGreaterThan(result.byteCount, 0)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("Folder/Nested/note.md")), Data("# Note".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent(".ecpad/settings.json").path))
    }

    func testCopyRefusesAnExistingLibrary() async throws {
        let source = try temporaryDirectory("source")
        let destination = try temporaryDirectory("destination")
        try Data("source".utf8).write(to: source.appendingPathComponent("source.md"))
        try Data("destination".utf8).write(to: destination.appendingPathComponent("existing.md"))

        do {
            _ = try await CloudLibraryMigration.copy(from: source, to: destination)
            XCTFail("Expected an existing-library refusal")
        } catch {
            XCTAssertEqual(error as? CloudLibraryMigration.Error, .destinationHasLibrary)
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("existing.md")), Data("destination".utf8))
    }

    func testAppModelCopiesVerifiesAndSwitchesToCloud() async throws {
        let source = try temporaryDirectory("model-source")
        let container = try temporaryDirectory("model-container")
        try FileManager.default.createDirectory(at: source.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        try Data("# Source".utf8).write(to: source.appendingPathComponent("source.md"))
        try Data("settings".utf8).write(to: source.appendingPathComponent(".ecpad/settings.json"))
        let state = try temporaryDirectory("model-state")
        let oldKey = LibraryLocation.storageKey(for: source)
        try FileManager.default.createDirectory(at: state.appendingPathComponent("Pins"), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: state.appendingPathComponent("Pins/\(oldKey).json"))
        let model = AppModel(lock: AppLock(enabled: false), clearLibraryLocation: {}, libraryStateRoot: state,
                             cloudLibrary: CloudLibrary(containerURL: { container }))
        await model.openLibrary(source, persist: false)

        model.prepareMoveLibraryToICloud()
        for _ in 0..<200 where !model.showMoveLibrarySheet { try await Task.sleep(for: .milliseconds(10)) }
        model.confirmMoveLibraryToICloud()
        for _ in 0..<400 where model.libraryLocationKind != .iCloud { try await Task.sleep(for: .milliseconds(10)) }

        let destination = container.appendingPathComponent("Documents", isDirectory: true)
        XCTAssertEqual(model.libraryLocationKind, .iCloud)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source.md")), Data("# Source".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("source.md").path))
        XCTAssertEqual(model.moveLibraryOldPath, (source.path as NSString).abbreviatingWithTildeInPath)
        XCTAssertGreaterThanOrEqual(model.moveLibrarySummary?.fileCount ?? 0, 2)   // opening may add `.ecpad/` state
        // Device-side state keyed by the library's path follows the copy; the old key's stays.
        let newKey = LibraryLocation.storageKey(for: destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathComponent("Pins/\(newKey).json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.appendingPathComponent("Pins/\(oldKey).json").path))
    }

    func testMoveOffersTheExistingCloudLibraryInsteadOfCopying() async throws {
        let source = try temporaryDirectory("offer-source")
        let container = try temporaryDirectory("offer-container")
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents.appendingPathComponent(".ecpad"), withIntermediateDirectories: true)
        try Data("# Source".utf8).write(to: source.appendingPathComponent("source.md"))
        let model = AppModel(lock: AppLock(enabled: false), clearLibraryLocation: {},
                             cloudLibrary: CloudLibrary(containerURL: { container }))
        await model.openLibrary(source, persist: false)

        model.prepareMoveLibraryToICloud()
        for _ in 0..<200 where !model.showMoveLibrarySheet { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.moveLibraryDestinationHasLibrary)
        model.confirmMoveLibraryToICloud()
        for _ in 0..<100 where model.isMovingLibrary { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: documents.appendingPathComponent("source.md").path))
    }

    func testAppModelChecksumFailureKeepsOldLibraryAndRollsBack() async throws {
        let source = try temporaryDirectory("model-source")
        let container = try temporaryDirectory("model-container")
        try Data("# Source".utf8).write(to: source.appendingPathComponent("source.md"))
        let model = AppModel(
            lock: AppLock(enabled: false), cloudLibrary: CloudLibrary(containerURL: { container }),
            migrateLibrary: { source, destination, progress in
                try await CloudLibraryMigration.copy(from: source, to: destination, digest: { url in
                    url.path.hasPrefix(destination.path + "/")
                        ? Data("mismatch".utf8)
                        : try CloudLibraryMigration.sha256(url)
                }, progress: progress)
            }
        )
        await model.openLibrary(source, persist: false)

        model.prepareMoveLibraryToICloud()
        for _ in 0..<200 where !model.showMoveLibrarySheet { try await Task.sleep(for: .milliseconds(10)) }
        model.confirmMoveLibraryToICloud()
        for _ in 0..<400 where model.isMovingLibrary { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.showMoveLibrarySheet)

        let destination = container.appendingPathComponent("Documents", isDirectory: true)
        XCTAssertEqual(model.libraryLocationKind, .folder)
        XCTAssertEqual(model.libraryURL?.standardizedFileURL, source.standardizedFileURL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("source.md").path))
        XCTAssertEqual(model.errorTitle, "Couldn't Copy Library")
    }

    func testChecksumMismatchRollsBackPartialCopy() async throws {
        let source = try temporaryDirectory("source")
        let destination = try temporaryDirectory("destination")
        try Data("one".utf8).write(to: source.appendingPathComponent("one.md"))
        try Data("two".utf8).write(to: source.appendingPathComponent("two.txt"))
        do {
            _ = try await CloudLibraryMigration.copy(from: source, to: destination, digest: { url in
                url.path.hasPrefix(destination.path + "/")
                    ? Data("mismatch".utf8)
                    : try CloudLibraryMigration.sha256(url)
            })
            XCTFail("Expected verification failure")
        } catch {
            XCTAssertEqual(error as? CloudLibraryMigration.Error, .verificationFailed("one.md"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("one.md").path))
    }

    func testSymlinkIsRefusedWithoutFollowingIt() async throws {
        let source = try temporaryDirectory("source")
        let destination = try temporaryDirectory("destination")
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("outside").path, withDestinationPath: "/private/tmp")

        do {
            _ = try await CloudLibraryMigration.copy(from: source, to: destination)
            XCTFail("Expected symlink refusal")
        } catch {
            XCTAssertEqual(error as? CloudLibraryMigration.Error, .symbolicLink("outside"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    }

    func testKeychainQueriesCarryTheExpectedSynchronizableFlags() {
        for item in [KeychainItem.libraryAIKey, .googleAIKey, .granolaKey, .personalOSCaptureToken, .notionToken] {
            XCTAssertTrue(item.synchronizable)
            XCTAssertEqual(item.addQuery[kSecAttrSynchronizable as String] as? Bool, true)
            #if os(macOS)
            XCTAssertEqual(item.addQuery[kSecUseDataProtectionKeychain as String] as? Bool, true)
            #endif
        }
        XCTAssertFalse(KeychainItem.lockPassword.synchronizable)
        XCTAssertEqual(KeychainItem.lockPassword.addQuery[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(KeychainItem.lockPassword.lookupQueries.count, 1)
        XCTAssertEqual(KeychainItem.lockPassword.lookupQueries.first?[kSecAttrSynchronizable as String] as? Bool, false)
    }

    /// A synced key is looked for first, then the pre-iCloud local item it is upgraded from.
    func testSynchronizableItemsReadSyncedThenLegacy() {
        let item = KeychainItem(service: "com.eddie.ecpad.tests.cloud-keychain", account: "query-only", synchronizable: true)
        let queries = item.lookupQueries
        XCTAssertEqual(queries.map { $0[kSecAttrSynchronizable as String] as? Bool }, [true, false])
        XCTAssertEqual(queries.map { $0[kSecAttrService as String] as? String }, Array(repeating: item.service, count: 2))
        #if os(macOS)
        XCTAssertEqual(queries[0][kSecUseDataProtectionKeychain as String] as? Bool, true)
        XCTAssertNil(queries[1][kSecUseDataProtectionKeychain as String])
        #endif
    }

    func testAppItemsStayShieldedInTests() {
        // The real items read as missing and refuse writes inside the test host.
        XCTAssertNil(KeychainItem.libraryAIKey.read())
        XCTAssertFalse(KeychainItem.notionToken.save("never-written"))
        XCTAssertFalse(KeychainItem.lockPassword.save("never-written"))
    }

    func testStateCopyFollowsTheLibraryKeyAndKeepsExistingState() throws {
        let root = try temporaryDirectory("state")
        let fm = FileManager.default
        let old = String(repeating: "a", count: 64), new = String(repeating: "b", count: 64)
        for path in ["Pins/\(old).json", "Connections/\(old)/connections.json", "Therapy/voice-memos-\(old).json",
                     "Journal/\(old).json", "Journal/\(new).json", "Unrelated/other.json"] {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }

        LibraryStateCopy.copy(from: old, to: new, in: root)

        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Pins/\(new).json")), Data("Pins/\(old).json".utf8))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Connections/\(new)/connections.json").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Therapy/voice-memos-\(new).json").path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Journal/\(new).json")), Data("Journal/\(new).json".utf8))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Pins/\(old).json").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("Unrelated").path), ["other.json"])
    }

    func testDownloaderRequestsEveryNonCurrentItemExactlyOnce() async throws {
        let root = try temporaryDirectory("downloads")
        func url(_ path: String) -> URL { root.appendingPathComponent(path) }
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var items: [CloudLibraryDownloads.Item] = []
            var requests: [URL] = []
            var scannedOnMain = false
        }
        let box = Box()
        box.items = [
            .init(url: url("note.md"), isCurrent: false, isDownloading: false),
            .init(url: url("Projects/Plan/project.md"), isCurrent: false, isDownloading: false),
            .init(url: url("Projects/Plan/brief.pdf"), isCurrent: false, isDownloading: false),
            .init(url: url(".ecpad/ink/page.json"), isCurrent: false, isDownloading: false),
            .init(url: url("current.md"), isCurrent: true, isDownloading: false),
            .init(url: url("arriving.md"), isCurrent: false, isDownloading: true),
        ]
        var pendingCounts: [Int] = []
        let downloads = CloudLibraryDownloads(
            root: root,
            scan: { _ in box.lock.withLock { if Thread.isMainThread { box.scannedOnMain = true }; return box.items } },
            request: { urls in box.lock.withLock { box.requests.append(contentsOf: urls) } },
            onPendingChange: { pendingCounts.append($0) })

        await downloads.refresh()
        await downloads.refresh()

        let expected = ["note.md", "Projects/Plan/project.md", "Projects/Plan/brief.pdf"].map(url)
        XCTAssertEqual(box.requests.sorted { $0.path < $1.path }, expected.sorted { $0.path < $1.path })
        XCTAssertEqual(downloads.pending, 4)
        XCTAssertEqual(pendingCounts, [4])
        XCTAssertFalse(box.scannedOnMain)

        // Everything arrives: nothing pending and nothing asked again.
        box.lock.withLock { box.items = box.items.map { .init(url: $0.url, isCurrent: true, isDownloading: false) } }
        await downloads.refresh()
        XCTAssertEqual(downloads.pending, 0)
        XCTAssertEqual(box.requests.count, 3)
        XCTAssertEqual(pendingCounts, [4, 0])

        // iCloud evicts a note later: it is asked for once more.
        box.lock.withLock { box.items[0] = .init(url: url("note.md"), isCurrent: false, isDownloading: false) }
        await downloads.refresh()
        await downloads.refresh()
        XCTAssertEqual(box.requests.count, 4)
        XCTAssertEqual(box.requests.last, url("note.md"))
    }

    func testLibraryScanMapsOldStylePlaceholdersAndSkipsLocalFiles() throws {
        let root = try temporaryDirectory("scan")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Folder/.away.md.icloud"))
        try Data("# Local".utf8).write(to: root.appendingPathComponent("local.md"))

        let items = CloudLibraryDownloads.scanLibrary(root)

        XCTAssertEqual(items.map(\.url.lastPathComponent), ["away.md"])
        XCTAssertEqual(items.first?.isCurrent, false)
    }

    func testPreferenceMirrorUsesLastWriterAndIgnoresDeviceState() throws {
        let suite = "ecpad-cloud-prefs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryUbiquitousKeyValueStore()
        store.values[AIModels.readingKey] = "remote-model"
        defaults.set("local-theme", forKey: "ecpad.theme")
        defaults.set(321.0, forKey: "ecpad.listWidth")

        let mirror = AppPreferenceMirror(defaults: defaults, store: store)
        mirror.start()

        XCTAssertEqual(defaults.string(forKey: AIModels.readingKey), "remote-model")
        XCTAssertEqual(store.values["ecpad.theme"] as? String, "local-theme")
        XCTAssertNil(store.values["ecpad.listWidth"])
        defaults.set("new-model", forKey: AIModels.thinkingKey)
        mirror.defaultsDidChange()
        XCTAssertEqual(store.values[AIModels.thinkingKey] as? String, "new-model")
        store.values[AIPersona.key] = "Remote persona"
        mirror.storeDidChange(keys: [AIPersona.key])
        XCTAssertEqual(defaults.string(forKey: AIPersona.key), "Remote persona")

        // Device-only traffic (window sizes) publishes nothing.
        let writes = store.writes
        defaults.set(400.0, forKey: "ecpad.listWidth")
        mirror.defaultsDidChange()
        XCTAssertEqual(store.writes, writes)
        XCTAssertNil(store.values["ecpad.listWidth"])
    }
}

private final class MemoryUbiquitousKeyValueStore: UbiquitousKeyValueStoring {
    var values: [String: Any] = [:]
    var writes = 0
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value; writes += 1 }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
    func synchronize() -> Bool { true }
}
