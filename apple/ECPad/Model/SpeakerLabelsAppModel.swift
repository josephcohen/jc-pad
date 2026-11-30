import Foundation
import Observation
import OSLog

/// One Label Speakers sheet: the recording and the number of voices (step 1), the passes while they
/// run (step 2), then who is speaking and how to rewrite the note (step 3). Nothing is written
/// until the last step's Label (`AppModel.applySpeakerLabels`), and only while the memo is as it was when the
/// sheet opened.
@MainActor
@Observable
final class SpeakerLabelSession: Identifiable {
    enum SpeakerCount: String, CaseIterable, Identifiable {
        case two, three, four, notSure
        var id: Self { self }
        var title: String {
            switch self {
            case .two: "2"
            case .three: "3"
            case .four: "4"
            case .notSure: "Not Sure"
            }
        }
        /// The number told to the diarizer; nil lets it decide.
        var value: Int? {
            switch self {
            case .two: 2
            case .three: 3
            case .four: 4
            case .notSure: nil
            }
        }
    }

    /// “Rewrite the note as”: a format, or the note's text left as it is.
    enum Rewrite: Hashable, Identifiable {
        case format(VoiceFormat)
        case leave
        var id: Self { self }
        var title: String {
            switch self {
            case .format(let format): format.title
            case .leave: "Leave the note's text as it is"
            }
        }
        static var all: [Rewrite] { VoiceFormat.allCases.map(Rewrite.format) + [.leave] }
    }

    enum Stage: Equatable {
        case choose
        case working(SpeakerLabelEngine.Step, Double)
        case review
        /// One voice remains after the same-person join: a result, not an error; nothing is
        /// written. `isYou`: it is recognized as his remembered voice.
        case oneVoice(isYou: Bool)
        case applying
        case failed(String)
    }

    /// Who a voice is, chosen in the review step's “This is” menu.
    enum Choice: Hashable {
        case me
        case person(UUID)
        case newPerson
        case unnamed
    }

    let id = UUID()
    let path: String
    /// The memo's body and fold as the sheet found them: Apply writes only over the same.
    let body: String
    let fold: String
    let memo: VoiceNoteEngine.Memo
    /// The label of the one unnamed voice: “Therapist” in a therapy project, else “Them” when it is
    /// the only other voice (`SpeakerSummaries.labels`).
    let other: String
    let match: RecordingMatch
    private(set) var recordings: [KeptRecording]
    var selected: KeptRecording?
    var speakers: SpeakerCount = .two
    var rewrite: Rewrite
    private(set) var stage: Stage = .choose
    /// After the passes: the turns and the voices, most words first.
    private(set) var turns: [SpeakerTurn] = []
    private(set) var voices: [SpeakerSummary] = []
    /// Who each voice is (by voice id; Unnamed when absent), and the name typed for a New Person.
    private(set) var choices: [String: Choice] = [:]
    var newNames: [String: String] = [:]
    /// The New Person fields he has left: their names are checked from then on (HIG: validate on
    /// leaving the field).
    var leftNames: Set<String> = []
    /// The next run keeps every voice the diarizer finds apart (no same-person join): set when he
    /// goes back from a one-voice result, so a recording of two people alike is never stuck.
    private(set) var keepVoicesApart = false
    /// The recording's words are unlike the note's transcript (`SpeakerSummaries.overlap`).
    private(set) var wordsDiffer = false
    /// Each voice's embedding, after the passes (numbers only; never shown or logged).
    @ObservationIgnored private(set) var embeddings: [String: [Float]] = [:]
    /// The voices remembered on this device when the sheet opened, and the model the voices are
    /// embedded with now (a set of another version is never compared).
    @ObservationIgnored let remembered: RememberedVoices?
    @ObservationIgnored let voiceModelVersion: String
    /// Remember Voices on This Device (on by default, remembered per device by `onRememberChange`;
    /// the setting that was Remember My Voice): off, nothing is compared and nothing is stored, and
    /// names he types are still this note's labels. On again, a recognized voice still Unnamed
    /// takes its person.
    var rememberVoice: Bool {
        didSet {
            guard rememberVoice != oldValue else { return }
            onRememberChange(rememberVoice)
            if rememberVoice { applyRecognition() }
        }
    }
    @ObservationIgnored private let onRememberChange: (Bool) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?

