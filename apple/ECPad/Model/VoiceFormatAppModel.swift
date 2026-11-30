import Foundation

/// The open note and its text as Format Voice Note last looked at them.
struct VoiceMemoKey: Equatable {
    let path: String
    let edits: Int
    let length: Int
}

/// A memo's words as written in a format (`VoiceFormat`): what goes between the heading and the
/// fold, the title Claude gave (nil: none asked for, or none came), and what was actually written.
struct FormattedVoiceMemo: Equatable {
    let format: VoiceFormat
    let title: String?
    let text: String
    /// Tidied Words: `tidied` of `parts` parts were tidied (0: the raw words). A preset: 1 of 1.
    let tidied: Int
    let parts: Int
}

/// Voice memos in a format (2026-11-24, Eddie: “it should format it like the presets we made”).
/// A new recording is written in the Format menu's choice with a fallback chain; Format Voice Note
/// (the open note's “…”) writes any voice memo again in a chosen format from its folded transcript,
/// on whichever device recorded it (read from the note's text; the voice-notes ledger is per
/// device). One undo step; the fold is never touched.
extension AppModel {
    /// The open note holds a voice memo (the “…” menu offers Format Voice Note only then).
    var canFormatVoiceNote: Bool {
        isUsable && canFormat && !isMarkingUp && openNoteVoiceMemo != nil
    }

    /// The open note's voice memo (`VoiceNoteEngine.memo`). Looked for at most once per text edit
    /// (cached by note, edit count and length), and past one search for the fold's marker only in a
    /// note that holds a transcript fold. Reads `stats`, so a view asking follows the text as its
    /// word count does (after a pause in typing in a long note).
    var openNoteVoiceMemo: VoiceNoteEngine.Memo? {
        _ = stats
        guard let path = openSheet?.path else { return nil }
        let text = editor.storage.nsString
        let key = VoiceMemoKey(path: path, edits: editor.storage.characterEditCount, length: text.length)
        if let cached = voiceMemoCache, cached.key == key { return cached.memo }
        // No fold, no memo: one search of the backing characters, no copy of the text.
        let hasFold = text.range(of: TranscriptFold.marker, options: .literal).location != NSNotFound
        let memo = hasFold ? VoiceNoteEngine.memo(in: text as String) : nil
        voiceMemoCache = (key, memo)
        return memo
    }

    /// Writes the open note's voice memo again as `format`, from its folded transcript (never from
    /// the words above it): the quiet notice says it is working, then how it went. Written only when
    /// the memo is still there with the same body and fold (else nothing), as one “Format Voice Note”
    /// step from the heading line (Claude's title over a fallback `# Voice memo · …`) to the fold's
    /// marker line, then saved. A failure leaves the note as it was.
    func formatVoiceNote(_ format: VoiceFormat) {
        guard canFormatVoiceNote, !isFormattingVoiceNote, let path = openSheet?.path, let memo = openNoteVoiceMemo else { return }
        let source = editor.text as NSString
        let body = source.substring(with: memo.body), fold = source.substring(with: memo.fold)
        isFormattingVoiceNote = true
        addToNotice = "Formatting the voice note with Claude…"
        Task { [weak self] in
            guard let self else { return }
            let formatted = await self.formattedVoiceMemo(memo.entries, format: format, wantsTitle: memo.fallbackTitle != nil)
            self.isFormattingVoiceNote = false
            guard let formatted else {
                self.showAddToNotice("Couldn't format the voice note. It is unchanged.")
                return
            }
            // He may have typed meanwhile: write only over the same memo, wherever it now is.
            let text = self.editor.text
            let source = text as NSString
            guard self.openSheet?.path == path, self.canFormat, let now = self.openNoteVoiceMemo, now.transcript == memo.transcript,
                  source.substring(with: now.fold) == fold, source.substring(with: now.body) == body,
                  let edit = VoiceNoteEngine.reformat(now, in: text, body: formatted.text, title: formatted.title) else {
                self.showAddToNotice("The note changed, so the voice note was not formatted.")
                return
            }
            self.editor.replace(edit.range, with: edit.text, selecting: NSRange(location: edit.range.location, length: 0),
                                undoName: "Format Voice Note")
            self.flushSave()
            self.showAddToNotice(Self.formattedNotice(formatted))
        }
    }

    /// The line after a format is written.
    static func formattedNotice(_ formatted: FormattedVoiceMemo) -> String {
        guard formatted.format == .tidied else { return "Formatted as \(formatted.format.title)." }
        return formatted.tidied == formatted.parts ? "Tidied the words." : "Tidied \(formatted.tidied) of \(formatted.parts) parts."
    }

    /// `transcript` written as `format`, or nil when that format could not be written (no key, a
    /// failed or untrusted reply, no part tidied). `wantsTitle`: also Claude's title (Tidied Words
    /// asks with the words; a preset asks once more over its notes, and a failed title is no title).
    func formattedVoiceMemo(_ transcript: String, format: VoiceFormat, wantsTitle: Bool) async -> FormattedVoiceMemo? {
        await formattedVoiceMemo([GranolaTranscriptEntry(text: transcript, speaker: "Me")], format: format, wantsTitle: wantsTitle)
    }

