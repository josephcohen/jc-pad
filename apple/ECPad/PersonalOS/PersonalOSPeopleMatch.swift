import Foundation

/// Matches the people Insights found in notes to real Personal OS people (the directory the
/// activities run already reads: ids, names and any aliases), so the page can show their
/// Personal OS name and link to their profile. Pure; nothing is sent.
enum PersonalOSPeopleMatch {
    /// The one Personal OS person `trend` names: a full name or alias equal to one of the trend's
    /// names (case, accents and spacing ignored), else, for a one-word name, the only person whose
    /// first name or a one-word alias is that word. Nil when nobody or more than one person fits.
    static func person(for trend: PersonTrend, in directory: [PersonalOSDirectory.Person]) -> PersonalOSDirectory.Person? {
        let wanted = Set(([trend.name] + trend.aliases).map(normalized).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return nil }
        let exact = directory.filter { !Set($0.names.map(normalized)).isDisjoint(with: wanted) }
        if !exact.isEmpty { return unique(exact) }
        let single = wanted.filter { !$0.contains(" ") }
        guard !single.isEmpty else { return nil }
        return unique(directory.filter { person in
            let first = normalized(person.name).split(separator: " ").first.map(String.init)
            let words = Set((person.aliases ?? []).map(normalized).filter { !$0.contains(" ") } + [first].compactMap { $0 })
            return !words.isDisjoint(with: single)
        })
    }

    /// The person's profile in the Personal OS web app (`/friends?person=<id>`, the link its Call
    /// Sheet uses); nil for an origin that is not a plain HTTPS origin.
    static func profileURL(origin: String, id: String) -> URL? {
        guard !id.isEmpty, let base = try? DatingIntakeClient.validatedOrigin(origin),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/friends"
        components.queryItems = [URLQueryItem(name: "person", value: id)]
        return components.url
    }

    private static func unique(_ people: [PersonalOSDirectory.Person]) -> PersonalOSDirectory.Person? {
        Set(people.map(\.id)).count == 1 ? people.first : nil
    }

    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