    init(path: String, body: String, fold: String, memo: VoiceNoteEngine.Memo, other: String, match: RecordingMatch, rewrite: Rewrite,
         remembered: RememberedVoices? = nil, voiceModelVersion: String = "", rememberVoice: Bool = true, onRememberChange: @escaping (Bool) -> Void = { _ in }) {
        self.path = path
        self.body = body
        self.fold = fold
        self.memo = memo
        self.other = other
        self.match = match
        self.rewrite = rewrite
        self.remembered = remembered
        self.voiceModelVersion = voiceModelVersion
        self.rememberVoice = rememberVoice
        self.onRememberChange = onRememberChange
        recordings = match.candidates
        if case .certain(let recording) = match { selected = recording }
    }

    /// The remembered people (not him) offered in each row's menu, by name.
    var people: [RememberedVoice] { remembered?.people ?? [] }

    /// The voices recognized as remembered people (voice id → person id, `VoiceprintMath.assign`),
    /// only while Remember Voices is on and only against a set of this model version.
    var recognition: [String: UUID] {
        guard rememberVoice, stage == .review || stage == .applying, let remembered, remembered.version == voiceModelVersion else { return [:] }
        return VoiceprintMath.assign(embeddings, to: remembered.voices)
    }

    /// The person a voice is recognized as (nil: none).
    func recognizedPerson(_ voice: String) -> RememberedVoice? {
        recognition[voice].flatMap { id in remembered?.voices.first { $0.id == id } }
    }

    /// The voice recognized as his (nil: none).
    var recognized: String? {
        guard let me = remembered?.me?.id else { return nil }
        return recognition.first { $0.value == me }?.key
    }

    func choice(_ voice: String) -> Choice { choices[voice] ?? .unnamed }

    /// Sets who a voice is. Another row keeps its choice even when it now clashes: the clash is
    /// said under the rows (`labelProblem`) and Label waits, nothing changes behind his back.
    func choose(_ choice: Choice, for voice: String) {
        choices[voice] = choice
        if choice != .newPerson { leftNames.remove(voice) }
    }

    /// The voice he said is him (the first, when he chose Me twice); setting it makes that voice Me
    /// and any other Me voice Unnamed (tests and the one-tap path).
    var me: String? {
        get { voices.map(\.id).first { choice($0) == .me } }
        set {
            for voice in voices.map(\.id) where choice(voice) == .me && voice != newValue { choices[voice] = .unnamed }
            if let newValue { choices[newValue] = .me }
        }
    }

    /// Who is speaking, as it starts: each recognized voice on its person, everything else Unnamed.
    private func applyRecognition() {
        let chosen = Set(choices.values)
        for (voice, person) in recognition where choice(voice) == .unnamed {
            let choice: Choice = remembered?.me?.id == person ? .me : .person(person)
            guard !chosen.contains(choice) else { continue }
            choices[voice] = choice
        }
    }

    /// The names other voices have: every remembered person's, and the names typed in other rows.
    private func takenNames(besides voice: String) -> [String] {
        (remembered?.people.map(\.name) ?? []) + voices.map(\.id).filter { $0 != voice && choice($0) == .newPerson }
            .compactMap { newNames[$0].flatMap(VoiceName.cleaned) }
    }

    /// What is wrong with the name typed for `voice` (nil: fine, or not a New Person).
    func nameProblem(_ voice: String) -> String? {
        guard choice(voice) == .newPerson else { return nil }
        return VoiceName.problem(newNames[voice] ?? "", taken: takenNames(besides: voice))
    }

    /// The message shown beside a New Person field: only once he has left it.
    func shownNameProblem(_ voice: String) -> String? {
        leftNames.contains(voice) ? nameProblem(voice) : nil
    }

