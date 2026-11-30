// Send Feedback (a sheet) and the Changelog (needs your answer, upcoming, done). Ported from
// Panther, in plain system controls and monochrome. Feedback is typed; the keyboard's own
// dictation speaks it on iPhone and Mac.
import SwiftUI

/// A one-line problem, in the text colour with a symbol (no custom colours).
struct SelfDriveProblemLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.primary)
    }
}

struct FeedbackSheet: View {
    let session: SelfDriveSession
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var session = session
        NavigationStack {
            Form {
                Section {
                    TextField("What should JC Pad do better?", text: $session.draft, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($focused)
                } footer: {
                    Text("Goes to the Changelog, where you can follow what happens to it.")
                }
                if session.recorder.canRecord {
                    Section {
                        Button {
                            dismiss()
                            // Start once the sheet is gone, so the recording opens on the app itself.
                            Task {
                                try? await Task.sleep(for: .milliseconds(600))
                                session.startRecording()
                            }
                        } label: {
                            Label("Record the Screen Instead", systemImage: "record.circle")
                        }
                    } footer: {
                        Text("Talk while you use the app. Turn on the pencil to draw on the screen.")
                    }
                }
                if let problem = session.setupProblem {
                    Section { SelfDriveProblemLabel(text: problem.message) }
                } else if let error = session.error ?? session.recordingError {
                    Section { SelfDriveProblemLabel(text: error) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Send Feedback")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(session.isSending ? "Sending\u{2026}" : "Send") {
                        Task { if await session.send() { dismiss() } }
                    }
                    .disabled(!session.canSend || session.setupProblem != nil)
                }
            }
            .onAppear {
                session.refreshConnection()
                focused = true
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 280)
        #endif
    }
}

struct ChangelogView: View {
    let session: SelfDriveSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let sections = session.sections
        NavigationStack {
            List {
                if let problem = session.setupProblem {
                    Section { SelfDriveProblemLabel(text: problem.message) }
                } else {
                    Section { ComposeRow(session: session) }
                }
                if !sections.needsAnswer.isEmpty {
                    Section("Needs Your Answer") {
                        ForEach(sections.needsAnswer) { item in QuestionRow(session: session, item: item) }
                    }
                }
                if !sections.upcoming.isEmpty {
                    Section("Upcoming") {
                        ForEach(sections.upcoming) { item in ItemRow(session: session, item: item) }
                    }
                }
                if !sections.done.isEmpty {
                    Section("Done") {
                        ForEach(sections.done) { row in
                            switch row {
                            case .build(let entry, let items): BuildRow(entry: entry, items: items)
                            case .feedback(let item): ItemRow(session: session, item: item)
                            }
                        }
                    }
                }
                if session.isLoading && !session.hasLoaded {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading your feedback\u{2026}").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            #endif
            .navigationTitle("Changelog")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable { await session.load() }
            .onAppear {
                session.refreshConnection()
                session.startRefreshing()
            }
            .onDisappear { session.stopRefreshing() }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}

private struct ComposeRow: View {
    let session: SelfDriveSession

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 8) {
            TextField("Send feedback", text: $session.draft, axis: .vertical)
                .lineLimit(1...6)
            HStack(alignment: .firstTextBaseline) {
                if let error = session.error {
                    SelfDriveProblemLabel(text: error)
                }
                Spacer()
                Button(session.isSending ? "Sending\u{2026}" : "Send") { Task { await session.send() } }
                    .disabled(!session.canSend)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct QuestionRow: View {
    let session: SelfDriveSession
    let item: FeedbackItem

    var body: some View {
        let typed = session.answers[item.id] ?? ""
        VStack(alignment: .leading, spacing: 8) {
            Text(item.text)
                .foregroundStyle(.secondary)
            if let question = item.resolution {
                Text(question).font(.callout.weight(.semibold))
            }
            TextField("Your answer", text: Binding(
                get: { session.answers[item.id] ?? "" },
                set: { session.answers[item.id] = $0 }), axis: .vertical)
                .lineLimit(1...6)
            HStack {
                Spacer()
                Button("Send Answer") { Task { await session.answer(item) } }
                    .disabled(session.isSending || typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ItemRow: View {
    let session: SelfDriveSession
    let item: FeedbackItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if item.hasMedia {
                    Image(systemName: "video")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Screen recording")
                }
                Text(item.text)
                    .foregroundStyle(item.isAnswer ? .secondary : .primary)
                    .lineLimit(6)
                Spacer(minLength: 8)
                Menu {
                    ForEach(FeedbackStatusChange.allCases, id: \.self) { status in
                        Button(status.label) { Task { await session.setStatus(item, status) } }
                            .disabled(item.status == status.rawValue)
                    }
                } label: {
                    Text(item.statusLabel).font(.footnote)
                }
                .fixedSize()
                .accessibilityLabel("Status: \(item.statusLabel)")
            }
            if let note = item.resolution, item.status != "needs_input", !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(item.tasks) { task in
                Label(task.title, systemImage: Self.symbol(task.status))
                    .font(.footnote)
                    .foregroundStyle(task.status == "skipped" ? .secondary : .primary)
            }
        }
        .padding(.vertical, 2)
    }

    static func symbol(_ status: String) -> String {
        switch status {
        case "done": return "checkmark.circle.fill"
        case "doing": return "circle.dotted"
        case "skipped": return "minus.circle"
        default: return "circle"
        }
    }
}

private struct BuildRow: View {
    let entry: ChangelogBuild
    let items: [FeedbackItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Build \(String(entry.build))").font(.headline)
            Text(entry.dateText).font(.footnote).foregroundStyle(.secondary)
            ForEach(Array(entry.items.enumerated()), id: \.offset) { _, line in
                Text(verbatim: "\u{2022} " + line).font(.callout)
            }
            ForEach(items) { item in
                Label(item.text, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
