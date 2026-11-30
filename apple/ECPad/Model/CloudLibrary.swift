import CryptoKit
import Foundation

/// EC Pad's public iCloud Drive document container ("EC Pad" in Files and Finder). Container
/// lookup is deliberately detached: `url(forUbiquityContainerIdentifier:)` may block while the
/// account or daemon becomes ready.
struct CloudLibrary: Sendable {
    static let identifier = "iCloud.com.eddie.ecpad"

    enum LaunchChoice: Equatable {
        case iCloud(URL)
        case savedFolder(showCloudBanner: Bool)
        case unavailable
    }

    private let containerURL: @Sendable () -> URL?

    init(containerURL: @escaping @Sendable () -> URL? = {
        FileManager.default.url(forUbiquityContainerIdentifier: CloudLibrary.identifier)
    }) {
        self.containerURL = containerURL
    }

    /// `<container>/Documents` (created when missing), or nil when iCloud Drive is off or signed out.
    func resolve() async -> URL? {
        let resolve = containerURL
        return await Task.detached(priority: .userInitiated) {
            guard let container = resolve() else { return nil }
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
                return documents
            } catch {
                return nil
            }
        }.value
    }

    /// `holdsLibrary` off the main thread (the container may still be materializing).
    static func holdsLibraryDetached(_ documents: URL) async -> Bool {
        await Task.detached(priority: .userInitiated) { holdsLibrary(documents) }.value
    }

    /// A top-level Markdown file (or its not-yet-downloaded placeholder) or EC Pad's own state
    /// folder identifies an existing library. This inspects names only; it never opens a note.
    static func holdsLibrary(_ documents: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        let state = documents.appendingPathComponent(".ecpad", isDirectory: true)
        if fileManager.fileExists(atPath: state.path, isDirectory: &isDirectory), isDirectory.boolValue { return true }
        guard let names = try? fileManager.contentsOfDirectory(atPath: documents.path) else { return false }
        return names.contains { name in
            let lower = name.lowercased()
            return lower.hasSuffix(".md") || (lower.hasPrefix(".") && lower.hasSuffix(".md.icloud"))
        }
    }

    /// The app-owned local library is disposable only while its sole visible file is the original,
    /// byte-identical seeded welcome note. Hidden EC Pad state does not count as writing.
    static func isUntouchedSeed(_ root: URL, fileManager: FileManager = .default) -> Bool {
        let visibleRoot = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter { !$0.lastPathComponent.hasPrefix(".") } ?? []
        guard visibleRoot.count == 1, visibleRoot[0].lastPathComponent == "Welcome",
              (try? visibleRoot[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        let visibleWelcome = (try? fileManager.contentsOfDirectory(at: visibleRoot[0], includingPropertiesForKeys: nil))?
            .filter { !$0.lastPathComponent.hasPrefix(".") } ?? []
        guard visibleWelcome.count == 1, visibleWelcome[0].lastPathComponent == "Welcome.md",
              let data = try? MaterializedFile.read(visibleWelcome[0]) else { return false }
        return data == Data(LibraryStore.welcome.utf8)
    }

    static func launchChoice(savedFolderAvailable: Bool, cloudDocuments: URL?) -> LaunchChoice {
        if savedFolderAvailable {
            return .savedFolder(showCloudBanner: cloudDocuments.map { holdsLibrary($0) } == true)
        }
        if let cloudDocuments { return .iCloud(cloudDocuments) }
        return .unavailable
    }
}

/// Copy-first move of a folder library into the iCloud library: every file is copied, then
/// checked (same relative paths, byte sizes and SHA-256). The source is never modified; any
/// failure removes the partial copy.
struct CloudLibraryMigration: Sendable {
    struct Summary: Equatable, Sendable {
        let fileCount: Int
        let byteCount: Int64
    }

    struct Progress: Equatable, Sendable {
        let copiedFiles: Int
        let totalFiles: Int
    }

    enum Error: Swift.Error, Equatable, LocalizedError {
        case destinationHasLibrary
        case destinationItemExists(String)
        case symbolicLink(String)
        case notDownloaded(String)
        case unreadable(String)
        case verificationFailed(String)

        var errorDescription: String? {
            switch self {
            case .destinationHasLibrary: "The iCloud library already contains notes or EC Pad settings."
            case .destinationItemExists(let path): "The iCloud destination already contains \(path)."
            case .symbolicLink(let path): "The library contains a symbolic link that cannot be copied safely: \(path)."
            case .notDownloaded(let path): "A file in the library is not downloaded yet: \(path). Download it in Finder and try again."
            case .unreadable(let path): "Part of the library could not be read: \(path)."
            case .verificationFailed(let path): "The copied file could not be verified: \(path)."
            }
        }
    }

    private struct File: Sendable {
        let source: URL
        let relativePath: String
        let byteCount: Int64
    }

    static func summary(of source: URL) throws -> Summary {
        let files = try files(in: source)
        return Summary(fileCount: files.count, byteCount: files.reduce(0) { $0 + $1.byteCount })
    }

    static func summaryDetached(of source: URL) async throws -> Summary {
        try await Task.detached(priority: .userInitiated) { try summary(of: source) }.value
    }

    static func copy(
        from source: URL,
        to destination: URL,
        digest: @escaping @Sendable (URL) throws -> Data = { try sha256($0) },
        progress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Summary {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard !CloudLibrary.holdsLibrary(destination, fileManager: fm) else { throw Error.destinationHasLibrary }
            let files = try files(in: source)
            let topLevel = Set(files.compactMap { $0.relativePath.split(separator: "/").first.map(String.init) })
            for item in topLevel.sorted() where fm.fileExists(atPath: destination.appendingPathComponent(item).path) {
                throw Error.destinationItemExists(item)
            }
            var createdTopLevel: Set<String> = []
            do {
                for (index, file) in files.enumerated() {
                    let target = destination.appendingPathComponent(file.relativePath)
                    if let top = file.relativePath.split(separator: "/").first { createdTopLevel.insert(String(top)) }
                    try verifiedCopy(file.source, to: target, relativePath: file.relativePath,
                                     expectedBytes: file.byteCount, digest: digest)
                    progress(Progress(copiedFiles: index + 1, totalFiles: files.count))
                }
                // The copy holds exactly the source's files: nothing missing, nothing extra.
                let expected = files.map(\.relativePath)
                let copied = try Self.files(in: destination).map(\.relativePath).filter { path in
                    path.split(separator: "/").first.map { createdTopLevel.contains(String($0)) } == true
                }
                guard copied == expected else {
                    throw Error.verificationFailed(Set(expected).symmetricDifference(copied).sorted().first ?? "")
                }
                return Summary(fileCount: files.count, byteCount: files.reduce(0) { $0 + $1.byteCount })
            } catch {
                for item in createdTopLevel { try? fm.removeItem(at: destination.appendingPathComponent(item)) }
                throw error
            }
        }.value
    }

    static func sha256(_ url: URL) throws -> Data {
        try MaterializedFile.requireMaterialized(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return Data(hash.finalize())
    }

    /// The single copy primitive for both the Mac whole-library move and the iOS merge import.
    /// A caller never treats a file as copied until its byte count and SHA-256 both match.
    static func verifiedCopy(
        _ source: URL,
        to target: URL,
        relativePath: String,
        expectedBytes: Int64? = nil,
        digest: @escaping @Sendable (URL) throws -> Data = { try sha256($0) }
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target)
        let sourceSize: Int64
        if let expectedBytes { sourceSize = expectedBytes }
        else { sourceSize = Int64((try source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let targetSize = Int64((try target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
        guard targetSize == sourceSize, try digest(source) == digest(target) else {
            try? fm.removeItem(at: target)
            throw Error.verificationFailed(relativePath)
        }
    }

    /// Every regular file under `root` (hidden ones and `.ecpad/` included), sorted by relative
    /// path. A symbolic link or an old-style iCloud placeholder refuses the whole copy rather than
    /// following it out of the library or copying a stub instead of the note; an unreadable
    /// folder refuses it rather than leaving files behind.
    private static func files(in root: URL) throws -> [File] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        final class FirstError: @unchecked Sendable { var url: URL? }
        let failure = FirstError()
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                             errorHandler: { url, _ in
                                                 if failure.url == nil { failure.url = url }
                                                 return false
                                             }) else { throw Error.unreadable(root.lastPathComponent) }
        var result: [File] = []
        let rootComponents = root.standardizedFileURL.pathComponents
        for case let url as URL in enumerator {
            let relative = url.standardizedFileURL.pathComponents.dropFirst(rootComponents.count).joined(separator: "/")
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { throw Error.symbolicLink(relative) }
            if values.isDirectory == true { continue }
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") { throw Error.notDownloaded(relative) }
            guard values.isRegularFile == true else { throw Error.unreadable(relative) }
            result.append(File(source: url, relativePath: relative, byteCount: Int64(values.fileSize ?? 0)))
        }
        if let url = failure.url { throw Error.unreadable(url.lastPathComponent) }
        return result.sorted { $0.relativePath < $1.relativePath }
    }
}

/// Copies the app-owned iOS library into an existing iCloud library without changing the source.
/// Writer-visible files live below `From <device>`; markup stays in iCloud's canonical hidden
/// folders so Pencil work remains usable. Only the byte-identical seeded Welcome note is omitted.
struct OnDeviceLibraryTransfer: Sendable {
    struct Summary: Equatable, Sendable {
        let noteCount: Int
    }

    struct Result: Equatable, Sendable {
        let noteCount: Int
        let copiedNoteCount: Int
        let folderName: String
    }

    private struct Item: Sendable {
        let source: URL
        let relativePath: String
        let isDirectory: Bool
        let isNote: Bool
    }

    private struct Inventory {
        var files: [Item] = []
        var directories: [String] = []
    }

    static func summary(of source: URL) throws -> Summary {
        var count = 0
        try enumerateVisibleItems(in: source) { item in
            if item.isNote { count += 1 }
            return true
        }
        return Summary(noteCount: count)
    }

    static func hasNotesDetached(in source: URL) async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            var found = false
            try enumerateVisibleItems(in: source) { item in
                found = item.isNote
                return !found
            }
            return found
        }.value
    }

    static func summaryDetached(of source: URL) async throws -> Summary {
        try await Task.detached(priority: .userInitiated) { try summary(of: source) }.value
    }

    static func copy(from source: URL, to destination: URL, deviceName: String) async throws -> Result {
        try await Task.detached(priority: .userInitiated) {
            let tree = try inventory(in: source)
            let importRoot = try mergeDirectory(destination.appendingPathComponent("From \(deviceName)", isDirectory: true))
            var copiedNotes = 0
            var notePaths: [String: String] = [:]
            var folders = ["": importRoot]

            for relative in tree.directories {
                let parent = (relative as NSString).deletingLastPathComponent
                let parentURL = folders[parent] ?? importRoot.appendingPathComponent(parent, isDirectory: true)
                let preferred = parentURL.appendingPathComponent((relative as NSString).lastPathComponent, isDirectory: true)
                folders[relative] = try mergeDirectory(preferred)
            }

            for item in tree.files {
                let parent = (item.relativePath as NSString).deletingLastPathComponent
                let preferred = (folders[parent] ?? importRoot.appendingPathComponent(parent, isDirectory: true))
                    .appendingPathComponent((item.relativePath as NSString).lastPathComponent)
                let target = try mergeTarget(for: item.source, preferred: preferred)
                if target.copyNeeded {
                    try CloudLibraryMigration.verifiedCopy(item.source, to: target.url,
                                                           relativePath: item.relativePath)
                    if item.isNote { copiedNotes += 1 }
                }
                if item.isNote {
                    notePaths[item.relativePath] = relativePath(of: target.url, under: destination)
                }
            }

            try MarkupStore.importPackages(from: MarkupStore.root(in: source), to: MarkupStore.root(in: destination),
                                           notePaths: notePaths) { source, target, path in
                try CloudLibraryMigration.verifiedCopy(source, to: target, relativePath: path)
            }
            try copyLegacyInk(from: source, to: destination)
            return Result(noteCount: notePaths.count, copiedNoteCount: copiedNotes,
                          folderName: importRoot.lastPathComponent)
        }.value
    }

    /// Moves only eligible Markdown notes to the local library's Trash. The confirmation is owned
    /// by AppModel/UI; this operation is never called speculatively.
    static func moveNotesToTrash(in source: URL) throws {
        let fm = FileManager.default
        let tree = try inventory(in: source)
        let trash = source.appendingPathComponent(GroupID.trash, isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        var folders = ["": trash]
        for relative in tree.directories {
            let parent = (relative as NSString).deletingLastPathComponent
            let parentURL = folders[parent] ?? trash.appendingPathComponent(parent, isDirectory: true)
            folders[relative] = try mergeDirectory(parentURL.appendingPathComponent(
                (relative as NSString).lastPathComponent, isDirectory: true))
        }
        for item in tree.files {
            let parent = (item.relativePath as NSString).deletingLastPathComponent
            let preferred = (folders[parent] ?? trash.appendingPathComponent(parent, isDirectory: true))
                .appendingPathComponent((item.relativePath as NSString).lastPathComponent)
            let target = uniqueURL(preferred, fileManager: fm)
            try fm.moveItem(at: item.source, to: target)
        }
        removeEmptyVisibleFolders(in: source, excluding: trash)
    }

    /// A single walker owns exclusions and symlink rejection. Returning false stops early;
    /// counts and the bootstrap existence check never allocate or sort an inventory.
    private static func enumerateVisibleItems(in root: URL, visit: (Item) -> Bool) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [],
                                                              errorHandler: { _, _ in false }) else {
            throw CloudLibraryMigration.Error.unreadable(root.lastPathComponent)
        }
        let components = root.standardizedFileURL.pathComponents
        for case let url as URL in enumerator {
            let relative = url.standardizedFileURL.pathComponents.dropFirst(components.count).joined(separator: "/")
            let first = relative.split(separator: "/").first.map(String.init) ?? ""
            if first.hasPrefix(".") { enumerator.skipDescendants(); continue }
            let values = try url.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true { throw CloudLibraryMigration.Error.symbolicLink(relative) }
            let isDirectory = values.isDirectory == true
            if isDirectory {
                if relative == "Welcome", isSeedOnlyWelcomeDirectory(url) { continue }
            } else {
                guard values.isRegularFile == true else { throw CloudLibraryMigration.Error.unreadable(relative) }
                if relative == "Welcome/Welcome.md",
                   (try? MaterializedFile.read(url)) == Data(LibraryStore.welcome.utf8) { continue }
            }
            let isNote = !isDirectory && url.pathExtension.lowercased() == "md" && !LibraryFiles.isOwnProjectPath(relative)
            if !visit(Item(source: url, relativePath: relative, isDirectory: isDirectory, isNote: isNote)) { return }
        }
    }

    private static func inventory(in root: URL) throws -> Inventory {
        var tree = Inventory()
        try enumerateVisibleItems(in: root) { item in
            if item.isDirectory { tree.directories.append(item.relativePath) }
            else { tree.files.append(item) }
            return true
        }
        tree.files.sort { $0.relativePath < $1.relativePath }
        tree.directories.sort {
            let left = $0.split(separator: "/").count, right = $1.split(separator: "/").count
            return left == right ? $0 < $1 : left < right
        }
        return tree
    }

    private static func mergeDirectory(_ preferred: URL) throws -> URL {
        let fm = FileManager.default
        var candidate = preferred, index = 1
        while true {
            var isDirectory: ObjCBool = false
            if !fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory) {
                try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
                return candidate
            }
            if isDirectory.boolValue { return candidate }
            index += 1
            candidate = suffixed(preferred, index: index)
        }
    }

    private static func isSeedOnlyWelcomeDirectory(_ folder: URL) -> Bool {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              urls.count == 1, urls[0].lastPathComponent == "Welcome.md",
              let data = try? MaterializedFile.read(urls[0]) else { return false }
        return data == Data(LibraryStore.welcome.utf8)
    }

    private static func mergeTarget(for source: URL, preferred: URL) throws -> (url: URL, copyNeeded: Bool) {
        let fm = FileManager.default
        var candidate = preferred
        var index = 1
        let sourceSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        var sourceDigest: Data?
        while fm.fileExists(atPath: candidate.path) {
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue,
               try candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize == sourceSize {
                if sourceDigest == nil { sourceDigest = try CloudLibraryMigration.sha256(source) }
                if try sourceDigest == CloudLibraryMigration.sha256(candidate) { return (candidate, false) }
            }
            index += 1
            candidate = suffixed(preferred, index: index)
        }
        return (candidate, true)
    }

    private static func copyLegacyInk(from source: URL, to destination: URL) throws {
        let sourceRoot = source.appendingPathComponent(".ecpad/ink", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        let destinationRoot = destination.appendingPathComponent(".ecpad/ink", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [],
                                                              errorHandler: { _, _ in false }) else { return }
        let components = sourceRoot.standardizedFileURL.pathComponents
        for case let url as URL in enumerator {
            if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true { continue }
            let relative = url.standardizedFileURL.pathComponents.dropFirst(components.count).joined(separator: "/")
            let target = try mergeTarget(for: url, preferred: destinationRoot.appendingPathComponent(relative))
            if target.copyNeeded {
                try CloudLibraryMigration.verifiedCopy(url, to: target.url, relativePath: ".ecpad/ink/\(relative)")
            }
        }
    }

    private static func suffixed(_ url: URL, index: Int) -> URL {
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let name = "\(base) \(index)" + (ext.isEmpty ? "" : ".\(ext)")
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }

    private static func uniqueURL(_ preferred: URL, fileManager fm: FileManager) -> URL {
        var candidate = preferred, index = 1
        while fm.fileExists(atPath: candidate.path) {
            index += 1
            candidate = suffixed(preferred, index: index)
        }
        return candidate
    }

    private static func relativePath(of url: URL, under root: URL) -> String {
        url.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count).joined(separator: "/")
    }

    private static func removeEmptyVisibleFolders(in root: URL, excluding trash: URL) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return }
        var folders: [URL] = []
        for case let url as URL in enumerator {
            if url.standardizedFileURL == trash.standardizedFileURL || url.lastPathComponent.hasPrefix(".") {
                enumerator.skipDescendants(); continue
            }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { folders.append(url) }
        }
        for folder in folders.sorted(by: { $0.path.count > $1.path.count }) {
            if (try? fm.contentsOfDirectory(atPath: folder.path).isEmpty) == true { try? fm.removeItem(at: folder) }
        }
    }
}