    /// Why Label is not available yet, in one line (nil: it is). Exactly one voice is him; no
    /// person or name is given to two voices; every New Person has a good name.
    var labelProblem: String? {
        let ids = voices.map(\.id)
        let mine = ids.filter { choice($0) == .me }.count
        if mine == 0 { return "Choose which voice is you." }
        if mine > 1 { return "Only one voice can be you." }
        var seen: [UUID: Int] = [:]
        for voice in ids { if case .person(let id) = choice(voice) { seen[id, default: 0] += 1 } }
        if let twice = seen.first(where: { $0.value > 1 })?.key {
            return "\(remembered?.voices.first { $0.id == twice }?.name ?? "That person") is chosen for more than one voice."
        }
        for (index, voice) in ids.enumerated() where nameProblem(voice) != nil {
            return (newNames[voice] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                ? "Enter a name for Voice \(index + 1), or choose Unnamed."
                : "Choose a different name for Voice \(index + 1)."
        }
        return nil
    }

    /// The label each voice is written as (`SpeakerSummaries.labels`): Me, the person's name or
    /// the typed name, and for the unnamed voices Therapist, Them or Speaker n.
    func labels() -> [String: String] {
        var named: [String: String] = [:]
        for voice in voices.map(\.id) {
            switch choice(voice) {
            case .me: named[voice] = "Me"
            case .person(let id): if let name = remembered?.voices.first(where: { $0.id == id })?.name { named[voice] = TranscriptFold.speakerLabel(name) }
            case .newPerson: if let name = newNames[voice].flatMap(VoiceName.cleaned) { named[voice] = name }
            case .unnamed: break
            }
        }
        var order: [String] = []
        for turn in turns where !order.contains(turn.speaker) { order.append(turn.speaker) }
        return SpeakerSummaries.labels(order: order, named: named, other: other)
    }

    /// What Label stores (nil: nothing): with Remember Voices on, his voice and each named voice,
    /// never an unnamed one, in this model version's set (a set of another version is replaced).
    /// A voice given the person it was recognized as, or a person recognized nowhere, is averaged
    /// in; a person recognized as one voice but given another starts again from the voice he chose
    /// (a correction replaces, never reinforces); a person recognized but given to nobody is left
    /// as it was. A New Person is added; past `RememberedVoices.limit` the least recently updated
    /// person is dropped.
    func rememberedAfterLabel(now: Date = Date()) -> RememberedVoices? {
        guard rememberVoice else { return nil }
        var set = remembered.flatMap { $0.version == voiceModelVersion ? $0 : nil } ?? RememberedVoices(version: voiceModelVersion, voices: [])
        let recognition = recognition
        var changed = false
        func learn(_ index: Int, _ voice: String, _ vector: [Float]) {
            let recognizedVoice = recognition.first { $0.value == set.voices[index].id }?.key
            set.voices[index] = set.voices[index].learning(vector, restart: recognizedVoice != nil && recognizedVoice != voice, now: now)
        }
        for voice in voices.map(\.id) {
            guard let vector = embeddings[voice], !vector.isEmpty else { continue }
            let unit = VoiceprintMath.normalized(vector)
            switch choice(voice) {
            case .me:
                if let index = set.voices.firstIndex(where: \.isMe) {
                    learn(index, voice, vector)
                } else {
                    set.voices.append(RememberedVoice(id: UUID(), name: "", isMe: true, vector: unit, count: 1, updated: now))
                }
            case .person(let id):
                if let index = set.voices.firstIndex(where: { $0.id == id }) {
                    learn(index, voice, vector)
                } else if let name = remembered?.voices.first(where: { $0.id == id })?.name {
                    // A set of another model version: the person starts again under the same name.
                    set.voices.append(RememberedVoice(id: id, name: name, isMe: false, vector: unit, count: 1, updated: now))
                } else {
                    continue
                }
            case .newPerson:
                guard let name = newNames[voice].flatMap(VoiceName.cleaned) else { continue }
                set.voices.append(RememberedVoice(id: UUID(), name: name, isMe: false, vector: unit, count: 1, updated: now))
            case .unnamed:
                continue
            }
            changed = true
        }
        guard changed else { return nil }
        set.trim()
        return set
    }

    var isWorking: Bool { if case .working = stage { true } else { false } }
    var isOneVoice: Bool { if case .oneVoice = stage { true } else { false } }
    /// The recording was found for him (no list to pick from).
    var isCertain: Bool { if case .certain = match { true } else { false } }
    var canLabel: Bool { stage == .choose && selected != nil }
    var canApply: Bool { stage == .review && labelProblem == nil }

    /// The recordings' lengths, read from their files off the main thread.
    func loadDurations() async {
        let urls = recordings.map(\.url)
        let durations = await Task.detached(priority: .userInitiated) { urls.map(VoiceMemoStore.duration) }.value
        for (index, duration) in durations.enumerated() where index < recordings.count {
            recordings[index].duration = duration
        }
        if let selected, let index = recordings.firstIndex(where: { $0.url == selected.url }) { self.selected = recordings[index] }
    }

    /// Runs the passes over the selected recording.
    func label(with engine: SpeakerLabelEngine) {
        guard canLabel, let recording = selected else { return }
        let speakers = speakers.value
        let duration = Int(recording.duration ?? 0)
        VoiceMemoController.log.notice("Voice: labelling speakers in a \(duration, privacy: .public) s recording (speakers \(speakers.map(String.init) ?? "auto", privacy: .public)).")
        stage = .working(.downloading, 0)
        if engine.diarizer.isModelPresent() { stage = .working(.reading, 0) }
        // The session is main-actor bound (so Sendable): the passes report to it until they end.
        let session = self
        let report: @Sendable (SpeakerLabelEngine.Step, Double) -> Void = { step, fraction in
            Task { @MainActor in session.progress(step, fraction) }
        }
        task = Task {
            do {
                let result = try await engine.run(recording.url, speakers: speakers, report: report)
                guard !Task.isCancelled else { return }
                session.finish(result)
            } catch {
                guard !Task.isCancelled, session.isWorking else { return }
                VoiceMemoController.log.error("Voice: labelling failed: \(AppModel.voiceFailureKind(error), privacy: .public), code \((error as NSError).code, privacy: .public).")
                session.stage = .failed(Self.message(for: error))
            }
        }
    }

    private func progress(_ step: SpeakerLabelEngine.Step, _ fraction: Double) {
        guard isWorking else { return }
        // A late report from an earlier step never moves the sheet back.
        if case .working(let current, _) = stage, Self.order(step) < Self.order(current) { return }
        stage = .working(step, fraction)
    }

    private static func order(_ step: SpeakerLabelEngine.Step) -> Int {
        switch step {
        case .downloading: 0
        case .reading: 1
        case .separating: 2
        }
    }

    private func finish(_ found: SpeakerLabelEngine.Result) {
        // Voices that are one person become one (`SpeakerMerge.joiningSameVoices`), unless he
        // went back from a one-voice result to keep them apart.
        // Then a sliver left beside one voice is folded into it (`SpeakerMerge.foldingSliver`).
        let result = keepVoicesApart ? found : SpeakerMerge.foldingSliver(SpeakerMerge.joiningSameVoices(found.turns, voices: found.voices))
        let turns = result.turns
        let voices = SpeakerSummaries.summaries(turns)
        let joined = SpeakerSummaries.summaries(found.turns).count - voices.count
        if joined > 0 { VoiceMemoController.log.notice("Voice: \(joined, privacy: .public) voices joined as the same person.") }
        guard !voices.isEmpty else {
            VoiceMemoController.log.notice("Voice: no words found; nothing to label.")
            stage = .failed("No words were found in the recording. Check that this is the note's recording, then try again.")
            return
        }
        self.turns = turns
        self.voices = voices
        // Only voices with words have a row to pick (and can be recognized).
        embeddings = result.voices.filter { id, _ in voices.contains { $0.id == id } }
        guard voices.count > 1 else {
            var isYou = false
            if rememberVoice, let remembered, remembered.version == voiceModelVersion, let me = remembered.me {
                isYou = VoiceprintMath.assign(embeddings, to: remembered.voices)[voices[0].id] == me.id
            }
            stage = .oneVoice(isYou: isYou)
            VoiceMemoController.log.notice("Voice: one voice (\(isYou ? "recognized as his" : "not recognized", privacy: .public)); nothing to label.")
            return
        }
        wordsDiffer = SpeakerSummaries.overlap(turns.map(\.text).joined(separator: " "), memo.transcript) < SpeakerSummaries.likelySameRecording
        VoiceMemoController.log.notice("Voice: \(voices.count, privacy: .public) voices, \(turns.count, privacy: .public) turns.")
        stage = .review
        choices = [:]
        // Recognized voices start on their person (he can choose another); the rest Unnamed.
        applyRecognition()
        if rememberVoice, let remembered, !remembered.voices.isEmpty {
            let named = recognition.count - (recognized == nil ? 0 : 1)
            VoiceMemoController.log.notice("Voice: \(self.recognized == nil ? "no voice clearly his" : "recognized his voice", privacy: .public); \(named, privacy: .public) named voices recognized.")
        }
    }

    /// Label New Recordings Automatically asked him (two voices, his not recognized): the sheet
    /// opens at its review step with the voices that run found, no second run of the passes.
    func adopt(_ found: SpeakerLabelEngine.Result, recording: KeptRecording) {
        guard stage == .choose else { return }
        selected = recording
        speakers = .two
        VoiceMemoController.log.notice("Voice: the sheet opened with the voices already found.")
        finish(found)
    }

    /// Stops the passes (the sheet's Cancel, or the app leaving the screen); nothing was written.
    func cancel(reason: String? = nil) {
        guard isWorking else { return }
        task?.cancel()
        task = nil
        VoiceMemoController.log.notice("Voice: labelling stopped.")
        stage = reason.map(Stage.failed) ?? .choose
    }

    /// iOS: the app went to the background mid-pass. The passes need the screen (the GPU and the
    /// speech service are not ours in the background), so they stop cleanly and nothing is written.
    func stopForBackground() {
        cancel(reason: "Labelling stopped because EC Pad left the screen. Keep EC Pad open until it finishes, then try again.")
    }

    /// Try Again after a failure: back to the first step, the recording and count as they were.
    func retry() {
        guard case .failed = stage else { return }
        stage = .choose
    }

    /// Back from a one-voice result: the first step again, and the next run keeps every voice it
    /// finds apart, in case two people really are speaking.
    func goBackKeepingVoicesApart() {
        guard isOneVoice else { return }
        keepVoicesApart = true
        turns = []
        voices = []
        embeddings = [:]
        choices = [:]
        stage = .choose
    }

    func beginApplying() { stage = .applying }
    func applyFailed(_ message: String) { stage = .failed(message) }

    static func message(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return "The voice model couldn't be downloaded. Check the connection and try again."
        }
        return "Couldn't label the speakers (error \(nsError.code)). Try again; if it keeps failing, restart EC Pad."
    }
}

