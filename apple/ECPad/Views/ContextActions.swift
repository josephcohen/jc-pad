import SwiftUI
#if os(macOS)
import AppKit
#endif

enum ContextAction: Equatable { case openBeside, liveVersion }

extension EnvironmentValues {
    /// Open Beside can show here: always on the Mac; on iOS only at regular width (the iPad and
    /// the unfolded iPhone Duo: the split), never in the iPhone's stack (`phoneLayout`).
    var besideAvailable: Bool {
        #if os(macOS)
        true
        #else
        !phoneLayout
        #endif
    }
}

/// Pure menu policy shared by rows, cards and search, so links/ordinary files can never acquire
/// note actions and the iPhone (compact width) can never acquire Open Beside. `beside`: the
/// window is wide enough for two documents (`besideAvailable`).
enum ContextActions {
    static var optionHeld: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    static func note(beside: Bool) -> [ContextAction] { beside ? [.openBeside, .liveVersion] : [.liveVersion] }

    static func projectItem(_ type: ProjectItem.ItemType, extension ext: String, beside: Bool) -> [ContextAction] {
        switch type {
        case .note, .meeting, .voice, .passage:
            note(beside: beside)
        case .file where ext.lowercased() == "pdf" && beside, .claudeCode where beside:
            [.openBeside]
        default:
            []
        }
    }
}

/// The two navigation actions every actual note menu starts with. Live is shared with iPhone;
/// Open Beside shows where two documents fit (the Mac, wide iOS).
struct NoteContextActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.besideAvailable) private var besideAvailable
    let sheet: SheetMeta

    var body: some View {
        if besideAvailable {
            Button("Open Beside") { model.openBeside(sheet.path) }
                .disabled(model.openSheet?.path == sheet.path)
        }
        Button("Live Version") { model.openLiveVersion(for: sheet.path) }
        Divider()
    }
}
