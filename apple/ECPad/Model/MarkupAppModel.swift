import Foundation
#if os(macOS)
import AppKit
import PDFKit
#else
import UIKit
#endif

extension AppModel {
    #if os(iOS)
    /// The note bar's Done: ends editing in whichever note has the keyboard, the Open Beside note
    /// included. A tap on the text begins editing (there is no Edit, 2026-11-20).
    func doneEditingNote() {
        // The Pencil's tools showing: Done puts them away (the next stroke brings them back).
        if handwriting.toolsShown { hideHandwritingTools() }
        else if besideEditorIsFirstResponder { besideEditor.endEditing() }
        else if editorIsFirstResponder { editor.endEditing() }
    }

    /// The note bar shows Done while either note is being edited or the Pencil's tools show.
    var anyEditorIsFirstResponder: Bool { editorIsFirstResponder || besideEditorIsFirstResponder || handwriting.toolsShown }
    #endif

    /// The Markup sheet closed: open the copy it chose, or the Import to Annotate sheet its button
    /// asked for, now that no sheet is on screen.
    func markupInboxDismissed() {
        markup.openAfterInbox()
        #if os(iOS)
        if importAfterMarkupInbox {
            importAfterMarkupInbox = false
            showAnnotateImport = true
        }
        #endif
    }

    #if os(iOS)
    /// The Markup screen's Import to Annotate: close it, then (on its dismissal) the import sheet.
    func importToAnnotateFromMarkupInbox() {
        importAfterMarkupInbox = true
        markup.showInbox = false
    }
    #endif

    /// The open note can be marked up: a live note (not in the Trash) whose text is loaded.
    var canMarkUpCurrentNote: Bool {
        isUsable && openSheet != nil && openSheet?.isTrashed == false && editor.isEditable && !isMarkingUp
    }

    /// Whether the app shows dark now (Settings' Light/Dark, else the system's).
    var showsDarkAppearance: Bool {
        switch themeMode {
        case .dark: return true
        case .light: return false
        default:
            #if os(macOS)
            return NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            #else
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            return (window?.traitCollection ?? UITraitCollection.current).userInterfaceStyle == .dark
            #endif
        }
    }

    /// A note copy drawn like the editor: the writer's typography, in the appearance shown now
    /// (a printed copy is always light).
    func markupEditorStyle(dark: Bool? = nil) -> (theme: Theme, dark: Bool) {
        (Theme.standard.with(typography), dark ?? showsDarkAppearance)
    }

    /// Mark Up: on iPhone and iPad the note itself, in the editor, under a Pencil layer
    /// (`beginMarkUp`); the Mac makes a numbered copy for the inbox (its Print for Markup… prints one).
    func markUpCurrentNote() {
        #if os(iOS)
        beginMarkUp()
        #else
        guard isUsable, let path = openSheet?.path, openSheet?.isTrashed == false else { return }
        flushSave()
        do {
            _ = try markup.create(notePath: path, text: editor.text, editor: markupEditorStyle())
            markup.showInbox = true
        } catch { report(error, title: "Couldn't Make Markup Copy") }
        #endif
    }

    func printCurrentNoteForMarkup() {
        guard isUsable, let path = openSheet?.path, openSheet?.isTrashed == false else { return }
        flushSave()
        do {
            let package = try markup.create(notePath: path, text: editor.text, editor: markupEditorStyle(dark: false))
            guard let url = markup.pdfURL(package) else { return }
            #if os(macOS)
            guard !MaterializedFile.isPending(url), let document = PDFDocument(url: url) else { throw CocoaError(.fileReadCorruptFile) }
            let view = PDFView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
            view.document = document
            NSPrintOperation(view: view).run()
            #else
            markup.selected = nil
            let controller = UIPrintInteractionController.shared
            controller.printingItem = url
            controller.present(animated: true)
            #endif
        } catch { report(error, title: "Couldn't Print Markup Copy") }
    }

    func readMarkup(_ package: MarkupPackage) {
        guard !package.isDocument else { return }   // an imported PDF has no note for Claude to edit
        guard let request = AIRouter().vision(for: .markupRevision) else {
            report(LibraryAIError.noKey, title: "Couldn't Read Markup")
            return
        }
        Task {
            await markup.read(package, request: request, persona: libraryAI.persona)
            #if os(macOS)
            if markup.reviewPackage != nil { showMarkupReview() }
            #endif
        }
    }

