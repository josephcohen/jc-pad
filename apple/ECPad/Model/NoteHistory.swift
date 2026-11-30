import Foundation
#if os(iOS)
import UIKit
#endif

enum NoteHistoryReason: Equatable, Sendable {
    case edit
    case beforeClaudeEdit
    case beforeRestore
    case externalChange(String)

    var label: String? {
        switch self {
        case .edit: nil
        case .beforeClaudeEdit: "Before Claude edit"
        case .beforeRestore: "Before restore"
        case .externalChange(let device): "From \(device)"
        }
    }

    fileprivate var stored: Stored {
        switch self {
        case .edit: .init(kind: "edit", detail: nil)
        case .beforeClaudeEdit: .init(kind: "beforeClaudeEdit", detail: nil)
        case .beforeRestore: .init(kind: "beforeRestore", detail: nil)
        case .externalChange(let device): .init(kind: "externalChange", detail: device)
        }
    }

    fileprivate struct Stored: Codable, Equatable, Sendable {
        var kind: String
        var detail: String?

        var value: NoteHistoryReason {
            switch kind {
            case "beforeClaudeEdit": .beforeClaudeEdit
            case "beforeRestore": .beforeRestore
            case "externalChange": .externalChange(detail ?? "another app")
            default: .edit
            }
        }
    }
}

struct NoteHistoryVersion: Identifiable, Equatable, Sendable {
    var id: String
    var timestamp: Date
    var device: String
    var wordCount: Int
    var label: String?
    var pinned: Bool
    var reason: NoteHistoryReason
    var contentHash: String
}

extension NoteHistoryVersion: Codable {
    private enum CodingKeys: String, CodingKey { case id, timestamp, device, wordCount, label, pinned, reason, contentHash }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        timestamp = try box.decode(Date.self, forKey: .timestamp)
        device = try box.decode(String.self, forKey: .device)
        wordCount = try box.decode(Int.self, forKey: .wordCount)
        label = try box.decodeIfPresent(String.self, forKey: .label)
        pinned = try box.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        reason = try box.decode(NoteHistoryReason.Stored.self, forKey: .reason).value
        contentHash = try box.decode(String.self, forKey: .contentHash)
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(timestamp, forKey: .timestamp)
        try box.encode(device, forKey: .device)
        try box.encode(wordCount, forKey: .wordCount)
        try box.encodeIfPresent(label, forKey: .label)
        try box.encode(pinned, forKey: .pinned)
        try box.encode(reason.stored, forKey: .reason)
        try box.encode(contentHash, forKey: .contentHash)
    }
}

private struct NoteHistoryIndex: Codable {
    static let schema = 1
    var schema = Self.schema
    var stableID: String
    var path: String
    var versions: [NoteHistoryVersion]
}

enum NoteHistoryRetention {
    static let hour: TimeInterval = 60 * 60
    static let day: TimeInterval = 24 * hour

    static func kept(_ versions: [NoteHistoryVersion], now: Date, calendar: Calendar = .current) -> [NoteHistoryVersion] {
        let sorted = versions.sorted { $0.timestamp > $1.timestamp }
        var bucketed = Set<String>()
        var ordinary: [NoteHistoryVersion] = []
        var protected: [NoteHistoryVersion] = []

        for version in sorted {
            if version.pinned {
                protected.append(version)
                continue
            }
            let age = max(0, now.timeIntervalSince(version.timestamp))
            let key: String?
            if age < day {
                key = nil
            } else if age < 7 * day {
                let parts = calendar.dateComponents([.year, .month, .day, .hour], from: version.timestamp)
                key = "hour-\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)-\(parts.hour ?? 0)"
            } else if age < 90 * day {
                let start = calendar.startOfDay(for: version.timestamp).timeIntervalSinceReferenceDate
                key = "day-\(Int(start))"
            } else {
                let parts = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: version.timestamp)
                key = "week-\(parts.yearForWeekOfYear ?? 0)-\(parts.weekOfYear ?? 0)"
            }
            if let key, !bucketed.insert(key).inserted { continue }
            ordinary.append(version)
        }
        return (protected + ordinary.prefix(300)).sorted { $0.timestamp > $1.timestamp }
    }
}

/// The one serial queue every history read and write runs on, in order (2026-11-14). An autosave's
/// version (a hash, a word count, coordinated writes of the whole text and of the index) is queued
/// (`async`) instead of run on the main thread; anything that reads or changes history runs through
/// `sync`, so it sees every version queued before it. A queued version is never lost: on the Mac
/// sudden termination is off while one waits and the process waits for the queue before it exits;
/// on iOS a background task covers it.
final class NoteHistoryQueue: @unchecked Sendable {
    static let shared = NoteHistoryQueue()

