import Foundation
import OSLog
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// The memo he is asked about: two voices, his own not recognized. Shown once, quietly, on that
/// note (`AddToNotice`), with Label Speakers… opening the sheet at its review step.
struct AutoLabelAsk: Equatable {
    let path: String
    /// The memo's fingerprint (`AutoLabel.identity`) and the recording's file name.
    let memo: String
    let recording: String
}

/// Label New Recordings Automatically (2026-11-25). A memo is queued once it is written
/// (`writeVoiceMemo`, never before: writing never waits on the passes); one job runs at a time,
/// never while a recording is being made or the Label Speakers sheet is open; jobs wait in a small
/// file on this device (`AutoLabelStore`) so one interrupted by the app leaving the screen, a quit
/// or a crash runs again when EC Pad is next active. A job runs the passes (told 2 voices), joins
/// one person's voices and folds a sliver, then: one voice → nothing; his voice recognized → the
/// labels written as one “Label Speakers” step (the open note) or one coordinated write with the
/// previous version in the note's history (any other note), the body rewritten in the format it
/// was written in; otherwise he is asked, once. Logs counts only: never names, words or numbers.
extension AppModel {
    /// This library's waiting jobs on this device (nil without a library).
    var autoLabelStore: AutoLabelStore? {
        guard let library = libraryURL else { return nil }
        return AutoLabelStore(url: AutoLabelStore.url(for: library, in: autoLabelDirectory()))
    }

    /// Settings › Privacy › Label New Recordings Automatically. Off: nothing is queued and the
    /// waiting jobs are dropped (the manual Label Speakers is as it was).
    var labelsNewRecordingsAutomatically: Bool {
        get { voice.labelsNewRecordingsAutomatically }
        set {
            voice.labelsNewRecordingsAutomatically = newValue
            guard !newValue else { return runAutoLabelJobs() }
            autoLabelTask?.cancel()
            try? autoLabelStore?.save([])
            autoLabelAsk = nil
            autoLabelFound = [:]
            VoiceMemoController.log.notice("Voice: automatic labelling turned off; waiting jobs dropped.")
        }
    }

    /// The memo just written to `path` (the last one in the note, or the last under `heading`) is
    /// queued with its recording and the format it was written in.
    func queueAutoLabel(path: String, recording: URL, format: VoiceFormat, heading: String? = nil) {
        guard voice.labelsNewRecordingsAutomatically, let store = autoLabelStore, let text = currentAutoLabelText(path) else { return }
        let memos = VoiceNoteEngine.memos(in: text)
        guard let memo = heading.map({ title in memos.last { $0.heading == title } }) ?? memos.last else {
            VoiceMemoController.log.notice("Voice: the new memo was not found by its shape; not queued for labelling.")
            return
        }
        let source = text as NSString
        let job = AutoLabelJob(id: UUID(), path: path,
                               memo: AutoLabel.identity(body: source.substring(with: memo.body), fold: source.substring(with: memo.fold)),
                               recording: recording.lastPathComponent, format: format.rawValue, queued: clock())
        var jobs = store.load()
        jobs.append(job)
        saveAutoLabelJobs(jobs)
        autoLabelLines[job.recording] = "Telling the voices apart…"
        VoiceMemoController.log.notice("Voice: a new memo was queued for labelling (\(jobs.count, privacy: .public) waiting).")
        runAutoLabelJobs()
    }

    /// The note's text as EC Pad has it now: the editor's for the open note it can edit, else the
    /// file's (the same choice `appendVoiceMemo` makes).
    func currentAutoLabelText(_ path: String) -> String? {
        if autoLabelWritesThroughEditor(path) { return editor.text }
        return try? store?.readIfPresent(path)
    }

    /// The note is open in an editor that can take the edit: written there as one undo step.
    func autoLabelWritesThroughEditor(_ path: String) -> Bool { openSheet?.path == path && canFormat }

    /// The jobs may run now: the Mac any time; iOS while EC Pad is on screen or the system's
    /// continued-processing task holds it (`AutoLabelKeepingAlive`).
    var autoLabelMayRun: Bool {
        #if os(iOS)
        isInForeground || autoLabelKeepAlive?.isRunning == true
        #else
        true
        #endif
    }

