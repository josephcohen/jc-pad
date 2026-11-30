import Foundation

/// One voice remembered on this device so Label Speakers can pick it next time: the owner's own
/// (2026-11-25, Eddie: “can u have it remember my voice”) or a person he named (2026-11-25, “i should
/// be able to name people's voices. it should remember them”). A voice he leaves unnamed is never
/// kept. Numbers only (no audio, no words): a running average of the voice's embeddings from the
/// recordings he labelled with Remember Voices on. It lives in this device's Application Support,
/// never in the library, iCloud or a log, and is never sent.
struct RememberedVoice: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// The name he gave (`VoiceName`); empty for his own voice.
    var name: String
    /// His own voice (at most one per set).
    var isMe: Bool
    /// Unit length (L2-normalized).
    var vector: [Float]
    /// How many recordings went into it (the average weighs at most `VoiceprintMath.cap` of them).
    var count: Int
    var updated: Date

    /// “You”, or the name (Settings and the sheet's menu).
    var title: String { isMe ? "You" : name }

    /// This voice after another recording of it: a running average (the past weighed as at most
    /// `VoiceprintMath.cap` recordings), renormalized; with `restart` (a correction: the voice he
    /// gave this person was not the one recognized as them), or vectors of different sizes, it
    /// starts again from `voice` alone, so a wrong print is replaced, never reinforced.
    func learning(_ voice: [Float], restart: Bool, now: Date) -> RememberedVoice {
        let unit = VoiceprintMath.normalized(voice)
        var next = self
        next.updated = now
        guard !restart, vector.count == unit.count else {
            next.vector = unit
            next.count = 1
            return next
        }
        let weight = Float(min(count, VoiceprintMath.cap))
        next.vector = VoiceprintMath.normalized(zip(vector, unit).map { ($0 * weight + $1) / (weight + 1) })
        next.count = count + 1
        return next
    }
}

/// The voices one library remembers on this device, made with one embedding model: at most
/// `limit` (his own and up to 19 people). Past that, the person whose voice was least recently
/// updated is dropped (never his own), so a voice he keeps labelling is never the one forgotten.
struct RememberedVoices: Codable, Equatable, Sendable {
    /// The file's layout (build 180 wrote a single voiceprint without one; `VoiceprintStore.load`
    /// reads that as his entry).
    static let currentFormat = 2
    static let limit = 20

    var format = currentFormat
    /// The embedding model (`SpeakerDiarizing.voiceModelVersion`): another model's numbers mean
    /// something else, so a set of another version is never compared and is replaced on the next save.
    var version: String
    var voices: [RememberedVoice]

    var me: RememberedVoice? { voices.first(where: \.isMe) }
    /// Everyone but him, by name.
    var people: [RememberedVoice] {
        voices.filter { !$0.isMe }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    /// Settings' order: “You”, then names alphabetically.
    var listed: [RememberedVoice] { (me.map { [$0] } ?? []) + people }

    /// Drops the least recently updated people until at most `limit` voices remain.
    mutating func trim(to limit: Int = limit) {
        while voices.count > limit {
            guard let oldest = voices.indices.filter({ !voices[$0].isMe }).min(by: { voices[$0].updated < voices[$1].updated }) else { return }
            voices.remove(at: oldest)
        }
    }
}

/// Comparing voices with the remembered ones (pure).
enum VoiceprintMath {
    /// The past weighs at most this many recordings in the running average, so a newer recording
    /// always counts for at least 1/(cap+1), and one bad pick fades instead of staying forever.
    static let cap = 8

    /// Cosine similarity a voice must reach to be recognized as someone, and how far it must be
    /// ahead of the next candidate. Set from public AMI audio (2026-11-25, `VoiceprintRealRunTests`,
    /// 48 two-speaker recordings of IS1009a–d, headset and far-field table microphone, four women):
    /// one speaker against herself in another meeting scored 0.726 at the lowest (headset against
    /// far-field), different speakers 0.576 at the highest; the threshold sits in that gap. Her own
    /// voice was at least 0.161 ahead of the other voice in the same recording; the margin stays
    /// under that and refuses two candidates about as alike. Table in `tasks/todo.md`.
    static let threshold = 0.65
    static let margin = 0.10

    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + Double($1) * Double($1) }.squareRoot()
        guard length > 0, length.isFinite else { return vector.map { _ in 0 } }
        return vector.map { Float(Double($0) / length) }
    }

    /// Cosine similarity, −1…1; 0 for vectors of different sizes or no length.
    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, left = 0.0, right = 0.0
        for index in a.indices {
            dot += Double(a[index]) * Double(b[index])
            left += Double(a[index]) * Double(a[index])
            right += Double(b[index]) * Double(b[index])
        }
        guard left > 0, right > 0 else { return 0 }
        return dot / (left.squareRoot() * right.squareRoot())
    }

    /// The found voices recognized as remembered people, one to one (voice id → person id). A pair
    /// counts only when its similarity is at least `threshold`, at least `margin` above that voice's
    /// next-best person and at least `margin` above that person's next-best voice; pairs are taken
    /// from the most alike down, each voice and each person once. Anyone not clearly matched is
    /// left out: then he is asked. The caller compares only voices of the set's own model version.
    static func assign(_ voices: [String: [Float]], to people: [RememberedVoice],
                       threshold: Double = threshold, margin: Double = margin) -> [String: UUID] {
        guard !voices.isEmpty, !people.isEmpty else { return [:] }
        let ids = voices.keys.sorted()
        var score: [String: [UUID: Double]] = [:]
        for id in ids {
            for person in people { score[id, default: [:]][person.id] = cosine(voices[id]!, person.vector) }
        }
        func nextBest(_ values: [Double], without value: Double) -> Double {
            var rest = values
            if let index = rest.firstIndex(of: value) { rest.remove(at: index) }
            return rest.max() ?? -.infinity
        }
        var pairs: [(voice: String, person: UUID, score: Double)] = []
        for id in ids {
            for person in people {
                let value = score[id]![person.id]!
                guard value >= threshold,
                      value - nextBest(people.map { score[id]![$0.id]! }, without: value) >= margin,
                      value - nextBest(ids.map { score[$0]![person.id]! }, without: value) >= margin else { continue }
                pairs.append((id, person.id, value))
            }
        }
        var result: [String: UUID] = [:]
        var taken = Set<UUID>()
        for pair in pairs.sorted(by: { ($0.score, $1.voice) > ($1.score, $0.voice) })
        where result[pair.voice] == nil && !taken.contains(pair.person) {
            result[pair.voice] = pair.person
            taken.insert(pair.person)
        }
        return result
    }
}