    func reviseMarkup(_ package: MarkupPackage) {
        guard !package.isDocument else { return }
        guard let request = markupRevisionRequest() else {
            markup.needsClaudeKey = true
            markup.reviewIsCarriedOut = false
            markup.reviewPackage = package
            markup.selected = nil
            #if os(macOS)
            showMarkupReview()
            #endif
            return
        }
        markup.revise(package, request: request, persona: libraryAI.persona) { [weak self] in
            #if os(macOS)
            self?.showMarkupReview()
            #endif
        }
    }

    @discardableResult
    func acceptMarkupEdit(_ edit: MarkupEdit, package: MarkupPackage) -> Bool {
        if openSheet?.path != package.notePath { selectedSheet = package.notePath }
        guard openSheet?.path == package.notePath else { markup.conflicts.insert(edit.id); return false }
        guard edit.kind != .comment else {
            markup.accepted.insert(edit.id)
            finishMarkupIfDecided(package)
            return true
        }
        let plan = MarkupApply.plan([edit], package: package, currentText: editor.text,
                                    selectedSuggestions: markup.selectedSuggestions)
        guard let change = plan.changes.first, plan.conflicts.isEmpty else {
            markup.conflicts.insert(edit.id)
            return false
        }
        let caret = change.range.location + (change.replacement as NSString).length
        editor.replace(change.range, with: change.replacement, selecting: NSRange(location: caret, length: 0), undoName: "Apply Markup")
        markup.accepted.insert(edit.id)
        finishMarkupIfDecided(package)
        return true
    }

    func acceptAllMarkup() {
        guard let package = markup.reviewPackage else { return }
        if openSheet?.path != package.notePath { selectedSheet = package.notePath }
        guard openSheet?.path == package.notePath else { return }
        // Not a card already in the note (accepted, or carried out at Mark Up's Done): planned again
        // its words would be gone and it would read as a conflict.
        let eligible = markup.proposals.filter {
            !markup.rejected.contains($0.id) && !markup.conflicts.contains($0.id) && !markup.accepted.contains($0.id) &&
            (!$0.isSuggestion || markup.selectedSuggestions.contains($0.id))
        }
        let plan = MarkupApply.plan(eligible, package: package, currentText: editor.text,
                                    selectedSuggestions: markup.selectedSuggestions)
        markup.conflicts.formUnion(plan.conflicts.map(\.id))
        MarkupApply.applyAll(plan, to: editor)
        markup.accepted.formUnion(eligible.filter { !markup.conflicts.contains($0.id) }.map(\.id))
        flushSave()
        finishMarkupIfDecided(package)
    }

    func rejectMarkupEdit(_ edit: MarkupEdit) {
        markup.rejected.insert(edit.id)
        if let package = markup.reviewPackage { finishMarkupIfDecided(package) }
    }

    private func finishMarkupIfDecided(_ package: MarkupPackage) {
        let decisions = markup.accepted.union(markup.rejected).union(markup.conflicts)
        let required = Set(markup.proposals.filter { !$0.isSuggestion || markup.selectedSuggestions.contains($0.id) }.map(\.id))
        guard required.isSubset(of: decisions), !markup.isReading else { return }
        do {
            // A live-editor markup is its note's (2026-11-13): it stays, never applied, so it is
            // never hidden or cleaned up. A Mac or paper copy is done with and goes after 30 days.
            if !package.isOverlay { try markup.markApplied(package) }
            markup.result = "Applied \(markup.accepted.count) of \(required.count) changes"
        } catch { report(error, title: "Couldn't Finish Markup") }
    }

    func closeMarkupReview() {
        markup.cancelReading()
        markup.reviewPackage = nil
        markup.reviewIsCarriedOut = false
        #if os(macOS)
        closeDraftPane()
        #endif
    }

    func discardMarkup(_ package: MarkupPackage) {
        do { try markup.discard(package) }
        catch { report(error, title: "Couldn't Discard Markup") }
    }
}
