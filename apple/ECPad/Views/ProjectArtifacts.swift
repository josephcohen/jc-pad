import PDFKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What an artifact card says (pure, tested): a few lines of preview and a short meta line.
/// A note, voice note or meeting: its first words (the shared card preview, `NotePreview`); a link:
/// its summary (host in the meta); a PDF: its page count; a file: its kind and size; a journal
/// passage: its first words.
enum ProjectArtifact {
    /// A copied file or a Claude Code note is also discovered on disk, so unlinking its entry
    /// cannot remove its card. Both card menus use Delete (to Trash, with Undo); other items only
    /// lose their project link.
    enum RemovalAction: Equatable {
        case unlink, trash

        init(_ item: ProjectItem) {
            self = (item.type == .file || item.type == .claudeCode) && item.state == .live ? .trash : .unlink
        }

        var title: String { self == .trash ? "Delete" : "Remove from Project" }
        var role: ButtonRole? { self == .trash ? .destructive : nil }

        @MainActor
        func perform(_ model: AppModel, folder: String, target: String) {
            switch self {
            case .unlink: model.removeFromProject(folder: folder, target: target)
            case .trash: model.trashProjectFile(folder: folder, target: target)
            }
        }
    }

    /// A copied file still in the project can go to Notion as a page holding it (Send to Notion…,
    /// the card's menu and VoiceOver action, `AppModel.sendProjectFileToNotion`); links, notes and
    /// missing files cannot.
    static func sendsToNotion(_ item: ProjectItem) -> Bool { item.type == .file && item.state == .live }

    /// A live note or Claude Code research note in the project can be shared as a clean PDF
    /// (`Share PDF…` in its card menu and VoiceOver actions).
    static func sharesPDF(_ item: ProjectItem) -> Bool { (item.isNote || item.type == .claudeCode) && item.state == .live }

    struct Text: Equatable {
        var preview: String
        var meta: String
    }

    static func text(_ item: ProjectItem, sheet: SheetMeta?, pdfPages: Int? = nil, handwritten: Bool = false,
                     now: Date = Date(), calendar: Calendar = .current) -> Text {
        let date: String
        if let sheet, [.note, .meeting, .voice].contains(item.type), NoteDates.named(path: sheet.path, calendar: calendar) != nil {
            date = NoteDates.card(sheet, now: now, calendar: calendar)
        } else {
            date = item.date.map { NoteDates.card($0, now: now, calendar: calendar) } ?? ""
        }
        guard item.state == .live else { return Text(preview: item.subtitle, meta: date) }
        let words = item.excerpt.isEmpty ? NoteRowText.emptyBody : item.excerpt
        switch item.type {
        case .passage, .claudeCode:
            return Text(preview: words, meta: date)
        case .note, .voice, .meeting:
            // The note's cached excerpt (`MarkdownText.excerpt`): its own words, without a repeated
            // title, a date or byline line or a bare “Summary” (`NotePreview`). The mic or waveform
            // glyph says what a voice note or meeting is.
            return Text(preview: sheet.map { NoteCardItem.preview($0, handwritten: handwritten) } ?? words, meta: date)
        case .link:
            // With a summary: it, and the host. Without one the card says the address once: the
            // date the project added it as the meta, as other cards do, and no preview line unless
            // a page title hides the host (2026-11-14).
            if !item.detail.isEmpty { return Text(preview: item.detail, meta: item.subtitle) }
            guard let added = item.added else { return Text(preview: "", meta: item.subtitle) }
            let preview = item.title == ProjectLinks.webTitle(item.target) ? "" : item.subtitle
            return Text(preview: preview, meta: NoteDates.card(added, now: now, calendar: calendar))
        case .file, .synthesis, .debate:
            if let pdfPages { return Text(preview: "PDF · \(pdfPages) \(pdfPages == 1 ? "page" : "pages")", meta: date) }
            return Text(preview: item.subtitle, meta: date)
        }
    }

    /// Cards per row: one on the iPhone and in a narrow column, two from `twoColumns` points.
    static func columns(width: CGFloat, phone: Bool, twoColumns: CGFloat = Theme.standard.artifactTwoColumnsWidth) -> Int {
        phone || width < twoColumns ? 1 : 2
    }

