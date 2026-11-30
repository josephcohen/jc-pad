import Foundation
import Observation

/// The one library setting devices share. Other journal preferences stay per device.
struct SharedLibrarySettings: Codable, Equatable {
    static let fileName = "settings.json"
    var journal: String?
    var daily: DailyJournalSettings? = nil

    static func url(in library: URL) -> URL {
        library.appendingPathComponent(SharedInsights.folderName, isDirectory: true).appendingPathComponent(fileName)
    }

    static func decode(_ data: Data) -> SharedLibrarySettings? {
        try? JSONDecoder().decode(SharedLibrarySettings.self, from: data)
    }

    static func write(
        journal: String?, daily: DailyJournalSettings? = nil,
        to url: URL,
        writer: (Data, URL) throws -> Void = SharedLibraryFile.write
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writer(encoder.encode(SharedLibrarySettings(journal: journal, daily: daily)), url)
    }
}

struct DailyJournalSettings: Codable, Equatable {
    var folder: String
    var dateStyle: NoteOutline.DateStyle
    var days: [String: String]
    /// Unsplit historical journals retained when new writing switches to daily notes.
    var sources: Set<String>? = nil
}

enum JournalDesignation: Equatable {
    case none
    case single(String)
    case daily(DailyJournalSettings)

    var path: String? { if case .single(let path) = self { path } else { nil } }
    var daily: DailyJournalSettings? { if case .daily(let settings) = self { settings } else { nil } }
}

/// The library’s journal: a legacy source note or a folder of daily notes. Its designation is shared in
/// `<library>/.ecpad/settings.json`; preferences stay per device and Markdown stays untouched.
@MainActor
@Observable
final class JournalNote {
    private(set) var designation: JournalDesignation
    var path: String? { if case .single(let path) = designation { path } else { nil } }
    var daily: DailyJournalSettings? { if case .daily(let settings) = designation { settings } else { nil } }
    var isDaily: Bool { daily != nil }
    var dailyFolder: String? { daily?.folder }
    var dailyDateStyle: NoteOutline.DateStyle? { daily?.dateStyle }
    func dailyPath(for day: String) -> String? { daily?.days[day] }
    var legacyPaths: Set<String> { daily?.sources ?? [] }
    var dailyPaths: Set<String> { Set(daily?.days.values.map { $0 } ?? []) }
    @ObservationIgnored private let url: URL
    @ObservationIgnored private let sharedURL: URL?
    @ObservationIgnored private let requestDownload: (URL) -> Void
    @ObservationIgnored private let writeShared: (Data, URL) throws -> Void
    @ObservationIgnored private var sharedReady = true
    @ObservationIgnored private var sharedMigration = false
    @ObservationIgnored private var localStateExists: Bool
    @ObservationIgnored private var localLoaded = true

    /// Settings are optional so older files (path only) read as the defaults.
    private struct Stored: Codable {
        var path: String?
        var sharedMigration: Bool?
        var daily: DailyJournalSettings?
    }

    private var stored: Stored {
        Stored(path: path,
               sharedMigration: sharedURL == nil ? nil : sharedMigration, daily: daily)
    }

