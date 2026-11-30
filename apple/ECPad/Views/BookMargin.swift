import PencilKit
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The writing margin beside the page (2026-11-11). iPhone and iPad: a PencilKit canvas the
/// height of the page; ink is kept as notes anchored to the line it was written beside (strokes
/// written together are one note), so when the text reflows each note is drawn beside its line
/// again. Finger draws until the first Pencil touch on an iPhone, then Pencil only
/// (`PencilInputPolicy`). Every platform: typed notes as quiet cards at their lines, Add Note at
/// the bottom; the Mac shows ink written elsewhere as pictures.
struct BookMarginColumn: View {
    @Environment(\.theme) private var theme
    let reader: BookReader
    let width: CGFloat
    let onEdit: (BookMarginNote) -> Void
    let onAdd: () -> Void
    @State private var placements: [String: CGFloat] = [:]

    var body: some View {
        ZStack(alignment: .topLeading) {
            #if os(iOS)
            BookMarginCanvas(reader: reader, width: width, placements: placements)
            #else
            BookMarginInkPictures(reader: reader, width: width, placements: placements)
            #endif
            BookMarginCards(reader: reader, placements: placements, onEdit: onEdit)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) { BookMarginAddButton(action: onAdd) }
        .overlay(alignment: .leading) { Rectangle().fill(theme.mdHr.color).frame(width: theme.artifactBorderWidth) }
        .task(id: "\(reader.spine)|\(reader.page)|\(reader.ready)|\(reader.positionRevision)|\(reader.marginRevision)|\(reader.pages)") {
            guard reader.ready else { return }
            placements = await reader.marginPlacements()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Margin")
        .accessibilityIdentifier("book-margin")
    }
}

private struct BookMarginAddButton: View {
    @Environment(\.theme) private var theme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Add Note", systemImage: "plus")
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .padding(.vertical, theme.space3)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("book-margin-add")
    }
}

/// Typed notes at their lines, pushed down so none overlap.
private struct BookMarginCards: View {
    @Environment(\.theme) private var theme
    let reader: BookReader
    let placements: [String: CGFloat]
    let onEdit: (BookMarginNote) -> Void

    var body: some View {
        let notes = reader.state.marginNotes.filter { $0.text?.isEmpty == false && placements[$0.id] != nil }
        let estimate = theme.uiSizeSm * 1.4 * CGFloat(theme.bookMarginNoteLines) / 2 + theme.space5
        let tops = BookMarginInk.stacked(notes.map { (placements[$0.id] ?? 0, estimate) })
        ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
            BookMarginCard(note: note) { onEdit(note) }
                .padding(.horizontal, theme.space3)
                .offset(y: tops[index])
        }
    }
}

private struct BookMarginCard: View {
    @Environment(\.theme) private var theme
    let note: BookMarginNote
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: note.text ?? "")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(theme.bookMarginNoteLines)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(theme.space3)
                .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.answerBlockBg.color))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Margin note: \(note.text ?? "")")
        .accessibilityHint("Edits the note")
        .accessibilityIdentifier("book-margin-note")
    }
}

/// Writing or editing a typed margin note; empty text removes it.
struct BookNoteEditor: View {
    @Environment(\.theme) private var theme
    let note: BookMarginNote
    let save: (String) -> Void
    let delete: () -> Void
    let cancel: () -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(note: BookMarginNote, save: @escaping (String) -> Void, delete: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.note = note
        self.save = save
        self.delete = delete
        self.cancel = cancel
        _text = State(initialValue: note.text ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: theme.space4) {
                Text(verbatim: "“\(note.anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines))…”")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(2)
                TextEditor(text: $text)
                    .font(theme.ui(theme.uiSize + 2))
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(theme.space3)
                    .background(RoundedRectangle(cornerRadius: theme.radiusLg).fill(theme.fieldBg.color))
                    .accessibilityIdentifier("book-note-text")
                if note.text?.isEmpty == false {
                    Button("Delete Note", role: .destructive, action: delete)
                }
            }
            .padding(theme.space5)
            .navigationTitle(note.text?.isEmpty == false ? "Margin Note" : "New Margin Note")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(text) }.accessibilityIdentifier("book-note-save")
                }
            }
        }
        .tint(theme.accent.color)
        .frame(minWidth: 360, idealWidth: 420, minHeight: 300, idealHeight: 360)
        .onAppear { focused = true }
    }
}

// MARK: Ink

extension BookMarginNote {
    /// The note's ink placed on this page: its line at `top`, scaled into a margin of `width`.
    func placedDrawing(top: CGFloat, width: CGFloat) -> PKDrawing? {
        guard let drawing, let ink = try? PKDrawing(data: drawing) else { return nil }
        let scale = BookMarginInk.scale(noteWidth: self.width, marginWidth: width)
        return ink.transformed(using: CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: 0, y: top)))
    }
}

#if os(iOS)
/// The margin's PencilKit canvas. The ink on it is this page's notes, placed at their lines; a
/// second after the last stroke (and before any turn, reflow or close) it is read back into
/// notes: strokes grouped top to bottom, each group anchored to the line beside its top.
private struct BookMarginCanvas: UIViewRepresentable {
    let reader: BookReader
    let width: CGFloat
    let placements: [String: CGFloat]

