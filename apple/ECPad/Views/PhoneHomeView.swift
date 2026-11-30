import SwiftUI

/// The iPhone's calm landing page: capture first, then the library's latest writing. It is kept
/// platform-neutral so the exact phone-sized composition can be rendered offscreen in tests.
struct PhoneHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.phoneLayout) private var phoneLayout
    @State private var captureFeedback = 0
    var voiceTransition: Namespace.ID?
    var compactCapture = false

    init(voiceTransition: Namespace.ID? = nil, compactCapture: Bool = false) {
        self.voiceTransition = voiceTransition
        self.compactCapture = compactCapture
    }

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.homeBody(model)
        #endif
        // Under a pushed screen on the iPhone, the cards it last showed (`homeCards(covered:)`).
        let cards = model.homeCards(covered: model.usesPhoneStack && !model.phonePath.isEmpty)
        if usesStack {
            stack(cards)
        } else {
            list(cards)
        }
    }

    /// The Mac draws Home as its other lists do, a lazy stack on the page gutter: a Mac `List` adds
    /// 8 pt of its own inside each row's insets, which no content margin removes, so Home's cards
    /// sat 24 pt from the column's edges where every other list's sit 16 (2026-11-14). It needs
    /// neither swipes nor pull to refresh. iOS (and offscreen phone renders) keep the `List`.
    private var usesStack: Bool {
        #if os(macOS)
        !phoneLayout
        #else
        false
        #endif
    }

    /// Rows only (no sections, no dividers): the tiles, date headers and every card share one
    /// page gutter, so their edges line up.
    private func list(_ cards: NoteCardList) -> some View {
        List {
            heading.modifier(HomeRow(top: 0, bottom: theme.space2))
            if Self.showsEmptyHint(total: cards.total, scanned: model.hasScannedLibrary) {
                emptyRecents.modifier(HomeRow(top: theme.space3, bottom: theme.space3))
            }
            sections(cards)
            seeAll.modifier(HomeRow(top: theme.space2, bottom: theme.space4))
        }
        .modifier(PhoneCardListStyle())
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .refreshable { await model.refresh() }
        .background(compactCapture ? Color.clear : theme.mainBg.color)
        .sensoryFeedback(.impact(weight: .light), trigger: captureFeedback)
    }

    /// The Mac's Home: `NotesCardStack`'s stack and spacing, on the same gutter.
    private func stack(_ cards: NoteCardList) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.space3) {
                heading.padding(.bottom, theme.space2)
                if Self.showsEmptyHint(total: cards.total, scanned: model.hasScannedLibrary) {
                    emptyRecents.padding(.vertical, theme.space3)
                }
                sections(cards)
                seeAll.padding(.top, theme.space2)
            }
            .padding(.horizontal, theme.pageGutter)
            .padding(.bottom, theme.space5)
        }
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(compactCapture ? Color.clear : theme.mainBg.color)
        .sensoryFeedback(.impact(weight: .light), trigger: captureFeedback)
    }

    /// A banner when one is due, then the capture tiles. No date line (2026-11-20, Eddie: the
    /// cards' date headers already say Today).
    private var heading: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            HomeBanner()
            capture
        }
    }

    /// The last 30 days' notes as the shared cards under their date headers (Today, …). In the list
    /// column (Mac, iPad: `compactCapture`) the open note's card is drawn selected, as in every
    /// other list; the iPhone pushes the note, so its Home never marks one.
    private func sections(_ cards: NoteCardList) -> some View {
        NoteCardSections(cards: cards, selectedPath: compactCapture ? model.listSelectedPath : nil) { item in
            model.openFromDrawer(item.path)
            if model.usesPhoneStack { model.phoneShowDetail() }
        }
    }

    private var seeAll: some View {
        Button("See All Notes") {
            model.selectScope(.all)
            if model.usesPhoneStack { model.phoneShowList() }
        }
        .font(theme.ui(theme.uiSize, .medium))
        .foregroundStyle(theme.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, theme.space3)
        .accessibilityHint("Shows every note in the library")
    }

    /// “Your writing will appear here” only once the library has been read and holds no recent
    /// note: never while its first scan is still running at launch (2026-11-14).
    static func showsEmptyHint(total: Int, scanned: Bool) -> Bool { scanned && total == 0 }

    private var capture: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            GlassEffectContainer {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: theme.space4) { newNote; record }
                    } else {
                        HStack(spacing: theme.space4) { newNote; record }
                    }
                }
            }
        }
    }

    private var newNote: some View {
        CaptureTile(title: "New Note", systemImage: "square.and.pencil", compact: compactCapture) {
            guard model.isUsable else { return }
            captureFeedback += 1
            model.newSheetFromHome()
        }
        // While the library opens a tap could do nothing: the tile says so (muted) and never buzzes.
        .disabled(!model.isUsable)
    }

    private var record: some View {
        Group {
            if let voiceTransition {
                recordTile
                    .matchedTransitionSource(id: HomeVoiceTransition.id, in: voiceTransition)
            } else {
                recordTile
            }
        }
    }

    private var recordTile: some View {
        CaptureTile(title: "Record", systemImage: "mic.fill", compact: compactCapture) {
            guard model.isUsable else { return }
            captureFeedback += 1
            model.recordVoiceMemoFromHome()
        }
        .disabled(!model.isUsable)
    }

    private var emptyRecents: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Text("Your writing will appear here")
                .font(theme.ui(theme.uiSizeTitle, .medium))
                .foregroundStyle(theme.textPrimary.color)
            Text("Start with New Note, or say what is on your mind.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

}

