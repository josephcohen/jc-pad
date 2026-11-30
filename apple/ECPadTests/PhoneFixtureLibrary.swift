import AppKit
import XCTest

/// A library shaped like Eddie's (2026-10-17: "I don't see any projects here, or folders … a lot of
/// redundant notes that say IM 2026 Thinking"), built in a temp folder only, through the app's own
/// code paths where one exists:
///
/// 1. **Before 2026-10-16**: a dozen real folders with dated notes, a journal with dated entries,
///    Granola meetings, pinned notes edited recently, and the folder “IM 2026 Thinking” EC Pad used
///    as a project (twelve notes, several sharing the first heading “IM 2026 Thinking”, untitled
///    ones, voice notes, one Claude wrote titled “IM 2026 Thoughts [AI]”, and the container note
///    `IM 2026 Thinking/im-2026-thinking.md` with its `## Material` list: notes, a link, a meeting).
/// 2. **The Mac's migration** (`AppModel.migrateProjectFolders`, run by the first scan on macOS):
///    `Projects/IM 2026 Thinking/project.md`, the container to the Trash, the marker.
/// 3. **Later builds**: items moved into kind sections, a link with its summary, `## People`,
///    `Status: active`, `AI Doc.md`, `.history/`, `CLAUDE.md`, a data file; two more projects.
/// 4. **iCloud + the phone's build 75**: the container note written again after the migration, its
///    iCloud conflict copy, conflict copies of a note, of `project.md`, `AI Doc.md` and `CLAUDE.md`,
///    a whole conflict copy of the project folder, and `.icloud` placeholders for notes and for a
///    project's `project.md`.
///
/// `export(to:)` lays the result out like the iPhone app's container (`Documents/` for the library
/// “On My iPhone”, `Library/Application Support/EC Pad/…` for its pins, journal and ledgers).
@MainActor
final class PhoneFixtureLibrary {
    static let thinking = "IM 2026 Thinking"
    static let project = "Projects/IM 2026 Thinking"
    static let container = "IM 2026 Thinking/im-2026-thinking.md"
    static let containerCopy = "IM 2026 Thinking/im-2026-thinking 2.md"
    static let conflictProject = "Projects/IM 2026 Thinking 2"
    static let pinnedThoughts = "im-2026-thoughts.md"
    static let claudeThoughts = "IM 2026 Thinking/im-2026-thoughts-ai.md"
    static let journal = "2026-journal.md"
    static let therapy = "Therapy/therapy-notes.md"
    static let therapyCopy = "Therapy/therapy-notes 2.md"
    static let voiceNotes = ["IM 2026 Thinking/voice-note-oct-14.md", "IM 2026 Thinking/voice-note-oct-15.md"]
    /// Notes under the shared first heading “IM 2026 Thinking”.
    static let sameHeading = ["IM 2026 Thinking/market-size.md", "IM 2026 Thinking/positioning.md", "IM 2026 Thinking/hiring.md"]

    let root: URL
    var library: URL { root.appendingPathComponent("library") }
    var support: URL { root.appendingPathComponent("support") }
    let now: Date
    private(set) var model: AppModel!
    private(set) var defaults: UserDefaults!
    private var suite = ""

    init(root: URL, now: Date = Date()) {
        self.root = root
        self.now = now
    }