/// A library's device-side state in Application Support (journal designation, pins, note
/// connections and their import ledgers, drafts, voice memos, the Library AI index…) is keyed by
/// the library's path (`LibraryLocation.storageKey`). After a verified copy the Mac opens the
/// same notes at a new path, so that state is copied (never moved) to the new key; anything
/// already there is kept.
enum LibraryStateCopy {
    static func copy(from oldKey: String, to newKey: String, in root: URL, fileManager fm: FileManager = .default) {
        guard oldKey != newKey, !oldKey.isEmpty,
              let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                             options: [], errorHandler: { _, _ in true }) else { return }
        var matches: [URL] = []
        for case let url as URL in enumerator where url.lastPathComponent.contains(oldKey) {
            enumerator.skipDescendants()
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
            matches.append(url)
        }
        for url in matches {
            let target = url.deletingLastPathComponent()
                .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: oldKey, with: newKey))
            guard !fm.fileExists(atPath: target.path) else { continue }
            try? fm.copyItem(at: url, to: target)
        }
    }

    /// `Application Support/EC Pad` (inside the sandbox container on macOS), where every
    /// library-keyed store lives.
    static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad", isDirectory: true)
    }
}

protocol UbiquitousKeyValueStoring: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: UbiquitousKeyValueStoring {}

