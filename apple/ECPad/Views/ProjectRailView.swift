import SwiftUI

/// The project rail in the detail's left margin (`ProjectRail`): while the columns are away, the
/// open item's project and its items, so another one is a click away. Part of the page margin, not
/// a second sidebar: no fill, no divider, muted titles, the open row in `rowHighlight`. Absent (no
/// space taken) unless the margin left of the text holds it (`AppModel.projectRailShown`, asked once
/// by `DetailColumn` for the rail and for the tables beside it); it never moves or covers the text,
/// and a wide table starts right of it (`EditorTables.leadingReserve`).
struct ProjectRailHost: View {
    @Environment(\.theme) private var theme
    let rail: ProjectRail
    /// The detail column's size.
    let size: CGSize

    var body: some View {
        ProjectRailView(rail: rail)
            .frame(maxHeight: max(0, size.height - theme.projectRailTop - theme.projectRailBottom), alignment: .top)
            .padding(.leading, theme.projectRailGutter)
            .padding(.top, theme.projectRailTop)
    }
}

/// The project's name, then one line per row; scrolling inside itself only when the rows are
/// taller than the room (else nothing here takes a scroll from the note).
struct ProjectRailView: View {
    @Environment(\.theme) private var theme
    let rail: ProjectRail

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            ProjectRailHeading(name: rail.name)
            ViewThatFits(in: .vertical) {
                ProjectRailRows(rail: rail)
                ProjectRailScrollingRows(rail: rail)
            }
        }
        .frame(width: theme.projectRailWidth, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project items")
    }
}

/// The rows in a scroll view, the open one scrolled into view when the rail appears or it changes.
private struct ProjectRailScrollingRows: View {
    let rail: ProjectRail

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ProjectRailRows(rail: rail)
            }
            .scrollIndicators(.automatic)
            .onAppear { proxy.scrollTo(rail.selectedID, anchor: .center) }
            .onChange(of: rail.selectedID) { proxy.scrollTo(rail.selectedID) }
        }
    }
}

private struct ProjectRailRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let rail: ProjectRail

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rail.rows) { row in
                ProjectRailRow(row: row, selected: row.id == rail.selectedID) { open(row) }
                    .id(row.id)
            }
        }
    }

    /// As from the project's own list (`ProjectColumn.open`, the master-doc rows); the columns stay away.
    private func open(_ row: ProjectRail.Row) {
        switch row {
        case .myDoc: model.openProjectMyDoc(rail.folder)
        case .aiDoc: model.openProjectSynthesis(rail.folder)
        case .debate: model.openProjectDebate(rail.folder)
        case .highlights: model.openProjectHighlightsPage(rail.folder)
        case .item(let item):
            model.openProjectItem(item)
            if item.type == .link, let url = URL(string: item.target) { openURL(url) }
        }
    }
}

/// The project's name, small and muted; a click brings the columns back with its list (Show Sidebar).
private struct ProjectRailHeading: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let name: String
    @State private var hovering = false

    var body: some View {
        Button { model.setDrawer(open: true) } label: {
            Text(verbatim: name)
                .font(theme.ui(theme.uiSizeSm, .semibold))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, theme.drawerRowPadX)
                .frame(maxWidth: .infinity, alignment: .leading)
                .rowFrame(height: theme.projectRailRowHeight)
        }
        .buttonStyle(DrawerRowStyle(theme: theme, selected: false, hovering: hovering))
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
        .help("Show Sidebar (⌃⌘S)")
        .accessibilityLabel(name)
        .accessibilityHint("Shows the sidebar and the project's list")
        .accessibilityAddTraits(.isHeader)
    }
}

/// One item: its title on one line, muted; the open one in the primary color on `rowHighlight`.
private struct ProjectRailRow: View {
    @Environment(\.theme) private var theme
    let row: ProjectRail.Row
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space2) {
                Text(verbatim: row.title)
                    .foregroundStyle((selected ? theme.textPrimary : theme.textMuted).color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let state = row.state {
                    Text(verbatim: state)
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            .font(theme.ui(theme.uiSizeSm))
            .padding(.horizontal, theme.drawerRowPadX)
            .rowFrame(height: theme.projectRailRowHeight)
        }
        .buttonStyle(DrawerRowStyle(theme: theme, selected: selected, hovering: hovering))
        #if os(macOS)
        .onHover { hovering = $0 }
        .help(row.title)
        #endif
        .accessibilityLabel(row.title)
        .accessibilityValue(row.state ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
