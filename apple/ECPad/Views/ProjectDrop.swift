import OSLog
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

private let dropLog = Logger(subsystem: "com.eddie.ecpad", category: "drop")

/// Every visible project destination uses the same handler; the surface value keeps source/target
/// coverage explicit without giving any one view its own acceptance rules.
enum ProjectDropTarget: String, CaseIterable, Sendable {
    case sidebarProjectRow
    case itemsArea
    case dropZone
}

enum ProjectDropHandler {
    /// Notes, Finder files and text; on the Mac also a browser's link (`LinkDropProvider`).
    static let acceptedTypes: [UTType] = {
        #if os(macOS)
        [.ecPadNote, .fileURL, .plainText, .url]
        #else
        [.ecPadNote, .fileURL, .plainText]
        #endif
    }()

    static func accepts(_ types: [UTType]) -> Bool {
        types.contains { acceptedTypes.contains($0) }
    }

    @MainActor
    static func perform(_ providers: [NSItemProvider], on target: ProjectDropTarget, model: AppModel,
                        folder: String, keepBoth: Bool) async -> Bool {
        let payload = await NoteDropProvider.decode(providers, model: model)
        #if os(macOS)
        // Neither a note nor a file: one web link is added like Add Link… (a Google Doc becomes a
        // note, a Granola meeting link a meeting, anything else a link item).
        if payload.notes.isEmpty, payload.externalFiles.isEmpty, let link = await LinkDropProvider.link(from: providers) {
            model.addWebLink(folder: folder, urlString: link)
            dropLog.notice("Drop on \(target.rawValue, privacy: .public): one web link.")
            return true
        }
        #endif
        var performed = false
        if !payload.notes.isEmpty {
            performed = model.dropOnProject(payload.notes, folder: folder, keepBoth: keepBoth)
        }
        if !payload.externalFiles.isEmpty {
            performed = await model.addFilesToProject(folder: folder, urls: payload.externalFiles) > 0 || performed
        }
        // Counts only: never a note's path or text.
        dropLog.notice("Drop on \(target.rawValue, privacy: .public): \(providers.count, privacy: .public) providers, \(payload.notes.count, privacy: .public) notes, \(payload.externalFiles.count, privacy: .public) files, performed=\(performed, privacy: .public).")
        return performed
    }
}

@MainActor
enum FolderDropHandler {
    /// A project's types (on the Mac a browser's link among them).
    static let acceptedTypes: [UTType] = ProjectDropHandler.acceptedTypes

    static func perform(_ providers: [NSItemProvider], model: AppModel, group: String) async -> Bool {
        let payload = await NoteDropProvider.decode(providers, model: model)
        #if os(macOS)
        // Neither a note nor a file: a Google Docs or Notion link imports into this folder.
        if payload.notes.isEmpty, payload.externalFiles.isEmpty, let link = await LinkDropProvider.link(from: providers) {
            return await model.importDroppedLink(link, into: group)
        }
        #endif
        // A shared project asks to be added as a new project; other files never land in a folder.
        let packages = payload.externalFiles.filter { ProjectShare.isPackage($0.lastPathComponent) }
        for url in packages { await model.readProjectPackage(url, inboxCopy: nil) }
        return model.dropOnFolder(payload.notes, group: group) || !packages.isEmpty
    }
}

/// Drops on a project (its sidebar row, its list): notes are listed in it, or moved from the
/// project they were dragged from (Option held keeps them in both: the copy cursor); files from
/// the Finder are copied into its folder and listed under Files; on the Mac one web link is added
/// as Add Link… adds it.
struct ProjectDropDelegate: DropDelegate {
    let model: AppModel
    let folder: String
    let target: ProjectDropTarget
    @Binding var targeted: Bool

