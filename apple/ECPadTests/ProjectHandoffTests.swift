import AppKit
import XCTest

/// Hand-offs: Open in Claude Code's request and bundled script (run under `/bin/zsh` with a
/// temporary HOME, a unique private named pasteboard and a fake `claude`, never the real one or
/// the general clipboard), its link and Claude Code's settings file in the project (Knife Terminal
/// is never launched and no link is ever opened: the launcher is a fake; the clipboard is a fake
/// too) and Export for Claude…'s folder (the Markdown file and the project's files). Temp libraries
/// only.
@MainActor
final class ProjectHandoffTests: XCTestCase {
    private var root: URL!
    private var testPasteboards: [String] = []

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-handoff-\(UUID().uuidString)")
        testPasteboards = []
    }

    override func tearDown() {
        for name in testPasteboards {
            NSPasteboard(name: .init(name)).releaseGlobally()
        }
        testPasteboards = []
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func freshPasteboardName() -> String {
        let name = "com.eddie.ecpad.tests.\(UUID().uuidString)"
        testPasteboards.append(name)
        return name
    }

    /// Records what it is asked to run or open. `knifeInstalled` false (the default) is a Mac
    /// without Knife Terminal; `knifeOpens` false simulates Knife failing to accept the script;
    /// `handles` false is a Mac where Claude Code has not registered its link yet.
    final class FakeLauncher: ClaudeCodeLaunching {
        var knifeInstalled = false
        var knifeOpens = true
        var handles = true
        var ranInKnife: [URL] = []
        var opened: [URL] = []
        var knifeTerminalInstalled: Bool { knifeInstalled }
        func runInKnifeTerminal(_ script: URL) -> Bool { ranInKnife.append(script); return knifeInstalled && knifeOpens }
        func open(_ link: URL) -> Bool { opened.append(link); return handles }
    }

    /// The launcher script inside the built Mac app. The tests have no host app; the scheme builds
    /// `EC Pad.app` beside this bundle.
    private var bundledScript: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("EC Pad.app/Contents/Resources/" + ClaudeCodeHandoff.scriptName + ".command")
    }

    func testTheRequestIsTheProjectThenTheLibraryOnePerLine() {
        let project = URL(fileURLWithPath: "/Users/me/Writing/Projects/Eddie's Deal")
        let library = URL(fileURLWithPath: "/Users/me/Writing")
        XCTAssertEqual(ClaudeCodeHandoff.request(project: project, library: library),
                       "/Users/me/Writing/Projects/Eddie's Deal\n/Users/me/Writing\n")
        XCTAssertNil(ClaudeCodeHandoff.request(project: URL(fileURLWithPath: "/Users/me/Writing/Projects/Two\nLines"), library: library))
        XCTAssertNil(ClaudeCodeHandoff.request(project: project, library: URL(fileURLWithPath: "/Users/me/Writ\ning")))
        XCTAssertEqual(ClaudeCodeHandoff.pasteboardName(bundleID: "com.eddie.ecpad"), "com.eddie.ecpad.claude-code")
        XCTAssertEqual(ClaudeCodeHandoff.knifeBundleID, "com.zelig.knifeterminal")
    }

    func testTheScriptShipsInsideTheAppExecutable() {
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundledScript.path), bundledScript.path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bundledScript.path), "Knife runs the file's path as a command")
    }

    /// Runs `script` with `/bin/zsh` (not a login shell, so the system's PATH setup is not read)
    /// under `home`, PATH `/usr/bin:/bin`, reading from the private named `pasteboard`; the
    /// script's fallback shell is `/usr/bin/true`, which ends it. Returns its exit status and
    /// output; fails after 10 s.
    private func run(_ script: URL, home: URL, pasteboard: String) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path]
        process.environment = ["HOME": home.path, "ZDOTDIR": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/usr/bin/true",
                               "ECPAD_CLAUDE_PASTEBOARD": pasteboard]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate(); XCTFail("the script did not finish") }
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, output)
    }

    /// Stages a request for `project` and `library` on a fresh private named pasteboard.
    private func stageRequest(project: URL, library: URL) throws -> String {
        let name = freshPasteboardName()
        let board = NSPasteboard(name: .init(name))
        board.clearContents()
        XCTAssertTrue(board.setString(try XCTUnwrap(ClaudeCodeHandoff.request(project: project, library: library)), forType: .string))
        return name
    }

    func testTheScriptRunsClaudeInTheProjectWithTheLibrary() throws {
        let home = root.appendingPathComponent("Ed's home"), record = root.appendingPathComponent("ran.txt")
        let project = root.appendingPathComponent(#"Ed's Writing/Projects/Eddie's $1 \ Deal — 日記"#)
        let library = root.appendingPathComponent("Ed's Writing")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        // The fake `claude` sits only in ~/.local/bin, which a login shell's PATH often lacks.
        let fake = home.appendingPathComponent(".local/bin/claude")
        try FileManager.default.createDirectory(at: fake.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '%s\\n' \"$(pwd -P)\" \"$@\" > \(ClaudeCodeHandoff.quoted(record.path))\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let pasteboard = try stageRequest(project: project, library: library)

        let result = try run(bundledScript, home: home, pasteboard: pasteboard)
        XCTAssertEqual(result.status, 0, result.output)
        let lines = try String(contentsOf: record, encoding: .utf8).components(separatedBy: "\n")
        let real = try XCTUnwrap(realpath(project.path, nil))
        defer { free(real) }
        XCTAssertEqual(lines, [String(cString: real), "--add-dir", library.path, ""],
                       "claude ran in the project folder with the library added")
        XCTAssertNil(NSPasteboard(name: .init(pasteboard)).string(forType: .string), "the request is used once and cleared")
        XCTAssertEqual(result.output, "")
    }

    func testTheScriptSaysSoWhenClaudeIsMissing() throws {
        // The script also looks in two system folders; never run a real Claude Code from a test.
        for place in ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"] where FileManager.default.isExecutableFile(atPath: place) {
            throw XCTSkip("\(place) exists on this Mac, so the missing case cannot be run here without starting it")
        }
        let home = root.appendingPathComponent("home"), project = root.appendingPathComponent("library/Projects/Deal")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let pasteboard = try stageRequest(project: project, library: library)

        let result = try run(bundledScript, home: home, pasteboard: pasteboard)
        XCTAssertEqual(result.status, 0, "the shell left open (here /usr/bin/true) ends it: \(result.output)")
        XCTAssertEqual(result.output, "Claude Code isn't installed. Install it, then run: claude --add-dir \(library.path)\n")
        XCTAssertNil(NSPasteboard(name: .init(pasteboard)).string(forType: .string))
    }

    func testTheScriptSaysSoWithoutARequest() throws {
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let untouched = freshPasteboardName()
        let empty = freshPasteboardName()
        let emptyBoard = NSPasteboard(name: .init(empty))
        emptyBoard.clearContents()
        emptyBoard.setString("", forType: .string)
        let oneLine = freshPasteboardName()
        let oneLineBoard = NSPasteboard(name: .init(oneLine))
        oneLineBoard.clearContents()
        oneLineBoard.setString("/only/project\n", forType: .string)
        for (label, pasteboard) in [("untouched", untouched), ("empty", empty), ("one-line", oneLine)] {
            let result = try run(bundledScript, home: home, pasteboard: pasteboard)
            XCTAssertEqual(result.status, 0, result.output)
            XCTAssertEqual(result.output, "EC Pad: no project to open. Choose Open in Claude Code on a project in EC Pad.\n", label)
            XCTAssertNil(NSPasteboard(name: .init(pasteboard)).string(forType: .string), "\(label) is cleared")
        }
    }

    func testTheLinkEncodesEverythingButPlainLetters() throws {
        // 日記 are letters to `CharacterSet.alphanumerics`; the link encodes them all the same.
        let path = "/Users/me/Writing/Projects/Eddie's Deal + Co & #1 ~ 100% — 日記"
        let link = ClaudeCodeHandoff.link(project: URL(fileURLWithPath: path))
        XCTAssertEqual(link.absoluteString,
                       "claude-cli://open?cwd=/Users/me/Writing/Projects/Eddie%27s%20Deal%20%2B%20Co%20%26%20%231%20~%20100%25%20%E2%80%94%20%E6%97%A5%E8%A8%98")
        XCTAssertTrue(link.absoluteString.contains("%2B"), "the handler reads a bare + as a space")
        XCTAssertFalse(link.absoluteString.contains("+"))
        XCTAssertEqual(link.scheme, "claude-cli")
        XCTAssertEqual(link.host, "open")
        let items = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items, [URLQueryItem(name: "cwd", value: path)], "the handler gets the folder back exactly")
    }

    func testTheCommandForTheClipboard() {
        let project = URL(fileURLWithPath: "/Users/me/Writing/Projects/Eddie's Deal")
        let library = URL(fileURLWithPath: "/Users/me/Writing")
        XCTAssertEqual(ClaudeCodeHandoff.command(project: project, library: library),
                       #"cd '/Users/me/Writing/Projects/Eddie'\''s Deal' && claude --add-dir '/Users/me/Writing'"#)
    }

    private let writing = URL(fileURLWithPath: "/Users/me/Writing")

    private func json(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }

    func testTheSettingsStartWithJustTheLibrary() throws {
        let data = try XCTUnwrap(ClaudeCodeHandoff.settings(adding: writing, to: nil))
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       "{\n  \"permissions\" : {\n    \"additionalDirectories\" : [\n      \"/Users/me/Writing\"\n    ]\n  }\n}\n",
                       "pretty, slashes unescaped, a newline at the end")
        for blank in ["", "  \n"] {
            XCTAssertEqual(ClaudeCodeHandoff.settings(adding: writing, to: Data(blank.utf8)), data, "an empty file is a new one")
        }
        XCTAssertEqual(ClaudeCodeHandoff.settingsPath, ".claude/settings.local.json")
    }

    func testTheSettingsKeepEverythingAlreadyThere() throws {
        let existing = #"{"model":"opus","includeCoAuthoredBy":false,"permissions":{"allow":["Bash(ls:*)"],"deny":["Read(./.env)"],"additionalDirectories":["/tmp/other"]}}"#
        let merged = try json(ClaudeCodeHandoff.settings(adding: writing, to: Data(existing.utf8)))
        XCTAssertEqual(merged["model"] as? String, "opus")
        XCTAssertEqual(merged["includeCoAuthoredBy"] as? Bool, false)
        let permissions = try XCTUnwrap(merged["permissions"] as? [String: Any])
        XCTAssertEqual(permissions["allow"] as? [String], ["Bash(ls:*)"])
        XCTAssertEqual(permissions["deny"] as? [String], ["Read(./.env)"])
        XCTAssertEqual(permissions["additionalDirectories"] as? [String], ["/tmp/other", "/Users/me/Writing"], "appended after the others")
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(permissions.count, 3)
    }

    func testTheSettingsAreLeftAloneWhenListedOrNotTheirShape() {
        let cases = [
            #"{"permissions":{"additionalDirectories":["/tmp/other","/Users/me/Writing"]}}"#,  // listed already
            #"{"permissions":"#,                                                              // invalid JSON
            #"["/Users/me/Writing"]"#,                                                        // an array
            #""text""#,                                                                       // a string
            #"{"permissions":[]}"#,                                                           // permissions not an object
            #"{"permissions":{"additionalDirectories":"/tmp/other"}}"#,                       // not a list
            #"{"permissions":{"additionalDirectories":[1]}}"#,                                // not a list of paths
        ]
        for text in cases {
            XCTAssertNil(ClaudeCodeHandoff.settings(adding: writing, to: Data(text.utf8)), text)
        }
    }

    private func model() async throws -> (AppModel, URL) {
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        for (path, text) in ["Work/kickoff.md": "# Kickoff\n\nFirst call. Terms by Friday.",
                             "Granola/Team/standup.md": "# Standup\n\nOctober 14, 2026 · Ana Ruiz\n\n## Summary\n\nShip Friday."] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/kickoff.md", .notes), ("Granola/Team/standup.md", .meetings),
                                                                         ("https://example.com/q3", .links)], description: "Raising the round.")
        try ProjectPageTests.writePDF("The valuation is twelve million dollars.", to: library.appendingPathComponent("Projects/Deal/term sheet.pdf"))
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let ai = LibraryAIController(requestProvider: { _ in nil }, location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false), projectKinds: ProjectKindController(delay: .seconds(60)))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.count < 2 || model.project(ProjectPageTests.deal)?.files.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        return (model, library)
    }

    /// `Projects/Deal/.claude/settings.local.json`'s `permissions.additionalDirectories`.
    private func directories(_ library: URL) throws -> [String] {
        let file = library.appendingPathComponent("Projects/Deal/" + ClaudeCodeHandoff.settingsPath)
        let permissions = try XCTUnwrap(json(try Data(contentsOf: file))["permissions"] as? [String: Any])
        return try XCTUnwrap(permissions["additionalDirectories"] as? [String])
    }

    func testOpenInClaudeCodeOpensItsLinkWithTheLibraryInTheProjectSettings() async throws {
        let (model, library) = try await model()
        let launcher = FakeLauncher() // no Knife Terminal
        var clipboard: [String] = []
        let pasteboard = freshPasteboardName()
        model.claudeCodeLauncher = launcher
        model.copyToClipboard = { clipboard.append($0) }
        model.claudeCodeScript = bundledScript
        model.claudeCodePasteboardName = pasteboard
        let files = model.project(ProjectPageTests.deal)?.files.map(\.path)
        let libraryPath = library.standardizedFileURL.path
        let projectPath = library.appendingPathComponent("Projects/Deal").standardizedFileURL.path

        let link = try XCTUnwrap(model.openInClaudeCode(ProjectPageTests.deal))
        XCTAssertEqual(launcher.ranInKnife, [], "without Knife Terminal the script is not used")
        XCTAssertNil(NSPasteboard(name: .init(pasteboard)).string(forType: .string), "and no request is staged")
        XCTAssertEqual(launcher.opened, [link], "the link is opened (the fake records it)")
        XCTAssertEqual(link.scheme, "claude-cli")
        XCTAssertEqual(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cwd" }?.value, projectPath,
                       "Claude Code starts in the project folder")
        XCTAssertEqual(try directories(library), [libraryPath], "the whole library readable from the project")
        XCTAssertNil(model.errorMessage, "no alert")
        XCTAssertEqual(clipboard, [], "the clipboard is left alone")

        XCTAssertEqual(model.openInClaudeCode(ProjectPageTests.deal), link, "again: the same link")
        XCTAssertEqual(launcher.opened, [link, link])
        XCTAssertEqual(try directories(library), [libraryPath], "listed once")

        // Settings Claude Code wrote itself keep their keys; the library is added again when gone.
        let settings = library.appendingPathComponent("Projects/Deal/" + ClaudeCodeHandoff.settingsPath)
        try Data(#"{"model":"opus","permissions":{"allow":["Read"],"additionalDirectories":["/tmp/other"]}}"#.utf8).write(to: settings)
        XCTAssertEqual(model.openInClaudeCode(ProjectPageTests.deal), link)
        let merged = try json(try Data(contentsOf: settings))
        XCTAssertEqual(merged["model"] as? String, "opus")
        XCTAssertEqual((merged["permissions"] as? [String: Any])?["allow"] as? [String], ["Read"])
        XCTAssertEqual(try directories(library), ["/tmp/other", libraryPath])

        // The hidden `.claude` folder is never a project file, a note or a folder.
        await model.refresh()
        XCTAssertEqual(model.project(ProjectPageTests.deal)?.files.map(\.path), files, "the project's files are unchanged")
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path.contains(".claude") })
        XCTAssertNil(model.errorMessage, "no alert")
        XCTAssertEqual(clipboard, [])
    }

    func testOpenInClaudeCodePutsTheCommandOnTheClipboardWhenNothingHandlesTheLink() async throws {
        let (model, library) = try await model()
        let launcher = FakeLauncher()
        launcher.handles = false
        var clipboard: [String] = []
        model.claudeCodeLauncher = launcher
        model.copyToClipboard = { clipboard.append($0) }

        XCTAssertNil(model.openInClaudeCode(ProjectPageTests.deal))
        XCTAssertEqual(launcher.opened.count, 1, "the link was tried")
        XCTAssertEqual(model.errorTitle, "Claude Code Isn't Ready")
        XCTAssertEqual(model.errorMessage,
                       "Run claude in Terminal once and send a message, then try again. Until then, the command for this project is on the clipboard.")
        let projectPath = library.appendingPathComponent("Projects/Deal").standardizedFileURL.path
        XCTAssertEqual(clipboard, ["cd '\(projectPath)' && claude --add-dir '\(library.standardizedFileURL.path)'"])
    }

    func testOpenInClaudeCodeRunsTheBundledScriptInKnifeTerminal() async throws {
        let (model, library) = try await model()
        let launcher = FakeLauncher()
        launcher.knifeInstalled = true
        var clipboard: [String] = []
        let pasteboard = freshPasteboardName()
        model.claudeCodeLauncher = launcher
        model.copyToClipboard = { clipboard.append($0) }
        model.claudeCodeScript = bundledScript
        model.claudeCodePasteboardName = pasteboard
        let projectPath = library.appendingPathComponent("Projects/Deal").standardizedFileURL.path

        XCTAssertEqual(model.openInClaudeCode(ProjectPageTests.deal), bundledScript)
        XCTAssertEqual(launcher.ranInKnife, [bundledScript], "Knife Terminal is asked to open the script inside the app (the fake records it)")
        XCTAssertEqual(launcher.opened, [], "no link")
        XCTAssertEqual(NSPasteboard(name: .init(pasteboard)).string(forType: .string),
                       projectPath + "\n" + library.standardizedFileURL.path + "\n",
                       "the script reads the project, then the library from the private named pasteboard")
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("Projects/Deal/.claude").path),
                       "--add-dir covers the library: no settings file")
        XCTAssertNil(model.errorMessage, "no alert")
        XCTAssertEqual(clipboard, [])
    }

    func testOpenInClaudeCodeFallsBackToTheLinkWhenTheScriptIsMissing() async throws {
        let (model, library) = try await model()
        let launcher = FakeLauncher()
        launcher.knifeInstalled = true
        let pasteboard = freshPasteboardName()
        model.claudeCodeLauncher = launcher
        model.copyToClipboard = { _ in XCTFail("no clipboard") }
        model.claudeCodeScript = nil
        model.claudeCodePasteboardName = pasteboard

        let link = try XCTUnwrap(model.openInClaudeCode(ProjectPageTests.deal))
        XCTAssertEqual(link.scheme, "claude-cli")
        XCTAssertEqual(launcher.ranInKnife, [])
        XCTAssertEqual(launcher.opened, [link])
        XCTAssertNil(NSPasteboard(name: .init(pasteboard)).string(forType: .string), "no request")
        XCTAssertEqual(try directories(library), [library.standardizedFileURL.path], "the link's way: the settings file")
    }

    func testOpenInClaudeCodeClearsThePasteboardWhenKnifeDeclinesToRun() async throws {
        let (model, library) = try await model()
        let launcher = FakeLauncher()
        launcher.knifeInstalled = true
        launcher.knifeOpens = false
        let pasteboard = freshPasteboardName()
        model.claudeCodeLauncher = launcher
        model.copyToClipboard = { _ in XCTFail("no clipboard") }
        model.claudeCodeScript = bundledScript
        model.claudeCodePasteboardName = pasteboard

        let link = try XCTUnwrap(model.openInClaudeCode(ProjectPageTests.deal))
        XCTAssertEqual(link.scheme, "claude-cli")
        XCTAssertEqual(launcher.ranInKnife, [bundledScript])
        XCTAssertEqual(launcher.opened, [link])
        XCTAssertNil(NSPasteboard(name: .init(pasteboard)).string(forType: .string), "staged request is cleared on fallback")
        XCTAssertEqual(try directories(library), [library.standardizedFileURL.path])
    }

    func testExportForClaudeWritesTheMarkdownAndTheFiles() async throws {
        let (model, library) = try await model()
        model.openProject(ProjectPageTests.deal)
        try Data("# Deal\n\nWe should close by Friday.".utf8)
            .write(to: library.appendingPathComponent(ProjectPageTests.deal + "/My Doc.md"))
        await model.refresh()
        try model.writeProjectSynthesis(ProjectPageTests.deal, text: "# Deal · AI Doc\n\n## Where it stands\n\nTerms by Friday ([Kickoff](../../Work/kickoff.md)).\n")
        let destination = root.appendingPathComponent("export")
        let written = try model.exportForClaude(ProjectPageTests.deal, to: destination)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)), ["Deal for Claude.md", "term sheet.pdf"])
        XCTAssertEqual(written.first?.lastPathComponent, "Deal for Claude.md")
        let text = try String(contentsOf: destination.appendingPathComponent("Deal for Claude.md"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Deal for Claude\n"))
        XCTAssertTrue(text.contains("## About this project"))
        XCTAssertTrue(text.contains("This folder is the EC Pad project “Deal”"), "CLAUDE.md's text")
        XCTAssertFalse(text.contains(ProjectClaudeFile.startMarker))
        let myDoc = try XCTUnwrap(text.range(of: "## My Doc\n\nWe should close by Friday."))
        let aiDoc = try XCTUnwrap(text.range(of: "## AI Doc\n\n#### Where it stands"))
        XCTAssertLessThan(myDoc.lowerBound, aiDoc.lowerBound, "My Doc is first")
        XCTAssertTrue(text.contains("## AI Doc\n\n#### Where it stands\n\nTerms by Friday"), "the synthesis, its headings under the export's")
        for piece in ["### 1. ", "First call. Terms by Friday.", "Ship Friday.", "Source: Work/kickoff.md", "Source: https://example.com/q3",
                      "Source: term sheet.pdf", "twelve million dollars", "Conversations · meeting"] {
            XCTAssertTrue(text.contains(piece), piece)
        }
        // A second export beside the first keeps both.
        try model.exportForClaude(ProjectPageTests.deal, to: destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Deal for Claude 2.md").path))
    }
}
