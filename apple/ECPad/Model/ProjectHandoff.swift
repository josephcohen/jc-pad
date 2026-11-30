import Foundation
#if os(macOS)
import AppKit
import OSLog
#endif

/// Open in Claude Code (Mac). With Knife Terminal installed: the app puts the project and library
/// paths on a private named `NSPasteboard` (`<bundle id>.claude-code`, never `NSPasteboard.general`)
/// and asks Launch Services to open `Open in Claude Code.command`, a static script inside the
/// signed app, with Knife; Knife opens a tab in the script's folder and runs it, and the script
/// reads and clears the named pasteboard, `cd`s into the project and runs `claude --add-dir
/// <library>`. The script ships in the bundle because every file a sandboxed app writes is
/// quarantined, the sandbox will not let it lift that, and macOS refuses to run such a script
/// (“is damaged and can't be opened”); the paths travel on a named pasteboard instead of a file in
/// the app's container because macOS App Data Protection (`kTCCServiceSystemPolicyAppData`) blocks
/// Knife Terminal from reading inside `~/Library/Containers/<bundle id>/Data/`. Without Knife:
/// Claude Code's own link, `claude-cli://open?cwd=<project folder>`, which its URL handler answers
/// with a window in a terminal it knows (iTerm, Ghostty, kitty, Alacritty, WezTerm or Terminal,
/// never Knife); the link cannot add a directory, so the project's `.claude/settings.local.json`
/// (Claude Code's per-folder settings) lists the library root in `permissions.additionalDirectories`,
/// merged into what is there. Pure, tested; no AppleScript, no automation of other apps.
enum ClaudeCodeHandoff {
    /// Knife Terminal, Eddie's terminal: it runs a file Launch Services hands it in a new tab.
    static let knifeBundleID = "com.zelig.knifeterminal"
    /// The launcher script in the Mac app's `Contents/Resources` (`.command`).
    static let scriptName = "Open in Claude Code"
    /// Suffix added to the app's bundle id for the private named pasteboard carrying the request;
    /// the script computes the same name from `Info.plist`.
    static let pasteboardSuffix = ".claude-code"

    /// The private named pasteboard for `bundleID` (`<bundle id>.claude-code`).
    static func pasteboardName(bundleID: String) -> String { bundleID + pasteboardSuffix }

    /// The request the script reads: the project's path, then the library's, one per line. Nil
    /// when either holds a newline (it could not be read back as one line).
    static func request(project: URL, library: URL) -> String? {
        guard !project.path.contains(where: \.isNewline), !library.path.contains(where: \.isNewline) else { return nil }
        return project.path + "\n" + library.path + "\n"
    }

    /// `value` in single quotes for zsh (a `'` inside closed, escaped and reopened).
    static func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// The command a person would type (what the clipboard gets when nothing handles the link yet).
    static func command(project: URL, library: URL) -> String {
        "cd " + quoted(project.path) + " && claude --add-dir " + quoted(library.path)
    }

    /// What stays literal in the link's `cwd`: ASCII letters and digits and `-._~/`. Everything
    /// else is percent-encoded as UTF-8, `+` included (the handler reads a `+` as a space).
    private static let linkAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")

    /// `claude-cli://open?cwd=<the project's absolute path>`.
    static func link(project: URL) -> URL {
        let cwd = project.path.addingPercentEncoding(withAllowedCharacters: linkAllowed) ?? ""
        return URL(string: "claude-cli://open?cwd=" + cwd)!
    }

    /// Claude Code's per-folder settings file, relative to the project folder.
    static let settingsPath = ".claude/settings.local.json"

    /// `existing` (the settings file's bytes, nil when there is none) with `library`'s path added
    /// to `permissions.additionalDirectories`, every other key and entry kept, the directories
    /// listed already first. Nil when there is nothing to write: the path is listed already, or
    /// the file is not the JSON object Claude Code writes (invalid, an array, a `permissions` or
    /// `additionalDirectories` of another type) and is left alone.
    static func settings(adding library: URL, to existing: Data?) -> Data? {
        var root: [String: Any] = [:]
        if let existing, !String(decoding: existing, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let object = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any] else { return nil }
            root = object
        }
        var permissions: [String: Any] = [:]
        if let value = root["permissions"] {
            guard let object = value as? [String: Any] else { return nil }
            permissions = object
        }
        var directories: [String] = []
        if let value = permissions["additionalDirectories"] {
            guard let list = value as? [String] else { return nil }
            directories = list
        }
        guard !directories.contains(library.path) else { return nil }
        permissions["additionalDirectories"] = directories + [library.path]
        root["permissions"] = permissions
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return data + Data("\n".utf8)
    }
}