enum HomeVoiceTransition {
    static let id = "home-recording"
}

/// Reserved between the date and Capture. Deliberately empty until Home has something urgent
/// enough to deserve interrupting the writer.
struct HomeBanner: View {
    @Environment(AppModel.self) private var model

    /// The iCloud library holds notes while a folder is open: one tap uses it. The phone opened the
    /// parent of the Mac's library: one tap opens the library itself. Otherwise, while the library is
    /// the app's own folder: one tap opens iCloud Drive to pick another.
    @ViewBuilder var body: some View {
        if model.showCloudLibraryBanner {
            CloudLibraryBanner(visible: true) { model.useICloudLibrary() }
        } else if model.nestedLibraryCandidate != nil {
            NestedLibraryBanner(folder: model.nestedLibraryCandidate) { model.useNestedLibrary() }
        }
        #if os(iOS)
        if !model.showCloudLibraryBanner && model.nestedLibraryCandidate == nil && model.isUsingAppDocuments {
            LibraryPickBanner()
        }
        #endif
    }
}

#if os(iOS)
/// Shown while the library is the app's own folder: the writer's notes live in iCloud Drive.
struct LibraryPickBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.space3) {
            Text("Your notes are in iCloud Drive.")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Folder…") { model.showFolderPicker = true }
                .secondaryAction()
                .controlSize(.small)
        }
        .font(theme.ui(theme.uiSizeSm))
        .foregroundStyle(theme.textPrimary.color)
        .padding(.horizontal, theme.space4)
        .padding(.vertical, theme.space3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("library-pick-banner")
    }
}
#endif

private struct CaptureTile: View {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let systemImage: String
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space3) {
                Image(systemName: systemImage)
                    .font(theme.glyph(theme.homeCaptureGlyphSize, .medium))
                    .accessibilityHidden(true)
                Text(title)
                    .font(theme.ui(theme.uiSizeTitle, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle((isEnabled ? theme.textPrimary : theme.textMuted).color)
            .padding(.horizontal, theme.space4)
            .frame(maxWidth: .infinity, minHeight: compact ? theme.homeCaptureHeight * 0.75 : theme.homeCaptureHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: theme.homeCaptureRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.homeCaptureRadius, style: .continuous))
        .accessibilityLabel(title)
        .accessibilityHint(title == "Record" ? "Starts a voice note" : "Creates a note")
    }
}

/// A Home row on the page gutter, with no background or divider.
private struct HomeRow: ViewModifier {
    @Environment(\.theme) private var theme
    let top: CGFloat
    let bottom: CGFloat

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: top, leading: theme.pageGutter, bottom: bottom, trailing: theme.pageGutter))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// The existing library hierarchy, recast as Home's left overlay (Settings is at the top-right corner).
/// Equatable, its closures ignored (they only close the drawer and hand on the choice): a drag
/// frame or the keyboard in `PhoneShell` doesn't re-run the sidebar (2026-11-14).
struct PhoneLibraryDrawer: View, Equatable {
    #if DEBUG
    @Environment(AppModel.self) private var model
    #endif
    @Environment(\.theme) private var theme
    let onChoose: (AppModel.SidebarSelection) -> Void
    let onClose: () -> Void

    var body: some View {
        #if DEBUG
        let _ = RenderCounter.phoneDrawerBody(model)
        #endif
        SidebarView(onChoose: onChoose, phone: true, onSearch: onClose)
            .padding(.top, theme.space3)
            .frame(maxHeight: .infinity, alignment: .top)
            // The panel runs under the status bar and home indicator; its rows stay inside them.
            .background {
                Color.clear
                    .ecGlass(.chrome, in: RoundedRectangle(cornerRadius: theme.glassPanelRadius, style: .continuous), floating: true)
                    .ignoresSafeArea(edges: .vertical)
            }
            .accessibilityLabel("Library")
            .accessibilityIdentifier(Self.accessibilityID)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { true }

    /// UI tests scope drawer queries to this panel (Home's own toolbar stays in the hierarchy).
    static let accessibilityID = "library-drawer"
}
