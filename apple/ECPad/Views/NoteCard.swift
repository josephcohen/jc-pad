import SwiftUI
import ImageIO

enum ArtifactThumbnailSide { case leading, trailing }

/// THE note card (2026-10-18, Eddie: “all notes should be like this regardless of the view”): the
/// project Items card, used by every note list on Mac, iPad and iPhone. A kind glyph and bold
/// title, up to two lines of preview, then the date with the tag capsules right after it, on the
/// theme's card fill with a hairline border (`artifactCard`; Claude's orange when Claude made it).
/// Callers supply only the optional thumbnail and the capsules; text grows with Dynamic Type
/// without clipping.
struct NoteCard<Thumbnail: View, Capsules: View>: View {
    @Environment(\.theme) private var theme
    let glyph: String
    let title: String
    let preview: String
    let meta: String
    var selected = false
    var hovering = false
    /// Who wrote it (`NoteProvenance.card`): the writer's grays, Claude's orange card (`claudeCard*`,
    /// 2026-11-16), or blue once the writer edited Claude's note (`claudeEditedCard*`, 2026-11-17).
    var claude: CardProvenance = .writer
    var minHeight: CGFloat? = nil
    var titleSize: CGFloat? = nil
    var titleWeight: Font.Weight = .medium
    var previewSize: CGFloat? = nil
    var titleMuted = false
    var thumbnailSide: ArtifactThumbnailSide = .leading
    let thumbnail: Thumbnail
    let capsules: Capsules

    init(glyph: String, title: String, preview: String, meta: String, selected: Bool = false,
         hovering: Bool = false, claude: CardProvenance = .writer, minHeight: CGFloat? = nil, titleSize: CGFloat? = nil,
         titleWeight: Font.Weight = .medium, previewSize: CGFloat? = nil, titleMuted: Bool = false,
         thumbnailSide: ArtifactThumbnailSide = .leading,
         @ViewBuilder thumbnail: () -> Thumbnail, @ViewBuilder capsules: () -> Capsules) {
        self.glyph = glyph
        self.title = title
        self.preview = preview
        self.meta = meta
        self.selected = selected
        self.hovering = hovering
        self.claude = claude
        self.minHeight = minHeight
        self.titleSize = titleSize
        self.titleWeight = titleWeight
        self.previewSize = previewSize
        self.titleMuted = titleMuted
        self.thumbnailSide = thumbnailSide
        self.thumbnail = thumbnail()
        self.capsules = capsules()
    }

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.noteCardBody()
        #endif
        VStack(alignment: .leading, spacing: theme.space2) {
            HStack(alignment: .firstTextBaseline, spacing: theme.space2) {
                Image(systemName: glyph)
                    .font(theme.glyph(theme.drawerIconSize - 1))
                    .foregroundStyle(theme.cardGlyph(claude: claude).color)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(theme.ui(titleSize ?? theme.uiSize, titleWeight))
                    .foregroundStyle((titleMuted ? theme.textMuted : theme.textPrimary).color)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            // Up to two lines of the note's own words; no line when nothing is left (`NotePreview`).
            if preview.isEmpty {
                thumbnail
            } else {
                HStack(alignment: .top, spacing: theme.space3) {
                    if thumbnailSide == .leading { thumbnail }
                    Text(verbatim: preview)
                        .font(theme.ui(previewSize ?? theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .lineSpacing(theme.space1)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if thumbnailSide == .trailing { thumbnail }
                }
            }
            Spacer(minLength: 0)
            NoteCardFooter(meta: meta) { capsules }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .padding(theme.space4)
        .artifactCard(theme, selected: selected, hovering: hovering, claude: claude)
    }
}

/// The card's last line, one metadata line: the date, then the capsules right after it (under it
/// when narrow). No spacer pushes them right: a note card's `FlowLayout` takes the whole width and
/// starts at the left, a project card's fixed chip did not, so the same chips sat in two places
/// (2026-11-14).
private struct NoteCardFooter<Capsules: View>: View {
    @Environment(\.theme) private var theme
    let meta: String
    @ViewBuilder let capsules: () -> Capsules

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // 12 pt, the gap the spacer used to leave before a note card's chips.
            HStack(alignment: .center, spacing: theme.space4) {
                metaText
                capsules()
            }
            VStack(alignment: .leading, spacing: theme.space2) {
                metaText
                capsules()
            }
        }
    }

    private var metaText: some View {
        Text(verbatim: meta)
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .monospacedDigit()
            .lineLimit(1)
    }
}

/// A note list's header between cards: Pinned (with the only pin), Today, Yesterday, Previous
/// 7 Days, Previous 30 Days, then month and year. iOS uses Apple Notes' small muted section style. In a `List`
/// it is an ordinary row on the page gutter, so it lines up with the cards (no section inset, no
/// divider).
struct NoteDateSectionHeader: View {
    @Environment(\.theme) private var theme
    let title: String
    var pinned = false

