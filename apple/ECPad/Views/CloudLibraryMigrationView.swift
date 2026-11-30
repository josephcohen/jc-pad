#if os(macOS)
import SwiftUI

/// The Mac-only, copy-first migration. The source is named only in the final reassurance; note
/// names and contents never enter UI state or logs.
struct CloudLibraryMigrationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            Text(title).font(theme.ui(20, .medium))
            if let oldPath = model.moveLibraryOldPath {
                Text("Your old folder is untouched at \(oldPath); delete it whenever you like.")
                    .foregroundStyle(theme.textMuted.color)
                HStack { Spacer(); Button("Done") { dismiss() }.primaryAction(theme) }
            } else if model.moveLibraryDestinationHasLibrary {
                Text("iCloud Drive › JC Pad already contains a library. Nothing was copied.")
                    .foregroundStyle(theme.textMuted.color)
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(.plain)
                    Spacer()
                    Button("Use iCloud Library") { model.useICloudLibrary(); dismiss() }
                        .primaryAction(theme)
                }
            } else {
                let summary = model.moveLibrarySummary
                Text("Copy \(summary?.fileCount ?? 0) files (\(bytes(summary?.byteCount ?? 0))) to iCloud Drive › JC Pad. The current folder will not be moved or deleted.")
                    .foregroundStyle(theme.textMuted.color)
                if model.isMovingLibrary {
                    ProgressView(value: Double(model.moveLibraryProgress?.copiedFiles ?? 0),
                                 total: Double(max(1, model.moveLibraryProgress?.totalFiles ?? summary?.fileCount ?? 1)))
                    Text("Copied \(model.moveLibraryProgress?.copiedFiles ?? 0) of \(summary?.fileCount ?? 0) files")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                }
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(.plain).disabled(model.isMovingLibrary)
                    Spacer()
                    Button("Copy to iCloud") { model.confirmMoveLibraryToICloud() }
                        .primaryAction(theme)
                        .disabled(model.isMovingLibrary)
                }
            }
        }
        .padding(theme.space6)
        .frame(width: 460)
        .background(theme.mainBg.color)
        .interactiveDismissDisabled(model.isMovingLibrary)
    }

    private var title: String {
        if model.moveLibraryOldPath != nil { return "Library Copied" }
        if model.moveLibraryDestinationHasLibrary { return "iCloud Library Already Exists" }
        return "Move Library to iCloud?"
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
#endif
