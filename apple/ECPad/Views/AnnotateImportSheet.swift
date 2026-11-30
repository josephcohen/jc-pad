import SwiftUI
import UniformTypeIdentifiers

/// Import to Annotate (iPhone and iPad): a PDF or a picture from Files, or a link (a Notion page, a
/// Google Doc or a Google Slides deck). A PDF, a picture (as a one-page PDF of it) or a deck opens
/// in the annotator as a copy; a Notion page
/// becomes a note and opens in Mark Up with Pencil; a Google Doc becomes a note and opens to
/// read and edit. Errors stay in the sheet, under what caused them.
struct AnnotateImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var link = ""
    @State private var choosingPDF = false
    @State private var working: Work?
    @State private var error: String?

    enum Work { case pdf, picture, notion, googleDoc, slides, book }

    /// Offscreen previews pin the sheet mid-import or showing an error.
    init(previewWorking: Work? = nil, previewError: String? = nil, previewLink: String = "") {
        _working = State(initialValue: previewWorking)
        _error = State(initialValue: previewError)
        _link = State(initialValue: previewLink)
    }

    var body: some View {
        NavigationStack {
            Form {
                AnnotateImportPDFSection(working: working) { choosingPDF = true }
                AnnotateImportLinkSection(link: $link, working: working, submit: importLink)
                AnnotateImportStatus(working: working, error: error)
            }
            .formStyle(.grouped)
            .navigationTitle("Import to Annotate")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.showAnnotateImport = false }
                        .accessibilityIdentifier("annotate-import-cancel")
                }
            }
        }
        .font(theme.ui(theme.uiSize))
        .tint(theme.accent.color)   // monochrome: a sheet does not inherit the shell's tint
        .frame(minWidth: 360, idealWidth: 420, minHeight: 360)
        .fileImporter(isPresented: $choosingPDF, allowedContentTypes: [.pdf, .image, .epub]) { result in
            switch result {
            case .success(let url) where BookStore.isBookFile(url.lastPathComponent): importBook(url)
            case .success(let url): importPDF(url)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private func importPDF(_ url: URL) {
        error = nil
        working = AnnotatableFile.kind(of: url.lastPathComponent) == .picture ? .picture : .pdf
        Task {
            defer { working = nil }
            do {
                let package = try await model.importPDFToAnnotate(from: url)
                model.finishAnnotateImport(.document(package))
            } catch { self.error = error.localizedDescription }
        }
    }

    /// An EPUB goes to the library's Books folder and opens in the reader; a copy-protected one
    /// says so here.
    private func importBook(_ url: URL) {
        error = nil
        working = .book
        Task {
            defer { working = nil }
            do {
                let path = try await model.importBook(from: url)
                model.finishAnnotateImport(.book(path))
            } catch { self.error = error.localizedDescription }
        }
    }

    /// One field, routed by the link: a Google Slides deck opens as a PDF copy, a Notion page or a
    /// Google Doc becomes a note; anything else says what the field takes (no network involved).
    private func importLink() {
        guard working == nil else { return }
        error = nil
        let pasted = link
        switch AnnotateImport.linkKind(pasted) {
        case .unsupported:
            error = AnnotateImportError.unsupportedLink.localizedDescription
        case .googleSlides:
            working = .slides
            Task {
                defer { working = nil }
                do {
                    let package = try await model.importGoogleSlides(link: pasted)
                    model.finishAnnotateImport(.document(package))
                } catch { self.error = AnnotateImportError.from(error).localizedDescription }
            }
        case .googleDoc:
            working = .googleDoc
            Task {
                defer { working = nil }
                do {
                    try await model.importGoogleDoc(link: pasted, project: model.newNoteProject)
                    model.finishAnnotateImport(.openNote)
                } catch { self.error = AnnotateImportError.from(error).localizedDescription }
            }
        case .notion:
            working = .notion
            Task {
                defer { working = nil }
                do {
                    try await model.importNotionPage(link: pasted, project: model.newNoteProject)
                    model.finishAnnotateImport(.markUpOpenNote)
                } catch { self.error = AnnotateImportError.from(error).localizedDescription }
            }
        }
    }
}

extension AnnotateImportSheet.Work {
    /// What an import says while it works: this sheet, the Mac's Import from Link and a link
    /// dropped on the Mac.
    var progress: String {
        switch self {
        case .pdf: "Importing the PDF…"
        case .picture: "Importing the picture…"
        case .slides: "Downloading the deck…"
        case .googleDoc: "Downloading the Doc…"
        case .book: "Adding the book…"
        case .notion: "Reading the Notion page…"
        }
    }

    /// The work a pasted or dropped link starts; nil for a link the field doesn't take.
    init?(link kind: AnnotateImport.LinkKind) {
        switch kind {
        case .notion: self = .notion
        case .googleDoc: self = .googleDoc
        case .googleSlides: self = .slides
        case .unsupported: return nil
        }
    }
}

private struct AnnotateImportPDFSection: View {
    @Environment(\.theme) private var theme
    let working: AnnotateImportSheet.Work?
    let choose: () -> Void

    var body: some View {
        Section {
            Button("Choose PDF, Picture or Book…", action: choose)
                .disabled(working != nil)
                .accessibilityIdentifier("annotate-choose-pdf")
        } header: {
            Text("PDF, Picture or Book")
        } footer: {
            Text("You write on a copy of a PDF or a picture; the file itself stays as it is. A book (EPUB) goes to your Books folder and opens to read.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
    }
}

private struct AnnotateImportLinkSection: View {
    @Environment(\.theme) private var theme
    @Binding var link: String
    let working: AnnotateImportSheet.Work?
    let submit: () -> Void

    var body: some View {
        Section {
            TextField("Notion, Google Docs or Slides link", text: $link, prompt: Text("Notion, Google Docs or Slides link"))
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .submitLabel(.go)
                .onSubmit(submit)
                .accessibilityLabel("Notion, Google Docs or Slides link")
                .accessibilityIdentifier("annotate-link")
            Button("Import", action: submit)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working != nil)
                .accessibilityIdentifier("annotate-link-import")
        } header: {
            Text("Link")
        } footer: {
            Text("A Notion page or a Google Doc becomes a note; a deck opens as a PDF copy.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
    }
}

/// "Importing…" while working, else the last error, in the sheet rather than an alert.
private struct AnnotateImportStatus: View {
    @Environment(\.theme) private var theme
    let working: AnnotateImportSheet.Work?
    let error: String?

    static func text(_ work: AnnotateImportSheet.Work?) -> String { (work ?? .notion).progress }

    var body: some View {
        if working != nil {
            Section {
                HStack(spacing: theme.space3) {
                    BusySpinner(label: "Importing")
                    Text(Self.text(working))
                        .foregroundStyle(theme.textMuted.color)
                }
            }
        } else if let error {
            Section {
                Label {
                    Text(verbatim: error)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(theme.textMuted.color)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("annotate-import-error")
            }
        }
    }
}
