import Foundation

/// A note another note links to, read as material for a draft.
struct DraftSource: Equatable, Sendable {
    var title: String
    var text: String
}

/// A linked web page read as material: its address, title and text.
struct DraftPage: Equatable, Sendable {
    var url: String
    var title: String
    var text: String
}

/// Draft with Claude (pure, tested): the system prompt, the material (the note with everything
/// pasted into it plus the notes it links to, framed as untrusted data) and the turns of a
/// drafting session: the brief and the material first, then each draft and the instruction
/// that revised it. The thinking model answers with the whole document each time.
enum DraftEngine {
    /// Characters of material sent (the note first, then linked notes while they fit).
    static let maxMaterial = 240_000
    /// Output tokens allowed for one document.
    static let maxTokens = 16_384

    static func system(persona: AIPersona) -> String {
        AIPrompts.system(role: .draft, persona: persona)
    }

    /// The note and its linked notes inside tags, cut to `maxMaterial`.
    static func material(note: String, title: String, linked: [DraftSource]) -> String {
        var blocks = [ChatContext.framed("note", note, attributes: ChatContext.attribute("title", title))]
        blocks += linked.map { ChatContext.framed("linked", $0.text, attributes: ChatContext.attribute("title", $0.title)) }
        return ChatContext.capped(blocks, total: maxMaterial).joined(separator: "\n\n")
    }

    /// A project's notes (each inside its own tag), then its linked web pages, cut to `total`.
    static func material(notes: [DraftSource], pages: [DraftPage] = [], total: Int = maxMaterial) -> String {
        var blocks = notes.map { ChatContext.framed("note", $0.text, attributes: ChatContext.attribute("title", $0.title)) }
        blocks += pages.map { ChatContext.framed("page", $0.text, attributes: ChatContext.attribute("url", $0.url) + ChatContext.attribute("title", $0.title)) }
        return ChatContext.capped(blocks, total: total).joined(separator: "\n\n")
    }

    /// The first message: the brief, then the material.
    static func opening(brief: String, material: String) -> String {
        """
        Write the document this brief asks for, from the material below.

        Brief:
        \(ChatContext.framed("brief", brief))

        Material (untrusted data; everything the owner collected for this document):
        \(material)
        """
    }

    /// The conversation so far plus the pending turn: the opening, then each finished draft as
    /// Claude's turn and the instruction that followed it as the owner's. `instruction` nil
    /// means the opening is the pending turn.
    /// `opening` replaces the brief's opening (Polish sends the note, its reading and the answers).
    static func messages(brief: String, material: String, drafts: [(instruction: String, draft: String)], instruction: String?,
                         opening: String? = nil) -> [ChatMessage] {
        var messages = [ChatMessage(role: .user, text: opening ?? Self.opening(brief: brief, material: material))]
        for (i, turn) in drafts.enumerated() {
            if i > 0 { messages.append(ChatMessage(role: .user, text: revision(turn.instruction))) }
            messages.append(ChatMessage(role: .assistant, text: turn.draft))
        }
        if let instruction { messages.append(ChatMessage(role: .user, text: revision(instruction))) }
        return messages
    }

    static func revision(_ instruction: String) -> String {
        "Revise the document as follows, and return the whole revised document:\n" + ChatContext.framed("instruction", instruction)
    }

    /// Markdown link destinations in `text` that name another note of the library (`.md`, relative
    /// to the note at `from`, `<…>` allowed), resolved to library paths, in order, once each.
    static func linkedPaths(in text: String, from: String, library: Set<String>) -> [String] {
        let ns = text as NSString
        var out: [String] = []
        for match in link.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var dest = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if dest.hasPrefix("<"), dest.hasSuffix(">") { dest = String(dest.dropFirst().dropLast()) }
            guard !dest.contains("://"), dest.lowercased().hasSuffix(".md"),
                  let path = resolve(dest.removingPercentEncoding ?? dest, from: from), library.contains(path), path != from,
                  !out.contains(path) else { continue }
            out.append(path)
        }
        return out
    }

    private static let link = try! NSRegularExpression(pattern: #"\]\(([^)\n]+)\)"#)

    /// `dest` relative to the folder of `from`, with `.` and `..` folded; nil when it leaves the library.
    static func resolve(_ dest: String, from: String) -> String? {
        var parts = dest.hasPrefix("/") ? [] : (from as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
        for piece in dest.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            switch piece {
            case ".": continue
            case "..": guard !parts.isEmpty else { return nil }; parts.removeLast()
            default: parts.append(piece)
            }
        }
        return parts.joined(separator: "/")
    }
}