/// Label Speakers on the open note (2026-11-24): offered in Format Voice Note's submenu while this
/// device keeps a recording that can be the memo's; one “Label Speakers” undo step.
extension AppModel {
    /// The recordings this device keeps for the open library (`VoiceMemoStore`), listed at most
    /// every few seconds (the “…” menu asks as it draws).
    var keptVoiceRecordings: [KeptRecording] {
        let now = Date()
        if let cached = keptRecordingsCache, now.timeIntervalSince(cached.at) < 5 { return cached.list }
        let list = voiceRecordingsDirectory().map(VoiceMemoStore.kept(in:)) ?? []
        keptRecordingsCache = (now, list)
        return list
    }

    /// Which kept recording the open note's voice memo came from (`RecordingMatch`).
    var openNoteRecordingMatch: RecordingMatch {
        guard let memo = openNoteVoiceMemo, let path = openSheet?.path else { return .none }
        let created = snapshot.sheets.first { $0.path == path }?.created
        return RecordingMatch.match(title: memo.heading, level: memo.level, created: created, recordings: keptVoiceRecordings)
    }

    /// The “…” › Format Voice Note submenu ends with Label Speakers… (only then).
    var canLabelSpeakers: Bool { canFormatVoiceNote && openNoteRecordingMatch != .none }