    /// Option is held (Mac): a drag from another project keeps the note there too.
    static var keepsBoth: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    func validateDrop(info: DropInfo) -> Bool {
        ProjectDropHandler.accepts(ProjectDropHandler.acceptedTypes.filter { info.hasItemsConforming(to: [$0]) })
    }

    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }

    /// Before the drop only `hasItemsConforming` may be asked: on macOS `itemProviders(for:)` starts
    /// receiving the drag's file promises, which AppKit allows only inside `performDrop`; asked
    /// here it raised and AppKit cancelled every drag (2026-10-25, `DropInfoRulesTests`).
    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard info.hasItemsConforming(to: [.ecPadNote]) else { return DropProposal(operation: .copy) }
        guard let item = model.draggedNote else { return DropProposal(operation: .copy) }
        switch model.projectDropOperation(item, onto: folder, keepBoth: Self.keepsBoth) {
        case .add?: return DropProposal(operation: .copy)
        case .move?: return DropProposal(operation: .move)
        case nil: return DropProposal(operation: .forbidden)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        let keepBoth = Self.keepsBoth
        let model = model, folder = folder, target = target
        let providers = info.itemProviders(for: ProjectDropHandler.acceptedTypes)
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            _ = await ProjectDropHandler.perform(providers, on: target, model: model, folder: folder, keepBoth: keepBoth)
        }
        return true
    }
}

#if os(macOS)
/// A Google Docs or Notion link dragged from a browser (its address or a hyperlink: a URL item, or
/// plain text that is one link) onto the Mac's sidebar or note list: it imports
/// (`AppModel.importDroppedLink`); any other link is left alone. Finder files come in only while
/// All is shown (2026-11-18, `AppModel.fileDropGroup`): each lands in All as Open In's “All”
/// (`addDroppedFilesToAll`). Notes are never accepted here, so their drags and the rows' own
/// targets (projects, folders) are untouched.
struct LinkDropDelegate: DropDelegate {
    let model: AppModel
    /// Where the note goes, read at the drop; nil refuses (a project's list keeps its own drops).
    let group: () -> String?
    @Binding var targeted: Bool
    @Binding var fileTargeted: Bool

    /// Before the drop only `hasItemsConforming` (see `ProjectDropDelegate.dropUpdated`).
    static func accepts(_ info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: [.ecPadNote, .fileURL]) && info.hasItemsConforming(to: LinkDropProvider.types)
    }

    /// A browser's link (not just text): what the drop treatment is shown for.
    static func isLink(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.url]) && !info.hasItemsConforming(to: [.ecPadNote, .fileURL])
    }

    /// Finder files (never a note's drag).
    static func isFile(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL]) && !info.hasItemsConforming(to: [.ecPadNote])
    }

    private var takesFiles: Bool { model.fileDropGroup != nil }

    func validateDrop(info: DropInfo) -> Bool { (group() != nil && Self.accepts(info)) || (takesFiles && Self.isFile(info)) }
    func dropEntered(info: DropInfo) {
        targeted = group() != nil && Self.isLink(info)
        fileTargeted = takesFiles && Self.isFile(info)
    }
    func dropExited(info: DropInfo) { targeted = false; fileTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        fileTargeted = false
        let model = model
        if takesFiles && Self.isFile(info) {
            let providers = info.itemProviders(for: [.fileURL])
            guard !providers.isEmpty else { return false }
            Task { @MainActor in await model.addDroppedFilesToAll(providers) }
            return true
        }
        guard let group = group() else { return false }
        let providers = info.itemProviders(for: LinkDropProvider.types)
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            guard let link = await LinkDropProvider.link(from: providers) else { return }
            await model.importDroppedLink(link, into: group)
        }
        return true
    }
}

/// The sidebar and the note list as link (and, while All Notes is shown, file) drop targets (Mac).
struct LinkDropTarget: ViewModifier {
    let model: AppModel
    let group: () -> String?
    /// Draws the drop treatment (“Import as Note”, “Import to Research”, “Add to All Notes”) over the
    /// view while a link or a file is over it.
    var showsOverlay = false
    @State private var targeted = false
    @State private var fileTargeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: LinkDropProvider.types + [.fileURL],
                    delegate: LinkDropDelegate(model: model, group: group, targeted: $targeted, fileTargeted: $fileTargeted))
            .overlay {
                if showsOverlay, fileTargeted {
                    ProjectDropOverlay(label: "Add to \(SidebarView.allNotesTitle)")
                } else if showsOverlay, targeted, let group = group() {
                    ProjectDropOverlay(label: GroupID.isNoFolder(group) ? "Import as Note" : "Import to \((group as NSString).lastPathComponent)")
                }
            }
    }
}
#endif

/// The one drop treatment used by a project's list and overview (and, on the Mac, the note list
/// under a dragged link). It deliberately sits above the whole column so the box, synthesis and
/// empty space read as one generous destination.
struct ProjectDropOverlay: View {
    @Environment(\.theme) private var theme
    let label: String

