import XCTest

/// `project.md` (`ProjectFile`): parse, add in section order, remove, follow moves, drop trashed
/// entries, relabel, rename; and the generated part of the folder's `CLAUDE.md`. Pure.
final class ProjectFileTests: XCTestCase {
    private let path = "Projects/Deal/project.md"

    func testParseAndWriteRoundTrip() {
        var text = ProjectFile.initial(name: "Deal")
        XCTAssertEqual(text, "# Deal\n")
        text = ProjectFile.adding(title: "Kickoff", target: "Work/kickoff.md", section: .notes, to: text, path: path)
        text = ProjectFile.adding(title: "report.pdf", target: "Projects/Deal/report.pdf", section: .files, to: text, path: path)
        text = ProjectFile.adding(title: "Q3", target: "https://example.com/q3", section: .links, to: text, path: path)
        text = ProjectFile.adding(title: "Standup", target: "Granola/Team/standup.md", section: .meetings, to: text, path: path)
        text = ProjectFile.adding(title: "Plan v2", target: "IM 2026 Thinking/plan v2.md", section: .notes, to: text, path: path)
        XCTAssertEqual(text, """
        # Deal

        ## Notes
        - [Kickoff](../../Work/kickoff.md)
        - [Plan v2](<../../IM 2026 Thinking/plan v2.md>)

        ## Links
        - [Q3](https://example.com/q3)

        ## Meetings
        - [Standup](../../Granola/Team/standup.md)

        ## Files
        - [report.pdf](report.pdf)

        """, "sections in the canonical order, links relative to the file")
        XCTAssertEqual(ProjectFile.adding(title: "Again", target: "Work/kickoff.md", section: .notes, to: text, path: path), text, "once")

        let parsed = ProjectFile.parse(text, path: path)
        XCTAssertEqual(parsed.name, "Deal")
        XCTAssertEqual(parsed.description, "")
        XCTAssertEqual(parsed.entries.map(\.target), ["Work/kickoff.md", "IM 2026 Thinking/plan v2.md", "https://example.com/q3",
                                                     "Granola/Team/standup.md", "Projects/Deal/report.pdf"])
        XCTAssertEqual(parsed.entries.map(\.section), [.notes, .notes, .links, .meetings, .files])
        XCTAssertEqual(parsed.entries.first?.title, "Kickoff")

        // Hand-written text is kept and read: a description, other sections, percent escapes, other list marks.
        let mine = """
        # IM 2026 Thinking

        Where the 2026 plan comes together.

        ## Notes
        * [Notes](../../Work/my%20notes.md) – the long one
        - not a link
        - [Outside](../../../escape.md)

        ## Questions
        - [Ignored](../../Work/q.md)
        """
        let read = ProjectFile.parse(mine, path: "Projects/IM 2026 Thinking/project.md")
        XCTAssertEqual(read.name, "IM 2026 Thinking")
        XCTAssertEqual(read.description, "Where the 2026 plan comes together.")
        XCTAssertEqual(read.entries.map(\.target), ["Work/my notes.md"], "escapes read; a link leaving the library and other sections ignored")
        let added = ProjectFile.adding(title: "B", target: "b.md", section: .notes, to: mine, path: "Projects/IM 2026 Thinking/project.md")
        XCTAssertTrue(added.contains("- not a link\n- [Outside](../../../escape.md)\n- [B](../../b.md)\n\n## Questions"), added)
        XCTAssertEqual(Project(folder: "Projects/IM 2026 Thinking", text: mine).name, "IM 2026 Thinking")
        XCTAssertEqual(Project(folder: "Projects/Untitled", text: "").name, "Untitled", "no title: the folder's name")
    }

    func testTagsLineIsMetadataNotDescription() {
        let text = """
        # Deal

        ## Notes
        - [Kickoff](../../Work/kickoff.md)
          Tags: Raw thoughts, Questions
          The buyer's open questions.
        """
        let entry = ProjectFile.parse(text, path: path).entries.first
        XCTAssertEqual(entry?.detail, "The buyer's open questions.")
        XCTAssertEqual(entry?.tagsOverride, ["Raw thoughts", "Questions"])

        let changed = ProjectFile.settingTags(["Voice note", "Plan"], target: "Work/kickoff.md", in: text, path: path)
        XCTAssertTrue(changed.contains("  Tags: Voice note, Plan\n  The buyer's open questions."), changed)
        XCTAssertEqual(ProjectFile.parse(changed, path: path).entries.first?.detail, "The buyer's open questions.")

        let reset = ProjectFile.settingTags(nil, target: "Work/kickoff.md", in: changed, path: path)
        XCTAssertFalse(reset.contains("Tags:"), reset)
        XCTAssertTrue(reset.contains("  The buyer's open questions."), reset)
    }