    /// The open note is in a project the app considers therapy: its other voice is “Therapist”.
    func isInTherapyProject(_ path: String) -> Bool {
        snapshot.projects.contains { isTherapyProject($0) && $0.contains(path) }
    }

    /// Opens the Label Speakers sheet for the open note's voice memo.
    func openLabelSpeakers() {
        guard canLabelSpeakers, speakerLabels == nil, let path = openSheet?.path, let memo = openNoteVoiceMemo else { return }
        // One set of passes at a time: an automatic job waits until the sheet closes.
        interruptAutoLabel()
        let source = editor.text as NSString
        let therapy = isInTherapyProject(path)
        let session = SpeakerLabelSession(path: path, body: source.substring(with: memo.body), fold: source.substring(with: memo.fold),
                                          memo: memo, other: therapy ? "Therapist" : TranscriptFold.room,
                                          match: openNoteRecordingMatch,
                                          rewrite: .format(therapy ? .therapy : voice.rememberedFormat),
                                          remembered: voiceprintStore?.load(),
                                          voiceModelVersion: speakerLabelEngine.diarizer.voiceModelVersion,
                                          rememberVoice: voice.rememberMyVoice,
                                          onRememberChange: { [weak self] in self?.voice.rememberMyVoice = $0 })
        speakerLabels = session
        Task { await session.loadDurations() }
    }

    /// Starts the passes for the sheet's recording.
    func labelSpeakers(_ session: SpeakerLabelSession) {
        session.label(with: speakerLabelEngine)
    }

    /// Closes the sheet; a pass still running stops (nothing was written).
    func closeLabelSpeakers() {
        speakerLabels?.cancel()
        speakerLabels = nil
        runAutoLabelJobs()
    }