    private let queue = DispatchQueue(label: "com.eddie.ecpad.note-history", qos: .utility)

    private init() {
        #if os(macOS)
        // Quitting runs `applicationWillTerminate` (a last save queues its version), then exit.
        atexit { NoteHistoryQueue.shared.drain() }
        #endif
    }

    /// `body` once every queued write has run (on the calling thread).
    func sync<T>(_ body: () throws -> T) rethrows -> T { try queue.sync(execute: body) }

    /// Wait for every queued write.
    func drain() { queue.sync {} }

    /// Run `body` after everything queued before it, off the calling thread.
    @MainActor
    func async(_ body: @escaping @Sendable () -> Void) {
        #if os(macOS)
        ProcessInfo.processInfo.disableSuddenTermination()
        queue.async {
            body()
            ProcessInfo.processInfo.enableSuddenTermination()
        }
        #else
        let task = UIApplication.shared.beginBackgroundTask(withName: "Note history")
        queue.async {
            body()
            Task { @MainActor in UIApplication.shared.endBackgroundTask(task) }
        }
        #endif
    }
}

/// Plain Markdown versions and a small coordinated JSON index for each stable note identity.
/// Nothing is written into the note itself. Used from `NoteHistoryQueue` (its folder cache is
/// locked; everything else is immutable).
struct NoteHistoryStore: @unchecked Sendable {
    let root: URL
    private let library: URL
    private let accessRoot: URL
    private let deviceName: String
    private let now: () -> Date
    private let coordinatesFiles: Bool
    private let fm = FileManager.default
    /// Each note's history folder, so an autosave reads one index, not every note's.
    private let folders = FolderCache()

    /// Path → history folder, checked on every use (another device may rename or remove it).
    private final class FolderCache: @unchecked Sendable {
        private let lock = NSLock()
        private var byPath: [String: URL] = [:]
        subscript(path: String) -> URL? {
            get { lock.lock(); defer { lock.unlock() }; return byPath[path] }
            set { lock.lock(); byPath[path] = newValue; lock.unlock() }
        }
        func reset(_ all: [(folder: URL, index: NoteHistoryIndex)]) {
            lock.lock(); defer { lock.unlock() }
            byPath = [:]
            for found in all where byPath[found.index.path] == nil { byPath[found.index.path] = found.folder }
        }
        func removeAll() { lock.lock(); byPath = [:]; lock.unlock() }
    }

    init(library: URL, accessRoot: URL? = nil, deviceName: String, now: @escaping () -> Date = Date.init,
         coordinatesFiles: Bool = true) {
        self.library = library.standardizedFileURL
        self.accessRoot = (accessRoot ?? library).standardizedFileURL
        self.root = library.standardizedFileURL.appendingPathComponent(".ecpad/history", isDirectory: true)
        self.deviceName = deviceName
        self.now = now
        self.coordinatesFiles = coordinatesFiles
    }

    func versions(for path: String) throws -> [NoteHistoryVersion] {
        try withAccess { try findIndex(path: path)?.index.versions.sorted { $0.timestamp > $1.timestamp } ?? [] }
    }

    func content(path: String, versionID: String) throws -> String? {
        try withAccess {
            guard let found = try findIndex(path: path),
                  found.index.versions.contains(where: { $0.id == versionID }) else { return nil }
            let url = found.folder.appendingPathComponent(versionID + ".md")
            if !fm.fileExists(atPath: url.path), fm.fileExists(atPath: found.folder.appendingPathComponent(".\(versionID).md.icloud").path) {
                try? fm.startDownloadingUbiquitousItem(at: url)
                return nil
            }
            return try coordinatedRead(url)
        }
    }

