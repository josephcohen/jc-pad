#if os(iOS)
import SwiftUI

/// iPhone: Home is the stack root. The library drawer chooses a list or detail, and notes, links
/// and files push above it. Back buttons say where they return. The 64 pt mic floats over a note.
struct PhoneShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The software keyboard is up (the floating mic hides).
    @State private var keyboardUp = false
    /// True only after the editor has stopped at its bottom edge.
    @State private var noteAtRestAtEnd = false
    @State private var drawerOpen = false
    /// The drawer is sliding away (it stays mounted until it is off screen).
    @State private var drawerClosing = false
    @State private var openingDrag: CGFloat = 0
    /// The shell's size: in landscape the folding iPhone's bar is vertical (`MarkupDonePlacement`).
    @State private var size: CGSize = .zero
    @GestureState private var closingDrag: CGFloat = 0
    @Namespace private var voiceTransition

    /// The root's title (the list's back button reads it).
    static let rootTitle = "EC Pad"

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            let drawerWidth = min(proxy.size.width * theme.drawerPhoneWidthFraction, theme.drawerPhoneMaxWidth)
            let reveal = drawerOpen ? drawerWidth + min(0, closingDrag) : openingDrag
            let progress = min(max(reveal / drawerWidth, 0), 1)
            ZStack(alignment: .leading) {
                NavigationStack(path: $model.phonePath) {
                    PhoneHomeView(voiceTransition: voiceTransition)
                        .background(BackButtonTitle(title: Self.rootTitle))
                        .navigationTitle("")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            // While the drawer covers Home its toolbar leaves the bar entirely: accessibility
                            // modifiers on a bar item don't reach UIKit's button, so VoiceOver would find it.
                            if progress == 0 {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button { setDrawer(open: true) } label: { Image(systemName: "line.3.horizontal") }
                                        .accessibilityLabel("Library")
                                }
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button { model.openGlobalSearch() } label: { Image(systemName: "magnifyingglass") }
                                        .accessibilityLabel("Search")
                                }
                            }
                        }
                        .navigationDestination(for: AppModel.PhoneRoute.self) { route in
                            switch route {
                            case .list: PhoneListScreen()
                            case .detail: detail
                            case .recording: recording
                            case .history: NoteHistoryListView()
                            case .historyVersion(_): NoteHistoryVersionView()
                            }
                        }
                }
                .environment(\.phoneLayout, true)
                .tint(theme.iconFg.color)
                .accessibilityHidden(progress > 0)

                theme.textPrimary.color.opacity(theme.dimOpacity * progress)
                    .ignoresSafeArea()
                    .allowsHitTesting(progress > 0)
                    .onTapGesture { setDrawer(open: false) }
                    .accessibilityHidden(true)

                // Mounted only where it can be used (Home, or while it slides away): under a pushed
                // note nothing of it re-runs on an autosave or the keyboard (2026-11-14).
                if model.phonePath.isEmpty || drawerOpen || drawerClosing {
                    PhoneLibraryDrawer(onChoose: { selection in
                        setDrawer(open: false)
                        model.phoneChose(selection)
                    }, onClose: { setDrawer(open: false) })
                        .equatable()
                        .frame(width: drawerWidth)
                        .offset(x: -drawerWidth + reveal)
                        .gesture(closeGesture(width: drawerWidth))
                        .allowsHitTesting(progress > 0)
                        .accessibilityHidden(progress == 0)
                }
            }
            // A swipe from the screen's left edge pulls the drawer out under the finger (a real
            // edge pan: taps and scrolls beside the edge reach Home's cards and list).
            .background(LeftEdgePan(isEnabled: !drawerOpen && model.phonePath.isEmpty,
                                    changed: { openingDrag = min(max($0, 0), drawerWidth) },
                                    ended: { setDrawer(open: $0 > drawerWidth / 4) }))
            // Home's colour runs under the status bar and the home indicator (no clip: the
            // drawer waits off-screen to the left, where nothing shows).
            .background(theme.mainBg.color.ignoresSafeArea())
            .onChange(of: model.phonePath) { if !model.phonePath.isEmpty { setDrawer(open: false) } }
            .onChange(of: model.showGlobalSearch) { if model.showGlobalSearch { setDrawer(open: false) } }
            .overlay {
                // One tap records: over the note (or its empty state), never over the keyboard or a list.
                if !model.phoneShowsLiveVersion,
                   let placement = model.floatingMicPlacement(keyboardUp: keyboardUp, drawerVisible: !model.phoneShowsDetail,
                                                              noteAtRestAtEnd: noteAtRestAtEnd) {
                    FloatingMicLayer(placement: placement)
                        .ignoresSafeArea(.keyboard)
                        .transition(.opacity)
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onAppear {
            model.usesPhoneStack = true
            model.editor.onViewportRestingAtEndChange = { noteAtRestAtEnd = $0 }
            noteAtRestAtEnd = model.editor.viewportIsAtEnd
        }
        .onDisappear { model.editor.onViewportRestingAtEndChange = nil }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }

    private func setDrawer(open: Bool) {
        let change = {
            drawerOpen = open
            openingDrag = 0
        }
        if reduceMotion { change(); return }
        if !open && (drawerOpen || openingDrag > 0) { drawerClosing = true }
        withAnimation(.easeOut(duration: theme.drawerAnimation), change) {
            if !drawerOpen { drawerClosing = false }
        }
    }

    private func closeGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: theme.space2)
            .updating($closingDrag) { value, state, _ in state = min(0, value.translation.width) }
            .onEnded { value in if value.translation.width < -width / 4 { setDrawer(open: false) } }
    }

    private var detail: some View {
        DetailColumn()
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(detailTitle)
            // Marking up: the mode's own bar; no Back (nor its swipe) until it ends.
            .navigationBarBackButtonHidden(model.isMarkingUp)
            .toolbar {
                if model.isMarkingUp {
                    MarkupOverlayToolbar(model: model, verticalBar: MarkupDonePlacement.verticalBar(pad: false, size: size))
                } else if !model.isFocus && model.openSheet != nil && !model.showsPage && model.projectPreview == nil {
                    NoteBarItems(model: model, placement: model.noteActionPlacement(.topBarTrailing))
                }
                TopCornerItems(model: model, placement: model.noteActionPlacement(.topBarTrailing), detail: true)
            }
    }

    private var detailTitle: String {
        if model.isMarkingUp { return MarkUpToolbarButton.title }
        return model.detailPage == .insights ? "Insights" : model.detailPage == .highlights ? "Highlights" : ""
    }

    @ViewBuilder
    private var recording: some View {
        if reduceMotion {
            VoiceRecordingScreen()
        } else {
            VoiceRecordingScreen()
                .navigationTransition(.zoom(sourceID: HomeVoiceTransition.id, in: voiceTransition))
        }
    }
}

