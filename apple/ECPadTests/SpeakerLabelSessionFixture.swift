import Foundation
#if os(iOS)
@testable import EC_Pad
#endif

extension SpeakerLabelFixture {
    /// A sheet's session over the synthetic memo, its recording found (48 minutes, Nov 23 at 5:58 PM),
    /// or a list of three to pick from (`certain` false).
    @MainActor
    static func session(certain: Bool = true, therapy: Bool = true, remembered: RememberedVoices? = nil, rememberVoice: Bool = true) -> SpeakerLabelSession {
        let note = memoNote()
        let memo = VoiceNoteEngine.memo(in: note)!
        let source = note as NSString
        let start = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 17, minute: 58))!
        func kept(_ start: Date, minutes: Double) -> KeptRecording {
            KeptRecording(url: URL(fileURLWithPath: "/tmp/" + VoiceMemoStore.fileName(for: start)), start: start,
                          end: start.addingTimeInterval(minutes * 60), duration: minutes * 60)
        }
        let session = kept(start, minutes: 48.2)
        let match: RecordingMatch = certain ? .certain(session)
            : .choose([kept(start.addingTimeInterval(20 * 3600), minutes: 3.4), session, kept(start.addingTimeInterval(-2 * 86_400), minutes: 12)])
        return SpeakerLabelSession(path: "session.md", body: source.substring(with: memo.body), fold: source.substring(with: memo.fold), memo: memo,
                                   other: therapy ? "Therapist" : "Them", match: match, rewrite: .format(therapy ? .therapy : .summary),
                                   remembered: remembered, voiceModelVersion: FakeDiarizer.version, rememberVoice: rememberVoice)
    }

    /// Remembered voices as stored: his (`me`, unless nil) and named people, updated at 1970.
    static func remembered(me: [Float]?, count: Int = 1, people: [(String, [Float])] = [],
                           version: String = FakeDiarizer.version) -> RememberedVoices {
        let epoch = Date(timeIntervalSince1970: 0)
        let mine = me.map { [RememberedVoice(id: UUID(), name: "", isMe: true, vector: VoiceprintMath.normalized($0), count: count, updated: epoch)] } ?? []
        return RememberedVoices(version: version, voices: mine + people.map {
            RememberedVoice(id: UUID(), name: $0.0, isMe: false, vector: VoiceprintMath.normalized($0.1), count: 1, updated: epoch)
        })
    }
}
