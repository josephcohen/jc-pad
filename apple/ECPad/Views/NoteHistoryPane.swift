import SwiftUI

#if os(macOS)
struct NoteHistoryPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HistoryHeader(close: { model.closeDraftPane() })
            HistoryScrubber()
                .padding(.horizontal, theme.space5)
                .padding(.bottom, theme.space4)
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            if model.historyVersions.isEmpty {
                HistoryEmpty()
            } else {
                HStack(spacing: 0) {
                    HistoryTimeline(pushesVersion: false)
                        .frame(width: theme.notePanelWidth)
                    theme.mdHr.color.frame(width: theme.notePanelDividerWidth)
                    NoteHistoryVersionView()
                }
            }
        }
        .padding(.top, theme.space4)
        .background(theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Document History")
    }
}
#endif

struct NoteHistoryListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if model.historyVersions.isEmpty { HistoryEmpty() }
            else { HistoryTimeline(pushesVersion: true) }
        }
        .background(theme.mainBg.color)
        .navigationTitle("History")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct HistoryHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let close: () -> Void

    var body: some View {
        HStack(spacing: theme.space3) {
            Text("History")
                .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Toggle("Show changes", isOn: Binding(get: { model.historyShowsChanges }, set: { model.historyShowsChanges = $0 }))
                .toggleStyle(.switch)
                .controlSize(.small)
            #if os(macOS)
            TitleIcon(symbol: "xmark", label: "Close History", help: "Close History") { close() }
            #endif
        }
        .padding(.horizontal, theme.space5)
        .padding(.bottom, theme.space3)
    }
}

private struct HistoryScrubber: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.space3) {
            Button { model.stepHistory(-1) } label: { Image(systemName: "arrow.left") }
                .disabled(index <= 0)
                .accessibilityLabel("Newer version")
            Slider(value: Binding(get: { Double(index) }, set: { select(Int($0.rounded())) }),
                   in: 0...Double(max(model.historyVersions.count - 1, 1)), step: 1)
                .disabled(model.historyVersions.count < 2)
                .accessibilityLabel("History timeline")
            Button { model.stepHistory(1) } label: { Image(systemName: "arrow.right") }
                .disabled(index >= model.historyVersions.count - 1)
                .accessibilityLabel("Older version")
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.iconFg.color)
    }

    private var index: Int { model.historyVersions.firstIndex { $0.id == model.selectedHistoryID } ?? 0 }
    private func select(_ index: Int) {
        guard model.historyVersions.indices.contains(index) else { return }
        model.selectHistoryVersion(model.historyVersions[index].id)
    }
}

private struct HistoryTimeline: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let pushesVersion: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.space1, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.versions) { version in
                            Button { model.selectHistoryVersion(version.id, pushOnPhone: pushesVersion) } label: {
                                HistoryRow(version: version, selected: !pushesVersion && version.id == model.selectedHistoryID)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(group.title)
                            .font(theme.ui(theme.uiSizeSm, .semibold))
                            .foregroundStyle(theme.textMuted.color)
                            .padding(.horizontal, theme.space4)
                            .padding(.vertical, theme.space2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.mainBg.color)
                    }
                }
            }
            .padding(.vertical, theme.space2)
        }
    }

    private var groups: [HistoryDayGroup] { HistoryDayGroup.make(model.historyVersions) }
}

private struct HistoryRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let version: NoteHistoryVersion
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            HStack(spacing: theme.space2) {
                Text(version.timestamp.formatted(date: .omitted, time: .shortened))
                    .font(theme.ui(theme.uiSize, .medium).monospacedDigit())
                if version.pinned { Image(systemName: "pin.fill").font(theme.ui(theme.uiSizeSm)) }
                Spacer(minLength: 0)
                Text(model.historyDeltas[version.id] ?? "+0 / −0 words")
                    .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                    .foregroundStyle(theme.textMuted.color)
            }
            Text(version.label.map { "\(version.device) · \($0)" } ?? version.device)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
        }
        .padding(.horizontal, theme.space4)
        .padding(.vertical, theme.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? theme.rowHighlight.color : Color.clear, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius))
        .padding(.horizontal, theme.space2)
        .contentShape(Rectangle())
        .accessibilityLabel("\(version.device), \(version.label ?? "unnamed version"), \(version.timestamp.formatted(date: .omitted, time: .shortened)), \(model.historyDeltas[version.id] ?? "")")
    }
}

struct NoteHistoryVersionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            HistoryHeader(close: {})
                .padding(.top, theme.space3)
            HistoryScrubber().padding(.horizontal, theme.space5).padding(.bottom, theme.space3)
            #endif
            Group {
                if model.historyShowsChanges {
                    ScrollView { HistoryChangedText(diff: model.selectedHistoryDiff) }
                } else {
                    MarkdownEditor(controller: model.historyEditor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
            actions
        }
        .background(theme.mainBg.color)
        .navigationTitle(model.selectedHistoryVersion?.label ?? "Version")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var actions: some View {
        HStack(spacing: theme.space4) {
            Button("Restore This Version") { model.restoreHistoryVersion() }
                .primaryAction(theme)
            Menu {
                Button("Copy") { model.copyHistoryVersion() }
                Button("Open as New Note") { model.openHistoryVersionAsNewNote() }
                Button("Name This Version…") { model.nameHistoryVersion() }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Version actions")
        }
        .padding(theme.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HistoryChangedText: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let diff: NoteHistoryDiff

    var body: some View {
        changedText
            .font(editorFont)
            .foregroundStyle(theme.textPrimary.color)
            .lineSpacing(Theme.lineSpacing(column.editorFont(size: column.editorSize), multiple: column.editorLineHeight))
            .textSelection(.enabled)
            .frame(maxWidth: column.editorMeasure, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
            .padding(.horizontal, theme.space5)
            .padding(.vertical, theme.editorPadTop)
    }

    private var column: Theme { theme.with(model.typography) }
    private var editorFont: Font { Font(column.editorFont(size: column.editorSize)) }
    private var changedText: Text { Text(changedString) }
    private var changedString: AttributedString {
        var result = AttributedString()
        for (index, segment) in diff.segments.enumerated() {
            var text = AttributedString((index == 0 ? "" : " ") + segment.text)
            switch segment.kind {
            case .unchanged: break
            case .added: text.underlineStyle = .single
            case .removed: text.strikethroughStyle = .single
            }
            result.append(text)
        }
        return result
    }
}

private struct HistoryEmpty: View {
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: theme.space3) {
            Text("No earlier versions")
                .font(theme.ui(theme.uiSizeTitle, .medium))
            Text("History begins after this note changes.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.mainBg.color)
    }
}

private struct HistoryDayGroup: Identifiable {
    var id: Date
    var title: String
    var versions: [NoteHistoryVersion]

    static func make(_ versions: [NoteHistoryVersion], now: Date = Date(), calendar: Calendar = .current) -> [Self] {
        Dictionary(grouping: versions) { calendar.startOfDay(for: $0.timestamp) }
            .map { day, versions in
                let title: String
                if calendar.isDateInToday(day) { title = "Today" }
                else if calendar.isDateInYesterday(day) { title = "Yesterday" }
                else { title = day.formatted(date: .abbreviated, time: .omitted) }
                return Self(id: day, title: title, versions: versions.sorted { $0.timestamp > $1.timestamp })
            }
            .sorted { $0.id > $1.id }
    }
}
