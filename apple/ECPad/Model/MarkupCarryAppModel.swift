import Foundation

/// Done in Mark Up hands the pen marks to Claude (2026-11-17; Eddie: “when i markup a note in
/// markdown, claude should implement my changes, for example if i cross something out or leave a
/// note”): Done hands your pen marks to Claude, who carries them out in the note; highlights stay
/// highlights; Undo puts it back.
///
/// Only Mark Up's Done starts a read (iPhone and iPad: the Mac has no Mark Up mode), and only for
/// pen ink Claude has not read (`MarkupPackage.needsReading`). While Claude reads, the note is the
/// normal editable note with its ink and the footer says so. When the whole stream has finished,
/// every grounded edit, expansion, cut, move and typed-out passage is applied against the text as
/// it is then, as one undo step (a change whose paragraph changed meanwhile is skipped), after a
/// History version; suggestions wait for the review and answers are never inserted. The pen marks
/// on the changed paragraphs go; the footer says what was done, with Undo and Review.
extension AppModel {
    /// The footer line for the note at `path` and the read it is about.
    func markupCarryLine(for path: String) -> (id: String, line: MarkupCarryLine)? {
        guard let found = markup.carry(forNote: path) else { return nil }
        return (found.id, found.carry.line)
    }

    /// Done: the note's pen marks Claude has not read go to Claude (nothing for highlighter-only
    /// ink, or pen ink unchanged since its last read).
    func carryOutMarks(onNote path: String) {
        guard let package = markup.storedNoteMarkup(for: path), package.needsReading else { return }
        startMarkupCarry(package)
    }

    /// Hands `package`'s marks to Claude: the line says it reads; the result is carried out when
    /// the stream has finished (now if its note is open, else when the note is next open).
    func startMarkupCarry(_ package: MarkupPackage) {
        markup.cancelCarries(forNote: package.notePath)
        let id = package.id
        var carry = MarkupCarry(package: package, pen: package.penInkFingerprint, phase: .reading)
        var request = markupRevisionRequest()
        #if DEBUG
        // The UI tests' sample ink (`-ecpad.markupTestInk`) is never sent to Claude.
        if UserDefaults.standard.bool(forKey: "ecpad.markupTestInk") { request = nil }
        #endif
        guard let request else {
            carry.phase = .needsKey
            carry.editCount = editor.storage.characterEditCount
            markup.carries[id] = carry
            return
        }
        markup.carries[id] = carry
        let persona = libraryAI.persona
        let controller = markup
        markup.carryTasks[id] = Task { [weak self] in
            let outcome: Result<MarkupRevision, Error>
            do { outcome = .success(try await controller.carryRead(package, request: request, persona: persona)) }
            catch { outcome = .failure(error) }
            guard let self, !Task.isCancelled, self.markup.carries[id]?.phase == .reading else { return }
            self.markup.carryTasks[id] = nil
            switch outcome {
            case .success(let revision): self.markupCarryLanded(id, revision)
            case .failure(let error):
                MarkupController.log.error("marks not read: \(error.localizedDescription, privacy: .public)")
                self.finishMarkupCarry(id, phase: (error as? LibraryAIError) == .noKey ? .needsKey : .failed)
            }
        }
    }

    /// The whole stream has finished: carried out now if its note is open and can take it.
    private func markupCarryLanded(_ id: String, _ revision: MarkupRevision) {
        guard var carry = markup.carries[id] else { return }
        if canCarryOut(carry) { applyMarkupCarry(id, revision) }
        else {
            carry.phase = .landed(revision)
            markup.carries[id] = carry
        }
    }

    private func canCarryOut(_ carry: MarkupCarry) -> Bool {
        openSheet?.path == carry.package.notePath && openSheet?.isTrashed == false && !isOpenSheetDownloading
            && !isMarkingUp && editor.isEditable
    }

    /// The open note: a read that finished while it was elsewhere is carried out now.
    func applyLandedMarkupCarry() {
        guard let path = openSheet?.path, let found = markup.carry(forNote: path),
              case .landed(let revision) = found.carry.phase, canCarryOut(found.carry) else { return }
        applyMarkupCarry(found.id, revision)
    }