    var body: some View {
        HStack(spacing: theme.space2) {
            if pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: Self.size(theme) - 4, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(verbatim: title)
        }
        .font(Self.font(theme))
        .foregroundStyle(Self.color(theme).color)
        .textCase(nil)
        .padding(.top, theme.drawerSectionGap - theme.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .listRowInsets(EdgeInsets(top: theme.space3, leading: theme.pageGutter, bottom: theme.space1, trailing: theme.pageGutter))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// The one section-header style of a note list (the day headers, “Written by Claude”).
    static func font(_ theme: Theme) -> Font { theme.ui(size(theme), .medium) }

    static func size(_ theme: Theme) -> CGFloat {
        #if os(iOS)
        theme.uiSizeSm
        #else
        theme.uiSize
        #endif
    }

    static func color(_ theme: Theme) -> ThemeColor {
        #if os(iOS)
        theme.textMuted
        #else
        theme.textPrimary
        #endif
    }
}

/// A list's cards under their headers, the same in a `List` (iPhone, Home) and the Mac/iPad
/// `LazyVStack`: each header is a row like the cards, so every edge sits on the page gutter and
/// only a list's own title stays pinned.
struct NoteCardSections: View {
    let cards: NoteCardList
    var selectedPath: String? = nil
    var keyboardPath: String? = nil
    let open: (NoteCardItem) -> Void

    var body: some View {
        ForEach(cards.sections) { section in
            if let title = section.title { NoteDateSectionHeader(title: title, pinned: section.pinned) }
            ForEach(section.rows) { entry in
                switch entry {
                case .note(let item): row(item)
                case .file(let file): ListedFileRow(file: file)
                }
            }
        }
    }

    private func row(_ item: NoteCardItem) -> NoteCardRow {
        NoteCardRow(item: item, selected: item.path == selectedPath, keyboardFocused: item.path == keyboardPath) { open(item) }
    }
}

/// One note in any list: the shared `NoteCard` as a button, with the note's menu (right-click,
/// long press), drag, hover, the keyboard ring and, on iOS, the shared swipes
/// (`NoteCardSwipeActions`). VoiceOver reads the title (“, written by Claude”, “…, edited by you”), then date, tags and preview.
struct NoteCardRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout
    let item: NoteCardItem
    var selected = false
    var keyboardFocused = false
    var onHover: ((Bool) -> Void)? = nil
    let action: () -> Void
    @State private var hovering = false

    static func dragItem(for item: NoteCardItem) -> NoteDragItem {
        NoteDragItem(path: item.path, title: item.title)
    }

    var body: some View {
        Button(action: action) {
            NoteCard(glyph: ProjectColumn.symbol(item.type), title: item.title, preview: item.preview, meta: item.date,
                     selected: selected, hovering: hovering,
                     claude: item.provenance,
                     titleSize: phoneLayout ? theme.phoneNoteTitleSize : nil,
                     titleWeight: .medium,
                     previewSize: phoneLayout ? theme.phoneNotePreviewSize : nil, thumbnailSide: .trailing) {
                if let source = item.imageSource { NoteCardThumbnail(source: source, notePath: item.path) }
            } capsules: {
                NoteCardCapsules(item: item)
            }
            .overlay {
                if keyboardFocused {
                    RoundedRectangle(cornerRadius: theme.artifactCardRadius, style: .continuous)
                        .strokeBorder(theme.textPrimary.color, lineWidth: theme.focusRingWidth)
                }
            }
        }
        .buttonStyle(NoteCardButtonStyle(theme: theme))
        .focusEffectDisabled()
        .help(item.title)
        .accessibilityLabel(DrawerAccessibility.label(item.title, provenance: item.provenance))
        .accessibilityValue(([item.date] + item.tags).joined(separator: ", "))
        .accessibilityHint(item.preview)
        .accessibilityAddTraits(DrawerAccessibility.traits(selected: selected))
        .onHover { inside in
            hovering = inside
            onHover?(inside)
        }
        .contextMenu { NoteRowMenu(sheet: item.sheet) }
        .onDrag { Self.dragItem(for: item).itemProvider() } preview: {
            NoteDragPreview(model: model, theme: theme, item: Self.dragItem(for: item))
        }
        .modifier(NoteCardSwipeActions(sheet: item.sheet))
        .modifier(NoteCardListRow())
    }
}

/// A card's row in a `List` (the iPhone and iPad lists, Home, a project's Items): the page gutter,
/// the gap between cards, no row fill and no separator, so the card is the only surface.
struct NoteCardListRow: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: theme.phoneNoteCardInsetY, leading: theme.pageGutter,
                                      bottom: theme.phoneNoteCardInsetY, trailing: theme.pageGutter))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// The card's capsules: “Claude” (“Claude · edited” once he edited it) on a note Claude's ledger
