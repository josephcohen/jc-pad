import SwiftUI

/// A book (EPUB) among a folder's or All's notes by date (`ListedFileRow`): its cover, title,
/// author and how far read; it opens the reader. Not a note: not counted, searched or read by Library AI.
struct FolderBookCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.phoneLayout) private var phoneLayout
    let file: Project.File
    @State private var hovering = false
    @State private var info: BookCardInfo?

    /// The card's quiet line: how far read, or that it is opening / still downloading. Pure.
    nonisolated static func meta(progress: Double?, opening: Bool, available: Bool) -> String {
        if opening { return "Opening…" }
        if !available { return "Downloading from iCloud…" }
        guard let progress, progress > 0 else { return "Not started" }
        return progress >= 0.995 ? "Finished" : "\(max(1, Int((progress * 100).rounded())))% read"
    }

    var body: some View {
        let title = info?.title ?? (file.name as NSString).deletingPathExtension
        let state = info.flatMap { $0.bookID.isEmpty ? nil : model.books.state($0.bookID) }
        let meta = Self.meta(progress: state?.progress, opening: model.books.opening == file.path, available: file.contentAvailable)
        let preview = info?.error ?? info?.author ?? ""
        Button { model.openBook(file.path) } label: {
            NoteCard(glyph: "book.closed", title: title, preview: preview, meta: meta, selected: model.books.reader?.path == file.path,
                     hovering: hovering, titleSize: phoneLayout ? theme.phoneNoteTitleSize : nil,
                     titleWeight: phoneLayout ? .bold : .semibold, thumbnailSide: .trailing) {
                BookCoverThumbnail(image: info?.cover)
            } capsules: { EmptyView() }
        }
        .buttonStyle(.plain)
        .disabled(!file.contentAvailable)
        .onHover { hovering = $0 }
        .task(id: "\(file.path)|\(file.modified?.timeIntervalSinceReferenceDate ?? 0)|\(file.contentAvailable)") {
            guard file.contentAvailable, let url = model.libraryFileURL(file.path) else { return }
            let loaded = await BookCatalog.shared.info(url, modified: file.modified, thumbnailHeight: theme.artifactThumbHeight)
            guard !Task.isCancelled else { return }
            info = loaded
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([ "Book: \(title)", preview, meta ].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("book-card")
        .accessibilityAction { model.openBook(file.path) }
        .contextMenu {
            Button("Open", systemImage: "book") { model.openBook(file.path) }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { model.trashFolderPDF(file.path) }
        }
        .accessibilityActions {
            Button("Delete", role: .destructive) { model.trashFolderPDF(file.path) }
        }
    }
}

/// The cover, its height a PDF card's thumbnail; a book glyph while there is none.
private struct BookCoverThumbnail: View {
    @Environment(\.theme) private var theme
    let image: CGImage?

    var body: some View {
        if let image {
            Image(decorative: image, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: theme.artifactThumbHeight)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(theme.mdHr.color, lineWidth: theme.artifactBorderWidth) }
        }
    }
}
