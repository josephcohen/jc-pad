import SwiftUI

/// Every keyboard shortcut EC Pad adds to the menus, in one table: the menus bind from it,
/// Help › EC Pad Keyboard Shortcuts lists it, and tests check it against the system's own
/// (`reserved`), so a new shortcut can never shadow Find, Close or a text-editing key.
enum AppShortcut: String, CaseIterable, Identifiable {
    case newNote, newProject, todaysJournal, save, sharePDF, print, duplicate, history, importFromLink, addFilesToProject, sendToPersonalOS, sendToNotion, draftWithClaude, voiceMemo
    case toggleSidebar, toggleFocus, notePanel, claude, liveVersion, openBeside, marginNotes, toggleMasterDoc, typewriter, nextFocusUnit, biggerText, smallerText, actualSize, insights, backToNote, goToSidebar, goToNote
    case searchNotes, enhanceSelection, askAboutSelection, comment, highlight
    case bold, italic, code, link, heading1, heading2, heading3, paragraph, insertTable, insertGranola

    var id: String { rawValue }

    /// The menu the command lives in, for the shortcuts window.
    enum Menu: String, CaseIterable { case file = "File", edit = "Edit", view = "View", format = "Format" }

    var title: String {
        switch self {
        case .newNote: "New Note"
        case .newProject: "New Project"
        case .todaysJournal: "Today's Journal Entry"
        case .save: "Save"
        case .sharePDF: "Share PDF"
        case .print: "Print"
        case .duplicate: "Duplicate"
        case .history: "Show History"
        case .importFromLink: "Import from Link"
        case .addFilesToProject: "Add Files to Project"
        case .sendToPersonalOS: "Send to Personal OS"
        case .sendToNotion: "Send to Notion"
        case .draftWithClaude: "Write It Up"
        case .voiceMemo: "Record Voice Memo"
        case .toggleSidebar: "Show or Hide Sidebar"
        case .toggleFocus: "Enter or Exit Focus"
        case .notePanel: "Show or Hide Note Panel"
        case .claude: "Claude"
        case .liveVersion: "Live Version"
        case .openBeside: "Open Beside"
        case .marginNotes: "Show or Hide Margin Notes"
        case .toggleMasterDoc: "Switch My Doc and AI Doc"
        case .typewriter: "Typewriter Scrolling"
        case .nextFocusUnit: "Next Focus Unit"
        case .biggerText: "Make Text Bigger"
        case .smallerText: "Make Text Smaller"
        case .actualSize: "Actual Size"
        case .insights: "Insights"
        case .backToNote: "Back to Note"
        case .goToSidebar: "Go to Sidebar"
        case .goToNote: "Go to Note"
        case .searchNotes: "Search Notes"
        case .enhanceSelection: "Enhance Selection"
        case .askAboutSelection: "Ask About Selection"
        case .comment: "Comment"
        case .highlight: "Highlight or Remove Highlight"
        case .bold: "Bold"
        case .italic: "Italic"
        case .code: "Code"
        case .link: "Link"
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .paragraph: "Paragraph"
        case .insertTable: "Insert Table"
        case .insertGranola: "Insert Granola Meeting"
        }
    }

    var menu: Menu {
        switch self {
        case .newNote, .newProject, .todaysJournal, .save, .sharePDF, .print, .duplicate, .history, .importFromLink, .addFilesToProject, .sendToPersonalOS, .sendToNotion, .draftWithClaude, .voiceMemo: .file
        case .searchNotes, .enhanceSelection, .askAboutSelection, .comment, .highlight: .edit
        case .toggleSidebar, .toggleFocus, .notePanel, .claude, .liveVersion, .openBeside, .marginNotes, .typewriter, .nextFocusUnit, .biggerText, .smallerText, .actualSize,
             .toggleMasterDoc, .insights, .backToNote, .goToSidebar, .goToNote: .view
        case .bold, .italic, .code, .link, .heading1, .heading2, .heading3, .paragraph, .insertTable, .insertGranola: .format
        }
    }