    /// The last step's Label: the fold's turns become the labelled turns and, unless he chose to leave the text,
    /// the body is written again in the chosen format from the labelled transcript (labels on,
    /// so `singleMicrophone` off). One “Label Speakers” step, then saved. Written only while the
    /// memo is still there with the same body and fold; a failed format still labels and says so.
    func applySpeakerLabels(_ session: SpeakerLabelSession) {
        guard session.canApply else { return }
        let labels = session.labels()
        let entries = SpeakerSummaries.entries(session.turns, labels: labels)
        let count = Set(entries.map(\.speaker)).count
        let path = session.path
        session.beginApplying()
        if case .format = session.rewrite { addToNotice = "Rewriting the note with Claude…" }
        Task { [weak self] in
            guard let self else { return }
            var formatted: FormattedVoiceMemo?
            var formatFailed = false
            if case .format(let format) = session.rewrite {
                formatted = await self.formattedVoiceMemo(entries, format: format, wantsTitle: session.memo.fallbackTitle != nil)
                formatFailed = formatted == nil
            }
            let text = self.editor.text
            let source = text as NSString
            guard self.openSheet?.path == path, self.canFormat, let now = self.openNoteVoiceMemo,
                  source.substring(with: now.body) == session.body, source.substring(with: now.fold) == session.fold else {
                VoiceMemoController.log.notice("Voice: the note changed; the speakers were not labeled.")
                self.finishLabelling(session, notice: "The note changed, so the speakers were not labeled.")
                return
            }
            guard let edit = VoiceNoteEngine.rewrite(now, in: text, body: formatted?.text, title: formatted?.title, entries: entries) else {
                self.finishLabelling(session, notice: "Couldn't label the speakers. The note is unchanged.")
                return
            }
            self.editor.replace(edit.range, with: edit.text, selecting: NSRange(location: edit.range.location, length: 0),
                                undoName: "Label Speakers")
            self.flushSave()
            VoiceMemoController.log.notice("Voice: labeled \(count, privacy: .public) speakers (\(entries.count, privacy: .public) turns).")
            // Only now, with the labels written: his voice and the named voices remembered (never an unnamed one).
            self.rememberVoices(from: session)
            let labeled = "Labeled \(count) speakers"
            if let formatted {
                self.finishLabelling(session, notice: "\(labeled) and rewrote the note as \(formatted.format.title).")
            } else if formatFailed {
                self.finishLabelling(session, notice: "\(labeled). Couldn't rewrite the note, so its text is as it was.")
            } else {
                self.finishLabelling(session, notice: "\(labeled).")
            }
        }
    }

    // MARK: Remembered voices

    /// This library's remembered-voices file on this device (nil without a library).
    var voiceprintStore: VoiceprintStore? {
        guard let library = libraryURL else { return nil }
        return VoiceprintStore(url: VoiceprintStore.url(for: library, in: voiceprintDirectory()))
    }

    /// Reads which voices are remembered (Settings › Privacy lists them, in its order).
    func refreshRememberedVoices() {
        rememberedVoices = voiceprintStore?.load()?.listed ?? []
    }

    /// Label wrote the labels: with Remember Voices on, his voice and the named voices are kept.
    private func rememberVoices(from session: SpeakerLabelSession) {
        guard let set = session.rememberedAfterLabel(), let store = voiceprintStore else { return }
        do {
            try store.save(set)
            let me = set.me?.count ?? 0
            VoiceMemoController.log.notice("Voice: \(set.voices.count, privacy: .public) voices remembered; his covers \(me, privacy: .public) recordings.")
        } catch {
            VoiceMemoController.log.error("Voice: the remembered voices could not be saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
        refreshRememberedVoices()
    }

    /// Settings › Remembered Voices › Forget: forgets one voice on this device at once.
    func forgetVoice(_ id: UUID) {
        do {
            try voiceprintStore?.forget(id)
            VoiceMemoController.log.notice("Voice: one remembered voice was forgotten.")
        } catch {
            VoiceMemoController.log.error("Voice: a remembered voice could not be forgotten: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
        refreshRememberedVoices()
    }

    /// Settings › Forget All Voices (after his confirmation): deletes every remembered voice.
    func forgetAllVoices() {
        do {
            try voiceprintStore?.forget()
            VoiceMemoController.log.notice("Voice: every remembered voice was forgotten.")
        } catch {
            VoiceMemoController.log.error("Voice: the remembered voices could not be forgotten: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
        refreshRememberedVoices()
    }

    private func finishLabelling(_ session: SpeakerLabelSession, notice: String) {
        if speakerLabels === session { speakerLabels = nil }
        showAddToNotice(notice)
        runAutoLabelJobs()
    }
}