    @discardableResult
    func snapshot(path: String, text: String, reason: NoteHistoryReason) throws -> NoteHistoryVersion? {
        try withAccess {
            let date = now()
            let hash = Self.hash(text)
            var found = try findIndex(path: path)
            if found?.index.versions.contains(where: { $0.contentHash == hash }) == true { return nil }

            if found == nil {
                let stableID = UUID().uuidString.lowercased()
                let folder = root.appendingPathComponent(stableID, isDirectory: true)
                found = (folder, NoteHistoryIndex(stableID: stableID, path: path, versions: []))
            }
            guard var found else { return nil }
            try fm.createDirectory(at: found.folder, withIntermediateDirectories: true)

            let newest = found.index.versions.max { $0.timestamp < $1.timestamp }
            let continuesSession = reason == .edit && newest?.reason == .edit
                && date.timeIntervalSince(newest?.timestamp ?? .distantPast) < 10 * 60
            let id = continuesSession ? newest!.id : uniqueID(at: date, in: found.folder)
            let version = NoteHistoryVersion(id: id, timestamp: date, device: deviceName,
                                             wordCount: Self.words(in: text), label: reason.label,
                                             pinned: false, reason: reason, contentHash: hash)
            if let i = found.index.versions.firstIndex(where: { $0.id == id }) {
                found.index.versions[i] = version
            } else {
                found.index.versions.append(version)
            }
            try coordinatedWrite(Data(text.utf8), to: found.folder.appendingPathComponent(id + ".md"))
            let beforePrune = found.index.versions
            found.index.versions = NoteHistoryRetention.kept(found.index.versions, now: date)
            let kept = Set(found.index.versions.map(\.id))
            for old in beforePrune where !kept.contains(old.id) {
                try? coordinatedRemove(found.folder.appendingPathComponent(old.id + ".md"))
            }
            try write(found.index, in: found.folder)
            folders[path] = found.folder
            return version
        }
    }

    func name(path: String, versionID: String, label: String) throws {
        try withAccess {
            guard var found = try findIndex(path: path),
                  let i = found.index.versions.firstIndex(where: { $0.id == versionID }) else { return }
            let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            found.index.versions[i].label = clean
            found.index.versions[i].pinned = true
            try write(found.index, in: found.folder)
        }
    }

    func remap(from: String, to: String, descendants: Bool = false) throws {
        try withAccess {
            defer { folders.removeAll() }
            for var found in try allIndices() {
                let path = found.index.path
                let matches = path == from || (descendants && path.hasPrefix(from + "/"))
                guard matches else { continue }
                found.index.path = path == from ? to : to + path.dropFirst(from.count)
                try write(found.index, in: found.folder)
            }
        }
    }

    func clearTrash() throws {
        try withAccess {
            defer { folders.removeAll() }
            for found in try allIndices() where found.index.path.hasPrefix(".trash/") {
                try coordinatedRemove(found.folder)
            }
            if (try? fm.contentsOfDirectory(atPath: root.path).isEmpty) == true { try coordinatedRemove(root) }
        }
    }