    /// Claude's changes in the open note as one undo step (after a History version), then saved;
    /// the pen marks on the paragraphs they changed go in the same turn; the line says what was done.
    private func applyMarkupCarry(_ id: String, _ revision: MarkupRevision) {
        guard var carry = markup.carries[id] else { return }
        let plan = MarkupApply.plan(revision.changes.filter(MarkupCarryOut.appliesItself), package: carry.package,
                                    currentText: editor.text)
        var applied: [MarkupEdit] = []
        if !plan.changes.isEmpty {
            guard snapshotBeforeClaudeEdit(), MarkupApply.applyAll(plan, to: editor) else {
                return finishMarkupCarry(id, phase: .failed)
            }
            applied = plan.changes.map(\.edit)
            flushSave()
        }
        var before: MarkupPackage?
        do {
            // A change whose paragraph changed meanwhile was not carried out: its marks stay unread,
            // so the next Done reads them again against the text as it is then.
            before = try markup.carriedOut(carry.package, pen: carry.pen, changed: Set(applied.map(\.paragraph)),
                                           stamp: plan.conflicts.isEmpty)
        } catch {
            MarkupController.log.error("carried-out marks not cleared: \(error.localizedDescription, privacy: .public)")
        }
        // The shown ink follows in this turn, not the list's next one.
        showNoteMarkupInk()
        let line = MarkupCarryLine.result(applied: applied.count, conflicts: plan.conflicts.count,
                                          answers: revision.changes.filter { $0.kind == .comment }.count,
                                          suggestions: revision.changes.filter(\.isSuggestion).count)
        carry.phase = .done(MarkupCarryResult(revision: revision, applied: Set(applied.map(\.id)),
                                              conflicts: Set(plan.conflicts.map(\.id)), line: line, before: before))
        carry.editCount = editor.storage.characterEditCount
        markup.carries[id] = carry
        if line.fades { fadeMarkupCarryLine(id, carry) }
    }

    private func finishMarkupCarry(_ id: String, phase: MarkupCarry.Phase) {
        guard var carry = markup.carries[id] else { return }
        markup.carryTasks[id] = nil
        carry.phase = phase
        carry.editCount = editor.storage.characterEditCount
        markup.carries[id] = carry
    }

    /// A line with nothing to tap goes by itself after a moment.
    private func fadeMarkupCarryLine(_ id: String, _ carry: MarkupCarry) {
        Task { [weak self] in
            try? await Task.sleep(for: MarkupCarryOut.quietLineDuration)
            guard let self, self.markup.carries[id] == carry else { return }
            self.markup.carries[id] = nil
        }
    }

    /// The line's buttons.
    func markupCarryAction(_ action: MarkupCarryLine.Action, id: String) {
        switch action {
        case .undo: undoMarkupCarry(id)
        case .review: reviewMarkupCarry(id)
        case .tryAgain: retryMarkupCarry(id)
        case .settings:
            markup.carries[id] = nil
            #if os(iOS)
            UserDefaults.standard.set(SettingsPane.claude.rawValue, forKey: SettingsPane.storageKey)
            showSettings = true
            #endif
        }
    }

    /// Undo: the text as it was (while the top undo step is still Claude's) and the marks that were
    /// cleared, unread again.
    func undoMarkupCarry(_ id: String) {
        guard let carry = markup.carries[id], case .done(let result) = carry.phase else { return }
        markup.carries[id] = nil
        if !result.applied.isEmpty {
            guard openSheet?.path == carry.package.notePath, let undo = editor.textView?.undoManager, undo.canUndo,
                  undo.undoActionName == MarkupApply.undoName, editor.storage.characterEditCount == carry.editCount else { return }
            undo.undo()
            flushSave()
        }
        if let before = result.before {
            do { try markup.restoreCarried(before) } catch { report(error, title: "Couldn't Restore Marks") }
            showNoteMarkupInk()
        }
    }

    /// Review: what was done, in the review's usual place (beside the note where it fits, else a sheet).
    func reviewMarkupCarry(_ id: String) {
        guard let carry = markup.carries[id], case .done(let result) = carry.phase else { return }
        markup.carries[id] = nil
        markup.showCarriedOut(result, package: carry.package)
    }

    /// Try Again after a failed read: the marks as stored now.
    func retryMarkupCarry(_ id: String) {
        guard let carry = markup.carries[id], carry.phase == .failed else { return }
        markup.carries[id] = nil
        carryOutMarks(onNote: carry.package.notePath)
    }

    /// The open note was edited: a finished line goes (a read still running stays).
    func markupCarryNoteEdited() {
        guard !markup.carries.isEmpty, let path = openSheet?.path, let found = markup.carry(forNote: path),
              !found.carry.isPending, editor.storage.characterEditCount != found.carry.editCount else { return }
        markup.carries[found.id] = nil
    }

    /// Leaving the note at `path`: its finished line goes (a read still running carries on, and its
    /// result waits for the note).
    func markupCarryLeft(_ path: String) {
        guard let found = markup.carry(forNote: path), !found.carry.isPending else { return }
        markup.carries[found.id] = nil
    }
}
