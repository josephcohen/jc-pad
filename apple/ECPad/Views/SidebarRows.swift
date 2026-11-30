import SwiftUI

/// A compact, monochrome drag preview rather than a snapshot of the whole row; while it shows,
/// the model knows which note is in flight (`draggedNote`), so targets can say what a drop does.
struct NoteDragPreview: View {
    /// Passed in, never read from the environment: UIKit asks for a drag's preview outside the
    /// row's SwiftUI environment (holding a note on iOS), where `@Environment(AppModel.self)` traps.
    let model: AppModel
    let theme: Theme
    let item: NoteDragItem

    var body: some View {
        HStack(spacing: theme.space3) {
            Image(systemName: "doc.text")
                .font(theme.glyph(theme.drawerIconSize))
            Text(verbatim: item.title).lineLimit(1)
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .padding(.horizontal, theme.drawerRowPadX)
        .rowFrame(height: theme.drawerRowHeightForDevice)
        .background(RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.drawerBg.color))
        .onAppear { model.draggedNote = item }
        .onDisappear { if model.draggedNote == item { model.draggedNote = nil } }
    }
}

/// The sidebar's sizes where a view is drawn (2026-11-20, the HIG pass): on the Mac the set for
/// the system's sidebar size (`sidebarRowSize`, System Settings › Appearance); on iOS 44 pt touch
/// rows whose icon column scales with Dynamic Type like the text, and whose titles may wrap to two
/// lines at accessibility sizes rather than truncate to nothing.
struct SidebarScale: DynamicProperty {
    @Environment(\.theme) private var theme
    #if os(macOS)
    @Environment(\.sidebarRowSize) private var rowSize
    #else
    @ScaledMetric(relativeTo: .body) private var factor: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    var metrics: SidebarMetrics {
        #if os(macOS)
        theme.sidebarMetrics(rowSize)
        #else
        theme.sidebarMetricsTouch
        #endif
    }

    /// The one fixed column every row's symbol is centred in, so every title starts on the same x.
    var iconColumn: CGFloat {
        #if os(macOS)
        metrics.iconColumn
        #else
        metrics.iconColumn * factor
        #endif
    }

    var titleLines: Int {
        #if os(macOS)
        1
        #else
        typeSize.isAccessibilitySize ? 2 : 1
        #endif
    }
}

/// A sidebar symbol in the row's icon column: outline, the title's weight, one size per row size.
struct SidebarIcon: View {
    @Environment(\.theme) private var theme
    var scale = SidebarScale()
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(theme.glyph(scale.metrics.iconSize))
            .foregroundStyle(theme.iconFg.color)
            .frame(width: scale.iconColumn)
            .accessibilityHidden(true)
    }
}

/// One drawer row: a button with a full-width rounded highlight on hover / selection, a
/// trailing "…" menu revealed on hover (rows that have one), and the same menu on right-click / long press.
/// Keyboard focus draws a `focusRingWidth` ink outline (never the system's accent ring).
struct DrawerRow<MenuContent: View>: View {
    @Environment(\.theme) private var theme
    var scale = SidebarScale()
    let title: String
    /// A muted second line under the title.
    var subtitle: String? = nil
    var icon: String?
    /// A note Claude wrote: a muted “Claude” tag at the right, and VoiceOver says so.
    var claude = false
    /// A muted count at the right (`SidebarCount`: none at zero); hidden while the hover “…” shows.
    var trailing: String? = nil
    /// A muted chip after the title (a project's status).
    var badge: String? = nil
    /// Dimmed (a project on hold or done): the title in `textMuted`, once; the badge as it is.
    var dimmed = false
    /// Where a long title is cut: projects and notes in the middle, so both ends stay readable.
    var truncation: Text.TruncationMode = .tail
    let selected: Bool
    /// The drawer list has keyboard focus and this row is where ↑ / ↓ stand.
    var keyboardFocused = false
    /// A project row accepting a note drag uses the selection fill plus an ink outline.
    var dropTargeted = false
    /// The tooltip (Mac): the full title by default, since rows truncate.
    var help: String?
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuContent

    @State private var hovering = false

    var body: some View {
        let metrics = scale.metrics
        Button(action: action) {
            HStack(spacing: theme.sidebarIconGap) {
                if let icon { SidebarIcon(name: icon) }
                VStack(alignment: .leading, spacing: theme.space1) {
                    Text(title)
                        .font(theme.ui(metrics.titleSize, subtitle == nil ? .regular : .medium))
                        .foregroundStyle((dimmed ? theme.textMuted : theme.textPrimary).color)
                        .lineLimit(scale.titleLines)
                        .truncationMode(truncation)
                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(theme.ui(metrics.detailSize))
                            .foregroundStyle(theme.textMuted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.vertical, subtitle == nil ? 0 : theme.space2)
                if let badge {
                    MutedChip(text: badge, small: true)
                        .fixedSize()
                        .accessibilityLabel("Status: \(badge)")
                }
                Spacer(minLength: 0)
                if claude {
                    Text(DrawerAccessibility.claudeTag)
                        .font(theme.ui(metrics.detailSize))
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                        .fixedSize()
                } else if let trailing, !hovering {
                    // Never truncated or pushed out: the title gives way first.
                    Text(verbatim: trailing)
                        .font(theme.ui(metrics.detailSize))
                        .foregroundStyle(theme.textMuted.color)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .layoutPriority(1)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, theme.drawerRowPadX)
            // The hover "…" gets its own room (it has no fill to cover the title with on glass).
            .padding(.trailing, theme.drawerRowPadX + (showsHoverMenu ? theme.space6 : 0))
            .rowFrame(height: metrics.rowHeight, flexible: subtitle != nil)
        }
        .buttonStyle(DrawerRowStyle(theme: theme, selected: selected, hovering: hovering,
                                    keyboardFocused: keyboardFocused, dropTargeted: dropTargeted))
        .focusEffectDisabled()
        .help(help ?? title)
        .accessibilityLabel(DrawerAccessibility.label(title, claude: claude))
        .accessibilityHint(subtitle ?? "")
        .accessibilityAddTraits(DrawerAccessibility.traits(selected: selected))
        // The hover "…" floats over the trailing edge, outside the row's button.
        .overlay(alignment: .trailing) {
            if showsHoverMenu {
                Menu { menu() } label: {
                    Image(systemName: "ellipsis")
                        .font(theme.glyph(metrics.titleSize, .medium))
                        .foregroundStyle(theme.iconFg.color)
                        .frame(minWidth: theme.space6, minHeight: theme.space6)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
                .padding(.trailing, theme.space2)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu { menu() }
    }

    /// The hover "…" only on a row that has a menu: Home, All Notes, Insights, Highlights and Markup
    /// pass `EmptyView`, and an unlabeled glyph that opens nothing is a mystery (2026-11-14).
    private var showsHoverMenu: Bool { hovering && Self.hasMenu }

    static var hasMenu: Bool { MenuContent.self != EmptyView.self }
}

/// A titled group's header (Projects, Pinned, Recent): a button that folds and unfolds the group,
/// its title then a small chevron (right when folded, down when open; the turn follows Reduce
/// Motion). VoiceOver reads the title, “Expanded” / “Collapsed”, and that it is a header. The
/// Projects header's + (on hover on the Mac; always on iOS, where it is the only way to start a
/// project) is its own button and never folds the group. The title sits on the rows' icon column's
/// leading edge.
struct SidebarGroupHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale = SidebarScale()
    let group: SidebarGroup
    let collapsed: Bool
    var add: Add? = nil
    @State private var hovering = false

    struct Add {
        let label: String
        let help: String
        let action: () -> Void
    }

    static func identifier(_ group: SidebarGroup) -> String { "sidebar-group-\(group.rawValue)" }

    var body: some View {
        if let add {
            header.contextMenu { Button(add.label + "…", action: add.action) }
        } else {
            header
        }
    }

    private var header: some View {
        let metrics = scale.metrics
        return HStack(alignment: .bottom, spacing: 0) {
            Button {
                withAnimation(Motion.animation(.easeInOut(duration: theme.drawerAnimation), reduced: reduceMotion)) {
                    model.sidebarFolds.toggle(group)
                }
            } label: {
                HStack(spacing: theme.space2) {
                    Text(group.title)
                        .font(theme.ui(metrics.detailSize, .medium))
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(theme.glyph(metrics.chevronSize, .semibold))
                        .foregroundStyle(theme.textMuted.color)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .padding(.leading, theme.drawerRowPadX)
                // A full hit target whose title sits at its foot, on its group's rows.
                .frame(minHeight: theme.minimumHitTarget, alignment: .bottom)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Show \(group.title)" : "Hide \(group.title)")
            .accessibilityLabel(group.title)
            .accessibilityValue(SidebarGroup.accessibilityValue(collapsed: collapsed))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(Self.identifier(group))
            if let add {
                Button(action: add.action) {
                    Image(systemName: "plus")
                        .font(theme.glyph(metrics.detailSize, .semibold))
                        .foregroundStyle(theme.textMuted.color)
                        // On the title's line: both sit at the foot of the header's hit target.
                        .frame(minWidth: theme.minimumHitTarget, minHeight: theme.minimumHitTarget, alignment: .bottom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .opacity(hovering ? 1 : 0)
                #endif
                .disabled(!model.isUsable)
                .help(add.help)
                .accessibilityLabel(add.label)
            }
        }
        .padding(.trailing, theme.space2)
        .padding(.top, theme.sidebarGroupGap)
        .padding(.bottom, theme.sidebarHeaderGap)
        .onHover { hovering = $0 }
    }
}

/// What VoiceOver hears in the drawer (pure, so tests can pin it).
enum DrawerAccessibility {
    /// The drawer's container (Mac, iPad and the iPhone overlay).
    static let sidebar = "Sidebar"
    /// The iPhone scrim behind the open drawer.
    static let closeSidebar = "Close Sidebar"

    /// The tag on a note Claude wrote.
    static let claudeTag = "Claude"
    /// The tag on a note Claude wrote that the writer has edited since (2026-11-17).
    static let claudeEditedTag = "Claude · edited"

    /// A card's tag for who wrote it: nil for the writer's own note.
    static func tag(_ provenance: CardProvenance) -> String? {
        switch provenance {
        case .writer: nil
        case .claude: claudeTag
        case .edited: claudeEditedTag
        }
    }

    /// A row's name; a note Claude wrote ends “, written by Claude”.
    static func label(_ title: String, claude: Bool) -> String { label(title, provenance: claude ? .claude : .writer) }

    /// A card's name: Claude's ends “, written by Claude”, and “, edited by you” once he edited it.
    static func label(_ title: String, provenance: CardProvenance) -> String {
        switch provenance {
        case .writer: title
        case .claude: title + ", written by Claude"
        case .edited: title + ", written by Claude, edited by you"
        }
    }

    /// A folder's disclosure state; empty for rows without one.
    static func value(disclosure: Bool?) -> String {
        disclosure.map { $0 ? "Expanded" : "Collapsed" } ?? ""
    }

    /// Rows are buttons (from `Button`); the open note's or folder's row is also selected.
    static func traits(selected: Bool) -> AccessibilityTraits { selected ? .isSelected : [] }
}

/// The drawer row's look: a non-interactive glass control when selected (`rowHighlight` without
/// glass), `rowHover` on hover or press, an ink focus ring under keyboard focus, and with Increase
/// Contrast an `iconFg` outline on the selected row.
struct DrawerRowStyle: ButtonStyle {
    let theme: Theme
    let selected: Bool
    var hovering = false
    var keyboardFocused = false
    var dropTargeted = false

    func makeBody(configuration: Configuration) -> some View {
        Body(theme: theme, selected: selected, highlighted: hovering || configuration.isPressed,
             keyboardFocused: keyboardFocused, dropTargeted: dropTargeted, label: configuration.label)
    }

    private struct Body<Label: View>: View {
        @Environment(\.colorSchemeContrast) private var contrast
        let theme: Theme
        let selected: Bool
        let highlighted: Bool
        let keyboardFocused: Bool
        let dropTargeted: Bool
        let label: Label

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: theme.drawerRowRadius)
            surface(label, shape)
                .overlay {
                    if dropTargeted {
                        shape.strokeBorder(theme.textPrimary.color, lineWidth: theme.focusRingWidth)
                    // Only the row ↑ / ↓ stands on: `\.isFocused` is true for every row inside the focused list.
                    } else if keyboardFocused {
                        shape.strokeBorder(theme.textPrimary.color, lineWidth: theme.focusRingWidth)
                    } else if selected && contrast == .increased {
                        shape.strokeBorder(theme.iconFg.color, lineWidth: theme.highContrastRowStroke)
                    }
                }
                .contentShape(shape)
        }

        /// Selected: glass (a drop target keeps the solid fill under its ring); else the hover fill.
        @ViewBuilder
        private func surface(_ label: Label, _ shape: RoundedRectangle) -> some View {
            if selected && !dropTargeted {
                label.background { shape.fill(theme.rowHighlight.color) }
            } else {
                label.background {
                    if highlighted || dropTargeted {
                        shape.fill(dropTargeted ? theme.rowHighlight.color : theme.rowHover.color)
                    }
                }
            }
        }
    }
}

/// A muted, never-selected row standing in for the AI folders until they exist. With an
/// action (turn on, paused) a click runs it; otherwise it is information only.
struct DrawerStatusRow: View {
    @Environment(\.theme) private var theme
    let title: String
    /// Library AI analyzing: a mini spinner on the trailing edge, as on the Folders header.
    var busy = false
    var action: (() -> Void)?

    var body: some View {
        let row = HStack(spacing: theme.space3) {
            Image(systemName: "folder")
                .font(theme.glyph(theme.drawerIconSize))
                .foregroundStyle(theme.textMuted.color)
                .frame(minWidth: theme.drawerIconSize + theme.space2)
            Text(title)
                .font(theme.ui(theme.uiSize))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if busy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(theme.textMuted.color)
                    .frame(width: theme.space6, height: theme.space6)
            }
        }
        .padding(.horizontal, theme.drawerRowPadX)
        .rowFrame(height: theme.drawerRowHeightForDevice)
        .contentShape(Rectangle())
        if let action {
            Button(action: action) { row }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
        } else {
            row
                .accessibilityElement(children: .combine)
        }
    }
}

/// Search, in the top group: a plain row (magnifier, "Search", muted ⌘K on the Mac) with no field
/// fill, highlighted on hover only.
struct SearchRow: View {
    @Environment(\.theme) private var theme
    var scale = SidebarScale()
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let metrics = scale.metrics
        Button(action: action) {
            HStack(spacing: theme.sidebarIconGap) {
                SidebarIcon(name: "magnifyingglass")
                Text("Search")
                    .font(theme.ui(metrics.titleSize))
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                #if os(macOS)
                Text("⌘K").font(theme.ui(metrics.detailSize)).foregroundStyle(theme.textMuted.color)
                #endif
            }
            .lineLimit(1)
            .padding(.horizontal, theme.drawerRowPadX)
            .rowFrame(height: metrics.rowHeight)
            .background {
                if hovering { RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHover.color) }
            }
            .contentShape(RoundedRectangle(cornerRadius: theme.drawerRowRadius))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Search")
    }
}

extension View {
    /// Drawer row sizing: a fixed height on the Mac; on iOS a minimum, so Dynamic Type can grow it.
    /// `flexible` (a row with a second line): a minimum everywhere.
    @ViewBuilder
    func rowFrame(height: CGFloat, flexible: Bool = false) -> some View {
        #if os(iOS)
        frame(minHeight: height)
        #else
        if flexible { frame(minHeight: height) } else { frame(height: height) }
        #endif
    }
}
