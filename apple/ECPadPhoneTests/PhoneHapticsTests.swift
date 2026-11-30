import SwiftUI
import XCTest
@testable import EC_Pad

/// The primary actions are felt (2026-11-14, B12): the recorder starting and stopping, and only
/// that (the haptic itself needs the device).
@MainActor
final class PhoneHapticsTests: XCTestCase {
    func testRecordingStartAndStopAreFeltAndNothingElse() {
        let feedback = VoiceRecordingScreen.feedback
        XCTAssertEqual(feedback(.idle, .recording), .start)
        XCTAssertEqual(feedback(.failed("x"), .recording), .start)
        XCTAssertEqual(feedback(.recording, .transcribing), .stop, "Stop")
        XCTAssertEqual(feedback(.recording, .idle), .stop, "Discard while recording")
        XCTAssertNil(feedback(.transcribing, .writing))
        XCTAssertNil(feedback(.writing, .done))
        XCTAssertNil(feedback(.done, .idle))
        XCTAssertNil(feedback(.recording, .recording))
    }
}
