import SwiftUI
import XCTest

/// One name per action (2026-11-14 review of every Claude surface): the words on screen, checked
/// on the source because SwiftUI exposes no accessibility tree offscreen. Only string literals on
/// code lines count; comments may tell the history.
@MainActor
final class ClaudeVocabularyTests: XCTestCase {
    /// Every string literal in the app's Swift sources, with its file, outside `//` comments.
    static func literals() throws -> [(file: String, text: String)] {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ECPad")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertGreaterThan(files.count, 50, "the app's sources were found")
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
        var found: [(String, String)] = []
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("//") { continue }
                let ns = line as NSString
                for match in literal.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                    found.append((file.lastPathComponent, ns.substring(with: match.range(at: 1))))
                }
            }
        }
        return found
    }

    func testEachActionHasOneName() throws {
        let literals = try Self.literals()
        let retired = ["Draft with Claude", "Make a Draft", "Open in Draft", "Opens the Draft pane", "Save as Note",
                       "Claude Connection…", "Google AI Connection…", "Open Claude Settings", "Note Options",
                       "Open My Doc beside", "‹ Back to note"]
        for old in retired {
            let uses = literals.filter { $0.text.contains(old) }.map { "\($0.file): \($0.text)" }
            XCTAssertTrue(uses.isEmpty, "“\(old)” is retired: \(uses)")
        }
        let current = ["Write It Up…", "Write It Up", "Opens Write It Up with your question as the brief", "Keep as Note",
                       "Configure Claude in Settings…", "Note Settings", "Open My Doc Beside", "‹ Back to Note"]
        for name in current {
            XCTAssertTrue(literals.contains { $0.text == name }, "“\(name)” is on screen")
        }
        XCTAssertEqual(AppShortcut.draftWithClaude.title, "Write It Up", "the shortcuts window names it as the menu does")
        XCTAssertTrue(literals.contains { $0.file == "PhoneWriteUpView.swift" && $0.text == "Add to Note" },
                      "the iPhone's Add to Note stays (the owner decides)")
    }

    /// Errors say who could not do what, in plain words, and what to do next; never a status code
    /// or "the AI service". Live names Google's model when one is picked.
    func testErrorsSayWhatHappenedInPlainWords() {
        let claude: [(LibraryAIError, String)] = [
            (.http(401), "Claude didn't accept your key. Check it in Settings."),
            (.http(403), "Claude didn't accept your key. Check it in Settings."),
            (.http(429), "Claude is at its limit for now. Try again in a minute."),
            (.http(500), "Claude couldn't answer just now. Your note is unchanged."),
            (.http(529), "Claude couldn't answer just now. Your note is unchanged."),
            (.stream("overloaded_error"), "Claude is busy. Try again in a moment."),
            (.invalidResponse, "Claude's reply couldn't be read. Try again."),
            (.noKey, "Add your Claude key in Settings."),
        ]
        for (error, message) in claude {
            XCTAssertEqual(error.errorDescription, message, error.code)
            XCTAssertEqual(error.message(for: .anthropic), message, error.code)
        }
        let all: [LibraryAIError] = [.noKey, .http(400), .http(401), .http(429), .http(503), .invalidResponse, .ungrounded,
                                     .stream("overloaded_error"), .stream("api_error"), .stopped("refusal"), .stopped("max_tokens")]
        for error in all {
            for provider in AIProvider.allCases {
                let text = error.message(for: provider)
                XCTAssertFalse(text.contains("AI service") || text.contains("The AI") || text.contains("refreshing"), text)
                XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), "no status code: \(text)")
            }
        }
        XCTAssertEqual(LibraryAIError.noKey.message(for: .google), "Add your Google AI key in Settings.")
        XCTAssertEqual(LibraryAIError.http(401).message(for: .google), "Gemini didn't accept your key. Check it in Settings.")
        XCTAssertEqual(AnalysisPane.needsKeyMessage, LibraryAIError.noKey.message(for: .anthropic), "one no-key sentence")
    }

    /// Settings says what Claude really does: it moves notes into folders and projects (with
    /// Undo), so "Files never change" was untrue; since Mark Up's Done carries out his marks
    /// (2026-11-17) it edits his words only where those marks ask.
    func testSettingsSaysWhatClaudeDoes() throws {
        XCTAssertEqual(AISettingsSection.whatIsSent, "Sends note text to Claude, billed to your API key. Claude edits what you wrote only where your own Mark Up marks ask it to, with Undo; when it files a note into a project or folder it says so under the note, with Undo.")
        XCTAssertFalse(AISettingsSection.whatIsSent.contains("never edits"), "no longer true")
        let literals = try Self.literals()
        XCTAssertFalse(literals.contains { $0.text.lowercased().contains("files never change") }, "no longer said anywhere")
        XCTAssertTrue(literals.contains { $0.file == "InsightsPage.swift" && $0.text.contains("Library AI reads your notes") })
    }

    /// Live's header names the model once (the picker) and its time moves by the minute.
    func testLiveSaysWhenItWasUpdated() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(LiveVersionPane.statusLine(status: "Updated", lastUpdated: now.addingTimeInterval(-7), now: now), "Updated just now")
        XCTAssertEqual(LiveVersionPane.statusLine(status: "Updated", lastUpdated: now.addingTimeInterval(-59), now: now), "Updated just now")
        XCTAssertEqual(LiveVersionPane.statusLine(status: "Updated", lastUpdated: now.addingTimeInterval(-130), now: now), "Updated 2 min ago")
        XCTAssertEqual(LiveVersionPane.statusLine(status: "Updated", lastUpdated: now.addingTimeInterval(-3 * 3_600 - 5), now: now), "Updated 3 hr ago")
        XCTAssertEqual(LiveVersionPane.statusLine(status: "Updating…", lastUpdated: now, now: now), "Updating…")
        XCTAssertEqual(LiveVersionPane.statusLine(status: "Ready", lastUpdated: nil, now: now), "Ready")
    }

    /// Insights: an empty page hides "Not written yet" and Refresh (the setup or the hint says why);
    /// a sent open loop is a state, not a button.
    func testInsightsStates() throws {
        XCTAssertFalse(InsightsPage.showsUpdatedRow(written: false, working: false), "nothing written: no row")
        XCTAssertTrue(InsightsPage.showsUpdatedRow(written: false, working: true), "the first insights being written")
        XCTAssertTrue(InsightsPage.showsUpdatedRow(written: true, working: false))
        XCTAssertFalse(InsightsPage.notWrittenHint(working: false).contains("Refresh"), "the hint never points at a hidden button")
        let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ECPad/Views/InsightsPage.swift")
        XCTAssertTrue(try String(contentsOf: page, encoding: .utf8).contains(#"Text("\(Image(systemName: "checkmark")) Sent to Personal OS")"#),
                      "✓ Sent to Personal OS")
    }

    /// The pane's text buttons (Send, Stop, Ask Again, Write It Up, Try Again, Note Settings) keep
    /// the text's layout but reach the Mac's 20 pt floor: `space2` above and below an 11.5 pt line.
    func testPaneTextButtonsAreTallerToHitWithoutMoving() {
        let t = Theme.standard
        let font = t.ui(t.uiSizeSm, .medium)
        let text = NSHostingView(rootView: Text("Note Settings").font(font).environment(\.theme, t)).fittingSize
        let button = NSHostingView(rootView: PaneTextButton("Note Settings") {}.font(font).environment(\.theme, t)).fittingSize
        XCTAssertEqual(button.height, text.height, accuracy: 0.5, "laid out as the text alone: nothing moves")
        XCTAssertGreaterThanOrEqual(text.height + 2 * t.space2, 20, "the hit area reaches the 20 pt floor")
    }

    /// Insights' programmatic scroll goes through `Motion` (a jump with Reduce Motion), never a bare
    /// `withAnimation`'s default spring.
    func testInsightsScrollHonoursReduceMotion() throws {
        let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ECPad/Views/InsightsPage.swift")
        let source = try String(contentsOf: page, encoding: .utf8)
        XCTAssertFalse(source.contains("withAnimation {"), "no default-spring scroll")
        XCTAssertTrue(source.contains("withAnimation(Motion.animation(.easeOut(duration: theme.drawerAnimation), reduced: reduceMotion))"))
        XCTAssertNil(Motion.animation(.easeOut(duration: Theme.standard.drawerAnimation), reduced: true), "Reduce Motion: no animation")
    }
}