    /// The card ↑/↓/←/→ move to from `index` (nil: none chosen yet) in a grid of `count` cards.
    static func step(from index: Int?, key: KeyEquivalent, columns: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return key == .upArrow || key == .leftArrow ? count - 1 : 0 }
        let delta = switch key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -columns
        case .downArrow: columns
        default: 0
        }
        return min(max(index + delta, 0), count - 1)
    }

    /// The AI Doc card's lines without its headings and Sources, flattened.
    static func synthesisPreview(_ text: String) -> String {
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("## sources") { break }
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            lines.append(MarkdownText.plain(trimmed))
        }
        return NoteRowText.flat(lines.joined(separator: " "))
    }

    /// What VoiceOver calls an artifact's type.
    static func kindName(_ type: ProjectItem.ItemType) -> String {
        switch type {
        case .passage: "Journal passage"
        case .note: "Note"
        case .meeting: "Meeting"
        case .claudeCode: "Claude Code note"
        case .link: "Link"
        case .file: "File"
        case .voice: "Voice note"
        case .synthesis: "AI Doc"
        case .debate: "Debate"
        }
    }
}

/// First-page thumbnails and page counts of a project's PDFs, cached per file and date.
@MainActor
enum PDFThumbnails {
    struct Entry: @unchecked Sendable { let image: CGImage?; let pages: Int }
    private static var cache: [String: Entry] = [:]

    static func entry(_ url: URL, modified: Date?, height: CGFloat) async -> Entry? {
        let key = url.path + "|" + String(modified?.timeIntervalSince1970 ?? 0)
        if let cached = cache[key] { return cached }
        let entry = await Task.detached(priority: .utility) { render(url, height: height) }.value
        if let entry { cache[key] = entry }
        return entry
    }

    private nonisolated static func render(_ url: URL, height: CGFloat) -> Entry? {
        guard let data = try? MaterializedFile.readIfMaterialized(url), let document = PDFDocument(data: data) else { return nil }
        var image: CGImage?
        if let page = document.page(at: 0) {
            let box = page.bounds(for: .mediaBox)
            let scale = 2 * height / max(box.height, 1)
            let size = CGSize(width: box.width * scale, height: box.height * scale)
            #if os(macOS)
            image = page.thumbnail(of: size, for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            image = page.thumbnail(of: size, for: .mediaBox).cgImage
            #endif
        }
        return Entry(image: image, pages: document.pageCount)
    }
}

/// A project's items as a collection of artifacts (2026-10-17, Eddie: “this should be a collection
/// of artifacts”): a card per item, two to a row from
/// `artifactTwoColumnsWidth` (one on the iPhone); under few cards a dashed drop zone.
struct ProjectArtifactGrid: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout
    let folder: String
    let items: [ProjectItem]
    var people: [String: [String]] = [:]
    let open: (ProjectItem) -> Void
    /// The cards per row now (the column reports it for ↑/↓/←/→).
    @Binding var columns: Int
    @State private var width: CGFloat = 0

    /// Fewer cards than this also show the drop zone.
    static let dropZoneBelow = 4

    var body: some View {
        let count = ProjectArtifact.columns(width: width, phone: phoneLayout, twoColumns: theme.artifactTwoColumnsWidth)
        VStack(alignment: .leading, spacing: theme.space3) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: theme.space3, alignment: .top), count: count),
                      alignment: .leading, spacing: theme.space3) {
                ForEach(items) { item in
                    ProjectArtifactCard(item: item, folder: folder, people: people[item.target] ?? [],
                                        selected: model.isProjectItemSelected(item), evenRows: count > 1) { open(item) }
                        .modifier(ProjectItemDrag(item: item, folder: folder))
                }
            }
            if items.count < Self.dropZoneBelow { ProjectDropZone(folder: folder) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: count, initial: true) { columns = count }
    }

}