    /// Commands that exist only in the Mac menus.
    var macOnly: Bool {
        switch self {
        case .history, .importFromLink, .addFilesToProject, .sendToPersonalOS, .notePanel, .claude, .liveVersion, .toggleMasterDoc, .insertGranola, .enhanceSelection, .askAboutSelection, .comment, .highlight, .draftWithClaude, .voiceMemo: true
        default: false
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .newNote: "n"
        case .newProject: "n"
        case .todaysJournal: "j"
        case .save: "s"
        case .sharePDF: "p"
        case .print: "p"
        case .duplicate: "d"
        case .history: "y"
        case .importFromLink: "l"
        case .addFilesToProject: "a"
        case .sendToPersonalOS: "p"
        case .sendToNotion: "n"
        case .draftWithClaude: "d"
        case .voiceMemo: "r"
        case .toggleSidebar: "s"
        case .toggleFocus: .return
        case .notePanel: "i"
        case .claude: "a"
        case .liveVersion: "l"
        case .openBeside: "o"
        case .marginNotes: "m"
        case .toggleMasterDoc: "d"
        case .typewriter: "t"
        case .nextFocusUnit: "p"
        case .biggerText: "+"
        case .smallerText: "-"
        case .actualSize: "0"
        case .insights: "i"
        case .backToNote: "["
        case .goToSidebar: .leftArrow
        case .goToNote: .rightArrow
        case .searchNotes: "k"
        case .enhanceSelection: "e"
        case .askAboutSelection: "a"
        case .comment: "m"
        case .highlight: "h"
        case .bold: "b"
        case .italic: "i"
        case .code: "c"
        case .link: "k"
        case .heading1: "1"
        case .heading2: "2"
        case .heading3: "3"
        case .paragraph: "0"
        case .insertTable: "t"
        case .insertGranola: "g"
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .newNote, .save, .print, .duplicate, .searchNotes, .bold, .italic, .biggerText, .smallerText, .actualSize, .backToNote: .command
        case .todaysJournal, .sharePDF, .sendToNotion, .toggleFocus, .code, .link, .insights, .enhanceSelection, .askAboutSelection, .comment, .highlight, .draftWithClaude: [.command, .shift]
        case .newProject, .history, .addFilesToProject, .sendToPersonalOS, .notePanel, .liveVersion, .openBeside, .toggleMasterDoc, .goToSidebar, .goToNote, .paragraph, .insertTable: [.command, .option]
        case .heading1, .heading2, .heading3: [.command, .option, .shift]
        case .toggleSidebar, .claude, .marginNotes, .typewriter, .nextFocusUnit, .insertGranola, .voiceMemo, .importFromLink: [.command, .control]
        }
    }

    /// The shortcut as the menus print it, e.g. "⇧⌘J".
    var display: String { Self.display(key, modifiers) }

    static func display(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch key {
        case .return: s += "↩"
        case .leftArrow: s += "←"
        case .rightArrow: s += "→"
        case .delete: s += "⌫"
        case .escape: s += "⎋"
        case "-": s += "−"
        default: s += String(key.character).uppercased()
        }
        return s
    }

    /// Shortcuts the system, the standard menus or the text view already own. Ours must not
    /// reuse any of them: ⌘J is Find › Jump to Selection, ⇧⌘G Find Previous, ⌘W Close, and
    /// ⌘⌫ deletes to the start of the line while writing.
    static let reserved: [(key: KeyEquivalent, modifiers: EventModifiers, owner: String)] = [
        ("j", .command, "Find › Jump to Selection"),
        ("g", .command, "Find › Find Next"),
        ("g", [.command, .shift], "Find › Find Previous"),
        ("f", .command, "Find › Find"),
        ("f", [.command, .option], "Find › Find and Replace"),
        ("e", .command, "Find › Use Selection for Find"),
        ("w", .command, "File › Close"),
        ("q", .command, "Quit"),
        ("h", .command, "Hide"),
        ("h", [.command, .option], "Hide Others"),
        ("m", .command, "Window › Minimize"),
        ("m", [.command, .option], "Window › Minimize All"),
        (",", .command, "Settings"),
        ("z", .command, "Edit › Undo"),
        ("z", [.command, .shift], "Edit › Redo"),
        ("x", .command, "Edit › Cut"),
        ("c", .command, "Edit › Copy"),
        ("v", .command, "Edit › Paste"),
        ("v", [.command, .option, .shift], "Edit › Paste and Match Style"),
        ("a", .command, "Edit › Select All"),
        (":", .command, "Spelling and Grammar"),
        (";", .command, "Check Spelling"),
        ("f", [.command, .control], "View › Enter Full Screen"),
        (" ", [.command, .control], "Emoji & Symbols"),
        (.delete, .command, "Delete to Beginning of Line"),
        ("/", [.command, .shift], "Help"),
    ]

    /// The table in menu order, for one platform.
    static func listed(mac: Bool) -> [AppShortcut] {
        allCases.filter { mac || !$0.macOnly }
    }
}

extension View {
    /// Bind a menu item to its row in `AppShortcut`.
    func keyboardShortcut(_ shortcut: AppShortcut) -> some View {
        keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    }
}