    func makeCoordinator() -> Coordinator { Coordinator(reader: reader) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 2.5)
        canvas.delegate = context.coordinator
        canvas.accessibilityLabel = "Writing margin"
        let watcher = PencilTouchWatcher { [weak coordinator = context.coordinator] in coordinator?.pencilSeen() }
        canvas.addGestureRecognizer(watcher)
        context.coordinator.canvas = canvas
        context.coordinator.applyPolicy()
        reader.flushMargin = { [weak coordinator = context.coordinator] in await coordinator?.commit() }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.reader = reader
        context.coordinator.place(placements: placements, width: width)
    }

    /// The margin hidden (or the reader closing) with ink not yet kept: keep it now.
    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        Task { @MainActor in
            if await coordinator.commit() { coordinator.reader.saveNow() }
        }
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var reader: BookReader
        /// Held strongly: a commit after the view is gone still reads its ink.
        var canvas: PKCanvasView?
        /// Which note each placed stroke came from (by its creation date).
        private var owners: [Date: String] = [:]
        /// The ink notes shown on this page now (replaced whole by a commit).
        private var shown: Set<String> = []
        private var placedKey = ""
        private var programmatic = false
        private var dirty = false
        private var pending: Task<Void, Never>?
        private var sawPencil = false
        private var width: CGFloat = 0

        init(reader: BookReader) { self.reader = reader }

        /// Draws this page's notes at their lines (unless unsaved ink is on the canvas).
        func place(placements: [String: CGFloat], width: CGFloat) {
            self.width = width
            let notes = reader.state.marginNotes.filter { $0.hasInk && placements[$0.id] != nil }
            let key = notes.map { "\($0.id)@\(Int(placements[$0.id] ?? 0)):\($0.modified.timeIntervalSince1970)" }.joined(separator: ",")
                + "|\(Int(width))"
            guard key != placedKey, !dirty, let canvas else { return }
            placedKey = key
            var drawing = PKDrawing()
            owners = [:]
            for note in notes {
                guard let top = placements[note.id], let placed = note.placedDrawing(top: top, width: width) else { continue }
                for stroke in placed.strokes { owners[stroke.path.creationDate] = note.id }
                drawing.append(placed)
            }
            shown = Set(notes.map(\.id))
            programmatic = true
            canvas.drawing = drawing
            programmatic = false
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !programmatic else { return }
            dirty = true
            pending?.cancel()
            pending = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                await self?.commit()
            }
        }

        /// The canvas's ink back into notes, each anchored to the line beside its top. True when
        /// there was unsaved ink.
        @discardableResult
        func commit() async -> Bool {
            pending?.cancel()
            guard dirty, let canvas else { return false }
            dirty = false
            let strokes = canvas.drawing.strokes
            var notes: [BookMarginNote] = []
            let now = Date()
            for group in BookMarginInk.groups(strokes.map(\.renderBounds)) {
                let members = group.map { strokes[$0] }
                let bounds = members.map(\.renderBounds).reduce(CGRect.null) { $0.union($1) }
                let line: (anchor: BookTextAnchor, top: CGFloat)?
                if let found = await reader.line(at: bounds.minY) { line = found } else { line = await reader.noteAnchor() }
                guard let line else { continue }
                let id = members.lazy.compactMap { self.owners[$0.path.creationDate] }.first ?? UUID().uuidString
                let existing = reader.state.marginNotes.first { $0.id == id }
                let ink = PKDrawing(strokes: members).transformed(using: CGAffineTransform(translationX: 0, y: -line.top))
                notes.append(BookMarginNote(id: id, anchor: line.anchor, chapter: reader.chapterTitle, text: nil,
                                            drawing: ink.dataRepresentation(), width: Double(width), height: Double(bounds.height),
                                            created: existing?.created ?? now, modified: now))
                for stroke in members { owners[stroke.path.creationDate] = id }
            }
            reader.setMarginNotes(notes, replacing: shown)
            shown = Set(notes.map(\.id))
            return true
        }

        func pencilSeen() {
            guard !sawPencil else { return }
            sawPencil = true
            applyPolicy()
        }

        func applyPolicy() {
            switch PencilInputPolicy.make(isPad: UIDevice.current.userInterfaceIdiom == .pad, sawPencil: sawPencil) {
            case .anyInput: canvas?.drawingPolicy = .anyInput
            case .pencilOnly: canvas?.drawingPolicy = .pencilOnly
            }
        }
    }
}

/// Notices an Apple Pencil touch without taking part (it never recognizes).
private final class PencilTouchWatcher: UIGestureRecognizer {
    private let seen: () -> Void

    init(_ seen: @escaping () -> Void) {
        self.seen = seen
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touches.contains(where: { $0.type == .pencil }) { seen() }
        state = .failed
    }
}
#else
/// The Mac draws ink written on an iPhone or iPad as pictures beside their lines.
private struct BookMarginInkPictures: View {
    @Environment(\.colorScheme) private var colorScheme
    let reader: BookReader
    let width: CGFloat
    let placements: [String: CGFloat]

    var body: some View {
        ForEach(reader.state.marginNotes.filter { $0.hasInk && placements[$0.id] != nil }) { note in
            if let top = placements[note.id], let image = picture(note) {
                Image(nsImage: image)
                    .offset(y: top)
                    .accessibilityLabel("Handwritten margin note")
            }
        }
    }

    private func picture(_ note: BookMarginNote) -> NSImage? {
        guard let placed = note.placedDrawing(top: 0, width: width) else { return nil }
        let bounds = placed.bounds.union(CGRect(x: 0, y: 0, width: 1, height: 1))
        var image: NSImage?
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            image = placed.image(from: CGRect(x: 0, y: 0, width: width, height: bounds.maxY), scale: 2)
        }
        return image
    }
}
#endif
