import Foundation

/// A link in a note: to a note elsewhere in the library, a synced Granola meeting, or a web page.
/// Before 2026-10-16 a project was a top-level folder whose links (and its container note's
/// `## Material` list, `ProjectLinks.notePath`) were its material; the migration reads them
/// (`ProjectMigration`). Projects now list their items in `project.md` (`ProjectFile`).
struct ProjectLink: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case note, meeting, web }
    var kind: Kind
    var title: String
    /// A library path (note, meeting) or an absolute URL (web).
    var destination: String
    /// The note holding the link, and its line there.
    var sourcePath: String
    var line: Int
    /// Unique even with several links on one line (one per destination there).
    var id: String { sourcePath + "#" + String(line) + "#" + destination }
}

enum ProjectLinks {
    static let materialHeading = "## Material"

    /// The container note EC Pad used to keep in a project folder: `<folder>/<Project name>.md`.
    static func notePath(folder: String, name: String) -> String {
        folder + "/" + MarkdownText.slugify(name) + ".md"
    }

    /// `[title](destination)`: escaped brackets allowed in the title (`line` writes them), `<…>` destinations may hold `)`.
    private static let link = try! NSRegularExpression(pattern: #"\[((?:\\.|[^\]\\\n])*)\]\((<[^>\n]+>|[^)\n]+)\)"#)

    /// Every link in `notes` (each `(path, text)`) that leads outside `folder`: library notes
    /// (`.md`, relative to the note, `<…>` allowed) as note or meeting (under Granola's folder),
    /// `http(s)` as web; in order, once per destination. Links to notes inside the folder are
    /// not material (they are the project's own notes).
    static func links(in notes: [(path: String, text: String)], folder: String, library: Set<String>) -> [ProjectLink] {
        var out: [ProjectLink] = []
        var seen = Set<String>()
        for note in notes {
            let lines = note.text.components(separatedBy: "\n")
            for (index, lineText) in lines.enumerated() {
                let ns = lineText as NSString
                for match in link.matches(in: lineText, range: NSRange(location: 0, length: ns.length)) {
                    let title = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "\\[", with: "[")
                        .replacingOccurrences(of: "\\]", with: "]").trimmingCharacters(in: .whitespaces)
                    var dest = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    if dest.hasPrefix("<"), dest.hasSuffix(">") { dest = String(dest.dropFirst().dropLast()) }
                    if dest.lowercased().hasPrefix("http://") || dest.lowercased().hasPrefix("https://") {
                        guard seen.insert(dest).inserted else { continue }
                        out.append(ProjectLink(kind: .web, title: title.isEmpty ? webTitle(dest) : title, destination: dest, sourcePath: note.path, line: index))
                        continue
                    }
                    guard dest.lowercased().hasSuffix(".md"), !dest.contains("://"),
                          let path = DraftEngine.resolve(dest.removingPercentEncoding ?? dest, from: note.path),
                          library.contains(path), !path.hasPrefix(folder + "/"), seen.insert(path).inserted else { continue }
                    let kind: ProjectLink.Kind = path.hasPrefix(GranolaSync.rootFolder + "/") ? .meeting : .note
                    out.append(ProjectLink(kind: kind, title: title, destination: path, sourcePath: note.path, line: index))
                }
            }
        }
        return out
    }

    /// "example.com/page" for a bare URL.
    static func webTitle(_ url: String) -> String {
        guard let parsed = URL(string: url), let host = parsed.host else { return url }
        let path = parsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? host : host + "/" + path
    }

    /// `- [title](destination)`, brackets in the title escaped.
    static func line(title: String, destination: String) -> String {
        let label = title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "- [\(label)](\(destination))"
    }

    /// An absolute http(s) link with a host, trimmed; nil otherwise.
    static func webURL(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return trimmed
    }
}
