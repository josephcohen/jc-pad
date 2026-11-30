import Foundation

/// Claude Code's drop box in a project (2026-11-12): every Markdown file directly inside
/// `<project>/Claude Code/` is one of the project's items, written there by Claude Code from any
/// folder (the project's `CLAUDE.md` says how). The scan lists them (`Project.claudeNotes`), so
/// nothing is written into `project.md`; they are Claude's, not the writer's notes (pure, tested).
enum ClaudeCodeNotes {
    /// The folder inside a project.
    static let folderName = "Claude Code"
    /// The cards' second line, and what the synthesis calls them.
    static let source = "Claude Code"
    static let synthesisType = "Claude Code note"

    /// A note of the drop box by its file name: a visible `.md` file.
    static func isNote(_ name: String) -> Bool {
        !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == "md"
    }

    /// A drop-box note by its library path: `Projects/<project>/Claude Code/<name>.md`. Such a
    /// note opens in the note editor (2026-11-12) but is never a note of the library.
    static func isNotePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == ProjectFile.folder && !parts[1].isEmpty
            && parts[2] == folderName && isNote(String(parts[3]))
    }

    /// The note behind iCloud's placeholder `.<name>.md.icloud`; nil for any other name.
    static func placeholderNote(_ name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return nil }
        let real = String(name.dropFirst().dropLast(".icloud".count))
        return isNote(real) ? real : nil
    }

    struct Card: Equatable {
        var title: String
        var excerpt: String
    }

    /// The card: the first `# ` heading (the file's name without `.md` when there is none) and the
    /// first non-empty line under it that is not a heading, as one plain line.
    static func card(_ text: String, fileName: String) -> Card {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let heading = lines.firstIndex { $0.hasPrefix("# ") }
        let title = heading.map { MarkdownText.plain(String(lines[$0].dropFirst(2))) } ?? ""
        let body = lines.indices.filter { $0 != heading }.map { lines[$0].trimmingCharacters(in: .whitespaces) }
        let first = body.first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
        let name = (fileName as NSString).deletingPathExtension
        return Card(title: title.isEmpty ? name : title,
                    excerpt: String(NoteRowText.flat(MarkdownText.plain(first)).prefix(200)))
    }
}