/// Starts Claude Code: the launcher script in Knife Terminal, else Claude Code's link (a fake in tests).
protocol ClaudeCodeLaunching {
    /// Knife Terminal is installed (Launch Services knows its bundle id).
    var knifeTerminalInstalled: Bool { get }
    /// Asks Knife Terminal to open `script` (it runs it in a new tab); false when Knife is missing.
    func runInKnifeTerminal(_ script: URL) -> Bool
    /// False when nothing handles the link (Claude Code has not registered it yet) or it could not be opened.
    func open(_ link: URL) -> Bool
}

#if os(macOS)
/// The real one: Launch Services hands the script to Knife Terminal, or the link to Claude Code's URL handler.
struct SystemClaudeCodeLauncher: ClaudeCodeLaunching {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "projects")

    private var knife: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: ClaudeCodeHandoff.knifeBundleID) }

    var knifeTerminalInstalled: Bool { knife != nil }

    func runInKnifeTerminal(_ script: URL) -> Bool {
        guard let knife else { return false }
        NSWorkspace.shared.open([script], withApplicationAt: knife, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error = error as NSError? {
                Self.log.error("Knife Terminal did not open the Claude Code script: \(error.domain, privacy: .public) \(error.code, privacy: .public).")
            }
        }
        return true
    }

    func open(_ link: URL) -> Bool {
        guard NSWorkspace.shared.urlForApplication(toOpen: link) != nil else { return false }
        return NSWorkspace.shared.open(link)
    }
}
#endif

/// Export for Claude… (pure, tested): one `<Project> for Claude.md` holding the project's
/// `CLAUDE.md` text, My Doc, AI Doc, then every item's text in order with its heading and
/// source; the project's files are copied beside it, ready to drop into a Claude project.
enum ProjectExport {
    struct Item: Equatable {
        var title: String
        var kind: String
        var type: String
        var date: Date?
        /// Where it came from: the library path, the address, the file's name.
        var source: String
        var text: String?
    }

    static func fileName(project name: String) -> String { name + " for Claude.md" }

    static func markdown(name: String, claude: String, synthesis: String?, myDoc: String? = nil, items: [Item]) -> String {
        var out = ["# \(name) for Claude", "",
                   "Everything in the EC Pad project “\(name)”: its instructions, the writer's My Doc, EC Pad's AI Doc, then every item with its source.", ""]
        let instructions = claude.replacingOccurrences(of: ProjectClaudeFile.startMarker + "\n", with: "")
            .replacingOccurrences(of: "\n" + ProjectClaudeFile.endMarker, with: "")
            .replacingOccurrences(of: ProjectClaudeFile.startMarker, with: "").replacingOccurrences(of: ProjectClaudeFile.endMarker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        out += ["## About this project", "", demoted(instructions), ""]
        out += ["## My Doc", ""]
        if let myDoc, !myDoc.isEmpty {
            var lines = myDoc.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
            out += [demoted(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)), ""]
        } else {
            out += ["My Doc has not been written yet.", ""]
        }
        out += ["## AI Doc", ""]
        if let synthesis, !synthesis.isEmpty {
            var lines = synthesis.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
            out += [demoted(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)), ""]
        } else {
            out += ["No AI Doc yet.", ""]
        }
        out += ["## Items", ""]
        for (index, item) in items.enumerated() {
            out.append("### \(index + 1). \(item.title)")
            var meta = [item.kind, item.type]
            if let day = ProjectSynthesisEngine.day(item.date) { meta.append(day) }
            meta.append("Source: " + item.source)
            out += ["", "_" + meta.joined(separator: " · ") + "_", ""]
            let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            out += [text.isEmpty ? "(No text: see the file or the source.)" : demoted(text, by: 3), ""]
        }
        return out.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    /// `text` with its headings pushed down `by` levels (at most `######`), so the export's own stay on top.
    static func demoted(_ text: String, by levels: Int = 2) -> String {
        text.components(separatedBy: "\n").map { line in
            guard line.hasPrefix("#") else { return line }
            let level = line.prefix(while: { $0 == "#" }).count
            guard level <= 6, line.dropFirst(level).first == " " else { return line }
            return String(repeating: "#", count: min(6, level + levels)) + line.dropFirst(level)
        }.joined(separator: "\n")
    }

    /// Writes the Markdown file and copies `files` into `folder` (a name taken gets “ 2”…).
    /// Returns what it wrote.
    @discardableResult
    static func write(to folder: URL, name: String, markdown: String, files: [URL]) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func free(_ fileName: String) -> URL {
            let base = (fileName as NSString).deletingPathExtension, ext = (fileName as NSString).pathExtension
            var candidate = folder.appendingPathComponent(fileName)
            var n = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = folder.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : "." + ext))
                n += 1
            }
            return candidate
        }
        let document = free(fileName(project: name))
        try Data(markdown.utf8).write(to: document, options: .atomic)
        var written = [document]
        for file in files {
            let target = free(file.lastPathComponent)
            try fm.copyItem(at: file, to: target)
            written.append(target)
        }
        return written
    }
}