    /// Starts the next waiting job, if one may run now (a job that failed in this activation waits
    /// for the next one).
    func runAutoLabelJobs() {
        guard autoLabelTask == nil, voice.labelsNewRecordingsAutomatically, isUsable, voice.stage != .recording,
              speakerLabels == nil, autoLabelMayRun, let store = autoLabelStore,
              let job = store.load().first(where: { !autoLabelLater.contains($0.id) }) else { return }
        autoLabelRunning = job
        autoLabelLines[job.recording] = "Telling the voices apart…"
        #if os(iOS)
        if isInForeground { autoLabelKeepAlive?.begin(job: job.id) }
        #endif
        autoLabelTask = Task { [weak self] in
            await self?.runAutoLabel(job)
            guard let self else { return }
            self.autoLabelTask = nil
            self.autoLabelRunning = nil
            #if os(iOS)
            self.autoLabelKeepAlive?.end()
            #endif
            self.runAutoLabelJobs()
        }
    }

    /// EC Pad is active again (or a library opened): every waiting job may run, failed ones included.
    func retryAutoLabelJobs() {
        autoLabelLater = []
        runAutoLabelJobs()
    }

    /// Stops the running job without counting it as a failure: it runs again later (a recording
    /// started; iOS left the screen with no system task to finish it).
    func interruptAutoLabel() {
        guard let task = autoLabelTask else { return }
        task.cancel()
        VoiceMemoController.log.notice("Voice: labelling paused; it runs again later.")
    }

    /// The recording controller's stage changed: a new recording pauses the job; the end of one lets it run.
    func voiceStageChanged(_ stage: VoiceMemoController.Stage) {
        switch stage {
        case .recording: interruptAutoLabel()
        case .idle, .done, .failed: runAutoLabelJobs()
        case .transcribing, .writing: break
        }
    }