    func tearDown() {
        model?.libraryAI.cancel()
        if !suite.isEmpty { UserDefaults().removePersistentDomain(forName: suite) }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Writing

    func write(_ path: String, _ text: String, days: Double = 0) throws {
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try touch(path, days: days)
    }

    func touch(_ path: String, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)],
                                              ofItemAtPath: library.appendingPathComponent(path).path)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: library.appendingPathComponent(path).path) }

    private func day(_ daysAgo: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, yyyy"
        return f.string(from: now.addingTimeInterval(-Double(daysAgo) * 86_400))
    }

    // MARK: Stage 1: the library before the migration

    func writeBase() throws {
        let folders: [(String, [(String, String, Double)])] = [
            ("Work", [("plan.md", "# Q4 plan\n\nShip the editor, then the phone.", 2), ("one-on-ones.md", "# One-on-ones\n\nAna wants more context on the roadmap.", 9),
                      ("offsite.md", "# Offsite\n\nAgenda for the November offsite.", 40)]),
            ("Home", [("garden.md", "# Garden\n\nPlant the bulbs before the frost.", 5), ("repairs.md", "# Repairs\n\nThe gutter on the north side.", 20)]),
            ("Health", [("running.md", "# Running log\n\n## \(day(1))\n\n5 km easy.\n\n## \(day(3))\n\nIntervals.", 1),
                        ("sleep.md", "# Sleep\n\nLights out by eleven.", 30)]),
            ("Reading", [("books-2026.md", "# Books 2026\n\nThe Overstory, then Middlemarch.", 12), ("articles.md", "# Articles\n\nOn attention and craft.", 60)]),
            ("Travel", [("lisbon.md", "# Lisbon\n\nTrams, tiles and the river.", 70), ("packing.md", "# Packing list\n\nAdapters, the good jacket.", 90)]),
            ("Ideas", [("pad-ideas.md", "# Pad ideas\n\nA voice-first capture screen.", 4), ("side-projects.md", "# Side projects\n\nA bread timer.", 45)]),
            ("Family", [("birthdays.md", "# Birthdays\n\nMom's is in December.", 15), ("holidays.md", "# Holidays\n\nWho hosts this year.", 25)]),
            ("Finance", [("budget.md", "# Budget\n\nRent, food, the rest.", 8), ("taxes.md", "# Taxes\n\nQuarterly estimate due.", 50)]),
            ("Writing", [("essay-draft.md", "# Essay draft\n\nWhy small tools matter.", 6), ("titles.md", "# Titles\n\nThe quiet editor.", 35)]),
            ("Recipes", [("bread.md", "# Bread\n\n500 g flour, 350 g water.", 80), ("soup.md", "# Soup\n\nLeeks and potatoes.", 100)]),
            ("Therapy", [("therapy-notes.md", "# Therapy Notes\n\n## \(day(3))\n\nWe talked about pace.\n\n## \(day(10))\n\nBoundaries at work.", 3),
                         ("homework.md", "# Homework\n\nWrite down three wins a day.", 10)]),
            ("Personal", [("goals.md", "# Goals\n\nRun a half marathon.", 18), ("letters.md", "# Letters\n\nTo my future self.", 120)]),
        ]
        for (folder, notes) in folders {
            for (name, text, days) in notes { try write(folder + "/" + name, text, days: days) }
        }
        try write("Work/Clients/acme.md", "# Acme\n\nRenewal in January.", days: 7)
        // The Inbox: the journal, a pinned note edited yesterday, loose notes.
        try write(Self.journal, "# 2026 Journal\n\n## \(day(1))\n\nSlow morning, good coffee.\n\n## \(day(2))\n\nLong walk by the water.", days: 1)
        try write(Self.pinnedThoughts, "# IM 2026 Thoughts\n\nWhat I believe about the year ahead, in one place.", days: 1)
        try write("feedback-for-future-wave.md", "# feedback for future wave\n\nOnboarding felt long.", days: 1)
        try write("pad-changes.md", "# Pad Changes\n\nSpacing, dates, pins.", days: 4)
        // Granola meetings.
        try write("Granola/Team/standup.md", "# Standup\n\nOctober 14, 2026 · Ana Ruiz, Ben Ode\n\nShipping the phone build.", days: 3)
        try write("Granola/Team/investor-call.md", "# Investor call\n\nOctober 10, 2026 · Ana Ruiz, Cara Lee\n\nWhat the 2026 plan needs.", days: 7)
        // The folder EC Pad used as a project, with its container note.
        let thinking: [(String, String, Double)] = [
            ("market-size.md", "# IM 2026 Thinking\n\nMarket size: four segments, the second one grows fastest.", 2),
            ("positioning.md", "# IM 2026 Thinking\n\nPositioning against the big suites: calm, plain files.", 3),
            ("hiring.md", "# IM 2026 Thinking\n\nHiring: one designer first, then an engineer.", 6),
            ("pricing.md", "# Pricing\n\nOne price, no tiers.", 4),
            ("untitled.md", "", 5),
            ("untitled-2.md", "Early thoughts on the waitlist and who gets in first.", 5),
            ("voice-note-oct-14.md", "# Voice note Oct 14, 9:12 AM\n\nI keep coming back to the idea of a quieter tool.", 3),
            ("voice-note-oct-15.md", "# Voice note Oct 15, 8:40 AM\n\nThe pricing should feel obvious.", 2),
            ("im-2026-thoughts-ai.md", "# IM 2026 Thoughts [AI]\n\nA synthesis Claude drafted from the notes in this folder.", 4),
            ("customers.md", "# Customers\n\nWriters, researchers, therapists.", 8),
            ("risks.md", "# Risks\n\nThe big suites copy the calm.", 9),
            ("Sub/notes-from-call.md", "# Notes from the call\n\nThey liked the plain files.", 11),
        ]
        for (name, text, days) in thinking { try write(Self.thinking + "/" + name, text, days: days) }
        try write(Self.container, Self.containerText, days: 3)
    }

    /// EC Pad's container note as build 75 kept it.
    static let containerText = """
    # IM 2026 Thinking

    My plan for 2026, in my words.

    ## Material
    - [Q4 plan](../Work/plan.md)
    - [Standup](../Granola/Team/standup.md)
    - [Market report](https://example.com/market)
    - [Pricing](pricing.md)
    """

    // MARK: Stage 2: the Mac's migration, through the app

    /// A Mac model on the library (temp support files): the first scan runs the migration.
    func openOnTheMac() async throws {
        suite = "ec-phone-fixture-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        let support = support
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("Intelligence/claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        self.model = model
        await model.openLibrary(library, persist: false)
        try await until { model.project(Self.project) != nil && !self.exists(Self.container) }
    }

    // MARK: Stage 3: what later builds wrote

    func applyLaterBuilds() throws {
        let file = ProjectFile.path(folder: Self.project)
        var text = try read(file)
        // The writer's kinds (sections), a link's summary, people and status.
        text = ProjectFile.settingKind(.research, target: Self.thinking + "/market-size.md", in: text, path: file)
        text = ProjectFile.settingKind(.thinking, target: Self.thinking + "/positioning.md", in: text, path: file)
        text = ProjectFile.settingKind(.conversations, target: "Granola/Team/standup.md", in: text, path: file)
        text = ProjectFile.describing(target: "https://example.com/market", detail: "A market report on writing tools.", in: text, path: file)
        text = ProjectFile.adding(title: "Investor call", target: "Granola/Team/investor-call.md", section: .conversations, to: text, path: file)
        text = ProjectFile.settingStatus(.active, in: text)
        text = ProjectFile.settingPeople([ProjectPerson(name: "Ana Ruiz", reason: "Runs the standup"),
                                          ProjectPerson(name: "Cara Lee", reason: "Asked about the plan")], in: text)
        try write(file, text, days: 1)
        try write(Self.project + "/AI Doc.md", "# AI Doc\n\n## Where it stands\n\nA calm tool for writers.", days: 1)
        try write(Self.project + "/.history/AI Doc-2026-10-15-090000.md", "# AI Doc\n\nAn earlier version.", days: 2)
        try write(Self.project + "/CLAUDE.md", ProjectClaudeFile.generated(name: Self.thinking, description: "", counts: "12 items") + "\n", days: 1)
        try write(Self.project + "/numbers.csv", "segment,size\nwriters,10\nresearchers,4\n", days: 2)
        // Two more projects: one with notes and a status, one whose project.md is still in iCloud.
        try PhoneFixtureLibrary.writeProject(library, name: "Home Renovation", status: .idea,
                                             entries: [("Home/repairs.md", .notes), ("Home/garden.md", .notes), ("Finance/budget.md", .notes)])
        try write("Projects/Reading List/.project.md.icloud", "placeholder", days: 2)
        // A small project with one of everything (the artifact cards' snapshot).
        try write("Work/launch-plan.md", "# Launch plan\n\nTestFlight first, then a quiet public launch in November.", days: 1)
        try write("Work/launch-copy.md", "# Launch copy\n\nA calm notepad for people who think in writing.", days: 2)
        try write("launch-voice.md", "# Voice note Oct 16, 7:05 PM\n\nThe launch should feel like a letter, not an ad.", days: 1)
        try PhoneFixtureLibrary.writeProject(library, name: "Pad Launch", status: .active,
                                             entries: [("Work/launch-plan.md", .notes), ("Work/launch-copy.md", .notes), ("launch-voice.md", .thinking),
                                                       ("Granola/Team/standup.md", .meetings), ("https://example.com/launch-checklist", .links)])
        let launch = "Projects/Pad Launch/project.md"
        try write(launch, ProjectFile.describing(target: "https://example.com/launch-checklist",
                                                 detail: "A checklist for small software launches: press, pricing page, support inbox.", in: try read(launch), path: launch), days: 1)
        let pdf = library.appendingPathComponent("Projects/Pad Launch/press-kit.pdf")
        try ProjectPageTests.writePDF("Press kit. EC Pad is a calm Markdown notepad for Mac and iPhone.", to: pdf)
        try write("Projects/Pad Launch/AI Doc.md", "# AI Doc\n\n## Where it stands\n\nThe launch is set for November: TestFlight first, the press kit is written, the copy is calm and plain.\n\n## Sources\n- [Launch plan](../../Work/launch-plan.md)", days: 1)
        try write("Projects/Reading List/CLAUDE.md", ProjectClaudeFile.generated(name: "Reading List", description: "") + "\n", days: 2)
    }

    /// The app's own state: pins, the journal, Claude's notes, voice notes.
    func applyAppState() throws {
        let model = try XCTUnwrap(model)
        for path in [Self.pinnedThoughts, Self.therapy, Self.journal] {
            let sheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == path }, path)
            if !model.isPinned(sheet) { model.togglePin(sheet) }
        }
        try model.journalNote?.set(path: Self.journal)
        model.markClaudeWritten(Self.claudeThoughts, true)
        for path in Self.voiceNotes + ["launch-voice.md"] { try model.voiceNotes?.set(path, written: true) }
    }

    // MARK: Stage 4: iCloud and the phone's build 75

    func applyICloudDebris() throws {
        let original = Self.containerText
        // Build 75 on the phone saved its container note again, then iCloud kept both versions.
        try write(Self.container, original + "\n- [Customers](customers.md)\n", days: 0.5)
        try write(Self.containerCopy, original, days: 0.6)
        // Conflict copies of a note and of EC Pad's own files.
        try write(Self.therapyCopy, try read(Self.therapy), days: 3)
        try touch(Self.therapy, days: 3)
        for name in ["project", "AI Doc", "CLAUDE"] {
            try write(Self.project + "/\(name) 2.md", try read(Self.project + "/\(name).md"), days: 1)
        }
        // A whole conflict copy of the project folder.
        for name in ["project.md", "AI Doc.md", "CLAUDE.md"] {
            try write(Self.conflictProject + "/" + name, try read(Self.project + "/" + name), days: 1.5)
        }
        // Not yet downloaded: two notes and a project's file.
        try write("Work/.q4-review.md.icloud", "placeholder", days: 1)
        try write(Self.thinking + "/.timeline.md.icloud", "placeholder", days: 1)
    }

    /// All four stages. The Mac model is parked on an empty folder before the iCloud debris is
    /// written (as if the Mac were off while the phone wrote), so the files stay as the phone sees
    /// them until `reopen()`.
    static func build(root: URL, now: Date = Date()) async throws -> PhoneFixtureLibrary {
        let fixture = PhoneFixtureLibrary(root: root, now: now)
        try fixture.writeBase()
        try await fixture.openOnTheMac()
        try fixture.applyLaterBuilds()
        await fixture.model.refresh()
        try fixture.applyAppState()
        let away = root.appendingPathComponent("away")
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        await fixture.model.openLibrary(away, persist: false)
        try await fixture.until { fixture.model.libraryURL == away && fixture.model.snapshot.projects.isEmpty }
        try fixture.applyICloudDebris()
        return fixture
    }

    /// The Mac model on the library again (its scan folds the returned container note).
    func reopen() async throws {
        await model.openLibrary(library, persist: false)
        try await until { self.model.libraryURL == self.library && self.model.project(Self.project) != nil }
        await model.refresh()
    }

    // MARK: The iPhone's container

    /// `<dir>/Documents` (the library “On My iPhone”) and `<dir>/Library/Application Support/EC Pad`
    /// (pins, journal, Claude's and voice notes under the container library's key), plus the
    /// defaults the phone had (`defaults.txt`: last note and scope).
    func export(to dir: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        let documents = dir.appendingPathComponent("Documents")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: library, to: documents)
        let key = LibraryLocation.storageKey(for: URL(fileURLWithPath: "/container/Documents"), containerHome: "/container")
        let app = dir.appendingPathComponent("Library/Application Support/EC Pad")
        let copies: [(String, String)] = [("pins.json", "Pins/\(key).json"), ("journal.json", "Journal/\(key).json"),
                                          ("Intelligence/claude-notes.json", "Intelligence/\(key)/claude-notes.json"),
                                          ("Intelligence/voice-notes.json", "Intelligence/\(key)/voice-notes.json")]
        for (from, to) in copies {
            let source = support.appendingPathComponent(from)
            guard fm.fileExists(atPath: source.path) else { continue }
            let target = app.appendingPathComponent(to)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
        }
    }

    // MARK: Helpers

    static func writeProject(_ root: URL, name: String, status: ProjectStatus? = nil, entries: [(String, ProjectFile.Section)]) throws {
        let folder = ProjectFile.folder + "/" + name
        let path = ProjectFile.path(folder: folder)
        var text = ProjectFile.initial(name: name)
        if let status { text = ProjectFile.settingStatus(status, in: text) }
        for (target, section) in entries {
            let title = ((target as NSString).lastPathComponent as NSString).deletingPathExtension.capitalized
            text = ProjectFile.adding(title: title, target: target, section: section, to: text, path: path)
        }
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }
}
