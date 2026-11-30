import SwiftUI

/// The words both sheets show (pure, tested), so a person reads the same counts on each side.
enum ProjectShareCopy {
    static let staysHere = "Claude chats, margin notes and handwriting stay here. Later changes aren't sent."
    static let nothingChanges = "Nothing already in your library changes."
    static let preparing = "Preparing a copy…"

    /// “A copy of 12 notes, 4 links, 3 files and My Doc.” and, when some listed items stay
    /// behind, how many.
    static func sending(_ summary: ProjectShare.Summary) -> String {
        let phrase = summary.counts.phrase
        var line = phrase.isEmpty ? "A copy of the project's name and description." : "A copy of \(phrase)."
        if summary.leftOut > 0 {
            line += " \(summary.leftOut) \(summary.leftOut == 1 ? "item" : "items") in the Trash or missing \(summary.leftOut == 1 ? "stays" : "stay") behind."
        }
        return line
    }

    /// “A new project with 12 notes, 4 links, 3 files and My Doc.”
    static func receiving(_ counts: ProjectShare.Counts) -> String {
        counts.phrase.isEmpty ? "A new, empty project." : "A new project with \(counts.phrase)."
    }
}

/// Share Project… (the project's “…” and its sidebar row): what is leaving before the system
/// share UI opens, since a project can list private notes. Share… hands the package to
/// `ShareLink` (AirDrop, Messages, Mail; Mac and iOS alike). Takes the model as a stored property.
struct ProjectShareSheet: View {
    @Environment(\.theme) private var theme
    let model: AppModel
    let request: ProjectShareRequest

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            Text("Share “\(request.name)”")
                .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if case .ready(_, let summary) = request.state {
                Text(ProjectShareCopy.sending(summary))
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: theme.space3) {
                    ProgressView().controlSize(.small)
                    Text(ProjectShareCopy.preparing)
                }
                .foregroundStyle(theme.textMuted.color)
            }
            Text(ProjectShareCopy.staysHere)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: theme.space3) {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { model.closeProjectShare() }
                    .keyboardShortcut(.cancelAction)
                    .secondaryAction()
                if case .ready(let url, _) = request.state {
                    ShareLink(item: ProjectSharePackageItem(url: url), preview: SharePreview(request.name)) { Text("Share…") }
                        .primaryAction(theme)
                        .accessibilityIdentifier("project-share-button")
                } else {
                    Button("Share…") {}
                        .primaryAction(theme)
                        .disabled(true)
                }
            }
            .padding(.top, theme.space2)
        }
        .font(theme.ui(theme.uiSize))
        .padding(theme.space6)
        #if os(macOS)
        .frame(width: theme.projectShareWidth)
        #else
        .presentationDetents([.medium])
        #endif
        .background(theme.mainBg.color)
        .alert("Couldn't Share Project", isPresented: Binding(get: { Self.failure(request) != nil }, set: { _ in })) {
            Button("OK") { model.closeProjectShare() }
        } message: {
            Text(Self.failure(request) ?? "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Share Project")
    }

    static func failure(_ request: ProjectShareRequest) -> String? {
        if case .failed(let message) = request.state { return message }
        return nil
    }
}

/// A shared project opened here: “Add “<name>”?” with what it holds; Add Project makes a new
/// project, Cancel writes nothing. Takes the model as a stored property.
struct IncomingProjectSheet: View {
    @Environment(\.theme) private var theme
    let model: AppModel
    let request: IncomingProjectPackage

    private var adding: Bool { model.incomingProjectPackageAddingID == request.id }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            Text("Add “\(request.incoming.name)”?")
                .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Text(ProjectShareCopy.receiving(request.incoming.counts))
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(ProjectShareCopy.nothingChanges)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: theme.space3) {
                if adding {
                    ProgressView().controlSize(.small)
                    Text("Adding…").foregroundStyle(theme.textMuted.color)
                }
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { model.cancelIncomingProject(request) }
                    .keyboardShortcut(.cancelAction)
                    .secondaryAction()
                    .disabled(adding)
                Button("Add Project") { Task { await model.addIncomingProject(request) } }
                    .keyboardShortcut(.defaultAction)
                    .primaryAction(theme)
                    .disabled(adding)
                    .accessibilityIdentifier("incoming-project-add")
            }
            .padding(.top, theme.space2)
        }
        .font(theme.ui(theme.uiSize))
        .padding(theme.space6)
        #if os(macOS)
        .frame(width: theme.projectShareWidth)
        #else
        .presentationDetents([.medium])
        #endif
        .background(theme.mainBg.color)
        .alert("Couldn't Add Project", isPresented: Binding(get: { request.failure != nil }, set: { _ in })) {
            Button("OK") { model.cancelIncomingProject(request) }
        } message: {
            Text(request.failure ?? "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add Shared Project")
    }
}
