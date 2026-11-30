// Turning the loop on for an app: `.selfDriveEnabled(session:)` on the root view listens for the
// two notifications any part of the app can post, presents Send Feedback, the Changelog and (on
// the Mac) the recording's review, and shows the recording controls over the Mac's window.
import Combine
import Observation
import SwiftUI

public extension Notification.Name {
    /// Post to open Send Feedback (`object` is ignored).
    static let selfDriveOpenFeedback = Notification.Name("SelfDriveKit.openFeedback")
    /// Post to start a screen recording with drawing and the microphone.
    static let selfDriveStartRecording = Notification.Name("SelfDriveKit.startRecording")
    /// Post to open the Changelog.
    static let selfDriveOpenChangelog = Notification.Name("SelfDriveKit.openChangelog")
}

/// A request to give feedback from outside the view tree (an App Intent such as Back Tap's
/// "Give Feedback"). `selfDriveEnabled` asks: record the screen, or write it.
@MainActor
@Observable
public final class SelfDriveLaunch {
    public static let shared = SelfDriveLaunch()

    public var requested = false

    public init() {}

    public func request() { requested = true }
}

public extension View {
    /// Wires the loop into this view (the app's root). With `enableKeyboardShortcut`, Option
    /// Command F opens Send Feedback (leave it off when the app has its own menu item for it).
    func selfDriveEnabled(session: SelfDriveSession, enableKeyboardShortcut: Bool = true) -> some View {
        modifier(SelfDriveModifier(session: session, enableKeyboardShortcut: enableKeyboardShortcut))
    }
}

/// Menu commands for apps that want them (Help menu): Send Feedback (Option Command F),
/// Record Screen Feedback and Changelog. Use either this or the modifier's keyboard shortcut.
public struct SelfDriveCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(after: .help) {
            Button("Send Feedback\u{2026}") {
                NotificationCenter.default.post(name: .selfDriveOpenFeedback, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Record Screen Feedback\u{2026}") {
                NotificationCenter.default.post(name: .selfDriveStartRecording, object: nil)
            }
            Button("Changelog") {
                NotificationCenter.default.post(name: .selfDriveOpenChangelog, object: nil)
            }
        }
    }
}

struct SelfDriveModifier: ViewModifier {
    let session: SelfDriveSession
    let enableKeyboardShortcut: Bool

    func body(content: Content) -> some View {
        @Bindable var session = session
        @Bindable var launch = SelfDriveLaunch.shared
        content
            .background {
                if enableKeyboardShortcut {
                    Button("Send Feedback") { session.openFeedback() }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            #if os(macOS)
            // The Mac draws over the main window, which ReplayKit records; the iPhone has its own window.
            .overlay { if session.recorder.isActive { RecorderOverlay(recorder: session.recorder) } }
            #endif
            .overlay(alignment: .top) {
                if session.recorder.phase == .finishing { RecorderFinishingBanner() }
            }
            .sheet(isPresented: $session.showFeedback) { FeedbackSheet(session: session) }
            .sheet(isPresented: $session.showChangelog) { ChangelogView(session: session) }
            #if os(macOS)
            .sheet(isPresented: Bindable(session.recorder).showReview) { RecordedFeedbackSheet(recorder: session.recorder) }
            #endif
            .confirmationDialog("Give Feedback", isPresented: $launch.requested, titleVisibility: .visible) {
                if session.recorder.canRecord {
                    Button("Record the Screen") { session.startRecording() }
                }
                Button("Write It") { session.openFeedback() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Record yourself using the app and draw on it, or type a note.")
            }
            .onReceive(NotificationCenter.default.publisher(for: .selfDriveOpenFeedback)) { _ in
                session.openFeedback()
            }
            .onReceive(NotificationCenter.default.publisher(for: .selfDriveStartRecording)) { _ in
                if session.recorder.isActive { session.stopRecording() } else { session.startRecording() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .selfDriveOpenChangelog)) { _ in
                session.openChangelog()
            }
    }
}