/// One artifact: its kind glyph, title, a few lines of preview (a PDF's first page beside them),
/// the date or host, and the item's menu (Kind ▸, Add to Project ▸, Move to Folder ▸, Remove).
struct ProjectArtifactCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout
    @Environment(\.besideAvailable) private var besideAvailable
    let item: ProjectItem
    let folder: String
    var people: [String] = []
    var selected = false
    /// Two to a row: a common minimum height so a row's cards line up (one to a row: as tall as its text).
    var evenRows = true
    let action: () -> Void
    @State private var hovering = false
    @State private var pdf: PDFThumbnails.Entry?
    /// The item `pdf` shows, and a retry for a PDF still downloading.
    @State private var pdfTarget: String?
    @State private var pdfRetry = 0

    private var isMyDoc: Bool { model.projectMyDoc(folder)?.path == item.target }

    /// Who wrote it, as its card shows (gray, Claude's orange, or blue once he edited it).
    private var provenance: CardProvenance {
        NoteProvenance.card(item.type, writtenByClaude: model.isClaudeWritten(item.target),
                            editedByWriter: model.isClaudeEdited(item.target))
    }

    var body: some View {
        let text = ProjectArtifact.text(item, sheet: item.isNote ? model.snapshot.sheets.first { $0.path == item.target } : nil, pdfPages: pdf?.pages,
                                        handwritten: item.isNote && model.hasHandwriting(item.target))
        let label = ProjectArtifact.kindName(item.type) + ": " + DrawerAccessibility.label(item.title, provenance: provenance) + ", "
            + text.preview + (text.meta.isEmpty ? "" : ", " + text.meta)
        card(text, image: pdf?.image)
            .task(id: "\(item.target)|\(item.date?.timeIntervalSinceReferenceDate ?? 0)|\(pdfRetry)") {
                // The thumbnail stays until its replacement is ready; only another item clears it.
                if pdfTarget != item.target { pdf = nil; pdfTarget = item.target }
                guard item.type == .file, item.state == .live, (item.target as NSString).pathExtension.lowercased() == "pdf",
                      let url = model.libraryFileURL(item.target), model.projectFileMetadata(item.target)?.contentAvailable != false else {
                    pdf = nil
                    return
                }
                let loaded = await PDFThumbnails.entry(url, modified: item.date, height: theme.artifactThumbHeight)
                guard !Task.isCancelled else { return }
                pdf = loaded
            }
            // A rescan retries a PDF that has no thumbnail yet (still downloading).
            .onChange(of: model.libraryContentRevision) { if pdf == nil { pdfRetry &+= 1 } }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityAction(named: Text("Open"), open)
            .focusEffectDisabled()
            .onHover { hovering = $0 }
            .help(item.type == .link ? (item.detail.isEmpty ? item.target : item.detail) : item.title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .contextMenu { menu }
            .accessibilityActions {
                if ProjectArtifact.sharesPDF(item) { sharePDFButton }
                if ProjectArtifact.sendsToNotion(item) { notionButton }
                removalButton
            }
    }

    private func open() {
        guard ContextActions.optionHeld else { action(); return }
        if item.isNote || item.type == .claudeCode { model.openBeside(item.target) }
        else if item.type == .file, (item.target as NSString).pathExtension.lowercased() == "pdf" { model.openBesidePDF(item) }
        else { action() }
    }

    private func card(_ text: ProjectArtifact.Text, image: CGImage?) -> some View {
        NoteCard(glyph: ProjectColumn.symbol(item.type), title: item.title, preview: text.preview, meta: text.meta,
                 selected: selected, hovering: hovering,
                 claude: provenance,
                 minHeight: evenRows ? theme.artifactCardMinHeight : nil,
                 titleSize: phoneLayout ? theme.phoneNoteTitleSize : nil, titleWeight: phoneLayout ? .bold : .semibold,
                 titleMuted: item.state != .live) {
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: theme.artifactThumbHeight)
                    .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(theme.mdHr.color, lineWidth: theme.artifactBorderWidth) }
            }
        } capsules: {
            ProjectItemTagChips(folder: folder, item: item, isMyDoc: isMyDoc, people: people)
        }
    }

    @ViewBuilder
    private var sharePDFButton: some View {
        if item.isNote, let sheet = model.snapshot.sheets.first(where: { $0.path == item.target }) {
            Button("Share PDF…") { model.shareNotePDF(sheet) }
                .disabled(!model.canShareNotePDF(sheet) || model.pdfShare.isPreparing)
        } else if item.type == .claudeCode {
            Button("Share PDF…") { model.shareProjectDocumentPDF(item.target) }
                .disabled(!model.canShareProjectDocumentPDF(item.target) || model.pdfShare.isPreparing)
        }
    }

    private var notionButton: some View {
        Button("Send to Notion…") { model.sendProjectFileToNotion(item) }
    }

    private var removalButton: some View {
        let action = ProjectArtifact.RemovalAction(item)
        return Button(action.title, role: action.role) {
            action.perform(model, folder: folder, target: item.target)
        }
    }

    @ViewBuilder
    private var menu: some View {
        if item.isNote, let sheet = model.snapshot.sheets.first(where: { $0.path == item.target }) {
            NoteContextActions(sheet: sheet)
            if ProjectArtifact.sharesPDF(item) { sharePDFButton }
            if !isMyDoc {
                Button("Use as My Doc") { model.useAsProjectMyDoc(sheet.path, folder: folder) }
            }
            Divider()
        } else if item.type == .file || item.type == .claudeCode {
            let beside = ContextActions.projectItem(item.type, extension: (item.target as NSString).pathExtension, beside: besideAvailable)
                .contains(.openBeside)
            if beside {
                // A Claude Code note goes beside editable, as it opens on the left; never on both sides.
                Button("Open Beside") { if item.type == .claudeCode { model.openBeside(item.target) } else { model.openBesidePDF(item) } }
                    .disabled(item.type == .claudeCode && model.openSheet?.path == item.target)
            }
            if ProjectArtifact.sharesPDF(item) { sharePDFButton }
            if ProjectArtifact.sendsToNotion(item) { notionButton }
            if beside || ProjectArtifact.sharesPDF(item) || ProjectArtifact.sendsToNotion(item) { Divider() }
        }
        if item.type == .meeting {
            Button("Open in Granola") { model.openMeetingInGranola(item) }
            Button("Copy Link") { model.copyMeetingLink(item) }
            if model.granola.unfindableMeetingLinks.contains(item.target) {
                Button("Try Again") { model.retryMeetingLink(item) }
            }
            Divider()
        }
        if item.type != .synthesis {
            ProjectTagMenu(model: model, folder: folder, item: item)
            Divider()
            if item.isNote, let sheet = model.snapshot.sheets.first(where: { $0.path == item.target }) {
                AddToProjectMenu(model: model, sheet: sheet)
                MoveNoteMenu(model: model, sheet: sheet)
                Divider()
            }
            removalButton
        }
    }
}