/// Mirrors only user choices that make sense on every device through iCloud's key-value store
/// (last writer wins). Window geometry, pane widths, navigation state, the lock and other
/// device-specific UI state remain solely in UserDefaults.
final class AppPreferenceMirror: @unchecked Sendable {
    static let keys: Set<String> = [
        AIModels.readingKey, AIModels.thinkingKey, AIPersona.key, LiveModel.defaultsKey,
        "ecpad.theme", TypographyPreferences.storageKey,
        "ecpad.typewriter", "ecpad.typewriterPosition", "ecpad.focusOn"
    ]

    private let defaults: UserDefaults
    private let store: UbiquitousKeyValueStoring
    private var observations: [NSObjectProtocol] = []
    private var applying = false
    var onExternalChange: ((Set<String>) -> Void)?

    init(defaults: UserDefaults = .standard, store: UbiquitousKeyValueStoring = NSUbiquitousKeyValueStore.default) {
        self.defaults = defaults
        self.store = store
    }

    deinit { observations.forEach(NotificationCenter.default.removeObserver) }

    /// The app's mirror, already started; nil inside the unit tests (they inject their own).
    static func started() -> AppPreferenceMirror? {
        guard !KeychainItem.isTestHost else { return nil }
        let mirror = AppPreferenceMirror()
        mirror.start()
        return mirror
    }