/// A name for a remembered voice (pure). Cleaned as a transcript speaker is
/// (`TranscriptFold.speakerLabel`), 1–40 characters, compared without regard to case. Not
/// allowed: “Me” (his own label), the labels an unnamed voice gets (“Them”, “Therapist”,
/// “Speaker <number>”), or a name another voice already has.
enum VoiceName {
    static let maxLength = 40

    /// The label written for `raw`; nil when it has no letter or digit.
    static func cleaned(_ raw: String) -> String? {
        guard raw.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return nil }
        return TranscriptFold.speakerLabel(raw)
    }

    static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    /// The label an unnamed voice may be written as, which no name may take.
    static func reserved(_ name: String) -> String? {
        if same(name, "Me") { return "Me" }
        for label in ["Them", "Therapist"] where same(name, label) { return label }
        let words = name.split(separator: " ")
        if words.count == 2, same(String(words[0]), "Speaker"), let number = Int(words[1]) { return "Speaker \(number)" }
        return nil
    }

    /// Nil when `raw` is a good name, else what to show beside the field: how to fix it, no blame.
    /// `taken`: the names other voices already have.
    static func problem(_ raw: String, taken: [String]) -> String? {
        guard let name = cleaned(raw) else { return "Enter a name." }
        if TranscriptFold.normalized(raw).count > maxLength { return "Use a name of \(maxLength) characters or fewer." }
        switch reserved(name) {
        case "Me"?: return "Choose a different name: “Me” is your own label."
        case let label?: return "Choose a different name: “\(label)” is the label for a voice without a name."
        case nil: break
        }
        if taken.contains(where: { same($0, name) }) { return "That name is already used for another voice." }
        return nil
    }
}

/// Where this device keeps one library's remembered voices: `Application Support/EC Pad/Voiceprint/
/// <library key>.json` (inside the app's container on the Mac), excluded from backups. Its contents
/// are never logged.
struct VoiceprintStore {
    let url: URL

    static func directory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Voiceprint", isDirectory: true)
    }

    static func url(for library: URL, in directory: URL = directory()) -> URL {
        directory.appendingPathComponent(LibraryLocation.storageKey(for: library) + ".json")
    }

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Build 180's file: his voiceprint alone.
    private struct SingleVoiceprint: Decodable {
        var version: String
        var vector: [Float]
        var count: Int
        var updated: Date
    }

    /// The remembered voices; nil when there are none or the file cannot be read. A build-180 file
    /// (his voiceprint alone) reads as a set holding only his entry.
    func load() -> RememberedVoices? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        if let set = try? decoder.decode(RememberedVoices.self, from: data) { return set }
        guard let single = try? decoder.decode(SingleVoiceprint.self, from: data) else { return nil }
        return RememberedVoices(version: single.version, voices: [RememberedVoice(id: UUID(), name: "", isMe: true, vector: single.vector,
                                                                                 count: single.count, updated: single.updated)])
    }

    /// Writes `set` (an empty set deletes the file).
    func save(_ set: RememberedVoices) throws {
        guard !set.voices.isEmpty else { return try forget() }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        try? directory.setResourceValues(excluded)
        try JSONEncoder().encode(set).write(to: url, options: [.atomic])
        var file = url
        try? file.setResourceValues(excluded)
    }

    /// Forgets one voice (the file goes with the last one).
    func forget(_ id: UUID) throws {
        guard var set = load() else { return }
        set.voices.removeAll { $0.id == id }
        try save(set)
    }

    /// Deletes every remembered voice (nothing when there are none).
    func forget() throws {
        guard exists else { return }
        try FileManager.default.removeItem(at: url)
    }
}
