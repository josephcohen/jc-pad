import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Label Speakers' sheet over the app's real `ContentView` on the iPhone, drawn by iOS: the
/// recording and the speaker count, the passes running, then Which one is you? and Rewrite the
/// note as. Synthetic session and fake passes (`SpeakerLabelFixture`). Writes
/// `apple/build/snapshots/ios/ios-label-speakers-<step>-iphone-<light|dark>.png`.
@MainActor
final class PhoneLabelSpeakersSnapshotTests: XCTestCase {
    func testTheSheetsThreeSteps() async throws {
        for dark in [false, true] {
            let shell = try await PhoneScreenShell(.iphone, dark: dark)
            defer {
                shell.model.closeLabelSpeakers()
                shell.close()
            }
            let suffix = "iphone-\(dark ? "dark" : "light")"
            shell.model.speakerLabelEngine = SpeakerLabelFixture.engine(hold: 0.42)
            let choose = SpeakerLabelFixture.session()
            shell.model.speakerLabels = choose
            try await shell.settle(1.2)
            XCTAssertFalse(shell.views(UIView.self).isEmpty)
            shell.attach(self, name: "ios-label-speakers-choose-\(suffix)")

            shell.model.labelSpeakers(choose)
            for _ in 0..<300 where choose.stage != .working(.reading, 0.42) { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(choose.stage, .working(.reading, 0.42))
            try await shell.settle(0.6)
            shell.attach(self, name: "ios-label-speakers-working-\(suffix)")
            choose.cancel()
            shell.model.closeLabelSpeakers()
            try await shell.settle(0.8)

            shell.model.speakerLabelEngine = SpeakerLabelFixture.engine()
            let review = SpeakerLabelFixture.session()
            shell.model.speakerLabels = review
            try await shell.settle(1.0)
            shell.model.labelSpeakers(review)
            for _ in 0..<300 where review.stage != .review { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(review.stage, .review)
            review.me = "A"
            try await shell.settle(0.6)
            shell.attach(self, name: "ios-label-speakers-review-\(suffix)")
        }
    }

    /// The review step and the one-voice result at the accessibility3 text size (the sheet hosted
    /// on its own with that size: a presented sheet does not take the host's text-size override):
    /// rows grow, nothing is cut. `ios-label-speakers-{review,one-voice}-iphone-ax3-light.png`.
    func testTheReviewAtALargeTextSizeAndOneVoice() async throws {
        let shell = try await PhoneScreenShell(.iphone)
        defer { shell.close() }
        let review = SpeakerLabelFixture.session()
        review.label(with: SpeakerLabelFixture.engine())
        for _ in 0..<300 where review.stage != .review { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(review.stage, .review)
        review.me = "A"
        let conversation = SpeakerLabelFixture.conversation()
        let one = SpeakerLabelFixture.session()
        one.label(with: SpeakerLabelEngine(
            diarizer: SpeakerLabelFixture.FakeDiarizer(segments: [SpeakerSegment(speaker: "A", start: 0, end: 20)]),
            transcriber: SpeakerLabelFixture.FakeTranscriber(runs: conversation.runs)))
        for _ in 0..<300 where !one.isOneVoice { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(one.stage, .oneVoice(isYou: false))
        for (session, name) in [(review, "review"), (one, "one-voice")] {
            let host = UIHostingController(rootView: LabelSpeakersSheet(session: session).environment(shell.model)
                .environment(\.theme, .standard).environment(\.dynamicTypeSize, .accessibility3))
            shell.window.rootViewController = host
            try await shell.settle(0.8)
            shell.attach(self, name: "ios-label-speakers-\(name)-iphone-ax3-light")
        }
        shell.window.rootViewController = shell.host
    }

    /// Who is speaking, recognized from the remembered voices: his row on Me (“Recognized as you”),
    /// the other on a named person (“Recognized as Dr. Rivera”), each with its “This is” menu, and
    /// Remember Voices under the rows; light, dark, and accessibility3 (hosted on its own with that
    /// size). Then a New Person field with its message beside it.
    /// `ios-label-speakers-recognized-iphone-{light,dark,ax3-light}.png`, `ios-label-speakers-new-person-iphone-light.png`.
    func testTheRecognizedRows() async throws {
        let print = SpeakerLabelFixture.remembered(me: SpeakerLabelFixture.voiceAAgain, count: 4, people: [("Dr. Rivera", SpeakerLabelFixture.voiceB)])
        let voices = ["A": SpeakerLabelFixture.voiceA, "B": SpeakerLabelFixture.voiceB]
        for dark in [false, true] {
            let shell = try await PhoneScreenShell(.iphone, dark: dark)
            defer {
                shell.model.closeLabelSpeakers()
                shell.close()
            }
            shell.model.speakerLabelEngine = SpeakerLabelFixture.engine(voices: voices)
            let session = SpeakerLabelFixture.session(remembered: print)
            shell.model.speakerLabels = session
            try await shell.settle(1.0)
            shell.model.labelSpeakers(session)
            for _ in 0..<300 where session.stage != .review { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(session.me, "A")
            XCTAssertEqual(session.recognizedPerson("B")?.name, "Dr. Rivera")
            try await shell.settle(0.6)
            shell.attach(self, name: "ios-label-speakers-recognized-iphone-\(dark ? "dark" : "light")")
            if !dark {
                session.choose(.newPerson, for: "B")
                session.newNames["B"] = "Them"
                session.leftNames.insert("B")
                try await shell.settle(0.6)
                shell.attach(self, name: "ios-label-speakers-new-person-iphone-light")
                session.choose(.person(try XCTUnwrap(print.people.first).id), for: "B")
            }
            if !dark {
                shell.model.closeLabelSpeakers()
                try await shell.settle(0.8)
                let host = UIHostingController(rootView: LabelSpeakersSheet(session: session).environment(shell.model)
                    .environment(\.theme, .standard).environment(\.dynamicTypeSize, .accessibility3))
                shell.window.rootViewController = host
                try await shell.settle(0.8)
                shell.attach(self, name: "ios-label-speakers-recognized-iphone-ax3-light")
                shell.window.rootViewController = shell.host
            }
        }
    }
}