/// One of a project's Items as a `List` row (iPhone, iPad): the artifact card with the note
/// lists' row and swipes (`NoteCardSwipeActions`: a note's own plus Remove, a copied file's
/// Delete, Remove for the rest).
struct ProjectArtifactRow: View {
    @Environment(AppModel.self) private var model
    let item: ProjectItem
    let folder: String
    var people: [String] = []
    let open: () -> Void

    var body: some View {
        let sheet = item.isNote ? model.visibleSheets.first { $0.path == item.target } : nil
        ProjectArtifactCard(item: item, folder: folder, people: people, selected: model.isProjectItemSelected(item),
                            evenRows: false, action: open)
            .modifier(ProjectItemDrag(item: item, folder: folder))
            .modifier(NoteCardSwipeActions(sheet: sheet, project: ProjectSwipeTarget(folder: folder, item: item)))
            .modifier(NoteCardListRow())
    }
}

/// The quiet dashed zone under a project's few cards; a drop target like the project's row.
struct ProjectDropZone: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    var previewTargeted = false
    @State private var targeted = false

    static let text = "Drop PDFs, notes, links or recordings here"

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.artifactCardRadius, style: .continuous)
        Text(Self.text)
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: theme.artifactDropZoneHeight)
            .padding(.horizontal, theme.space4)
            .background { if targeted || previewTargeted { shape.fill(theme.rowHover.color) } }
            .overlay {
                shape.strokeBorder(theme.mdHr.color, style: StrokeStyle(lineWidth: 1, dash: [theme.artifactDropDash, theme.artifactDropDash]))
            }
            .contentShape(shape)
            .projectDropTarget(model, folder: folder, target: .dropZone, targeted: $targeted)
            .accessibilityLabel(Self.text)
    }
}

extension Theme {
    /// A card's fill for its state (nil: none, the surface shows): rowHover / rowHighlight when
    /// hovered / chosen; a card Claude made (`NoteProvenance.card`) is always washed, in orange
    /// (2026-11-16) or, once the writer has edited it, in blue (2026-11-17), a step stronger for
    /// each state.
    func cardFill(selected: Bool, hovering: Bool, claude: CardProvenance) -> ThemeColor? {
        switch claude {
        case .writer: selected ? rowHighlight : hovering ? rowHover : nil
        case .claude: selected ? claudeCardSelected : hovering ? claudeCardHover : claudeCardBg
        case .edited: selected ? claudeEditedCardSelected : hovering ? claudeEditedCardHover : claudeEditedCardBg
        }
    }

    /// A card's hairline: `cardBorder` (`claudeCardBorder`, `claudeEditedCardBorder`), iconFg
    /// (`claudeCardIcon`, `claudeEditedCardIcon`) when chosen.
    func cardStroke(selected: Bool, claude: CardProvenance) -> ThemeColor {
        switch claude {
        case .writer: selected ? iconFg : cardBorder
        case .claude: selected ? claudeCardIcon : claudeCardBorder
        case .edited: selected ? claudeEditedCardIcon : claudeEditedCardBorder
        }
    }

    /// A card's kind glyph.
    func cardGlyph(claude: CardProvenance) -> ThemeColor {
        switch claude {
        case .writer: iconFg
        case .claude: claudeCardIcon
        case .edited: claudeEditedCardIcon
        }
    }
}

extension View {
    /// An artifact card's surface: its state's fill and hairline (`Theme.cardFill` / `cardStroke`).
    func artifactCard(_ theme: Theme, selected: Bool, hovering: Bool = false, claude: CardProvenance = .writer) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.artifactCardRadius, style: .continuous)
        return background(shape.fill(theme.cardFill(selected: selected, hovering: hovering, claude: claude)?.color ?? Color.clear))
            .overlay(shape.strokeBorder(theme.cardStroke(selected: selected, claude: claude).color, lineWidth: theme.artifactBorderWidth))
            .contentShape(shape)
    }
}