    func testTagRenameTouchesOnlyTagLinesAcrossTheProject() {
        let text = """
        # Deal

        ## Notes
        - [A](../../a.md)
          Tags: Raw thoughts, Questions
          Raw thoughts remain words in this description.
        - [B](../../b.md)
          Tags: Questions
        """
        let renamed = ProjectFile.renamingTag("Questions", to: "Open questions", in: text, path: path)
        XCTAssertTrue(renamed.contains("Tags: Raw thoughts, Open questions"), renamed)
        XCTAssertTrue(renamed.contains("Tags: Open questions"), renamed)
        XCTAssertTrue(renamed.contains("Raw thoughts remain words in this description."), renamed)
        XCTAssertEqual(ProjectFile.renamingTag("Missing", to: "Other", in: text, path: path), text)
    }

    func testClaudeCodeSectionRoundTrips() {
        let target = "Projects/Deal/Claude Code/2026-10-18 Funding.md"
        let text = ProjectFile.adding(title: "Funding", target: target, section: .claudeCode,
                                      to: ProjectFile.initial(name: "Deal"), path: path)
        XCTAssertEqual(text, "# Deal\n\n## Claude Code\n- [Funding](<Claude Code/2026-10-18 Funding.md>)\n")
        let entry = ProjectFile.parse(text, path: path).entries.first
        XCTAssertEqual(entry?.section, .claudeCode)
        XCTAssertEqual(entry?.type, .claudeCode)
        XCTAssertNil(entry?.kindOverride, "a section by type: the kind is the default (Research) or Claude's")
        XCTAssertEqual(ProjectFile.removing(target: target, from: text, path: path), "# Deal\n")
    }

    func testRemovingMovingTrashAndRenaming() {
        var text = ProjectFile.initial(name: "Deal")
        for (title, target) in [("A", "a.md"), ("B", "Work/b.md"), ("C", "Work/Sub/c.md")] {
            text = ProjectFile.adding(title: title, target: target, section: .notes, to: text, path: path)
        }
        text = ProjectFile.adding(title: "Q3", target: "https://example.com/q3", section: .links, to: text, path: path)

        // A note moved, a folder renamed: destinations follow, labels stay.
        var moved = ProjectFile.remapping(from: "a.md", to: "Home/a.md", descendants: false, in: text, path: path)
        moved = ProjectFile.remapping(from: "Work", to: "Office", descendants: true, in: moved, path: path)
        XCTAssertEqual(ProjectFile.parse(moved, path: path).entries.map(\.target),
                       ["Home/a.md", "Office/b.md", "Office/Sub/c.md", "https://example.com/q3"])
        XCTAssertTrue(moved.contains("- [B](../../Office/b.md)"))
        XCTAssertEqual(ProjectFile.remapping(from: "zzz.md", to: "y.md", descendants: false, in: moved, path: path), moved, "nothing to follow")

        // Trashed: listed as `.trash/…` until Empty Trash drops it.
        let trashed = ProjectFile.remapping(from: "Home/a.md", to: ".trash/a.md", descendants: false, in: moved, path: path)
        XCTAssertTrue(trashed.contains("- [A](../../.trash/a.md)"))
        let emptied = ProjectFile.droppingTrashed(in: trashed, path: path)
        XCTAssertFalse(emptied.contains("[A]"))
        XCTAssertTrue(emptied.contains("- [B](../../Office/b.md)"))

        // Removing the last entry of a section takes the section too.
        var removed = ProjectFile.removing(target: "https://example.com/q3", from: emptied, path: path)
        XCTAssertFalse(removed.contains("## Links"), removed)
        removed = ProjectFile.removing(target: "Office/b.md", from: removed, path: path)
        XCTAssertEqual(removed, "# Deal\n\n## Notes\n- [C](../../Office/Sub/c.md)\n")
        XCTAssertEqual(ProjectFile.removing(target: "missing.md", from: removed, path: path), removed)

        XCTAssertEqual(ProjectFile.relabelling(target: "Office/Sub/c.md", title: "See [this]", in: removed, path: path),
                       "# Deal\n\n## Notes\n- [See \\[this\\]](../../Office/Sub/c.md)\n")
        XCTAssertEqual(ProjectFile.renamed("Big Deal", in: removed), "# Big Deal\n\n## Notes\n- [C](../../Office/Sub/c.md)\n")
        XCTAssertEqual(ProjectFile.renamed("X", in: "## Notes\n"), "# X\n\n## Notes\n")
        XCTAssertEqual(ProjectFile.Section.of(path: "Granola/T/m.md", project: "Projects/Deal"), .meetings)
        XCTAssertEqual(ProjectFile.Section.of(path: "Projects/Deal/r.pdf", project: "Projects/Deal"), .files)
        XCTAssertEqual(ProjectFile.Section.of(path: "Work/n.md", project: "Projects/Deal"), .notes)
    }