    private func withAccess<T>(_ body: () throws -> T) rethrows -> T {
        let started = accessRoot.startAccessingSecurityScopedResource()
        defer { if started { accessRoot.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    private func allIndices() throws -> [(folder: URL, index: NoteHistoryIndex)] {
        guard fm.fileExists(atPath: root.path) else { return [] }
        var out: [(URL, NoteHistoryIndex)] = []
        for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let index = index(in: folder) else { continue }
            out.append((folder, index))
        }
        return out
    }

    /// One history folder's index (nil while it is still in iCloud, or unreadable).
    private func index(in folder: URL) -> NoteHistoryIndex? {
        let url = folder.appendingPathComponent("index.json")
        if !fm.fileExists(atPath: url.path), fm.fileExists(atPath: folder.appendingPathComponent(".index.json.icloud").path) {
            try? fm.startDownloadingUbiquitousItem(at: url)
            return nil
        }
        guard let data = try? coordinatedData(url), let index = try? Self.decoder.decode(NoteHistoryIndex.self, from: data),
              index.schema <= NoteHistoryIndex.schema else { return nil }
        return index
    }

    /// The remembered folder when its index still names `path`; otherwise one scan of every
    /// index, which also refreshes what is remembered.
    private func findIndex(path: String) throws -> (folder: URL, index: NoteHistoryIndex)? {
        if let folder = folders[path], let index = index(in: folder), index.path == path { return (folder, index) }
        let all = try allIndices()
        folders.reset(all)
        return all.first { $0.index.path == path }
    }

    private func write(_ index: NoteHistoryIndex, in folder: URL) throws {
        try coordinatedWrite(try Self.encoder.encode(index), to: folder.appendingPathComponent("index.json"))
    }

    private func coordinatedData(_ url: URL) throws -> Data {
        try MaterializedFile.requireMaterialized(url)
        if !coordinatesFiles { return try MaterializedFile.read(url) }
        var output = Data(), coordinationError: NSError?, inner: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { coordinated in
            do { output = try MaterializedFile.read(coordinated) } catch { inner = error }
        }
        if let error = coordinationError ?? inner { throw error }
        return output
    }

    private func coordinatedRead(_ url: URL) throws -> String {
        let data = try coordinatedData(url)
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text
    }

    private func coordinatedWrite(_ data: Data, to url: URL) throws {
        if !coordinatesFiles { try data.write(to: url, options: .atomic); return }
        var coordinationError: NSError?, inner: Error?
        let options: NSFileCoordinator.WritingOptions = fm.fileExists(atPath: url.path) ? .forReplacing : []
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinated in
            do { try data.write(to: coordinated, options: .atomic) } catch { inner = error }
        }
        if let error = coordinationError ?? inner { throw error }
    }

    private func coordinatedRemove(_ url: URL) throws {
        guard fm.fileExists(atPath: url.path) else { return }
        if !coordinatesFiles { try fm.removeItem(at: url); return }
        var coordinationError: NSError?, inner: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { coordinated in
            do { try fm.removeItem(at: coordinated) } catch { inner = error }
        }
        if let error = coordinationError ?? inner { throw error }
    }

    private func uniqueID(at date: Date, in folder: URL) -> String {
        var candidate = date
        while true {
            let id = Self.filename(candidate)
            if !fm.fileExists(atPath: folder.appendingPathComponent(id + ".md").path) { return id }
            candidate.addTimeInterval(1)
        }
    }

    private static func filename(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter.string(from: date)
    }

    private static func words(in text: String) -> Int { NoteHistoryDiff.wordCount(text) }

    private static func hash(_ text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return String(hash, radix: 16)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

struct NoteHistoryDiff: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case unchanged, added, removed }
    struct Segment: Equatable, Sendable { var text: String; var kind: Kind }

    var segments: [Segment]
    var addedWords: Int
    var removedWords: Int
    var summary: String { "+\(addedWords) / −\(removedWords) words" }

    static func make(version: String, current: String) -> Self {
        let old = tokens(version), new = tokens(current)
        let difference = new.difference(from: old)
        let removals = Set(difference.removals.compactMap { change -> Int? in
            guard case .remove(let offset, _, _) = change else { return nil }
            return offset
        })
        let insertions = Set(difference.insertions.compactMap { change -> Int? in
            guard case .insert(let offset, _, _) = change else { return nil }
            return offset
        })
        var i = 0, j = 0, segments: [Segment] = []
        func append(_ text: String, _ kind: Kind) {
            if segments.last?.kind == kind { segments[segments.count - 1].text += " " + text }
            else { segments.append(Segment(text: text, kind: kind)) }
        }
        while i < old.count || j < new.count {
            if i < old.count, removals.contains(i) { append(old[i], .removed); i += 1; continue }
            if j < new.count, insertions.contains(j) { append(new[j], .added); j += 1; continue }
            if i < old.count, j < new.count { append(old[i], .unchanged); i += 1; j += 1; continue }
            if i < old.count { append(old[i], .removed); i += 1 }
            if j < new.count { append(new[j], .added); j += 1 }
        }
        return Self(segments: segments, addedWords: insertions.count, removedWords: removals.count)
    }

    fileprivate static func tokens(_ text: String) -> [String] {
        text.components(separatedBy: wordCharacters.inverted).filter { !$0.isEmpty }
    }

    /// Letters, marks, digits and apostrophes: a word is a run of them.
    private static let wordCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’"))
    private static let asciiWordCharacters: [Bool] = (0..<128).map { wordCharacters.contains(Unicode.Scalar(UInt8($0))) }

    /// `tokens(text).count` without a string per word (every autosave's history version counts
    /// the whole note; 2026-11-14).
    static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let isWord = scalar.value < 128 ? asciiWordCharacters[Int(scalar.value)] : wordCharacters.contains(scalar)
            if isWord, !inWord { count += 1 }
            inWord = isWord
        }
        return count
    }
}

enum NoteHistoryDocument {
    static func openAsNewContent(version: String, currentTitle: String, date: Date,
                                 locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        let title = "\(currentTitle.isEmpty ? "Untitled" : currentTitle) (\(formatter.string(from: date)) version)"
        let expression = try! NSRegularExpression(pattern: #"^(\s{0,3}#{1,6}\s+).+$"#, options: .anchorsMatchLines)
        let ns = version as NSString
        if let match = expression.firstMatch(in: version, range: NSRange(location: 0, length: ns.length)) {
            return ns.replacingCharacters(in: match.range, with: ns.substring(with: match.range(at: 1)) + title)
        }
        return "# \(title)\n\n" + version
    }
}

enum NoteHistoryDevice {
    static var name: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    static var externalSource: String {
        #if os(macOS)
        "iPhone"
        #else
        "another app"
        #endif
    }
}
