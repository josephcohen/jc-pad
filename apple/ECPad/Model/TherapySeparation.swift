import Foundation

/// Therapy sessions out of the journal (Eddie, 2026-10-25: "separate out my therapy and my
/// journal so that they aren't redundant"). Sessions were written into the journal's day notes
/// (and the older collection notes) as `## title` / `### title` sections opening with an
/// "Open in Granola" link; each becomes its own meeting note under `Granola/Therapy`, like the
/// ones the Granola folder sync writes, and leaves the journal. Pure text rules here;
/// `AppModel.separateTherapyFromJournal` applies them.
enum TherapySeparation {
    struct Session: Equatable {
        /// The Granola document id from the link.
        var id: String
        var title: String
        var url: String
        /// `yyyy-MM-dd`.
        var day: String
        /// The section's text without its heading line and link line (what the meeting note keeps).
        var body: String
        /// The whole section in its source, heading through the last line before the next one.
        var range: NSRange
        /// From a collection note (`## date` / `### title`): the imported text alone.
        var fromCollection = false
    }

    private static let link = try! NSRegularExpression(pattern: #"\[Open in Granola\]\(<?([^)>\s]+)>?\)"#)

    /// A journal day note's sessions: its sections under any heading below the title (`##` to
    /// `######`; the by-date split kept the collection's `###`) that open with an "Open in Granola"
    /// link, dated `day`. A section runs to the next heading of its own level or shallower.
    static func sessions(inDayNote text: String, day: String) -> [Session] {
        var out: [Session] = []
        for level in 2...6 {
            for section in sections(in: text, titleLevel: level) {
                guard let found = session(section, day: day, text: text),
                      !out.contains(where: { NSIntersectionRange($0.range, found.range).length > 0 }) else { continue }
                out.append(found)
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// A collection note's sessions (`## date`, then `### title` sections): each dated by the
    /// date heading above it.
    static func sessions(inCollection text: String) -> [Session] {
        var day: String?
        var out: [Session] = []
        for heading in NoteOutline.headings(in: text) {
            if heading.level == 2 { day = NoteOutline.dateKey(heading.title); continue }
            guard heading.level == 3, let day else { continue }
            guard let section = sections(in: text, titleLevel: 3).first(where: { $0.heading.location == heading.location }),
                  var found = session(section, day: day, text: text) else { continue }
            found.fromCollection = true
            out.append(found)
        }
        return out
    }

    private struct Section { let heading: NoteHeading; let range: NSRange }

    /// Each heading at `titleLevel` with the text through the line before the next heading of
    /// that level or shallower.
    private static func sections(in text: String, titleLevel: Int) -> [Section] {
        let ns = text as NSString
        let headings = NoteOutline.headings(in: text)
        var out: [Section] = []
        for (index, heading) in headings.enumerated() where heading.level == titleLevel {
            let start = lineStart(ns, before: heading.location)
            let end = headings[(index + 1)...].first { $0.level <= titleLevel }.map { lineStart(ns, before: $0.location) } ?? ns.length
            out.append(Section(heading: heading, range: NSRange(location: start, length: end - start)))
        }
        return out
    }

    private static func lineStart(_ ns: NSString, before location: Int) -> Int {
        var i = min(location, ns.length)
        while i > 0, ns.character(at: i - 1) != 10 { i -= 1 }
        return i
    }

    /// The section as a session when its first lines hold the Granola link.
    private static func session(_ section: Section, day: String, text: String) -> Session? {
        let ns = text as NSString
        let whole = ns.substring(with: section.range)
        var lines = whole.components(separatedBy: "\n")
        guard !lines.isEmpty else { return nil }
        lines.removeFirst() // the heading
        // The link within the first three non-blank lines, before any further heading.
        var linkIndex: Int?
        var seen = 0
        for (i, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if line.range(of: #"^\s{0,3}#{1,6}\s"#, options: .regularExpression) != nil { break }
            seen += 1
            if link.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil { linkIndex = i; break }
            if seen >= 3 { break }
        }
        guard let linkIndex else { return nil }
        let linkLine = lines[linkIndex] as NSString
        guard let match = link.firstMatch(in: lines[linkIndex], range: NSRange(location: 0, length: linkLine.length)) else { return nil }
        let url = linkLine.substring(with: match.range(at: 1))
        guard let id = GranolaMeetingLink.documentID(in: url) else { return nil }
        lines.remove(at: linkIndex)
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Session(id: id, title: section.heading.title.trimmingCharacters(in: .whitespaces), url: url, day: day, body: body, range: section.range)
    }

    /// `text` without the sessions' sections; runs of blank lines left behind collapse to one.
    /// `canonical` (meeting id → the session's body as the collection note holds it) bounds a
    /// section precisely: writing after the imported text, under the same heading, stays.
    static func removing(_ sessions: [Session], from text: String, canonical: [String: String] = [:]) -> String {
        let ns = text as NSString
        let result = NSMutableString(string: text)
        for session in sessions.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: removal(for: session, canonical: canonical[session.id], in: ns), with: "")
        }
        var out = (result as String).replacingOccurrences(of: #"\n[ \t]*\n(?:[ \t]*\n)+"#, with: "\n\n", options: .regularExpression)
        while out.hasSuffix("\n\n") { out.removeLast() }
        return out.isEmpty || out.hasSuffix("\n") ? out : out + "\n"
    }

    /// What leaves the note for `session`: its whole section, or, when the collection's text for
    /// it is found at the top of the section, only up to the end of that text.
    static func removal(for session: Session, canonical: String?, in ns: NSString) -> NSRange {
        guard let canonical = canonical?.trimmingCharacters(in: .whitespacesAndNewlines), !canonical.isEmpty else { return session.range }
        let found = ns.range(of: canonical, options: .literal, range: session.range)
        guard found.location != NSNotFound else { return session.range }
        // Between the link and the body only blank lines may stand.
        let head = ns.substring(with: NSRange(location: session.range.location, length: found.location - session.range.location))
        let headLines = head.components(separatedBy: "\n").dropFirst().filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard headLines.count == 1, link.firstMatch(in: headLines[0], range: NSRange(location: 0, length: (headLines[0] as NSString).length)) != nil else {
            return session.range
        }
        var end = NSMaxRange(found)
        while end < NSMaxRange(session.range), ns.character(at: end) == 10 || ns.character(at: end) == 32 { end += 1 }
        return NSRange(location: session.range.location, length: end - session.range.location)
    }

    /// Nothing but a title (or whitespace) is left: the note was only its sessions.
    static func isEmptyEntry(_ text: String) -> Bool {
        text.components(separatedBy: "\n").allSatisfy { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed.range(of: #"^#{1,6}\s+\S"#, options: .regularExpression) != nil && NoteOutline.dateKey(trimmed) != nil
        }
    }

    /// The meeting note for a session, in the shape the Granola folder sync writes
    /// (`GranolaSync.markdown`): title, the day, the link, then the body.
    static func meetingNote(_ session: Session) -> String {
        "# \(session.title)\n\n\(WrittenDate.display(session.day))\n[Open in Granola](\(session.url))\n\n\(session.body)\n"
    }

    /// Where therapy meeting notes live: the Granola folder sync's "Therapy" folder.
    static let folder = "\(GranolaSync.rootFolder)/\(GranolaSync.folderName("Therapy"))"

    /// `Granola/Therapy/<yyyy-MM-dd>-<title-slug>.md`, as the folder sync names its notes.
    static func path(for session: Session) -> String {
        folder + "/" + MarkdownText.slugify("\(session.day) \(session.title)") + ".md"
    }
}