    private func saveAutoLabelJobs(_ jobs: [AutoLabelJob]) {
        do { try autoLabelStore?.save(jobs) } catch {
            VoiceMemoController.log.error("Voice: the labelling queue could not be saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    /// Counts a run of `job` in the queue file before its passes start. False when the job has
    /// already had `AutoLabel.maxAttempts` runs that failed or never finished (the app ended
    /// mid-run each time): it is dropped, and the manual Label Speakers stays available.
    private func beginAutoLabelRun(_ job: AutoLabelJob) -> Bool {
        var jobs = autoLabelStore?.load() ?? []
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return false }
        guard jobs[index].attempts < AutoLabel.maxAttempts else {
            jobs.remove(at: index)
            saveAutoLabelJobs(jobs)
            VoiceMemoController.log.notice("Voice: labelling dropped after \(AutoLabel.maxAttempts, privacy: .public) runs that did not finish.")
            return false
        }
        jobs[index].attempts += 1
        saveAutoLabelJobs(jobs)
        return true
    }

    /// The run was interrupted cleanly (a recording started, the app left the screen, offline): it
    /// does not count against the job.
    private func uncountAutoLabelRun(_ job: AutoLabelJob) {
        var jobs = autoLabelStore?.load() ?? []
        guard let index = jobs.firstIndex(where: { $0.id == job.id }), jobs[index].attempts > 0 else { return }
        jobs[index].attempts -= 1
        saveAutoLabelJobs(jobs)
    }

    /// The job leaves the queue (done, dropped, or he is asked).
    private func finishAutoLabelJob(_ job: AutoLabelJob, line: String?) {
        saveAutoLabelJobs((autoLabelStore?.load() ?? []).filter { $0.id != job.id })
        autoLabelLines[job.recording] = line
    }

    /// One job: every check is made again after each wait, and anything not exactly as written
    /// drops the job quietly.
    private func runAutoLabel(_ job: AutoLabelJob) async {
        let log = VoiceMemoController.log
        guard let directory = voiceRecordingsDirectory(), FileManager.default.fileExists(atPath: directory.appendingPathComponent(job.recording).path) else {
            log.notice("Voice: labelling dropped: the recording is gone.")
            return finishAutoLabelJob(job, line: nil)
        }
        guard let text = currentAutoLabelText(job.path), AutoLabel.memo(matching: job.memo, in: text) != nil else {
            log.notice("Voice: labelling dropped: the memo changed or is gone.")
            return finishAutoLabelJob(job, line: nil)
        }
        let url = directory.appendingPathComponent(job.recording)
        // A run that ends the app (a crash, or the system taking its memory back mid-pass) reaches
        // no catch, and the job would run again at every launch: the run is counted before it
        // starts, and uncounted when it is interrupted cleanly.
        guard beginAutoLabelRun(job) else {
            autoLabelLines[job.recording] = nil
            return
        }
        let found: SpeakerLabelEngine.Result
        do {
            found = try await speakerLabelEngine.run(url, speakers: AutoLabel.speakers) { [weak self] _, fraction in
                Task { @MainActor in self?.autoLabelKeepAlive?.report(fraction) }
            }
            try Task.checkCancellation()
        } catch {
            let nsError = error as NSError
            if Task.isCancelled || error is CancellationError || nsError.domain == NSURLErrorDomain || !autoLabelMayRun {
                // Interrupted, offline (the voice model not yet downloaded), or the app left the
                // screen: not a failure; it runs again when EC Pad is next active.
                if nsError.domain == NSURLErrorDomain { autoLabelLater.insert(job.id) }
                log.notice("Voice: labelling interrupted (\(nsError.domain == NSURLErrorDomain ? "offline" : "stopped", privacy: .public)); it stays queued.")
                uncountAutoLabelRun(job)
                autoLabelLines[job.recording] = nil
                return
            }
            // A failed run: already counted when it started.
            var jobs = autoLabelStore?.load() ?? []
            guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
            log.error("Voice: labelling failed (attempt \(jobs[index].attempts, privacy: .public)): \(Self.voiceFailureKind(error), privacy: .public), code \(nsError.code, privacy: .public).")
            if jobs[index].attempts >= AutoLabel.maxAttempts {
                jobs.remove(at: index)
                log.notice("Voice: labelling dropped after \(AutoLabel.maxAttempts, privacy: .public) failed runs.")
            } else {
                // Tried again after the others, at the next activation.
                jobs.append(jobs.remove(at: index))
                autoLabelLater.insert(job.id)
            }
            saveAutoLabelJobs(jobs)
            autoLabelLines[job.recording] = nil
            return
        }
        let result = SpeakerMerge.foldingSliver(SpeakerMerge.joiningSameVoices(found.turns, voices: found.voices))
        guard let text = currentAutoLabelText(job.path), let memo = AutoLabel.memo(matching: job.memo, in: text) else {
            log.notice("Voice: labelling dropped: the memo changed or is gone.")
            return finishAutoLabelJob(job, line: nil)
        }
        let remembered = voiceprintStore?.load()
        let other = isInTherapyProject(job.path) ? "Therapist" : TranscriptFold.room
        switch AutoLabel.decide(result, remembered: remembered, version: speakerLabelEngine.diarizer.voiceModelVersion,
                                rememberVoices: voice.rememberMyVoice, other: other) {
        case .oneVoice:
            log.notice("Voice: one voice in the new memo; nothing to label.")
            finishAutoLabelJob(job, line: nil)
        case .ask:
            log.notice("Voice: \(SpeakerSummaries.summaries(result.turns).count, privacy: .public) voices in the new memo, his not recognized; asking.")
            autoLabelFound = [job.memo: result]
            autoLabelAsk = AutoLabelAsk(path: job.path, memo: job.memo, recording: job.recording)
            finishAutoLabelJob(job, line: Self.autoLabelAskLine + " Open the note to label them.")
        case .label(let labels, let recognized):
            let entries = SpeakerSummaries.entries(result.turns, labels: labels)
            let format = VoiceFormat(rawValue: job.format) ?? .tidied
            var formatted: FormattedVoiceMemo?
            // A preset is written again from the labelled turns; Tidied Words are his words, which
            // the labels do not change: the fold alone changes.
            if format.style != nil {
                autoLabelLines[job.recording] = "Rewriting the note with Claude…"
                formatted = await formattedVoiceMemo(entries, format: format, wantsTitle: memo.fallbackTitle != nil)
            }
            let formatFailed = format.style != nil && formatted == nil
            guard !Task.isCancelled else {
                log.notice("Voice: labelling interrupted before writing; it stays queued.")
                uncountAutoLabelRun(job)
                autoLabelLines[job.recording] = nil
                return
            }
            let count = Set(entries.map(\.speaker)).count
            guard writeAutoLabels(job, entries: entries, formatted: formatted) else {
                log.notice("Voice: labelling dropped: the memo changed before the labels were written.")
                return finishAutoLabelJob(job, line: nil)
            }
            log.notice("Voice: labeled \(count, privacy: .public) speakers automatically (\(entries.count, privacy: .public) turns).")
            if let remembered, voice.rememberMyVoice, let store = voiceprintStore {
                let embeddings = result.voices.filter { id, _ in recognized[id] != nil }
                do { try store.save(remembered.reinforced(recognized, embeddings: embeddings, now: clock())) } catch {
                    log.error("Voice: the remembered voices could not be saved: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
                }
                refreshRememberedVoices()
            }
            let notice = Self.autoLabelNotice(count: count, formatted: formatted, formatFailed: formatFailed,
                                              title: autoLabelWritesThroughEditor(job.path) ? nil : noteTitle(job.path))
            finishAutoLabelJob(job, line: notice)
            showAddToNotice(notice)
        }
    }

    /// The quiet line after an automatic Label: Label Speakers' own wording on the open note; with
    /// the note's title when it was written elsewhere.
    static func autoLabelNotice(count: Int, formatted: FormattedVoiceMemo?, formatFailed: Bool, title: String?) -> String {
        let labeled = "Labeled \(count) speakers" + (title.map { " in “\($0)”" } ?? "")
        let it = title == nil ? "the note" : "it"
        if let formatted { return "\(labeled) and rewrote \(it) as \(formatted.format.title)." }
        if formatFailed { return "\(labeled). Couldn't rewrite \(it), so its text is as it was." }
        return "\(labeled)."
    }

    /// The labels written over the memo exactly as it was written: through the editor as one
    /// “Label Speakers” step when its note is open, else one coordinated write of the file (only if
    /// it still holds the memo as written), the previous version kept in the note's history, the
    /// note's listing and an open beside view following as with EC Pad's other writes outside the
    /// editor. False when nothing was written.
    private func writeAutoLabels(_ job: AutoLabelJob, entries: [GranolaTranscriptEntry], formatted: FormattedVoiceMemo?) -> Bool {
        if autoLabelWritesThroughEditor(job.path) {
            let text = editor.text
            guard let memo = AutoLabel.memo(matching: job.memo, in: text),
                  let edit = VoiceNoteEngine.rewrite(memo, in: text, body: formatted?.text, title: formatted?.title, entries: entries) else { return false }
            editor.replace(edit.range, with: edit.text, selecting: editor.selection.location <= edit.range.location ? editor.selection : NSRange(location: edit.range.location, length: 0),
                           undoName: "Label Speakers")
            flushSave()
            return true
        }
        guard let store, isUsable else { return false }
        var before: String?, after: String?
        do {
            _ = try store.updateFile(job.path) { text in
                guard let text, let memo = AutoLabel.memo(matching: job.memo, in: text),
                      let edit = VoiceNoteEngine.rewrite(memo, in: text, body: formatted?.text, title: formatted?.title, entries: entries) else { return nil }
                before = text
                after = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
                return after
            }
        } catch {
            VoiceMemoController.log.error("Voice: the labels could not be written: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
            return false
        }
        guard let before, let after else { return false }
        _ = recordHistory(path: job.path, text: before, reason: formatted == nil ? .edit : .beforeClaudeEdit)
        noteWrittenOutsideEditor(job.path, content: after)
        return true
    }

    // MARK: Asking

    /// What he is told when his voice is not recognized (the automatic run is told two voices).
    static let autoLabelAskLine = "Two voices are in this recording."

    /// The open note is the one he is asked about, its memo still as written: the quiet notice
    /// offers Label Speakers….
    var autoLabelAskForOpenNote: AutoLabelAsk? {
        guard let ask = autoLabelAsk, openSheet?.path == ask.path, let memo = openNoteVoiceMemo else { return nil }
        let source = editor.storage.nsString
        guard AutoLabel.identity(body: source.substring(with: memo.body), fold: source.substring(with: memo.fold)) == ask.memo else { return nil }
        return ask
    }

    /// The line under the recording screen's “Saved …” for the recording just made: queued or
    /// running, then what happened (nil: nothing to say, as for one voice).
    var autoLabelLineForLastRecording: String? {
        voice.recordingURL.flatMap { autoLabelLines[$0.lastPathComponent] }
    }

    /// The running job is the open note's: the quiet status line.
    var autoLabelStatusForOpenNote: String? {
        guard let job = autoLabelRunning, openSheet?.path == job.path else { return nil }
        return autoLabelLines[job.recording] ?? "Telling the voices apart…"
    }

    /// The notice's Label Speakers…: the sheet at its review step with the voices already found
    /// (no second run while EC Pad stayed open), or at its first step when they are gone.
    func openAutoLabelAsk() {
        guard let ask = autoLabelAskForOpenNote else { return }
        autoLabelAsk = nil
        let found = autoLabelFound.removeValue(forKey: ask.memo)
        openLabelSpeakers()
        guard let session = speakerLabels, let found,
              let directory = voiceRecordingsDirectory() else { return }
        let url = directory.appendingPathComponent(ask.recording)
        let recording = keptVoiceRecordings.first { $0.url.lastPathComponent == ask.recording }
            ?? KeptRecording(url: url, start: VoiceMemoStore.date(fromFileName: ask.recording) ?? Date(), end: Date())
        session.adopt(found, recording: recording)
    }

    /// The notice's close button: not asked again for this memo.
    func dismissAutoLabelAsk() {
        guard let ask = autoLabelAsk else { return }
        autoLabelFound[ask.memo] = nil
        autoLabelAsk = nil
    }
}

/// iOS: a job started with EC Pad on screen is handed to a `BGContinuedProcessingTask` (iOS 26),
/// the system's way to let work a person started finish after the app leaves the screen, with its
/// progress in a system Live Activity he can cancel. Asked for only while EC Pad is on screen
/// (the API requires it); refused or expired, the job stops cleanly and stays queued.
@MainActor
protocol AutoLabelKeepingAlive: AnyObject {
    var isRunning: Bool { get }
    func begin(job: UUID)
    func report(_ fraction: Double)
    func end()
    /// Called when the system expires the task (his cancel, or resources): the job is interrupted.
    var onExpire: (() -> Void)? { get set }
}

#if os(iOS)
@MainActor
final class ContinuedLabelling: AutoLabelKeepingAlive {
    /// `BGTaskSchedulerPermittedIdentifiers` lists `com.eddie.ecpad.labelSpeakers.*`.
    static let prefix = "com.eddie.ecpad.labelSpeakers."
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "voice")
    private var task: BGContinuedProcessingTask?
    private var identifier: String?
    var onExpire: (() -> Void)?
    var isRunning: Bool { task != nil }

    func begin(job: UUID) {
        // A fresh identifier each time: registering one twice ends the app (BGTaskScheduler.h).
        let id = Self.prefix + UUID().uuidString.prefix(8).lowercased()
        identifier = id
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask, self.identifier == id else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.task = task
                task.progress.totalUnitCount = 100
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        Self.log.notice("Voice: the system ended the labelling task.")
                        self?.task = nil
                        self?.onExpire?()
                    }
                }
            }
        }
        guard registered else {
            Self.log.error("Voice: the labelling task could not be registered.")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Labeling Speakers", subtitle: "Telling the voices apart")
        request.strategy = .fail
        // The completion-handler submit is iOS 27 only; this one is deprecated there, not before.
        do { try BGTaskScheduler.shared.submit(request) } catch {
            identifier = nil
            Self.log.notice("Voice: the labelling task was not started: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public).")
        }
    }

    func report(_ fraction: Double) {
        task?.progress.completedUnitCount = Int64((min(1, max(0, fraction)) * 99).rounded())
    }

    func end() {
        task?.progress.completedUnitCount = 100
        task?.setTaskCompleted(success: true)
        task = nil
        identifier = nil
    }
}
#endif
