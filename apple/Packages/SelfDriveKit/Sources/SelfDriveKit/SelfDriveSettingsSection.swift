// Feedback in the host's Settings form: Send Feedback, Record Screen Feedback (iPhone and iPad),
// the Changelog, and one quiet line saying whether this device can send. Plain system controls;
// the host's form gives them its look. The sheets are presented from here, so they open over the
// Settings sheet on iPhone and over the Settings window on the Mac. Rendering never reads the
// Keychain; the status line is checked when the section appears.
import SwiftUI

public struct SelfDriveSettingsSection: View {
    let session: SelfDriveSession
    @State private var showFeedback = false
    @State private var showChangelog = false
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    public init(session: SelfDriveSession) {
        self.session = session
    }

    public var body: some View {
        Section {
            Button("Send Feedback\u{2026}") { showFeedback = true }
                .sheet(isPresented: $showFeedback) { FeedbackSheet(session: session) }
                .accessibilityIdentifier("selfdrive-send-feedback")
            #if os(iOS)
            Button("Record Screen Feedback\u{2026}") {
                // Close Settings first, so the recording opens on the app itself.
                dismiss()
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    session.startRecording()
                }
            }
            .disabled(session.isRecording)
            .accessibilityIdentifier("selfdrive-record-feedback")
            #endif
            Button("Changelog") { showChangelog = true }
                .sheet(isPresented: $showChangelog) { ChangelogView(session: session) }
                .accessibilityIdentifier("selfdrive-changelog")
        } footer: {
            Text(session.connectionSummary)
                .foregroundStyle(.secondary)
                .task { session.refreshConnection() }
                .accessibilityIdentifier("selfdrive-status")
        }
    }
}
