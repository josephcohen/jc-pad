import AppKit
import SwiftUI
import XCTest

/// Verifies the 2026-11-30 Mac UI/UX clarity pass:
/// 1. `.secondaryAction()` stays calm monochrome (never white-tinted by the window's `.tint(theme.accent)`).
/// 2. Compact Claude inspector width clamping/persistence and compact vs. two-document mode rules.
/// 3. Sidebar `projectItemCount` matches `projectListedItems` (no count mismatch against project header).
/// 4. Offscreen snapshots of the 4-pane window, Claude pane glass buttons, and Project Docs/Items.
@MainActor
final class MacUIClarityTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ui-clarity-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel() async throws -> (AppModel, URL) {
        let library = root.appendingPathComponent("library")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)

        func write(_ path: String, _ body: String) throws {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: url)
        }

        let folder = "Projects/IM Future"
        try write("Work/josh-call.md", "# Call with Josh / IM\n\nJosh's read on Infinite Machine sees IM as ahead of the curve.\n")
        try write("Work/new-ai-hardware.md", "# New AI Hardware\n\nCamera that you can connect to a MCP audio device.\n")
        try write("Work/draft-by-claude.md", "# Draft Summary\n\nClaude drafted this summary.\n")
        try write("\(folder)/Claude Code/josh-call-in-context.md",
                  "# Josh call in context\n\n- It says Thrive may push back because Josh is leading the fund.\n- It says Josh suggested the pilots.\n\n## You and Joe\n\n- **Agreed:** software sold to companies is the fundable version.\n- **Different:** an AI-forward lab selling software and products.\n")
        try write("\(folder)/My Doc.md", "# IM Future · My Doc\n\n- buy businesses\n- factor financing\n")
        try write("\(folder)/AI Doc.md", "# IM Future · AI Doc\n\n## Summary\n\nInfinite Machine builds focused hardware and software.\n")
        try write("\(folder)/Highlights.md", "# Highlights: IM Future\n\n> Software sold to companies is the fundable version.\n")
        try ProjectPageTests.writeProject(library, name: "IM Future", entries: [
            ("\(folder)/My Doc.md", .notes),
            ("Work/josh-call.md", .notes),
            ("Work/new-ai-hardware.md", .notes),
            ("Work/draft-by-claude.md", .notes),
        ])

        let model = AppModel(lock: AppLock(enabled: false),
                             connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             sharedClaudeNotesURL: { _ in support.appendingPathComponent("shared-claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.draft.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { !model.projects.isEmpty && model.snapshot.sheets.count >= 3 }
        model.markClaudeWritten("Work/draft-by-claude.md", true)
        return (model, library)
    }

    func testSecondaryActionIsQuietAndNeverWhiteTintedInDarkMode() throws {
        let t = Theme.standard
        let size = NSSize(width: 240, height: 60)
        for dark in [false, true] {
            let view = Button("Analyze") {}
                .secondaryAction()
                .controlSize(.small)
                .tint(t.accent.color)
                .frame(width: size.width, height: size.height)
                .background(t.mainBg.color)
            let data = try XCTUnwrap(GlassSnapshot.hosted(view, size: size, dark: dark, solid: true))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            let scale = CGFloat(rep.pixelsWide) / size.width
            let midY = Int(size.height / 2 * scale)
            let bg = try XCTUnwrap(rep.colorAt(x: 2, y: midY))
            func diff(_ c: NSColor) -> CGFloat {
                abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent)
            }
            let left = try XCTUnwrap((0..<rep.pixelsWide).first { rep.colorAt(x: $0, y: midY).map(diff) ?? 0 > 0.02 },
                                     "secondary capsule visible (dark: \(dark))")
            let fill = try XCTUnwrap(rep.colorAt(x: left + Int(6 * scale), y: midY))
            let expected = dark ? t.fieldBg.dark : t.fieldBg.light
            XCTAssertEqual(Int((fill.redComponent * 255).rounded()), Int((expected >> 16) & 0xFF), accuracy: 8,
                           "secondary fill stays quiet fieldBg, never bright accent (dark: \(dark))")
        }
    }

    func testClaudeInspectorWidthClampsAndPersists() async throws {
        let t = Theme.standard
        XCTAssertEqual(AppModel.clampClaudeInspectorWidth(120), t.claudeInspectorMinWidth)
        XCTAssertEqual(AppModel.clampClaudeInspectorWidth(340), 340)
        XCTAssertEqual(AppModel.clampClaudeInspectorWidth(900), t.claudeInspectorMaxWidth)

        let suite = "ec-claude-width-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppModel.storedClaudeInspectorWidth(defaults), t.claudeInspectorWidth)
        defaults.set(360.0, forKey: AppModel.claudeInspectorWidthKey)
        XCTAssertEqual(AppModel.storedClaudeInspectorWidth(defaults), 360)

        let (model, _) = try await makeModel()
        model.selectedSheet = "Work/josh-call.md"
        model.openClaudePane(.reading)
        XCTAssertTrue(model.isCompactClaudeInspector, "reading uses compact inspector width")
        model.openClaudePane(.margins)
        XCTAssertTrue(model.isCompactClaudeInspector, "margins uses compact inspector width")
        model.openClaudePane(.draft)
        XCTAssertFalse(model.isCompactClaudeInspector, "Write It Up uses full two-document split")
        model.openClaudePane(.debate)
        XCTAssertFalse(model.isCompactClaudeInspector, "Debate uses full two-document split")
        model.openClaudePane(.analysis)
        XCTAssertFalse(model.isCompactClaudeInspector, "Analysis uses full two-document split")
    }

    func testSidebarProjectItemCountMatchesListedItems() async throws {
        let (model, _) = try await makeModel()
        let folder = "Projects/IM Future"
        let listed = model.projectListedItems(folder, hidesTrashed: false)
        // Expected: josh-call, new-ai-hardware, josh-call-in-context (3); excludes My Doc, AI Doc, and Claude draft.
        XCTAssertEqual(listed.count, 3)
        XCTAssertEqual(model.projectItemCount(folder), listed.count,
                       "sidebar count must match project column header count")
    }

    func testFourPaneAndGlassSnapshots() async throws {
        let (model, _) = try await makeModel()
        let folder = "Projects/IM Future"
        model.drawerOpen = true
        model.openProject(folder)
        let ccItem = try XCTUnwrap(model.projectListedItems(folder, hidesTrashed: false).first { $0.type == .claudeCode })
        model.openProjectItem(ccItem)
        model.openClaudePane(.reading)
        XCTAssertTrue(model.isCompactClaudeInspector)

        let t = Theme.standard
        for dark in [false, true] {
            let win = try XCTUnwrap(GlassSnapshot.window(model, dark: dark, solid: true, size: NSSize(width: 1440, height: 860)))
            print("snapshot: \(try EditorSnapshotTests.write(win, name: "ui-clarity-window-\(dark ? "dark" : "light")").path)")

            let glassRow = HStack(spacing: t.space3) {
                Button("Analyze") {}.secondaryAction().controlSize(.small)
                Button("Synthesize") {}.secondaryAction().controlSize(.small)
                Button("Debate") {}.secondaryAction().controlSize(.small)
                Button("Primary") {}.primaryAction(t)
            }
            .padding(t.space4)
            .tint(t.accent.color)
            .frame(width: t.claudeInspectorWidth, height: 64)
            .background(dark ? Color(white: 0.20) : Color(white: 0.94))
            let glassButtons = try XCTUnwrap(GlassSnapshot.render(glassRow, size: NSSize(width: t.claudeInspectorWidth, height: 64),
                                                                  dark: dark, solid: false))
            print("snapshot: \(try EditorSnapshotTests.write(glassButtons, name: "ui-clarity-buttons-glass-\(dark ? "dark" : "light")").path)")

            let docs = ProjectMasterDocCards(folder: folder, previewAIText: "# IM Future · AI Doc\n\nInfinite Machine builds focused hardware and software.", showsAIDoc: true)
                .environment(model)
                .padding(t.space4)
                .frame(width: t.listWidth, height: 280, alignment: .topLeading)
                .background(dark ? Color(white: 0.20) : Color(white: 0.94))
            let glassDocs = try XCTUnwrap(GlassSnapshot.render(docs, size: NSSize(width: t.listWidth, height: 280),
                                                               dark: dark, solid: false))
            print("snapshot: \(try EditorSnapshotTests.write(glassDocs, name: "ui-clarity-docs-glass-\(dark ? "dark" : "light")").path)")
        }
    }
}