    /// The same from a fold's turns: one `Me` turn as recorded, or the turns Label Speakers named.
    /// A preset reads them as labelled paragraphs, with the single-microphone instruction only
    /// while one voice is named; Tidied Words tidies every word in order (his words and theirs
    /// alike, as before the labels: the fold keeps who said what).
    func formattedVoiceMemo(_ entries: [GranolaTranscriptEntry], format: VoiceFormat, wantsTitle: Bool) async -> FormattedVoiceMemo? {
        if let style = format.style {
            guard let notes = await presetVoiceMemo(entries, style: style, format: format) else { return nil }
            let title = wantsTitle ? await voiceNotesTitle(notes) : nil
            return FormattedVoiceMemo(format: format, title: title, text: notes, tidied: 1, parts: 1)
        }
        let cleaned = await cleanedVoiceMemo(entries.map(\.text).joined(separator: " "))
        guard cleaned.cleaned > 0 else { return nil }
        return FormattedVoiceMemo(format: .tidied, title: cleaned.title, text: cleaned.text, tidied: cleaned.cleaned, parts: cleaned.parts)
    }

    /// A new recording's words: `format` (Tidied Words under `VoiceFormat.minimumWords` words); a
    /// preset that fails falls back to Tidied Words, and that to the raw words (no title).
    func formattedNewVoiceMemo(_ transcript: String, format: VoiceFormat, wantsTitle: Bool) async -> FormattedVoiceMemo {
        let chosen = VoiceFormat.effective(format, transcript: transcript)
        if chosen != .tidied {
            if let formatted = await formattedVoiceMemo(transcript, format: chosen, wantsTitle: wantsTitle) { return formatted }
            VoiceMemoController.log.notice("Voice: \(chosen.rawValue, privacy: .public) could not be written; tidying the words instead.")
        }
        let cleaned = await cleanedVoiceMemo(transcript)
        return FormattedVoiceMemo(format: .tidied, title: cleaned.title, text: cleaned.text, tidied: cleaned.cleaned, parts: cleaned.parts)
    }

    /// The transcript as a preset's notes (`TranscriptSummaryEngine.summarize`, first person; one
    /// microphone while only Me is named, labelled voices otherwise): the bold category lists, then
    /// the supporting excerpts. Nil without a key or when the summary fails; the failure is logged
    /// by kind and code, never its words.
    private func presetVoiceMemo(_ entries: [GranolaTranscriptEntry], style: TranscriptSummaryStyle, format: VoiceFormat) async -> String? {
        let text = TherapyNotesCollection.transcriptParagraphs(entries)
        let singleMicrophone = Set(entries.map(\.speaker)).isSubset(of: ["Me"])
        guard !text.isEmpty else { return nil }
        guard let request = libraryAI.requestForNoteSummary() else {
            VoiceMemoController.log.notice("Voice: no Claude key for \(format.rawValue, privacy: .public).")
            return nil
        }
        let session = TranscriptSections.Session(title: "Voice memo", text: text, insertion: 0, level: 2,
                                                 needsTranscriptHeading: false, source: .transcript)
        do {
            let notes = try await TranscriptSummaryEngine(request: request)
                .summarize(session, style: style, firstPerson: true, singleMicrophone: singleMicrophone, isCurrent: { [weak self] in self?.isUsable == true })
            VoiceMemoController.log.notice("Voice: wrote \(format.rawValue, privacy: .public) (\(notes.count, privacy: .public) characters).")
            return notes
        } catch {
            VoiceMemoController.log.error("Voice: \(format.rawValue, privacy: .public) failed: \(Self.voiceFailureKind(error), privacy: .public), code \((error as NSError).code, privacy: .public).")
            return nil
        }
    }

    /// Claude's title for a preset's notes (one small structured request on the reading model), or nil.
    private func voiceNotesTitle(_ notes: String) async -> String? {
        guard let send = libraryAI.structuredClient(role: .reading) else { return nil }
        do {
            let reply = try await send(VoiceNoteEngine.titleSystem, VoiceNoteEngine.titleInput(notes), VoiceNoteEngine.titleSchema)
            if let title = VoiceNoteEngine.parseTitle(reply) { return title }
            VoiceMemoController.log.error("Voice: the title reply was not valid.")
        } catch {
            VoiceMemoController.log.error("Voice: the title failed: \(Self.voiceFailureKind(error), privacy: .public), code \((error as NSError).code, privacy: .public).")
        }
        return nil
    }

    /// `LibraryAIError` names its case (and status) only; other errors only their type.
    nonisolated static func voiceFailureKind(_ error: Error) -> String {
        (error as? LibraryAIError).map { "\($0)" } ?? String(reflecting: type(of: error))
    }
}
