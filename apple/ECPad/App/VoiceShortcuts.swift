import AppIntents
import Foundation
import SelfDriveKit

/// “Record Voice Memo” for Shortcuts, Spotlight, Siri and the Action Button: opens EC Pad on the
/// recording screen, already recording into the journal (when one is designated) or a new note in
/// the Inbox. It never records unseen: the app comes to the front first, and while EC Pad is locked
/// the recording waits for the unlock (`AppModel.recordVoiceMemoFromShortcut`).
struct RecordVoiceMemoIntent: AppIntent {
    static let title: LocalizedStringResource = "Record Voice Memo"
    static let description = IntentDescription("Opens JC Pad and starts recording a voice memo, transcribed on this device, into your journal or a new note.")
    /// Always in the foreground (`openAppWhenRun`, deprecated in iOS 26 for this).
    static let supportedModes: IntentModes = .foreground(.immediate)
    /// The device must be unlocked; EC Pad's own lock is waited for in the app.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        VoiceShortcutInbox.post()
        return .result()
    }
}

/// The phrases Siri and Spotlight offer; the Action Button and Shortcuts list the same action.
/// (`AppIntents.AppShortcut`: the app's own `AppShortcut` is its keyboard shortcuts.)
struct ECPadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppIntents.AppShortcut] {
        AppIntents.AppShortcut(intent: RecordVoiceMemoIntent(),
                    phrases: ["Record a voice memo in \(.applicationName)", "Start a voice note in \(.applicationName)"],
                    shortTitle: "Record Voice Memo",
                    systemImageName: "mic.fill")
        AppIntents.AppShortcut(intent: GiveFeedbackIntent(),
                    phrases: ["Give \(.applicationName) feedback"],
                    shortTitle: "Give Feedback",
                    systemImageName: "bubble.left.and.text.bubble.right")
    }
}

/// "Give Feedback" for Shortcuts, Spotlight and Back Tap: opens JC Pad and asks whether to record
/// the screen or write it (SelfDriveKit). The feedback goes to the self-driving queue.
struct GiveFeedbackIntent: AppIntent {
    static let title: LocalizedStringResource = "Give Feedback"
    static let description = IntentDescription("Opens JC Pad to record your screen or write feedback.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        SelfDriveLaunch.shared.request()
        return .result()
    }
}

/// Where `RecordVoiceMemoIntent` finds the app: the model, attached at launch. A request that
/// arrives before it waits here and is handed over on attach.
@MainActor
enum VoiceShortcutInbox {
    private(set) static var pending = false

    static weak var model: AppModel? {
        didSet {
            guard pending, let model else { return }
            pending = false
            model.recordVoiceMemoFromShortcut()
        }
    }

    static func post() {
        if let model { model.recordVoiceMemoFromShortcut() } else { pending = true }
    }
}