    nonisolated static func url(for library: URL) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Journal/\(LibraryLocation.storageKey(for: library)).json")
    }

    init(
        url: URL,
        sharedURL: URL? = nil,
        requestDownload: @escaping (URL) -> Void = MaterializedFile.requestDownload,
        writeShared: @escaping (Data, URL) throws -> Void = SharedLibraryFile.write,
        deferLoading: Bool = false
    ) throws {
        self.url = url
        self.sharedURL = sharedURL
        self.requestDownload = requestDownload
        self.writeShared = writeShared
        if deferLoading {
            designation = .none
            localStateExists = false
            localLoaded = false
            sharedReady = false
            return
        }
        let local: Stored
        localStateExists = FileManager.default.fileExists(atPath: url.path)
        if localStateExists {
            local = try JSONDecoder().decode(Stored.self, from: MaterializedFile.read(url))
        } else {
            local = Stored(path: nil, sharedMigration: nil, daily: nil)
        }
        designation = Self.designation(path: local.path, daily: local.daily)
        sharedMigration = local.sharedMigration == true

        guard let sharedURL else { return }
        switch SharedLibraryFile.read(sharedURL, requestDownload: requestDownload) {
        case .downloading:
            sharedReady = false
        case .available(let data):
            if let shared = SharedLibrarySettings.decode(data) {
                try reconcile(shared)
            } else {
                try persistShared(path, daily: daily)
            }
        case .missing:
            // Completed after AppModel's first scan, before which `.ecpad` must stay absent so a
            // mistakenly picked parent can still offer its nested library.
            break
        }
    }

    /// Launch publishes the note list first. Local preferences are read away from the main actor;
    /// a pending legacy designation must never be migrated as an empty journal setting.
    func loadIfNeeded() async throws {
        guard !localLoaded else { return }
        let url = url
        let read = await Task.detached(priority: .utility) { SharedLibraryFile.read(url) }.value
        guard !localLoaded else { return }
        switch read {
        case .downloading: return
        case .missing:
            localStateExists = false
        case .available(let data):
            let local = try JSONDecoder().decode(Stored.self, from: data)
            designation = Self.designation(path: local.path, daily: local.daily)
                        sharedMigration = local.sharedMigration == true
            localStateExists = true
        }
        localLoaded = true
    }

    /// Makes `path` the journal, replacing any other. Trashed notes cannot be the journal.
    func set(path: String) throws {
        guard !path.hasPrefix(GroupID.trash + "/") else { return }
        try save(path, daily: nil)
    }

    func clear() throws { try save(nil, daily: nil) }

    func makeDaily(folder: String, dateStyle: NoteOutline.DateStyle, days: [String: String], sources: Set<String>? = nil) throws {
        let legacy = sources ?? daily?.sources ?? Set(path.map { [$0] } ?? [])
        try save(nil, daily: DailyJournalSettings(folder: folder, dateStyle: dateStyle, days: days, sources: legacy.isEmpty ? nil : legacy))
    }

    /// Restores the exact designation held before an undoable journal split.
    func restore(path: String?, daily: DailyJournalSettings?) throws {
        try save(path, daily: daily)
    }

    func recordDailyPath(_ path: String, day: String) throws {
        guard var daily else { return }
        guard daily.days[day] != path else { return }
        daily.days[day] = path
        try save(self.path, daily: daily)
    }

    func remap(from: String, to: String, descendants: Bool = false) throws {
        func moved(_ value: String) -> String {
            value == from || (descendants && value.hasPrefix(from + "/")) ? to + value.dropFirst(from.count) : value
        }
        let nextPath = path.map(moved)
        var nextDaily = daily
        if var value = nextDaily {
            value.folder = moved(value.folder)
            value.days = value.days.mapValues(moved)
            value.sources = value.sources.map { Set($0.map(moved)) }
            nextDaily = value
        }
        if nextPath != path || nextDaily != daily { try save(nextPath, daily: nextDaily) }
    }

    /// Empty Trash: a journal that was trashed is gone for good.
    func clearTrash() throws {
        if path?.hasPrefix(GroupID.trash + "/") == true { try save(nil, daily: daily) }
    }

    /// Picks up a designation another device changed, or completes migration after iCloud downloads.
    func refreshSharedIfAvailable(read: SharedLibraryFile.ReadResult? = nil) throws {
        guard localLoaded else { return }
        guard let sharedURL else { return }
        switch read ?? SharedLibraryFile.read(sharedURL, requestDownload: requestDownload) {
        case .downloading:
            sharedReady = false
        case .available(let data):
            sharedReady = true
            if let shared = SharedLibrarySettings.decode(data) {
                try reconcile(shared)
            } else {
                try persistShared(path, daily: daily)
            }
        case .missing:
            sharedReady = true
            try persistShared(path, daily: daily)
        }
    }

    /// Reconciles a valid shared file with any legacy per-device designation. An empty shared
    /// value with no legacy state is authoritative immediately and does not need a local marker.
    /// This also avoids rewriting unchanged shared state at launch.
    private func reconcile(_ shared: SharedLibrarySettings) throws {
        if sharedMigration {
            try adoptShared(shared.journal, daily: shared.daily)
        } else if localStateExists || shared.journal != nil || shared.daily != nil || path != nil || daily != nil {
            let next = shared.journal ?? path
            let nextDaily = shared.daily ?? daily
            try persistShared(next, daily: nextDaily)
        } else {
            // An empty shared designation and no legacy state need no compatibility mirror.
            designation = Self.designation(path: shared.journal, daily: shared.daily)
            sharedMigration = true
        }
    }

    /// Persist a new designation without changing any note’s contents.
    private func save(_ next: String?, daily nextDaily: DailyJournalSettings?) throws {
        let nextDesignation = Self.designation(path: next, daily: nextDaily)
        guard nextDesignation != designation else { return }
        var stored = stored
        stored.path = nextDesignation.path
        stored.daily = nextDesignation.daily
        if sharedURL != nil {
            guard sharedReady else { throw SharedLibraryFileError.downloading }
            try persistShared(nextDesignation.path, daily: nextDesignation.daily)
        } else {
            try persist(stored)
            designation = nextDesignation
        }
    }

    private func persistShared(_ next: String?, daily nextDaily: DailyJournalSettings?) throws {
        guard let sharedURL else { return }
        try SharedLibrarySettings.write(journal: next, daily: nextDaily, to: sharedURL, writer: writeShared)
        var local = stored
        local.path = next
        local.daily = nextDaily
        local.sharedMigration = true
        // A library with no journal has no legacy designation to mirror. Avoid materializing an
        // empty per-device file (and its parent directory); only `.ecpad` belongs in the library.
        // Existing local preferences still receive the migration marker, and a real designation
        // creates the compatibility mirror as before.
        if localStateExists || next != nil || nextDaily != nil { try persist(local) }
        designation = Self.designation(path: next, daily: nextDaily)
        sharedMigration = true
        sharedReady = true
    }

    /// Accepts an already-migrated setting without touching the shared file again.
    private func adoptShared(_ next: String?, daily nextDaily: DailyJournalSettings?) throws {
        guard next != path || nextDaily != daily else { return }
        var local = stored
        local.path = next
        local.daily = nextDaily
        local.sharedMigration = true
        try persist(local)
        designation = Self.designation(path: next, daily: nextDaily)
    }

    private static func designation(path: String?, daily: DailyJournalSettings?) -> JournalDesignation {
        if let daily { return .daily(daily) }
        if let path { return .single(path) }
        return .none
    }

    private func persist(_ stored: Stored) throws {
        guard localLoaded else { throw SharedLibraryFileError.downloading }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(stored).write(to: url, options: .atomic)
        localStateExists = true
    }

    /// Legacy single-note designations keep their source untouched. New writing goes to
    /// daily notes in the same folder, titled in the journal's own date style (the style
    /// Split into Notes would pick); Split into Notes migrates the historical days.
    func ensureDailyPath(for date: Date, store: LibraryStore, calendar: Calendar = .current) throws -> String {
        if daily == nil {
            guard let path, !path.hasPrefix(GroupID.trash + "/") else { throw VoiceMemoError.noJournal }
            try makeDaily(folder: (path as NSString).deletingLastPathComponent, dateStyle: Self.dateStyle(of: path, in: store), days: [:])
        }
        guard let daily else { throw VoiceMemoError.noJournal }
        let day = GranolaSync.day(date, calendar.timeZone)
        if let path = daily.days[day], !path.hasPrefix(GroupID.trash + "/"),
           let url = store.fileURL(path), FileManager.default.fileExists(atPath: url.path) { return path }
        let path: String
        if let existing = try DailyJournalSettings.existingPath(for: day, folder: daily.folder,
                                                               dateStyle: daily.dateStyle, store: store) {
            path = existing
        } else {
            path = try store.createSheet(in: daily.folder,
                content: "# \(daily.dateStyle.heading(for: day))\n\n", title: day)
        }
        try recordDailyPath(path, day: day)
        return path
    }
}

extension JournalNote {
    /// The date style a split of the single-note journal at `path` would give its daily notes;
    /// ISO when the note is unreadable or still downloading.
    static func dateStyle(of path: String, in store: LibraryStore) -> NoteOutline.DateStyle {
        guard let url = store.fileURL(path), !MaterializedFile.isPending(url),
              let text = (try? store.readIfPresent(path)) ?? nil else { return .iso }
        return NoteSplitPlan.make(data: Data(text.utf8), isJournal: true)?.dateStyle ?? NoteOutline.dominantDateStyle(in: text)
    }
}

extension DailyJournalSettings {
    /// ISO filenames are shared by splits and new daily notes. Also adopt a legacy
    /// style-named note after a second device creates it before its day map arrives.
    static func existingPath(for day: String, folder: String, dateStyle: NoteOutline.DateStyle,
                             store: LibraryStore) throws -> String? {
        for name in [day, MarkdownText.slugify(dateStyle.heading(for: day))] {
            let path = folder.isEmpty ? name + ".md" : folder + "/" + name + ".md"
            if let text = try store.readIfPresent(path),
               let firstLine = text.split(whereSeparator: \.isNewline).first,
               NoteOutline.dateKey(String(firstLine)) == day { return path }
        }
        return nil
    }
}
