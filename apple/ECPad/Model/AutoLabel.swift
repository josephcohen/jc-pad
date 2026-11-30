import CryptoKit
import Foundation

/// Label New Recordings Automatically (2026-11-25, Eddie: “label new recordings automatically when i
/// stop”). After Stop the memo is written as before; then a job runs Label Speakers' passes over the
/// kept recording (told 2 voices, then the same-person join and the sliver fold) and, only when his
/// own remembered voice is recognized, labels the memo without asking. Everything here is pure:
/// the job, its small file on this device, and the decision.

/// One memo waiting to be labelled. The file holds no words: the note's path, a fingerprint of the
/// memo as written (`AutoLabel.identity`), the recording's file name, the format it was written in,
/// when it was queued and how many runs failed.
struct AutoLabelJob: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    /// The note the memo is in, relative to the library.
    var path: String
    /// SHA-256 of the memo's body and fold as written: the memo is labelled only while it is exactly so.
    var memo: String
    /// The kept recording's file name in this device's recordings folder.
    var recording: String
    /// The format the memo was written in (`VoiceFormat` raw value).
    var format: String
    var queued: Date
    /// Runs that failed or never finished (counted when a run starts and taken back when it is
    /// interrupted cleanly, so a run that ended the app still counts); dropped at `AutoLabel.maxAttempts`.
    var attempts: Int = 0
}

/// Where this device keeps one library's waiting jobs: `Application Support/EC Pad/Label Speakers/
/// <library key>.json`, beside the remembered voices, excluded from backups; deleted when empty.
/// A job interrupted by the app leaving the screen, a quit or a crash is found here at the next launch.
struct AutoLabelStore {
    let url: URL

    static func directory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EC Pad/Label Speakers", isDirectory: true)
    }

    static func url(for library: URL, in directory: URL = directory()) -> URL {
        directory.appendingPathComponent(LibraryLocation.storageKey(for: library) + ".json")
    }

    private struct File: Codable {
        var format = 1
        var jobs: [AutoLabelJob]
    }

    /// The jobs in queue order; none when there is no file or it cannot be read.
    func load() -> [AutoLabelJob] {
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.jobs
    }

    func save(_ jobs: [AutoLabelJob]) throws {
        guard !jobs.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        try? directory.setResourceValues(excluded)
        try JSONEncoder().encode(File(jobs: jobs)).write(to: url, options: [.atomic])
        var file = url
        try? file.setResourceValues(excluded)
    }
}

enum AutoLabel {
    /// A job whose runs fail this many times is dropped (the manual Label Speakers stays available).
    static let maxAttempts = 3
    /// The automatic run is told this many voices (owner's decision, 2026-11-25: on the public
    /// measurement every one- and two-person recording came out right once slivers were folded,
    /// while Not Sure left a stray third voice in 6 of 18 two-person recordings).
    static let speakers = 2

    /// The memo's fingerprint: SHA-256 of its body and fold, as hex.
    static func identity(body: String, fold: String) -> String {
        let digest = SHA256.hash(data: Data((body + "\u{1F}" + fold).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The memo in `text` whose body and fold are still exactly as written (nil: edited or gone).
    static func memo(matching identity: String, in text: String) -> VoiceNoteEngine.Memo? {
        let source = text as NSString
        return VoiceNoteEngine.memos(in: text).last {
            Self.identity(body: source.substring(with: $0.body), fold: source.substring(with: $0.fold)) == identity
        }
    }

    /// What an automatic run does with the voices it found (after the join and the sliver fold).
    enum Decision: Equatable {
        /// One voice (or none): nothing changes, nothing is shown.
        case oneVoice
        /// His voice is recognized: these labels (voice id → label), and who was recognized (voice
        /// id → remembered person), to reinforce.
        case label([String: String], recognized: [String: UUID])
        /// Two or more voices, his not clearly among them: never guessed; he is asked.
        case ask
    }

    /// `other`: the one unnamed voice's label (“Therapist” in a therapy project, else “Them”).
    /// Recognition is `VoiceprintMath.assign` against the remembered set of this model version, only
    /// with Remember Voices on; the recognized people keep their names, nobody else is named.
    static func decide(_ result: SpeakerLabelEngine.Result, remembered: RememberedVoices?, version: String,
                       rememberVoices: Bool, other: String) -> Decision {
        let voices = SpeakerSummaries.summaries(result.turns)
        guard voices.count > 1 else { return .oneVoice }
        guard rememberVoices, let remembered, remembered.version == version, let me = remembered.me else { return .ask }
        let embeddings = result.voices.filter { id, _ in voices.contains { $0.id == id } }
        let recognized = VoiceprintMath.assign(embeddings, to: remembered.voices)
        guard recognized.values.contains(me.id) else { return .ask }
        var named: [String: String] = [:]
        for (voice, person) in recognized {
            if person == me.id {
                named[voice] = "Me"
            } else if let name = remembered.voices.first(where: { $0.id == person })?.name {
                named[voice] = TranscriptFold.speakerLabel(name)
            }
        }
        var order: [String] = []
        for turn in result.turns where !order.contains(turn.speaker) { order.append(turn.speaker) }
        return .label(SpeakerSummaries.labels(order: order, named: named, other: other), recognized: recognized)
    }
}

extension RememberedVoices {
    /// The set after an automatic run: each recognized person's voice averaged in (nobody created,
    /// nobody corrected: an automatic run only ever keeps what it recognized).
    func reinforced(_ recognized: [String: UUID], embeddings: [String: [Float]], now: Date) -> RememberedVoices {
        var set = self
        for (voice, person) in recognized {
            guard let vector = embeddings[voice], !vector.isEmpty, let index = set.voices.firstIndex(where: { $0.id == person }) else { continue }
            set.voices[index] = set.voices[index].learning(vector, restart: false, now: now)
        }
        return set
    }
}
