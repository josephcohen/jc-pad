import SwiftUI

/// The Insights page, meant to be read once a day: the date, For You Today (picks to learn, ideas,
/// things to try and read), On this day, then the conversation with Claude (Mac), From Claude, This
/// week and month, Themes over time, People, and Patterns and tensions. Every item is an outlined
/// card; empty sections are left out. Mac and iPad show it in place of the note; the iPhone pushes
/// it. Every claim shows its sources with the day they were written; a source opens a preview of
/// the passage in its note. Rendering never reads credentials or starts a request (the Mac writes
/// insights; iOS reads them).
struct InsightsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Sections showing every item (Show more).
    @State private var expanded: Set<String> = []
    private var ai: LibraryAIController { model.libraryAI }
    private var insights: InsightsController { model.libraryAI.insights }
    static let chatAnchor = "insights.chat"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    BackToNoteButton()
                    header
                    forYouToday
                    onThisDay
                    #if os(macOS)
                    Group { if ai.enabled { chat } else { setup } }
                        .id(Self.chatAnchor)
                    #endif
                    fromClaude
                    if insights.state.updated == nil {
                        if showsNotWrittenHint {
                            Text(Self.notWrittenHint(working: ai.isWorking || insights.isWorking || insights.isDownloadingFromMac))
                                .foregroundStyle(theme.textMuted.color)
                                .padding(.top, theme.insightsSectionGap)
                        }
                    } else {
                        sections
                    }
                }
                .frame(maxWidth: theme.insightsMeasure, alignment: .leading)
                .padding(.horizontal, theme.space6)
                .padding(.top, topInset)
                .padding(.bottom, theme.space8)
                .frame(maxWidth: .infinity)
            }
            #if os(macOS)
            // Ask (⌘K) and Discuss open a conversation: bring it into view.
            .onChange(of: model.conversations.activeConversation?.id) { _, id in
                guard id != nil else { return }
                // The drawer's ease, not the default spring; a jump with Reduce Motion.
                withAnimation(Motion.animation(.easeOut(duration: theme.drawerAnimation), reduced: reduceMotion)) {
                    proxy.scrollTo(Self.chatAnchor, anchor: .top)
                }
            }
            .onAppear {
                if model.conversations.isChatting { proxy.scrollTo(Self.chatAnchor, anchor: .top) }
            }
            #endif
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
        .navigationTitle("Insights")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Insights")
        // iOS: the Mac's latest copy, read again each time the page opens. Mac: the Personal OS
        // people directory for the People section (only when paired).
        .task {
            #if os(macOS)
            model.personalOSActivities.loadDirectory()
            #endif
            await insights.refreshFromMac()
        }
    }

    /// The Personal OS person a People entry names, and their profile link: Mac, paired, from the
    /// directory; iOS, as the Mac matched it in its shared copy.
    private func personalOSMatch(_ person: PersonTrend) -> (name: String, url: URL?)? {
        #if os(macOS)
        model.personalOSActivities.match(person).map { ($0.person.name, $0.url) }
        #else
        person.personalOS.map { ($0.name, $0.profileURL) }
        #endif
    }

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space6
        #else
        theme.space5
        #endif
    }

    /// Mac with Library AI off: the setup text already says what to do.
    private var showsNotWrittenHint: Bool {
        #if os(macOS)
        ai.enabled
        #else
        true
        #endif
    }

    /// Before the first insights: why the page is empty, in plain words. iOS: `working` is
    /// iCloud Drive downloading the Mac's copy.
    static func notWrittenHint(working: Bool) -> String {
        #if os(macOS)
        working ? "Insights are written once Library AI has read your notes." : "No insights yet. They are written once a day from your analyzed notes."
        #else
        working ? "Downloading insights from your Mac…" : "Insights are written on your Mac and appear here once iCloud Drive syncs this library."
        #endif
    }

    // MARK: Header

    /// "Insights", today's date large, then when it was written (and Refresh on the Mac).
    private var header: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Text("Insights")
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: Self.dateTitle(Date()))
                .font(theme.ui(theme.insightsDateSize, .bold))
                .tracking(-0.45)
            // When it was written and Refresh, only once there is something written (or being written)
            // and Library AI is on: an empty page says why in the setup or the hint instead.
            if showsUpdatedRow {
                HStack(spacing: theme.space3) {
                    Text(verbatim: updatedLine)
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                    if insights.isWorking { BusySpinner(label: "Writing insights") }
                    Spacer(minLength: theme.space3)
                    #if os(macOS)
                    Button("Refresh Insights") { insights.refresh() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!insights.canRefresh || !model.isUsable)
                        .help("Writes every section again from your analyzed notes, with new picks for today")
                    #endif
                }
                .padding(.top, theme.space1)
            }
            if let error = insights.error {
                Text(verbatim: error).font(theme.ui(theme.uiSizeSm))
            }
        }
    }

    /// The updated line and Refresh show once insights are written or being written, with Library AI on (Mac).
    private var showsUpdatedRow: Bool {
        #if os(macOS)
        guard ai.enabled else { return false }
        #endif
        return Self.showsUpdatedRow(written: insights.state.updated != nil, working: insights.isWorking)
    }

    static func showsUpdatedRow(written: Bool, working: Bool) -> Bool { written || working }

    /// "Monday, October 26".
    static func dateTitle(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    private var updatedLine: String {
        Self.updatedLine(updated: insights.state.updated, status: insights.isWorking ? insights.status : nil,
                         fromMac: insights.readsFromMac, downloading: insights.isDownloadingFromMac)
    }

    /// "Updated Oct 5, 2026 at 9:41 AM" (iOS adds "on your Mac", and says when a newer copy is downloading).
    static func updatedLine(updated: Date?, status: String?, fromMac: Bool, downloading: Bool) -> String {
        if let status { return status }
        guard let updated else { return "Not written yet" }
        let line = "Updated \(updated.formatted(date: .abbreviated, time: .shortened))" + (fromMac ? " on your Mac" : "")
        return downloading ? line + " · Downloading newer…" : line
    }

    // MARK: For You Today

    /// The day's picks (hidden when there are none). Picks from an earlier day say so.
    @ViewBuilder
    private var forYouToday: some View {
        let picks = insights.today
        if !picks.isEmpty {
            let detail = insights.picksAreFromEarlierDay
                ? insights.state.todayDay.map { "From \(WrittenDate.display($0))" }
                : "\(picks.count) \(picks.count == 1 ? "pick" : "picks")"
            VStack(alignment: .leading, spacing: theme.space4) {
                InsightsSectionTitle(title: "For You Today", detail: detail)
                ForEach(picks) { pick in
                    DailyPickCard(pick: pick, onDiscuss: discussAction(pick),
                                  onStart: { model.startNote(from: pick) }, onDismiss: { insights.dismiss(pick) })
                        .insightCard(theme)
                }
            }
            .padding(.top, theme.space7)
        }
    }

    /// Mac: Discuss opens a library conversation. iOS: none.
    private func discussAction(_ pick: DailyPick) -> (() -> Void)? {
        #if os(macOS)
        ai.enabled ? { model.discuss(pick) } : nil
        #else
        nil
        #endif
    }

    // MARK: Chat (Mac)

    #if os(macOS)
    /// Talk with Claude about the library: its Insights and the passages chosen for each message (⌘K's Ask lands here).
    private var chat: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            InsightsSectionTitle(title: "Ask Claude", detail: nil)
            ChatView()
        }
        .padding(.top, theme.insightsSectionGap)
    }

    /// Library AI off: what it does and where to turn it on.
    private var setup: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            Text(verbatim: "Library AI reads your notes to write insights, organize folders and answer questions with exact quotes. " + AISettingsSection.whatIsSent)
                .foregroundStyle(theme.textMuted.color)
            Toggle("Enable Library AI for this library", isOn: Binding(get: { ai.enabled }, set: { ai.setEnabled($0) }))
                .disabled(!model.isUsable)
            SettingsLink { Text("Configure Claude in Settings…") }
            if let error = ai.error { Text(verbatim: error) }
        }
        .padding(.top, theme.insightsSectionGap)
    }
    #endif

    // MARK: From Claude

    /// What Claude would like you to see; hidden when empty.
    @ViewBuilder
    private var fromClaude: some View {
        section("fromClaude", "From Claude", insights.fromClaude) { note in
            ClaudeNoteView(note: note, onDiscuss: discussAction(note), onDismiss: { insights.dismiss(note) })
        }
    }

    /// Mac: Discuss (a library conversation opened by the item). iOS: Dismiss only.
    private func discussAction(_ note: ClaudeNote) -> (() -> Void)? {
        #if os(macOS)
        insights.onDiscuss.map { discuss in { discuss(note) } }
        #else
        nil
        #endif
    }

    // MARK: Sections

    @ViewBuilder
    private var sections: some View {
        let state = insights.state
        section("recent", "This week and month", state.recent) { item in
            InsightItemView(item: item)
        }
        section("themes", "Themes over time", state.themes) { trend in
            ThemeTrendView(trend: trend, month: WrittenDate.month(WrittenDate.day(Date())))
        }
        section("people", "People", state.people) { person in
            PersonTrendView(person: person, match: personalOSMatch(person))
        }
        section("patterns", "Patterns and tensions", state.patterns) { item in
            InsightItemView(item: item)
        }
    }

    /// Passages written on this day in earlier months and years; hidden when there are none.
    private var onThisDay: some View {
        section("onThisDay", "On this day", insights.onThisDay.map { IdentifiedQuote(quote: $0) }) { item in
            QuoteButton(quote: item.quote)
        }
    }

    /// A section (left out when empty): its title and count, at most `Insights.visibleItems` cards,
    /// then Show more / Show less.
    @ViewBuilder
    private func section<Item: Identifiable, Row: View>(_ id: String, _ title: String, _ items: [Item],
                                                        @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        if !items.isEmpty {
            let showsAll = expanded.contains(id)
            VStack(alignment: .leading, spacing: theme.space4) {
                InsightsSectionTitle(title: title, detail: items.count > 1 ? "\(items.count)" : nil)
                ForEach(Array(items.prefix(showsAll ? items.count : Insights.visibleItems))) { item in
                    row(item).insightCard(theme)
                }
                if items.count > Insights.visibleItems {
                    Button(showsAll ? "Show Less" : "Show More (\(items.count - Insights.visibleItems))") {
                        if showsAll { expanded.remove(id) } else { expanded.insert(id) }
                    }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                }
            }
            .padding(.top, theme.insightsSectionGap)
        }
    }
}

