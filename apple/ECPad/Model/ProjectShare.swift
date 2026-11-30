import CoreTransferable
import Foundation
import OSLog
import UniformTypeIdentifiers

extension UTType {
    /// A shared project, `<Project>.ecpadproject` (2026-11-17): a ZIP, declared as plain data so
    /// Files and Finder open it with EC Pad instead of offering to unzip it.
    static let ecPadProject = UTType(exportedAs: ProjectShare.typeIdentifier, conformingTo: .data)
}

/// Share Project… (2026-11-17, Eddie: “build a feature that allows me to share a project with
/// another user of ec pad”). Sharing sends a **copy**: *Share Project sends a copy of what the
/// project shows; opening one always adds a new project and never changes anything already in
/// the library.* No sync, no account, no server.
///
/// The package is one file, `<Project>.ecpadproject`: a standard ZIP (rename it `.zip` and it
/// opens) holding
///
///     project.md               the project, every link relative to the package
///     manifest.json            {"format", "app", "exported", "claudeMade"}
///     My Doc.md                the generated My Doc (a chosen one is a note, `My Doc:` in project.md)
///     notes/<name>.md          the notes, meetings and journal passages it lists (a passage: that day only)
///     notes/<picture>          the pictures those notes link beside them
///     files/<name>             the files beside its project.md
///     Claude Code/<name>.md    Claude Code's notes, with `Claude Code/charts/<picture>`
///
/// Never in it: the AI Doc and its history, CLAUDE.md, Highlights.md, `.claude/`, the Granola
/// folder setting, Date Added and the sort, ink (handwriting, Mark Up), margin notes, threads,
/// Claude conversations, note history, anything in the Trash or missing. The manifest carries
/// what Markdown cannot: which notes Claude wrote, so they arrive as Claude's. Nothing app-specific
/// is written into a note. Pure and synchronous apart from the library reads and writes: run off
/// the main actor. Tested in `ProjectShareTests`.
enum ProjectShare {
    static let fileExtension = "ecpadproject"
    static let typeIdentifier = "com.eddie.ecpad.project"
    /// The package format this build writes and the newest it reads.
    static let format = 1
    static let projectName = ProjectFile.fileName
    static let manifestName = "manifest.json"
    static let myDocName = ProjectMasterDocs.myFileName
    static let notesFolder = "notes"
    static let filesFolder = "files"
    static let claudeFolder = ClaudeCodeNotes.folderName
    static let chartsFolder = "charts"
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "share")

    /// A shared project's file, by its extension (the unit-test bundle can't resolve the app's types).
    static func isPackage(_ name: String) -> Bool {
        (name as NSString).pathExtension.caseInsensitiveCompare(fileExtension) == .orderedSame
    }

    struct Manifest: Codable, Equatable, Sendable {
        var format: Int
        /// The sender's build (`CFBundleVersion`).
        var app: String
        var exported: Date
        /// Package paths of the notes the sender's ledger marks as written by Claude.
        var claudeMade: [String]

        static func encoded(_ manifest: Manifest) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            return try encoder.encode(manifest) + Data("\n".utf8)
        }

        static func decoded(_ data: Data) throws -> Manifest {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Manifest.self, from: data)
        }
    }

    enum Failure: Error, Equatable {
        /// Sending: this many included files are still in iCloud (their downloads were asked for).
        case downloading(Int)
        /// Sending: more than the package may hold (`ZipArchive`'s caps, no ZIP64).
        case tooLarge
        /// Receiving: not a ZIP, a damaged one, or past the reader's caps.
        case unreadable
        case missingManifest
        case malformedManifest
        case newerFormat(Int)
        /// Receiving: a name outside the package's folders (`allowedEntry`).
        case unexpectedEntry(String)
        case missingProjectFile
    }

    /// The case's name for the log (never a path or a title).
    static func errorKind(_ error: Error) -> String {
        if let failure = error as? Failure {
            switch failure {
            case .downloading: return "downloading"
            case .tooLarge: return "tooLarge"
            case .unreadable: return "unreadable"
            case .missingManifest: return "missingManifest"
            case .malformedManifest: return "malformedManifest"
            case .newerFormat: return "newerFormat"
            case .unexpectedEntry: return "unexpectedEntry"
            case .missingProjectFile: return "missingProjectFile"
            }
        }
        if let error = error as? ZipArchive.Failure { return "ZipArchive.\(error)".prefix { $0 != "(" }.description }
        if let error = error as? ZipWriter.Failure { return "ZipWriter.\(error)".prefix { $0 != "(" }.description }
        if let error = error as? LibraryError { return "LibraryError.\(error)".prefix { $0 != "(" }.description }
        let ns = error as NSError
        return "\(String(describing: type(of: error))) \(ns.domain) \(ns.code)"
    }

    /// The counts a sheet shows: “12 notes, 4 links, 3 files and My Doc”.
    struct Counts: Equatable, Sendable {
        var notes = 0
        var links = 0
        var files = 0
        var myDoc = false

        var phrase: String {
            let parts = [(notes, "note"), (links, "link"), (files, "file")].filter { $0.0 > 0 }
                .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" } + (myDoc ? ["My Doc"] : [])
            guard let last = parts.last else { return "" }
            return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        }
    }

    // MARK: - Sending

    /// What a project sends, gathered on the main actor from what the project shows (its live
    /// items and My Doc); nothing is read yet.
    struct Plan: Sendable {
        struct Note: Hashable, Sendable {
            /// The note's library path (a passage: its journal's).
            var path: String
            /// A journal passage's day; only that day's text is sent.
            var day: String?
            var claudeMade = false
        }
        enum Item: Sendable {
            case note(Note), link(String), file(String), claudeCode(String)
        }
        struct Entry: Sendable {
            var section: ProjectFile.Section
            var title: String
            var detail = ""
            var tags: [String]?
            var item: Item
        }
        enum MyDoc: Sendable {
            /// `Projects/<name>/My Doc.md`.
            case generated(String)
            /// A note chosen as My Doc.
            case note(Note)
        }
        var name: String
        var description = ""
        var status: ProjectStatus?
        var people: [ProjectPerson] = []
        /// What `project.md` lists that is live, in its order.
        var entries: [Entry] = []
        /// Files beside `project.md` and Claude Code's notes it shows without a line.
        var unlistedFiles: [String] = []
        var unlistedClaudeCode: [String] = []
        var myDoc: MyDoc?
        /// Listed items left behind: in the Trash or missing.
        var leftOut = 0
    }

    /// What a package holds once written (only what was actually sent is counted).
    struct Summary: Equatable, Sendable {
        var counts = Counts()
        var pictures = 0
        var leftOut = 0
        /// Package paths, sorted (tests).
        var entries: [String] = []
    }

    /// One note as it goes into the package: its package path and text (pictures relinked).
    private struct PackedNote {
        var path: String
        var text: String
        var claudeMade: Bool
    }

    /// Writes `plan` as a package to `url` (a new file; removed again on any failure). Every
    /// library file it would read is checked first: any still in iCloud fails the whole package
    /// with `.downloading(n)` (their downloads asked for), never a partial copy.
    @discardableResult
    static func write(_ plan: Plan, store: LibraryStore, to url: URL, app: String, date: Date = Date(),
                      limits: ZipWriter.Limits = ZipWriter.Limits()) throws -> Summary {
        try store.withAccess { try writeInScope(plan, store: store, to: url, app: app, date: date, limits: limits) }
    }

    /// A name as it may stand in the package: no `\`, no control characters (`ZipArchive.safePath`).
    static func packageName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "\\/").union(.controlCharacters)).joined(separator: "-")
        let visible = String(cleaned.drop { $0 == "." })
        return visible.isEmpty ? "Untitled" : visible
    }

    private static func writeInScope(_ plan: Plan, store: LibraryStore, to url: URL, app: String, date: Date,
                                     limits: ZipWriter.Limits) throws -> Summary {
        func exists(_ path: String) -> Bool {
            store.anyURL(path).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
        // Every file it reads is checked first: notes and passages (their sources), files,
        // Claude Code's notes, My Doc.
        var sources: [String] = []
        for entry in plan.entries {
            switch entry.item {
            case .note(let note): sources.append(note.path)
            case .file(let path), .claudeCode(let path): sources.append(path)
            case .link: break
            }
        }
        sources += plan.unlistedFiles + plan.unlistedClaudeCode
        switch plan.myDoc {
        case .generated(let path)?: sources.append(path)
        case .note(let note)?: sources.append(note.path)
        case nil: break
        }
        let pending = Set(sources).filter { store.isPendingFile($0) }.count
        guard pending == 0 else { throw Failure.downloading(pending) }

        var summary = Summary(leftOut: plan.leftOut)
        var names = Set<String>()
        func free(_ folder: String, _ name: String) -> String {
            let clean = packageName(name)
            let ext = (clean as NSString).pathExtension, base = (clean as NSString).deletingPathExtension
            var number = 1
            while true {
                let candidate = folder + "/" + base + (number == 1 ? "" : " \(number)") + (ext.isEmpty ? "" : "." + ext)
                if names.insert(candidate.lowercased()).inserted { return candidate }
                number += 1
            }
        }

        // Notes: read once each (a journal once for all its passages); their pictures named.
        var notes: [Plan.Note: PackedNote] = [:]
        var journals: [String: String] = [:]
        var pictures: [String: String] = [:] // library path → package path
        func pack(_ note: Plan.Note) throws -> PackedNote? {
            if let done = notes[note] { return done }
            let text: String
            if let day = note.day {
                if journals[note.path] == nil, let read = try readNote(note.path, store: store) { journals[note.path] = read }
                // Only that day's section: never a byte of another day.
                guard let journal = journals[note.path], let passage = JournalPassages.passage(in: journal, day: day) else { return nil }
                text = passage.text + "\n"
            } else {
                guard let read = try readNote(note.path, store: store) else { return nil }
                text = read
            }
            let path = free(notesFolder, note.day.map { $0 + ".md" } ?? (note.path as NSString).lastPathComponent)
            let folder = (note.path as NSString).deletingLastPathComponent
            var relink: [String: String] = [:]
            for name in NoteImages.referencedNames(in: text).sorted() where NoteImages.isImageFile(URL(fileURLWithPath: name)) {
                let source = folder.isEmpty ? name : folder + "/" + name
                if pictures[source] == nil {
                    guard exists(source) else { continue }
                    pictures[source] = free(notesFolder, name)
                }
                if let packed = pictures[source], (packed as NSString).lastPathComponent != name {
                    relink[name] = (packed as NSString).lastPathComponent
                }
            }
            let packed = PackedNote(path: path, text: NoteImages.relinking(relink, in: text), claudeMade: note.claudeMade)
            notes[note] = packed
            return packed
        }

        // Claude Code's notes and their charts (`charts/<name>` beside them).
        var claude: [String: (path: String, text: String)] = [:]
        func packClaude(_ source: String) throws -> String? {
            if let done = claude[source] { return done.path }
            guard let text = try readNote(source, store: store) else { return nil }
            let path = free(claudeFolder, (source as NSString).lastPathComponent)
            let folder = (source as NSString).deletingLastPathComponent
            var relink: [String: String] = [:]
            for reference in NoteImages.referencedPaths(in: text).sorted() {
                let parts = reference.split(separator: "/").map(String.init)
                guard parts.count == 2, parts[0] == chartsFolder, NoteImages.isImageFile(URL(fileURLWithPath: parts[1])) else { continue }
                let chart = folder + "/" + reference
                if pictures[chart] == nil {
                    guard exists(chart) else { continue }
                    pictures[chart] = free(claudeFolder + "/" + chartsFolder, parts[1])
                }
                if let packed = pictures[chart], (packed as NSString).lastPathComponent != parts[1] {
                    relink[reference] = chartsFolder + "/" + (packed as NSString).lastPathComponent
                }
            }
            claude[source] = (path, NoteImages.relinking(relink, in: text))
            return path
        }

        var files: [String: String] = [:] // library path → package path
        func packFile(_ source: String) -> String? {
            if let done = files[source] { return done }
            guard exists(source) else { return nil }
            let path = free(filesFolder, (source as NSString).lastPathComponent)
            files[source] = path
            return path
        }

        // project.md, built with the project file's own editors at the package's root.
        var text = ProjectFile.initial(name: plan.name)
        if !plan.description.isEmpty { text += "\n" + plan.description + "\n" }
        text = ProjectFile.settingStatus(plan.status, in: text)
        var linked = Set<String>()
        var listedNotes = Set<String>()
        for entry in plan.entries {
            let target: String
            switch entry.item {
            case .note(let note):
                guard let packed = try pack(note) else { summary.leftOut += 1; continue }
                target = packed.path
                listedNotes.insert(target)
            case .link(let url):
                guard ProjectLinks.webURL(url) != nil else { continue }
                target = url
            case .file(let source):
                guard let path = packFile(source) else { summary.leftOut += 1; continue }
                target = path
            case .claudeCode(let source):
                guard let path = try packClaude(source) else { summary.leftOut += 1; continue }
                target = path
            }
            guard linked.insert(target).inserted else { continue }
            if case .link = entry.item { summary.counts.links += 1 }
            text = ProjectFile.adding(title: entry.title, target: target, section: entry.section, to: text, path: projectName)
            if !entry.detail.isEmpty { text = ProjectFile.describing(target: target, detail: entry.detail, in: text, path: projectName) }
            if let tags = entry.tags { text = ProjectFile.settingTags(tags, target: target, in: text, path: projectName) }
        }
        for source in plan.unlistedFiles { _ = packFile(source) }
        for source in plan.unlistedClaudeCode { _ = try packClaude(source) }
        var generatedMyDoc: Data?
        switch plan.myDoc {
        case .generated(let path)?:
            do { generatedMyDoc = try store.readData(path) } catch LibraryError.notFound { generatedMyDoc = nil }
            catch LibraryError.notDownloaded { throw Failure.downloading(1) }
            if generatedMyDoc != nil { names.insert(myDocName.lowercased()); summary.counts.myDoc = true }
        case .note(let note)?:
            if let packed = try pack(note) {
                text = ProjectFile.settingMyDoc(packed.path, in: text, path: projectName)
                summary.counts.myDoc = true
            }
        case nil: break
        }
        text = ProjectFile.settingPeople(plan.people, in: text)
        // A note counts once, as My Doc when that is all it is here.
        summary.counts.notes = listedNotes.count + claude.count

        // Pictures and files are read only now: any still in iCloud fails the package before a byte is written.
        let pendingLater = (Array(pictures.keys) + Array(files.keys)).filter { store.isPendingFile($0) }.count
        guard pendingLater == 0 else { throw Failure.downloading(pendingLater) }
        let sentNotes = notes.values.sorted { $0.path < $1.path }
        let manifest = Manifest(format: format, app: app, exported: date, claudeMade: sentNotes.filter(\.claudeMade).map(\.path))

        let writer = try ZipWriter(url: url, date: date, limits: limits)
        do {
            try writer.add(projectName, data: Data(text.utf8), deflate: true)
            try writer.add(manifestName, data: try Manifest.encoded(manifest), deflate: true)
            if let generatedMyDoc { try writer.add(myDocName, data: generatedMyDoc, deflate: true) }
            for note in sentNotes { try writer.add(note.path, data: Data(note.text.utf8), deflate: true) }
            for note in claude.values.sorted(by: { $0.path < $1.path }) { try writer.add(note.path, data: Data(note.text.utf8), deflate: true) }
            for (source, path) in pictures.sorted(by: { $0.value < $1.value }) {
                guard let data = try optionalData(source, store: store) else { continue }
                try writer.add(path, data: data)
                summary.pictures += 1
            }
            for (source, path) in files.sorted(by: { $0.value < $1.value }) {
                guard let data = try optionalData(source, store: store) else { continue }
                try writer.add(path, data: data)
                summary.counts.files += 1
            }
            try writer.finish()
        } catch {
            try? writer.finish()
            try? FileManager.default.removeItem(at: url)
            switch error as? ZipWriter.Failure {
            case .tooManyEntries?, .entryTooLarge?, .tooLarge?: throw Failure.tooLarge
            default: throw error
            }
        }
        summary.entries = try ZipArchive(url: url).entries.map(\.path).sorted()
        return summary
    }

    /// A picture's or file's bytes; nil when it went away meanwhile; still in iCloud fails the package.
    private static func optionalData(_ path: String, store: LibraryStore) throws -> Data? {
        do { return try store.readData(path) }
        catch LibraryError.notFound { return nil }
        catch LibraryError.notDownloaded { throw Failure.downloading(1) }
    }

    /// A note's text as it is on disk; nil when it is gone (deleted, moved since the scan).
    private static func readNote(_ path: String, store: LibraryStore) throws -> String? {
        do {
            let data = try store.readData(path)
            return String(decoding: data, as: UTF8.self)
        } catch LibraryError.notFound {
            return nil
        } catch LibraryError.notDownloaded {
            throw Failure.downloading(1)
        }
    }

    // MARK: - Receiving

    /// A package as read: everything it may add, checked and parsed; nothing written yet.
    struct Incoming: Equatable, Sendable {
        enum Target: Equatable, Sendable {
            /// A package path under `notes/`, `files/` or `Claude Code/`.
            case note(String), file(String), claudeCode(String)
            case link(String)
        }
        struct Entry: Equatable, Sendable {
            var section: ProjectFile.Section
            var title: String
            var detail: String
            var tags: [String]?
            var target: Target
        }
        var name: String
        var description: String
        var status: ProjectStatus?
        var people: [ProjectPerson]
        var entries: [Entry]
        /// A note chosen as My Doc (its package path); the generated one is `hasMyDoc` alone.
        var myDoc: String?
        var hasMyDoc: Bool
        var files: [String]
        var claudeCode: [String]
        var claudeMade: Set<String>
        var manifest: Manifest

        /// What will be added: the notes it lists (and a chosen My Doc), Claude Code's notes,
        /// links and files.
        var counts: Counts {
            var notes = Set(entries.compactMap { entry -> String? in if case .note(let path) = entry.target { path } else { nil } })
            if let myDoc { notes.remove(myDoc) }
            return Counts(notes: notes.count + claudeCode.count,
                          links: entries.filter { if case .link = $0.target { true } else { false } }.count,
                          files: files.count, myDoc: hasMyDoc || myDoc != nil)
        }

        /// Notes to write: the ones listed, then a chosen My Doc not listed.
        var notes: [String] {
            var seen = Set<String>()
            let listed = entries.compactMap { entry -> String? in if case .note(let path) = entry.target { path } else { nil } }
            return (listed + (myDoc.map { [$0] } ?? [])).filter { seen.insert($0).inserted }
        }
    }

    /// The names a package may hold; anything else refuses the whole package.
    static func allowedEntry(_ path: String) -> Bool {
        if [projectName, manifestName, myDocName].contains(path) { return true }
        if [notesFolder + "/", filesFolder + "/", claudeFolder + "/", claudeFolder + "/" + chartsFolder + "/"].contains(path) { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return false }
        func image(_ name: String) -> Bool { NoteImages.isImageFile(URL(fileURLWithPath: name)) }
        switch parts.count {
        case 2 where parts[0] == notesFolder: return ClaudeCodeNotes.isNote(parts[1]) || image(parts[1])
        case 2 where parts[0] == filesFolder: return true
        case 2 where parts[0] == claudeFolder: return ClaudeCodeNotes.isNote(parts[1])
        case 3 where parts[0] == claudeFolder && parts[1] == chartsFolder: return image(parts[2])
        default: return false
        }
    }

    /// Reads a package's file (a copy the app owns) as untrusted input from another person: its
    /// names, its size, its manifest's format, then `project.md` parsed (never copied).
    static func read(_ url: URL) throws -> (Incoming, ZipArchive) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= ZipArchive.maxTotalSize + 64 * 1024 * 1024 else { throw Failure.unreadable }
        let archive: ZipArchive
        do { archive = try ZipArchive(url: url) } catch { throw Failure.unreadable }
        return (try read(archive), archive)
    }

    static func read(_ archive: ZipArchive) throws -> Incoming {
        var total = 0
        for entry in archive.entries {
            guard allowedEntry(entry.path) else { throw Failure.unexpectedEntry(entry.path) }
            guard !entry.isEncrypted, entry.size <= ZipArchive.maxEntrySize else { throw Failure.unreadable }
            total += entry.size
            guard total <= ZipArchive.maxTotalSize else { throw Failure.unreadable }
        }
        guard archive.contains(manifestName) else { throw Failure.missingManifest }
        let manifest: Manifest
        do { manifest = try Manifest.decoded(try archive.read(manifestName)) } catch { throw Failure.malformedManifest }
        guard manifest.format >= 1 else { throw Failure.malformedManifest }
        guard manifest.format <= format else { throw Failure.newerFormat(manifest.format) }
        guard archive.contains(projectName) else { throw Failure.missingProjectFile }
        let text: String
        do { text = String(decoding: try archive.read(projectName), as: UTF8.self) } catch { throw Failure.unreadable }

        let paths = Set(archive.entries.filter { !$0.isDirectory }.map(\.path))
        func inside(_ folder: String, _ target: String) -> Bool {
            let parts = target.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 2 && parts[0] == Substring(folder) && paths.contains(target)
        }
        let parsed = ProjectFile.parse(text, path: projectName)
        var entries: [Incoming.Entry] = []
        for entry in parsed.entries {
            let target: Incoming.Target
            if let url = ProjectLinks.webURL(entry.target), url == entry.target { target = .link(url) }
            else if inside(notesFolder, entry.target), ClaudeCodeNotes.isNote(entry.target) { target = .note(entry.target) }
            else if inside(filesFolder, entry.target) { target = .file(entry.target) }
            else if inside(claudeFolder, entry.target), ClaudeCodeNotes.isNote(entry.target) { target = .claudeCode(entry.target) }
            else { continue }
            entries.append(Incoming.Entry(section: entry.section, title: oneLine(entry.title), detail: oneLine(entry.detail),
                                          tags: entry.tagsOverride, target: target))
        }
        let myDoc = parsed.myDocPath.flatMap { inside(notesFolder, $0) && ClaudeCodeNotes.isNote($0) ? $0 : nil }
        let notes = Set(entries.compactMap { entry -> String? in if case .note(let path) = entry.target { path } else { nil } })
            .union(myDoc.map { [$0] } ?? [])
        let name = oneLine(parsed.name ?? "").isEmpty ? "Shared Project" : oneLine(parsed.name ?? "")
        return Incoming(name: name, description: description(parsed.description), status: parsed.status,
                        people: ProjectFile.people(in: text).prefix(ProjectPeople.maxPeople).map {
                            ProjectPerson(name: oneLine($0.name), reason: oneLine($0.reason))
                        },
                        entries: entries, myDoc: myDoc, hasMyDoc: paths.contains(myDocName),
                        files: paths.filter { inside(filesFolder, $0) }.sorted(),
                        claudeCode: paths.filter { inside(claudeFolder, $0) && ClaudeCodeNotes.isNote($0) }.sorted(),
                        claudeMade: Set(manifest.claudeMade).intersection(notes), manifest: manifest)
    }

    /// One line, control characters out.
    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The description as prose only: no line that a project file would read as a setting
    /// (`Status:`, `My Doc:`), no hidden comment (`<!-- … -->`, where settings such as the Granola
    /// folder live), no heading.
    static func description(_ text: String) -> String {
        var hidden = false
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if hidden || trimmed.hasPrefix("<!--") {
                hidden = !trimmed.contains("-->")
                continue
            }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("status:") || lower.hasPrefix("my doc:") || trimmed.hasPrefix("#") { continue }
            lines.append(line.components(separatedBy: .controlCharacters.subtracting(CharacterSet(charactersIn: "\t"))).joined())
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What one import wrote: package path → library path, and every file made (to undo).
    struct Installed: Sendable {
        var paths: [String: String] = [:]
        var created: [ProjectFileCopy] = []
        /// Library paths of the notes that arrive as Claude's.
        var claudeMade: [String] = []
    }

    /// Writes a package's notes (into `noteFolder`, where a project's new notes go, pictures
    /// beside them), its files, Claude Code's notes and My Doc into the new project `folder`.
    /// Never replaces anything: a taken name gets the library's next free one (a picture's link is
    /// rewritten to match). On any failure everything it wrote is removed before it throws.
    static func install(_ incoming: Incoming, from archive: ZipArchive, store: LibraryStore,
                        project folder: String, noteFolder: String) throws -> Installed {
        var done = Installed()
        do {
            var pictures: [String: String] = [:] // package path → library name
            for path in incoming.notes {
                var text = String(decoding: try archive.read(path), as: UTF8.self)
                var relink: [String: String] = [:]
                for name in NoteImages.referencedNames(in: text).sorted() {
                    let source = notesFolder + "/" + name
                    guard archive.contains(source), NoteImages.isImageFile(URL(fileURLWithPath: name)) else { continue }
                    if pictures[source] == nil {
                        let copy = try store.writeNewFile(try archive.read(source), named: LibraryStore.safeProjectAttachmentName(name), in: noteFolder)
                        done.created.append(copy)
                        pictures[source] = (copy.path as NSString).lastPathComponent
                    }
                    if let written = pictures[source], written != name { relink[name] = written }
                }
                text = NoteImages.relinking(relink, in: text)
                let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                let created = try store.createSheet(in: noteFolder, content: text, title: stem)
                if let copy = store.createdFile(created) { done.created.append(copy) }
                done.paths[path] = created
                if incoming.claudeMade.contains(path) { done.claudeMade.append(created) }
            }
            let claudeDir = folder + "/" + claudeFolder
            for path in incoming.claudeCode {
                let text = String(decoding: try archive.read(path), as: UTF8.self)
                var relink: [String: String] = [:]
                for reference in NoteImages.referencedPaths(in: text) {
                    let parts = reference.split(separator: "/").map(String.init)
                    let source = claudeFolder + "/" + reference
                    guard parts.count == 2, parts[0] == chartsFolder, archive.contains(source),
                          NoteImages.isImageFile(URL(fileURLWithPath: parts[1])) else { continue }
                    if pictures[source] == nil {
                        let copy = try store.writeNewFile(try archive.read(source), named: LibraryStore.safeProjectAttachmentName(parts[1]),
                                                          in: claudeDir + "/" + chartsFolder)
                        done.created.append(copy)
                        pictures[source] = (copy.path as NSString).lastPathComponent
                    }
                    if let written = pictures[source], written != parts[1] { relink[reference] = chartsFolder + "/" + written }
                }
                var name = LibraryStore.safeProjectAttachmentName((path as NSString).lastPathComponent)
                if !ClaudeCodeNotes.isNote(name) { name += ".md" }
                let copy = try store.writeNewFile(Data(NoteImages.relinking(relink, in: text).utf8), named: name, in: claudeDir)
                done.created.append(copy)
                done.paths[path] = copy.path
            }
            if incoming.hasMyDoc {
                let copy = try store.writeNewFile(try archive.read(myDocName), named: myDocName, in: folder, numbering: false)
                done.created.append(copy)
                done.paths[myDocName] = copy.path
            }
            for path in incoming.files {
                let copy = try store.writeNewFile(try archive.read(path),
                                                  named: LibraryStore.safeProjectAttachmentName((path as NSString).lastPathComponent), in: folder)
                done.created.append(copy)
                done.paths[path] = copy.path
            }
            return done
        } catch {
            undo(done.created, store: store)
            throw error
        }
    }

    /// Removes what an unfinished import wrote (each only while it is still that exact file).
    static func undo(_ created: [ProjectFileCopy], store: LibraryStore) {
        for copy in created.reversed() {
            do { try store.removeCreatedFile(copy) } catch {
                log.error("Couldn't remove a file of an unfinished import: \(errorKind(error), privacy: .public).")
            }
        }
    }

    /// The new project's `project.md`: `current` (its title, as `createProject` wrote it) with the
    /// package's description, status, entries (each with its description line and tags), My Doc
    /// and People, through the project file's own editors. A meeting arrives as a note, so one
    /// listed by type under Meetings keeps its kind under Conversations.
    static func projectText(_ incoming: Incoming, installed: Installed, current: String, path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        var text = current
        if !incoming.description.isEmpty {
            text = text.trimmingCharacters(in: .newlines) + "\n\n" + incoming.description + "\n"
        }
        text = ProjectFile.settingStatus(incoming.status, in: text)
        for entry in incoming.entries {
            let target: String
            switch entry.target {
            case .link(let url): target = url
            case .note(let package), .file(let package), .claudeCode(let package):
                guard let written = installed.paths[package] else { continue }
                target = written
            }
            let section: ProjectFile.Section
            if entry.section.kind != nil { section = entry.section }
            else if entry.section == .meetings, case .note = entry.target { section = .conversations }
            else { section = ProjectFile.Section(type: ProjectFile.EntryType.of(target: target, project: folder)) }
            text = ProjectFile.adding(title: entry.title, target: target, section: section, to: text, path: path)
            if !entry.detail.isEmpty { text = ProjectFile.describing(target: target, detail: entry.detail, in: text, path: path) }
            if let tags = entry.tags { text = ProjectFile.settingTags(tags, target: target, in: text, path: path) }
        }
        if let myDoc = incoming.myDoc, let written = installed.paths[myDoc] {
            text = ProjectFile.settingMyDoc(written, in: text, path: path)
        }
        return ProjectFile.settingPeople(incoming.people, in: text)
    }

    /// Copies a package handed to the app into its own temporary folder, read at once under the
    /// file's security scope (the Mac opens it in place; iOS hands over an inbox copy).
    static func copyIncoming(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("EC Pad Incoming/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: copy) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return copy
    }

    /// The temporary folder a package is built in for the share sheet (`<Project>.ecpadproject`),
    /// emptied of earlier packages first.
    static func outgoingURL(name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("EC Pad Share", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var base = name.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        while base.hasPrefix(".") { base.removeFirst() }
        return folder.appendingPathComponent((base.isEmpty ? "Project" : String(base.prefix(120))) + "." + fileExtension)
    }

    /// The running build (`CFBundleVersion`).
    static var appBuild: String {
        (Bundle(for: AppVersionBundleToken.self).infoDictionary?["CFBundleVersion"] as? String) ?? "unknown"
    }
}

/// The package for the system share UI (`ShareLink`), already written to `url`.
struct ProjectSharePackageItem: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .ecPadProject) { item in SentTransferredFile(item.url) }
    }
}
