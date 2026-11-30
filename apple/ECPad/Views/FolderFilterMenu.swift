import SwiftUI

/// All Notes' folder filter (2026-11-20, `FolderFilter`): one labeled menu in the filter row's
/// chip style, reading “All Folders” or the chosen folder's or theme's name. It lists “All
/// Folders”, the folders (a folder with folders of its own is a submenu, the folder itself first),
/// each with its count, Library AI's Themes as a submenu, then New Folder…. With a folder chosen,
/// a “…” beside it holds that folder's own actions (New Note, New Folder…, Rename…, Move to Trash),
/// the menu its sidebar row had. Takes the model as a stored property: no environment needed.
struct FolderFilterMenu: View {
    let model: AppModel
    @Environment(\.theme) private var theme

    static let identifier = "folder-filter"
    static let actionsIdentifier = "folder-filter-actions"

    var body: some View {
        let chosen = model.scope != .all
        HStack(spacing: theme.space2) {
            Menu {
                FolderFilterMenuItems(model: model)
            } label: {
                HStack(spacing: theme.space2) {
                    Text(verbatim: model.folderFilterTitle).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(theme.glyph(theme.uiSizeXs, .semibold))
                        .accessibilityHidden(true)
                }
                // One weight in both states: the menu sizes its label once, so a bolder chosen
                // title was cut at the capsule's ends.
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle((chosen ? theme.textPrimary : theme.textMuted).color)
                .padding(.horizontal, theme.space3)
                .padding(.vertical, theme.space2)
                .contentShape(Capsule())
                // On the label, not the menu: in a List row (the iPhone) the menu's own element
                // takes the whole row's frame, and a tap at its middle opened nothing.
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Folder")
                .accessibilityValue(model.folderFilterTitle)
                .accessibilityIdentifier(Self.identifier)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            // No outline when chosen (the filter chips' selected look): a menu's label drew it cut
            // at both ends; the folder's name in ink says it is chosen.
            .background(theme.fieldBg.color, in: Capsule())
            .help("Show one folder's notes, or a theme's")
            if let folder = model.folderFilterFolder {
                Menu {
                    FolderFilterFolderActions(model: model, folder: folder)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(theme.glyph(theme.uiSizeSm, .semibold))
                        .foregroundStyle(theme.iconFg.color)
                        .frame(minWidth: theme.minimumHitTarget, minHeight: theme.minimumHitTarget)
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Folder Actions")
                        .accessibilityIdentifier(Self.actionsIdentifier)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Folder actions")
            }
        }
    }
}

/// The filter menu's items: All Folders, the folders, Themes, New Folder….
private struct FolderFilterMenuItems: View {
    let model: AppModel

    var body: some View {
        FolderFilterChoice(model: model, title: FolderFilter.allTitle, scope: .all)
        Divider()
        ForEach(model.folderFilterItems) { item in FolderFilterFolderItem(model: model, item: item) }
        if model.showsAIFolders {
            Menu(FolderFilter.themesTitle) {
                ForEach(model.libraryAI.folders, id: \.id) { folder in
                    let count = model.libraryAI.paths(forFolder: folder.id)?.count ?? 0
                    FolderFilterChoice(model: model, title: "\(folder.name)  \(count)", scope: .aiFolder(folder.id))
                }
                if !model.libraryAI.unsortedPaths.isEmpty {
                    FolderFilterChoice(model: model, title: "\(AIFolder.unsortedName)  \(model.libraryAI.unsortedPaths.count)",
                                       scope: .aiFolder(AIFolder.unsortedID))
                }
            }
        }
        Divider()
        Button(FolderFilter.newFolderTitle) { model.newGroup() }
            .disabled(!model.isUsable)
    }
}

/// One folder: a choice, or (with folders of its own) a submenu that starts with the folder itself.
private struct FolderFilterFolderItem: View {
    let model: AppModel
    let item: FolderFilter.Item

    var body: some View {
        if item.children.isEmpty {
            FolderFilterChoice(model: model, title: item.title, scope: .folder(item.path))
        } else {
            Menu(item.name) {
                FolderFilterChoice(model: model, title: item.title, scope: .folder(item.path))
                Divider()
                ForEach(item.children) { child in FolderFilterFolderItem(model: model, item: child) }
            }
        }
    }
}

/// A menu choice, checked when it is the current filter.
private struct FolderFilterChoice: View {
    let model: AppModel
    let title: String
    let scope: NoteScope

    var body: some View {
        Button {
            model.chooseFolderFilter(scope)
        } label: {
            if model.scope == scope { Label(title, systemImage: "checkmark") } else { Text(verbatim: title) }
        }
    }
}

/// The chosen folder's own actions, as its sidebar row's menu had them.
private struct FolderFilterFolderActions: View {
    let model: AppModel
    let folder: GroupNode

    var body: some View {
        Button("New Note") { model.newSheet(in: folder.path) }
        Button("New Folder…") { model.newGroup(in: folder.path) }
        Divider()
        Button("Rename…") { model.rename(group: folder) }
        Button("Move to Trash", role: .destructive) { model.trash(group: folder) }
    }
}