/// An Insights section's title, with a muted detail (a count, "From Oct 25") after it.
struct InsightsSectionTitle: View {
    @Environment(\.theme) private var theme
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space3) {
            Text(verbatim: title)
                .font(theme.ui(theme.insightsSectionSize, .medium))
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(verbatim: detail)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
    }
}

extension View {
    /// An Insights item's surface: padded, an outline and no fill (like project artifact cards).
    func insightCard(_ theme: Theme) -> some View {
        padding(theme.space5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .artifactCard(theme, selected: false)
    }
}

/// A For You Today pick: its kind with a glyph, the thing itself, why it fits and where to start,
/// the passage that prompted it, then quiet "Start Note · Discuss · Dismiss".
struct DailyPickCard: View {
    @Environment(\.theme) private var theme
    let pick: DailyPick
    var onDiscuss: (() -> Void)?
    var onStart: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Label(pick.kind.label, systemImage: pick.kind.symbol)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
            Text(verbatim: ClaudeText.displayQuotes(pick.title))
                .font(theme.ui(theme.insightsCardTitleSize, .medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: ClaudeText.displayQuotes(pick.body))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let quote = pick.quote { QuoteButton(quote: quote) }
            HStack(spacing: theme.space2) {
                Button("Start Note", action: onStart)
                    .help("A new note titled “\(pick.title)”, with why it was suggested")
                Text(verbatim: "·").accessibilityHidden(true)
                if let onDiscuss {
                    Button("Discuss", action: onDiscuss)
                        .help("Talk this over with Claude")
                    Text(verbatim: "·").accessibilityHidden(true)
                }
                Button("Dismiss", action: onDismiss)
                    .help("Hides this on this device")
            }
            .buttonStyle(.plain)
            .font(theme.ui(theme.uiSizeSm, .medium))
            .foregroundStyle(theme.textMuted.color)
            .padding(.top, theme.space1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(pick.kind.label): \(pick.title)")
    }
}

private struct IdentifiedQuote: Identifiable {
    let quote: InsightQuote
    var id: String { quote.chunkID + "\u{0}" + quote.day + "\u{0}" + quote.quote }
}

/// A claim: its label, title, body and dated quotes.
struct InsightItemView: View {
    @Environment(\.theme) private var theme
    let item: InsightItem

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Text(verbatim: item.label).font(theme.ui(theme.uiSizeSm, .medium)).foregroundStyle(theme.textMuted.color)
            Text(verbatim: ClaudeText.displayQuotes(item.title)).font(theme.ui(theme.insightsCardTitleSize, .medium))
            Text(verbatim: ClaudeText.displayQuotes(item.body)).lineSpacing(3).textSelection(.enabled)
            ForEach(item.quotes, id: \.self) { QuoteButton(quote: $0) }
            if item.label == AppModel.openLoopLabel { OpenLoopAction(item: item) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A From Claude item: its kind, title, body, optional quote, then quiet "Discuss · Dismiss".
struct ClaudeNoteView: View {
    @Environment(\.theme) private var theme
    let note: ClaudeNote
    var onDiscuss: (() -> Void)?
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Text(verbatim: note.kind.label).font(theme.ui(theme.uiSizeSm, .medium)).foregroundStyle(theme.textMuted.color)
            Text(verbatim: ClaudeText.displayQuotes(note.title)).font(theme.ui(theme.insightsCardTitleSize, .medium))
            Text(verbatim: ClaudeText.displayQuotes(note.body)).lineSpacing(3).textSelection(.enabled)
            if let quote = note.quote { QuoteButton(quote: quote) }
            HStack(spacing: theme.space2) {
                if let onDiscuss {
                    Button("Discuss", action: onDiscuss)
                        .help("Talk this over with Claude")
                    Text(verbatim: "·").accessibilityHidden(true)
                }
                Button("Dismiss", action: onDismiss)
                    .help("Hides this on this device")
                    .accessibilityHint("Hides this on this device")
            }
            .buttonStyle(.plain)
            .font(theme.ui(theme.uiSizeSm, .medium))
            .foregroundStyle(theme.textMuted.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Mac, paired with Personal OS: a quiet Send to Personal OS under an open loop (its title, dated
/// quotes and a link to the note go to smart capture, which decides what it becomes, usually a
/// to-do), then “Sent to Personal OS” for good. Hidden otherwise (and always on iOS).
struct OpenLoopAction: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: InsightItem

    var body: some View {
        if model.canSendOpenLoops {
            VStack(alignment: .leading, spacing: theme.space2) {
                if model.openLoopSent(item) {
                    // A state, not a button: regular weight and a check, beside the button's medium.
                    Text("\(Image(systemName: "checkmark")) Sent to Personal OS")
                        .fontWeight(.regular)
                        .accessibilityLabel("Sent to Personal OS")
                } else if model.openLoopSending(item) {
                    Text("Sending to Personal OS…")
                } else {
                    Button("Send to Personal OS") { model.sendOpenLoop(item) }
                        .buttonStyle(.plain)
                        .disabled(model.personalOSCapture.isWorking || !model.isUsable)
                        .help("Adds this to Personal OS with its quotes, the days they were written and a link to the note. Personal OS decides what it becomes, usually a to-do.")
                }
                if let error = model.openLoopError(item) { Text(verbatim: error).font(theme.ui(theme.uiSizeSm)) }
            }
            .font(theme.ui(theme.uiSizeSm, .medium))
            .foregroundStyle(theme.textMuted.color)
        }
    }
}

/// A recurring theme: name and 12-month sparkline, first and latest days, how it changed.
struct ThemeTrendView: View {
    @Environment(\.theme) private var theme
    let trend: ThemeTrend
    /// The sparkline's last month (`yyyy-MM`): this month.
    let month: String

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            HStack(alignment: .center, spacing: theme.space4) {
                Text(verbatim: trend.name).font(theme.ui(theme.insightsCardTitleSize, .medium))
                Spacer(minLength: theme.space3)
                Sparkline(values: trend.series(endingAt: month))
                    .help(trend.explanation)
            }
            Text(verbatim: "First \(WrittenDate.display(trend.first)) · Latest \(WrittenDate.display(trend.latest)) · \(trend.passages) \(trend.passages == 1 ? "passage" : "passages")")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            if !trend.change.isEmpty { Text(verbatim: ClaudeText.displayQuotes(trend.change)).lineSpacing(3).textSelection(.enabled) }
            ForEach(trend.quotes, id: \.self) { QuoteButton(quote: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Someone you write about: last written day, passages naming them, how it shifted.
struct PersonTrendView: View {
    @Environment(\.theme) private var theme
    let person: PersonTrend
    /// The Personal OS person this is (Mac, paired): shown by that name, with a quiet profile link.
    var match: (name: String, url: URL?)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space3) {
            Text(verbatim: match?.name ?? person.name).font(theme.ui(theme.insightsCardTitleSize, .medium))
            HStack(spacing: 0) {
                Text(verbatim: "Last written \(WrittenDate.display(person.lastDay)) · \(person.mentions) \(person.mentions == 1 ? "passage" : "passages")")
                if let url = match?.url {
                    Text(verbatim: " · ")
                    Link("Open in Personal OS", destination: url)
                        .tint(theme.textMuted.color)
                        .accessibilityHint("Opens \(match?.name ?? person.name) in Personal OS in your browser")
                }
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            if !person.change.isEmpty { Text(verbatim: ClaudeText.displayQuotes(person.change)).lineSpacing(3).textSelection(.enabled) }
            ForEach(person.quotes, id: \.self) { QuoteButton(quote: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An exact quote behind a claim, as a quiet source line: the quote beside a thin rule, then its
/// day and note. Tapping shows the passage in its note (`InsightSourcePreview`: a popover on the
/// Mac, a sheet on iPhone and iPad), with Open Note there.
struct QuoteButton: View {
    @Environment(\.theme) private var theme
    let quote: InsightQuote
    @State private var previewing = false
    @State private var hovering = false

    var body: some View {
        Button { previewing = true } label: {
            HStack(alignment: .top, spacing: theme.space3) {
                Capsule()
                    .fill(theme.mdHr.color)
                    .frame(width: theme.space1)
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text(verbatim: "“\(quote.quote)”")
                        .foregroundStyle(theme.textPrimary.color.opacity(0.85))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: theme.space2) {
                        Image(systemName: "doc.text").accessibilityHidden(true)
                        Text(verbatim: WrittenDate.display(quote.day) + " · " + (quote.title.isEmpty ? "Untitled" : quote.title))
                            .lineLimit(1)
                    }
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, theme.space2)
            .padding(.horizontal, theme.space2)
            .background(hovering ? theme.rowHover.color : Color.clear, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -theme.space2)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows this passage in its note")
        #if os(macOS)
        .popover(isPresented: $previewing, arrowEdge: .bottom) {
            InsightSourcePreview(quote: quote) { previewing = false }
        }
        #else
        .sheet(isPresented: $previewing) {
            InsightSourcePreview(quote: quote) { previewing = false }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        #endif
    }
}

/// A source's preview: its note and day, the passage around the quote with the quote marked, and
/// Open Note (which opens the note at the quote, as the page's sources used to).
struct InsightSourcePreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let quote: InsightQuote
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            HStack(alignment: .top, spacing: theme.space3) {
                Image(systemName: "doc.text")
                    .foregroundStyle(theme.iconFg.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text(verbatim: quote.title.isEmpty ? "Untitled" : quote.title)
                        .font(theme.ui(theme.insightsCardTitleSize, .semibold))
                        .lineLimit(2)
                    Text(verbatim: "Written \(WrittenDate.display(quote.day))")
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                }
                Spacer(minLength: 0)
            }
            Divider()
            passage
            HStack {
                Spacer()
                Button("Open Note") {
                    close()
                    model.openInsightQuote(quote)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.isUsable)
            }
        }
        .padding(theme.space5)
        #if os(macOS)
        .frame(width: theme.insightsPreviewWidth)
        #endif
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Source: \(quote.title)")
    }

    @ViewBuilder
    private var passage: some View {
        if let context = model.insightContext(quote) {
            ScrollView {
                Text(Self.attributed(context, theme: theme))
                    .lineSpacing(theme.space1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: theme.insightsPreviewHeight)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: theme.space3) {
                Text(verbatim: "“\(quote.quote)”")
                Text("The note has changed since this was written, or it isn't downloaded yet.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
    }

    /// The surroundings muted, the quote in the primary color, medium weight, on the highlight fill.
    static func attributed(_ context: PassageContext, theme: Theme) -> AttributedString {
        var before = AttributedString((context.cutBefore ? "… " : "") + context.before)
        var match = AttributedString(context.match)
        var after = AttributedString(context.after + (context.cutAfter ? " …" : ""))
        before.foregroundColor = theme.textMuted.color
        after.foregroundColor = theme.textMuted.color
        match.foregroundColor = theme.textPrimary.color
        match.backgroundColor = theme.passageMatchBg.color
        match.font = theme.ui(theme.uiSize, .medium)
        return before + match + after
    }
}

/// A quoted passage on a glass block (the quiet field fill without glass): "Oct 5, 2026 · Note title", then the quote.
struct QuoteBlock: View {
    @Environment(\.theme) private var theme
    let title: String
    let day: String?
    let quote: String

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            HStack(spacing: theme.space2) {
                if let day { Text(verbatim: WrittenDate.display(day)).font(theme.ui(theme.uiSizeSm, .medium)) }
                if day != nil { Text(verbatim: "·").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color) }
                Text(verbatim: title.isEmpty ? "Untitled" : title)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
            }
            Text(verbatim: quote).foregroundStyle(theme.textMuted.color)
        }
        .multilineTextAlignment(.leading)
        .padding(theme.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ecGlass(.panel, in: theme.blockShape, solid: theme.fieldBg)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Passages per month over the last 12 months: a gray line, the latest month as a dot.
struct Sparkline: View {
    @Environment(\.theme) private var theme
    let values: [Int]

    var body: some View {
        let peak = max(1, values.max() ?? 1)
        let w = theme.sparklineWidth, h = theme.sparklineHeight, inset = theme.sparklineDot / 2
        let points = values.enumerated().map { i, v in
            CGPoint(x: values.count > 1 ? inset + (w - 2 * inset) * CGFloat(i) / CGFloat(values.count - 1) : w / 2,
                    y: h - inset - (h - 2 * inset) * CGFloat(v) / CGFloat(peak))
        }
        ZStack(alignment: .topLeading) {
            Path { path in
                guard let first = points.first else { return }
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            .stroke(theme.textMuted.color, style: StrokeStyle(lineWidth: theme.sparklineStroke, lineCap: .round, lineJoin: .round))
            if let last = points.last {
                Circle()
                    .fill(theme.textPrimary.color)
                    .frame(width: theme.sparklineDot, height: theme.sparklineDot)
                    .offset(x: last.x - inset, y: last.y - inset)
            }
        }
        .frame(width: w, height: h)
        .accessibilityElement()
        .accessibilityLabel("Passages per month, last \(values.count) months")
        .accessibilityValue(values.map(String.init).joined(separator: ", "))
    }
}