    /// The folder works as a Claude project: EC Pad's part of `CLAUDE.md` sits between markers and
    /// follows the name and description; the writer's own text around it stays.
    func testTheGeneratedClaudeFileKeepsTheWritersText() {
        let generated = ProjectClaudeFile.generated(name: "Deal", description: "Selling the company.")
        XCTAssertTrue(generated.hasPrefix(ProjectClaudeFile.startMarker + "\n# Deal\n\nSelling the company.\n"))
        XCTAssertTrue(generated.hasSuffix(ProjectClaudeFile.endMarker))
        XCTAssertTrue(generated.contains("`project.md`") && generated.contains("`My Doc.md`") && generated.contains("`AI Doc.md`"))
        XCTAssertTrue(generated.contains("edit only when asked"))
        XCTAssertTrue(generated.contains("- Save research and findings as separate Markdown notes in `Claude Code/`: one topic per file, a `# Title` first line;"))
        XCTAssertTrue(generated.contains("`![Title](charts/name.png)`. EC Pad lists them in the project automatically; do not edit `project.md` for this."))
        XCTAssertTrue(generated.contains("The writer may edit these notes and apply handwritten markup in EC Pad: read a note again just before changing it and keep their edits."))
        let fresh = ProjectClaudeFile.merged(nil, generated: generated)
        XCTAssertEqual(fresh, generated + "\n")
        let edited = fresh + "\nMy own instructions for Claude.\n"
        let next = ProjectClaudeFile.generated(name: "Big Deal", description: "")
        let merged = ProjectClaudeFile.merged(edited, generated: next)
        XCTAssertEqual(merged, next + "\n\nMy own instructions for Claude.\n")
        XCTAssertEqual(ProjectClaudeFile.merged(merged, generated: next), merged, "unchanged: nothing to write")
        XCTAssertEqual(ProjectClaudeFile.merged("Mine only.\n", generated: next), next + "\n\nMine only.\n", "no markers yet: on top")
        XCTAssertTrue(ProjectClaudeFile.isReserved("claude.md") && ProjectClaudeFile.isReserved("AI Doc.md") && ProjectClaudeFile.isReserved("project.md"))
        XCTAssertFalse(ProjectClaudeFile.isReserved("My Doc.md"), "the writer's master doc is a real note")
        XCTAssertFalse(ProjectClaudeFile.isReserved("report.pdf"))
    }

    func testProjectAttachmentNamesCannotHideOrReplaceGeneratedFiles() {
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("AI Doc.md"), "Attached AI Doc.md")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("My Doc.md"), "Attached My Doc.md")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("CLAUDE.md"), "Attached CLAUDE.md")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("project.md"), "Attached project.md")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName(".env"), "Attached env")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName(".report.pdf"), "Attached report.pdf")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("report.pdf"), "report.pdf")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("line\nbreak.pdf"), "line-break.pdf")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("greater>.pdf"), "greater-.pdf")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName(#"back\slash.pdf"#), "back-slash.pdf")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName("bracket[one].pdf"), "bracket[one].pdf")
        XCTAssertEqual(LibraryStore.safeProjectAttachmentName(" report .pdf "), "report .pdf")

        let bracketed = "Projects/Deal/bracket[one].pdf"
        let spaced = "Projects/Deal/report one.pdf"
        var text = ProjectFile.adding(title: "bracket[one].pdf", target: bracketed, section: .files,
                                      to: ProjectFile.initial(name: "Deal"), path: path)
        text = ProjectFile.adding(title: "report one.pdf", target: spaced, section: .files, to: text, path: path)
        XCTAssertEqual(ProjectFile.parse(text, path: path).entries.map(\.target), [bracketed, spaced])
    }

    func testReplacingANoteKeepsItsPositionDetailAndTagsForEverySplitEntry() {
        let input = """
        # Deal

        ## Notes
        - [Before](../../before.md)
        - [Master](../../Therapy/master.md)
          Hand-written context.
          Tags: private, health
        - [After](../../after.md)

        ## Links
        """
        let output = ProjectFile.replacing(
            target: "Therapy/master.md",
            with: [("Oct 12", "Therapy/oct-12.md"), ("Oct 19", "Therapy/oct-19.md")],
            in: input,
            path: path
        )
        let parsed = ProjectFile.parse(output, path: path)
        XCTAssertEqual(parsed.entries.map(\.target),
                       ["before.md", "Therapy/oct-12.md", "Therapy/oct-19.md", "after.md"])
        XCTAssertEqual(parsed.entries.filter { $0.target.contains("oct-") }.map(\.detail),
                       ["Hand-written context.", "Hand-written context."])
        XCTAssertEqual(parsed.entries.filter { $0.target.contains("oct-") }.map(\.tagsOverride),
                       [["Private", "Health"], ["Private", "Health"]])
        XCTAssertFalse(output.contains("Therapy/master.md"))
    }
}