/// The list pushed over Home (a folder, a project, All Notes). Its own view with no closure
/// properties, so `PhoneShell`'s state (the keyboard, the mic's place) doesn't re-run it under an
/// open note (2026-11-14).
private struct PhoneListScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        ListColumn(onOpen: { model.phoneShowDetail() })
            .background(theme.drawerBg.color)
            .background(BackButtonTitle(title: model.scopeTitle))
            .navigationTitle(model.scope.projectPath == nil ? model.scopeTitle : "")
            // A project draws its own title: an empty large title only left ~70 pt of blank bar.
            .navigationBarTitleDisplayMode(model.scope.projectPath == nil ? .large : .inline)
            .toolbar {
                if model.scope.projectPath == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { model.newSheet() } label: { Image(systemName: "square.and.pencil") }
                            .accessibilityLabel("New Note")
                    }
                }
            }
    }
}

/// iOS 26 draws Back as a bare chevron; this screen's title on the next screen's Back says where
/// it goes (“‹ EC Pad”, “‹ IM 2026 Thinking”). Sets the hosting screen's `backButtonTitle`.
private struct BackButtonTitle: UIViewControllerRepresentable {
    let title: String

    func makeUIViewController(context: Context) -> Probe { Probe() }

    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.backTitle = title
        probe.apply()
    }

    final class Probe: UIViewController {
        var backTitle = ""

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        /// The screen in the navigation stack that holds this probe.
        func apply() {
            var screen: UIViewController? = self
            while let current = screen, !(current.parent is UINavigationController) { screen = current.parent }
            guard let screen, !backTitle.isEmpty else { return }
            screen.navigationItem.backButtonDisplayMode = .default
            if screen.navigationItem.backButtonTitle != backTitle { screen.navigationItem.backButtonTitle = backTitle }
        }
    }
}
#endif
