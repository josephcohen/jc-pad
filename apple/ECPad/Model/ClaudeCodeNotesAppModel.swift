import Foundation

/// A project's Claude Code notes in the note editor (2026-11-12, “make them editable … work with
/// the markup feature”): one opens like a note (`openProjectItem`), the same `editor`, autosave,
/// history, outside-change rule and Mark Up, while staying Claude's material: its path stays in
/// `<project>/Claude Code/`, its metadata among `snapshot.projectDocuments` (never `sheets`: not
/// listed, searched or indexed), the file is never renamed, and `NoteProvenance` keeps it out of
/// what reads the owner's thinking (the AI Doc reads it as research). Its library entry
/// (`openSheetMeta`) stays nil, so Rename, Move, Pin, Add to Project and Duplicate don't apply.
extension AppModel {
    /// The open note is a project's Claude Code note.
    var isClaudeCodeNoteOpen: Bool { openSheet.map { ClaudeCodeNotes.isNotePath($0.path) } ?? false }

    /// The open Claude Code note as the scan or the last save knows it (title, date).
    var openClaudeCodeNote: SheetMeta? { openSheet.flatMap { claudeCodeNote($0.path) } }

    /// What the scan knows of a note the editor can open: a library note (the Trash included) or
    /// a project's Claude Code note.
    func scannedNote(_ path: String) -> SheetMeta? {
        snapshot.sheets.first { $0.path == path } ?? snapshot.trash.first { $0.path == path } ?? claudeCodeNote(path)
            ?? projectPageDocument(path)
    }

    /// A project's Highlights page (2026-11-12), opened in the editor like a note.
    func projectPageDocument(_ path: String) -> SheetMeta? {
        ProjectHighlightsPage.isPagePath(path) ? snapshot.projectDocuments[path] : nil
    }

    /// A note a markup or a highlight can go back to: a library note outside the Trash, or a
    /// project's Claude Code note.
    func liveNote(_ path: String) -> SheetMeta? {
        if let sheet = snapshot.sheets.first(where: { $0.path == path }), !sheet.isTrashed { return sheet }
        return claudeCodeNote(path)
    }

    /// Opens `path` in the editor: a Claude Code note as its project's item (the scope stays as
    /// it is), any other note as from the drawer.
    func openNote(_ path: String) {
        if let folder = ProjectHighlightsPage.folder(of: path) { return openProjectHighlightsPage(folder) }
        guard let note = claudeCodeNote(path) else { return openFromDrawer(path) }
        openProjectItem(ProjectItem(type: .claudeCode, title: note.title, target: path, subtitle: ClaudeCodeNotes.source,
                                    date: note.mtime))
    }
}