/// marks, the folder (lists that do not name one), the project tags, and up to two people by first name.
private struct NoteCardCapsules: View {
    @Environment(\.theme) private var theme
    let item: NoteCardItem

    var body: some View {
        if item.folder != nil || !item.tags.isEmpty || !item.people.isEmpty || item.claude {
            FlowLayout(spacing: theme.space2, lineSpacing: theme.space2) {
                if item.claude, let tag = DrawerAccessibility.tag(item.provenance) { MutedChip(text: tag, small: true).fixedSize() }
                if let folder = item.folder { MutedChip(text: folder, small: true).fixedSize() }
                ForEach(item.tags, id: \.self) { MutedChip(text: $0, small: true).fixedSize() }
                ForEach(item.people.prefix(2), id: \.self) { name in
                    MutedChip(text: name.split(separator: " ").first.map(String.init) ?? name, small: true).fixedSize()
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Every card swipe, the one source for note lists and a project's Items (and their tests).
enum NoteCardSwipeAction: String, CaseIterable, Identifiable {
    case addToProject, delete, removeFromProject, move, pin

    /// Where the swiped card is.
    enum Context: Equatable {
        /// A note in any note list.
        case note
        /// A live note, meeting or voice note in a project's Items: the note's swipes plus Remove.
        case projectNote
        /// A file the project copied in, or a note Claude Code saved in it. It lives in the
        /// project's folder, so taking its entry off would list it again; Delete (to the Trash,
        /// with Undo) is its way out.
        case projectFile
        /// A project's link or journal passage, or an item gone elsewhere.
        case projectItem
    }

    var id: Self { self }
    var title: String {
        switch self {
        case .addToProject: "Add to Project"
        case .delete: "Delete"
        case .removeFromProject: "Remove"
        case .move: "Move"
        case .pin: "Pin"
        }
    }
    var symbol: String {
        switch self {
        case .addToProject: "square.stack.3d.up"
        case .delete: "trash"
        case .removeFromProject: "minus.circle"
        case .move: "folder"
        case .pin: "pin"
        }
    }

    /// The actions on `edge` in `context`, outermost first (the first trailing one is the full swipe).
    static func actions(_ context: Context, edge: HorizontalEdge) -> [Self] {
        if edge == .leading { return context == .note || context == .projectNote ? [.addToProject] : [] }
        switch context {
        case .note: return [.delete, .move, .pin]
        case .projectNote: return [.delete, .removeFromProject, .move, .pin]
        case .projectFile: return [.delete]
        case .projectItem: return [.removeFromProject]
        }
    }

    /// A project item's context; `hasNote`: its note is in the library (a passage's journal never
    /// counts, so a swipe can't trash or move the whole journal).
    static func context(projectItem item: ProjectItem, hasNote: Bool) -> Context {
        switch (item.type, item.state) {
        case (.note, .live), (.meeting, .live), (.voice, .live): hasNote ? .projectNote : .projectItem
        case (.file, .live), (.claudeCode, .live): .projectFile
        default: .projectItem
        }
    }
}

/// The project item a card's swipes act on: Remove takes it off `folder`; a file's Delete trashes it.
struct ProjectSwipeTarget {
    let folder: String
    let item: ProjectItem
}

/// Native iPhone/iPad swipes from `NoteCardSwipeAction`: a note's Add to Project leading and
/// full-swipe Delete, Move and Pin trailing (in a project also Remove); a project's other items
/// Remove, its files Delete. A no-op on the Mac, which uses the cards' menus.
struct NoteCardSwipeActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// The note (nil: a project's link, file, passage or Claude Code note).
    let sheet: SheetMeta?
    var project: ProjectSwipeTarget? = nil
    @State private var moveOpen = false
    @State private var projectOpen = false

    private var context: NoteCardSwipeAction.Context {
        project.map { NoteCardSwipeAction.context(projectItem: $0.item, hasNote: sheet != nil) } ?? .note
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        let context = context
        content
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                ForEach(NoteCardSwipeAction.actions(context, edge: .leading)) { action in swipeButton(action) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                ForEach(NoteCardSwipeAction.actions(context, edge: .trailing)) { action in swipeButton(action) }
            }
            .confirmationDialog("Move to Folder", isPresented: $moveOpen, titleVisibility: .visible) {
                if let sheet {
                    Button(GroupID.noFolderName) { model.move(sheet, to: GroupID.inbox) }
                        .disabled(GroupID.isNoFolder(sheet.group))
                    ForEach(model.moveTargets, id: \.path) { folder in
                        Button(GroupID.displayPath(folder.path) ?? folder.name) { model.move(sheet, to: folder.path) }
                            .disabled(folder.path == sheet.group)
                    }
                }
            }
            .confirmationDialog("Add to Project", isPresented: $projectOpen, titleVisibility: .visible) {
                if let sheet {
                    ForEach(model.projects) { project in
                        Button((project.contains(sheet.path) ? "✓ " : "") + model.projectName(project.folder)) {
                            model.toggleProject(folder: project.folder, notePath: sheet.path)
                        }
                    }
                    Button("New Project…") { model.newProject(adding: sheet.path) }
                }
            }
        #else
        content
        #endif
    }

    @ViewBuilder
    private func swipeButton(_ action: NoteCardSwipeAction) -> some View {
        switch action {
        case .addToProject:
            Button { projectOpen = true } label: { Label(action.title, systemImage: action.symbol) }
                .tint(theme.textMuted.color)
        case .delete:
            Button(role: .destructive, action: delete) { Label(action.title, systemImage: action.symbol) }
        case .removeFromProject:
            Button {
                if let project { model.removeFromProject(folder: project.folder, target: project.item.target) }
            } label: { Label(action.title, systemImage: action.symbol) }
                .tint(theme.textMuted.color)
        case .move:
            Button { moveOpen = true } label: { Label(action.title, systemImage: action.symbol) }
                .tint(theme.iconFg.color)
        case .pin:
            if let sheet {
                Button { model.togglePin(sheet) } label: {
                    Label(model.isPinned(sheet) ? "Unpin" : action.title,
                          systemImage: model.isPinned(sheet) ? "pin.slash" : action.symbol)
                }
                .tint(theme.iconFg.color)
                .disabled(model.notePins == nil)
            }
        }
    }

    /// A note to the Trash; a project's copied file or Claude Code note to the Trash (both with Undo).
    private func delete() {
        if let project, context == .projectFile { model.trashProjectFile(folder: project.folder, target: project.item.target) }
        else if let sheet { model.moveToTrash(sheet) }
    }
}

/// Keeps a card one surface while keeping the native press feedback.
private struct NoteCardButtonStyle: ButtonStyle {
    let theme: Theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? theme.pressedOpacity : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The note's first image, small and square beside the preview. Decoded once off the main thread
/// and cached (never read while a list lays out); a web image loads like any `AsyncImage`.
private struct NoteCardThumbnail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let source: String
    let notePath: String
    @State private var image: CGImage?

    var body: some View {
        let url = resolved
        Group {
            if let url, !url.isFileURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { theme.rowHighlight.color }
                }
            } else if let image = image ?? url.flatMap(NoteCardThumbnails.cached) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                theme.rowHighlight.color
            }
        }
        .frame(width: theme.phoneNoteThumbnailSize, height: theme.phoneNoteThumbnailSize)
        .clipShape(RoundedRectangle(cornerRadius: theme.phoneNoteThumbnailRadius, style: .continuous))
        .accessibilityHidden(true)
        .task(id: "\(url?.absoluteString ?? "")|\(model.libraryContentRevision)") {
            guard let url, url.isFileURL else { return }
            image = await NoteCardThumbnails.image(url, pixels: Int(theme.phoneNoteThumbnailSize * 3))
        }
    }

    private var resolved: URL? {
        let folder = model.libraryURL?.appendingPathComponent(notePath).deletingLastPathComponent()
        return EditorImages.resolve(source, folder: folder)
    }
}

/// Card thumbnails, decoded in the background and kept by URL.
@MainActor
enum NoteCardThumbnails {
    private static let cache = NSCache<NSURL, CGImage>()

    /// An image already decoded (no file access).
    static func cached(_ url: URL) -> CGImage? { cache.object(forKey: url as NSURL) }

    static func image(_ url: URL, pixels: Int) async -> CGImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let image = await Task.detached(priority: .utility) { decode(url, pixels: pixels) }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    private nonisolated static func decode(_ url: URL, pixels: Int) -> CGImage? {
        guard !MaterializedFile.isPending(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, pixels),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
