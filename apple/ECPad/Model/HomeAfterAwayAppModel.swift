import Foundation

/// The iPhone returns to Home after a long absence (2026-11-19; Eddie: “the main screen upon
/// opening should be the home screen”, and on the iPhone opening is almost always coming back
/// from the background). Back after more than `AppSettings.homeAfterAway` in the background, Home
/// is the screen: the note is saved and left (Mark Up ended as leaving a note ends it, a PDF or
/// picture annotator closed, its ink saved); on the Duo unfolded into columns Home takes the list
/// column and the note stays in the detail. A shorter absence changes nothing. Nothing in progress
/// is interrupted: a recording or its transcription, dictation, Claude reading a markup, or a
/// sheet asking a question (Open In's “Add … to…”, an import, Add to…, a text prompt). Locked, it
/// waits for the unlock and applies once then. The iPad and the Mac never do this.
extension AppModel {
    /// Away longer than `after` in the background, on the iPhone. Pure.
    nonisolated static func showsHomeAfterAway(isPhone: Bool, backgroundedAt: Date?, now: Date,
                                               after: TimeInterval = AppSettings.homeAfterAway) -> Bool {
        guard isPhone, let backgroundedAt else { return false }
        return now.timeIntervalSince(backgroundedAt) > after
    }

    /// The scene is active again (`sceneBecameActive`): Home when the absence was long enough.
    func homeAfterAwayIfDue() {
        defer { backgroundedAt = nil }
        guard Self.showsHomeAfterAway(isPhone: returnsHomeAfterAway, backgroundedAt: backgroundedAt, now: clock()) else { return }
        homeAfterAwayPending = true
        showHomeAfterAwayIfPending()
    }

    /// Home, once and unlocked (also called by the unlock), unless something is in progress.
    func showHomeAfterAwayIfPending() {
        guard homeAfterAwayPending, !lock.isLocked else { return }
        homeAfterAwayPending = false
        guard !homeAfterAwayIsHeld else { return }
        flushSave()
        if markup.selected != nil {
            markup.flushDocument?()   // the annotator saves on leaving too; nothing waits on it
            markup.selected = nil
        }
        showGlobalSearch = false
        showNoteSettings = false
        showHistorySheet = false
        if usesPhoneStack {
            endMarkUpBeforeLeavingNote()
            phoneChose(.home)
        } else {
            showHome()   // the Duo unfolded: Home in the list, the note left in the detail
        }
    }

    /// Something he would lose, or that is still running, keeps the screen as it is.
    var homeAfterAwayIsHeld: Bool {
        let recording = voice.isRecording || voice.isBusy || showVoiceMemo || phonePath.contains(.recording)
            || dictation.target != nil
        let asking = showIncomingProjectFile || showIncomingProjectPackage || showAnnotateImport || showProjectFileImporter
            || addToRequest != nil || prompt != nil
        return recording || asking || markup.isReading
    }
}