    /// iCloud's values win at launch (another device wrote last); a choice only this device has
    /// is published.
    func start() {
        guard observations.isEmpty else { return }
        _ = store.synchronize()
        applying = true
        var published = false
        for key in Self.keys.sorted() {
            if let remote = store.object(forKey: key) {
                if !Self.same(remote, defaults.object(forKey: key)) { defaults.set(remote, forKey: key) }
            } else if let local = defaults.object(forKey: key) {
                store.set(local, forKey: key)
                published = true
            }
        }
        applying = false
        if published { _ = store.synchronize() }
        observations.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in self?.defaultsDidChange() })
        if let store = store as? NSUbiquitousKeyValueStore {
            observations.append(NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: store, queue: .main
            ) { [weak self] note in
                let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
                self?.storeDidChange(keys: keys)
            })
        }
    }

    /// Publishes this device's changed choices; other defaults traffic writes nothing.
    func defaultsDidChange() {
        guard !applying else { return }
        applying = true
        defer { applying = false }
        var changed = false
        for key in Self.keys.sorted() {
            let local = defaults.object(forKey: key)
            guard !Self.same(local, store.object(forKey: key)) else { continue }
            if let local { store.set(local, forKey: key) } else { store.removeObject(forKey: key) }
            changed = true
        }
        if changed { _ = store.synchronize() }
    }

    func storeDidChange(keys: [String]) {
        guard !applying else { return }
        applying = true
        let changed = Set(keys).intersection(Self.keys)
        for key in changed {
            if let value = store.object(forKey: key) { defaults.set(value, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        applying = false
        if !changed.isEmpty { onExternalChange?(changed) }
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b)
        default: false
        }
    }
}