    init(name: String) { label = "Add to \(name)" }
    init(label: String) { self.label = label }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: theme.drawerRowRadius)
                .inset(by: theme.space3)
                .stroke(theme.textPrimary.color, lineWidth: 1)
            Text(verbatim: label)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .padding(.horizontal, theme.space3)
                .padding(.vertical, theme.space2)
                .background(theme.fieldBg.color, in: Capsule())
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// A project's drop target (its sidebar row or list), with `targeted` while a drag is over it.
    func projectDropTarget(_ model: AppModel, folder: String, target: ProjectDropTarget,
                           targeted: Binding<Bool>) -> some View {
        onDrop(of: ProjectDropHandler.acceptedTypes,
               delegate: ProjectDropDelegate(model: model, folder: folder, target: target, targeted: targeted))
    }
}

/// Add to Project ▸: every project with a checkmark where the note is listed (choosing one adds
/// or takes it off), then New Project… (made with the note in it). Takes the model directly: the
/// menu bar's commands have no SwiftUI environment.
struct AddToProjectMenu: View {
    let model: AppModel
    let sheet: SheetMeta?

    var body: some View {
        Menu("Add to Project") {
            if let sheet {
                ForEach(model.projects) { project in
                    Toggle(model.projectName(project.folder), isOn: Binding(get: { project.contains(sheet.path) },
                                                       set: { _ in model.toggleProject(folder: project.folder, notePath: sheet.path) }))
                }
                if !model.projects.isEmpty { Divider() }
                Button("New Project…") { model.newProject(adding: sheet.path) }
            }
        }
    }
}

/// The projects a note is in, as small muted chips (the note's footer, Note Settings); a click
/// shows the project.
struct ProjectChips: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let path: String

    var body: some View {
        let projects = model.projects(containing: path)
        if !projects.isEmpty {
            HStack(spacing: theme.space2) {
                ForEach(projects) { project in
                    Button { model.openProject(project.folder) } label: {
                        Text(verbatim: model.projectName(project.folder))
                            .lineLimit(1)
                            .padding(.horizontal, theme.space3)
                            .padding(.vertical, theme.space1)
                            .background(theme.fieldBg.color, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("In the project “\(model.projectName(project.folder))”")
                    .accessibilityLabel("Project \(model.projectName(project.folder))")
                }
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Projects")
        }
    }
}

/// Claude's quiet line under a note it filed or moved (2026-11-13): “Filed in Deal · Moved to Work
/// · Undo”, “Moved to Work · Undo” or “Filed in Deal · Undo” (“Oct 16 filed in …” for a legacy
/// journal's passage). Nothing modal; Undo reverses all of it in one step (off the project, back
/// where it was) and Claude never files or moves it again.
struct AutoFiledLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let path: String

    static func text(key: String, path: String, project: String?, folder: String? = nil) -> String {
        var parts: [String] = []
        if let project {
            if key != path, let day = JournalPassages.split(key).day {
                parts.append("\(JournalPassages.title(day: day)) filed in \(project)")
            } else {
                parts.append("Filed in \(project)")
            }
        }
        if let folder { parts.append("Moved to \(folder)") }
        return parts.joined(separator: " · ")
    }

    /// What Undo does, for its tooltip and VoiceOver.
    static func undoHelp(project: String?, folder: String?) -> String {
        let steps = [project.map { "takes this note off “\($0)”" }, folder.map { _ in "moves it back where it was" }].compactMap { $0 }
        return steps.joined(separator: " and ").prefix(1).uppercased() + steps.joined(separator: " and ").dropFirst()
            + "; Claude won't file or move it again"
    }

    var body: some View {
        if let (notice, project, folder) = model.autoFileNotice(for: path) {
            HStack(spacing: theme.space3) {
                Image(systemName: "square.stack")
                    .accessibilityHidden(true)
                Text(verbatim: Self.text(key: notice.key, path: path, project: project?.name, folder: folder))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: "·").accessibilityHidden(true)
                Button { model.undoAutoFile(notice) } label: { Text("Undo").touchTarget() }
                    .buttonStyle(.plain)
                    .fontWeight(.medium)
                    .foregroundStyle(theme.textPrimary.color)
                    .help(Self.undoHelp(project: project?.name, folder: folder))
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(AutoFileNotice.spoken(project: project?.name, folder: folder))
            .accessibilityIdentifier("auto-filed-line")
        }
    }
}
