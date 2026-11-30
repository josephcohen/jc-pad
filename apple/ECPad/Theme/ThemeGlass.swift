//
// LIQUID GLASS for the chrome (macOS 26 / iOS 26), monochrome: never tinted.
//
// Three kinds, one helper (`View.ecGlass(_:in:)`), so views never pick a glass or a fill
// themselves. Reduce Transparency (or `\.solidGlass`, which offscreen snapshots set where they
// need it: `cacheDisplay` cannot render glass) draws each kind's solid fill instead, the look
// from before the glass pass. Increase Contrast adds an `iconFg` outline on top of either.
//
import SwiftUI

/// The three roles glass plays in the chrome.
enum GlassKind: CaseIterable {
    /// Interactive capsules and round buttons (title-bar glyphs); non-interactive for a selected row or a field.
    case control
    /// Floating panels (the note panel, the Draft pane) and the blocks on them (answers, quotes).
    case panel
    /// The sidebar (drawer) and bars.
    case chrome
}

/// What a glass surface draws.
enum GlassFill: Equatable {
    /// `.glassEffect(.regular[.interactive()])`, no tint.
    case glass(interactive: Bool)
    /// The kind's solid fill (`Theme.glassFallback`, or the view's own), with an `mdHr` outline
    /// when the surface floats (standing in for the divider the glass edge replaced).
    case solid(outlined: Bool)
}

extension Theme {
    /// A floating panel's shape: `glassPanelRadius`, continuous corners.
    var panelShape: RoundedRectangle { RoundedRectangle(cornerRadius: glassPanelRadius, style: .continuous) }
    /// A block's or field's shape inside a panel: `glassBlockRadius`, continuous corners.
    var blockShape: RoundedRectangle { RoundedRectangle(cornerRadius: glassBlockRadius, style: .continuous) }

    /// The solid fill a kind falls back to: the surfaces from before the glass pass.
    func glassFallback(_ kind: GlassKind) -> ThemeColor {
        switch kind {
        case .control: rowHighlight
        case .panel: mainBg
        case .chrome: drawerBg
        }
    }

    /// Glass, or (Reduce Transparency, or `solid` forced) the solid fill. Controls are interactive
    /// unless told otherwise.
    static func glassFill(_ kind: GlassKind, interactive: Bool? = nil, floating: Bool = false,
                          reduceTransparency: Bool, solid: Bool) -> GlassFill {
        if reduceTransparency || solid { return .solid(outlined: floating) }
        return .glass(interactive: interactive ?? (kind == .control))
    }
}

extension EnvironmentValues {
    /// Draw every glass surface as its solid fallback, as Reduce Transparency does. Offscreen
    /// snapshot tests set it; the app never does.
    @Entry var solidGlass = false

    /// Whether glass draws here: not with Reduce Transparency or `solidGlass`.
    var drawsGlass: Bool { !accessibilityReduceTransparency && !solidGlass }
}

extension View {
    /// This surface as Liquid Glass of `kind` in `shape` (no tint), or its solid fallback.
    /// `interactive`: nil = controls only. `solid`: the fallback fill (nil: `Theme.glassFallback`).
    /// `floating`: a panel over the window, outlined in its solid fallback.
    func ecGlass<S: InsettableShape>(_ kind: GlassKind, in shape: S, interactive: Bool? = nil,
                                     solid: ThemeColor? = nil, floating: Bool = false) -> some View {
        modifier(GlassSurface(kind: kind, shape: shape, interactive: interactive, solid: solid, floating: floating))
    }

    /// A title-bar glyph's surface (`TitleIcon`, the note's “…”): an interactive glass circle, or
    /// without glass the rounded `rowHighlight` hover from before.
    func titleGlyphSurface(hovering: Bool) -> some View {
        modifier(TitleGlyphSurface(hovering: hovering))
    }
}

private struct GlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.solidGlass) private var solidGlass
    @Environment(\.colorSchemeContrast) private var contrast
    let kind: GlassKind
    let shape: S
    let interactive: Bool?
    let solid: ThemeColor?
    let floating: Bool

    func body(content: Content) -> some View {
        let increased = contrast == .increased
        switch Theme.glassFill(kind, interactive: interactive, floating: floating,
                               reduceTransparency: reduceTransparency, solid: solidGlass) {
        #if os(macOS)
        case .glass where kind == .chrome:
            // The Mac's sidebars: the system's behind-window sidebar material, as Finder and Notes
            // use. Glass drawn over the window's own flat fill only reads as a lighter gray slab.
            content.background(SidebarMaterial())
        #endif
        case .glass(let interactive):
            content
                .glassEffect(.regular.interactive(interactive), in: shape)
                .overlay {
                    if increased { shape.strokeBorder(theme.iconFg.color, lineWidth: theme.glassBorderWidth) }
                }
        case .solid(let outlined):
            content
                .background(shape.fill((solid ?? theme.glassFallback(kind)).color))
                .overlay {
                    if increased {
                        shape.strokeBorder(theme.iconFg.color, lineWidth: theme.glassBorderWidth)
                    } else if outlined {
                        shape.strokeBorder(theme.mdHr.color, lineWidth: theme.glassBorderWidth)
                    }
                }
        }
    }
}

private struct TitleGlyphSurface: ViewModifier {
    @Environment(\.theme) private var theme
    let hovering: Bool

    // A quiet glyph with a soft rounded hover, glass or not: circles on every glyph crowded the
    // title row and doubled the sidebar's own surface.
    func body(content: Content) -> some View {
        content
            .background {
                if hovering { RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHighlight.color) }
            }
            .contentShape(Rectangle())
    }
}

extension View {
    /// The one primary action in a section: Liquid Glass prominent, tinted ink (black in light,
    /// white in dark) so it stays monochrome; without glass, the same capsule in solid ink
    /// (`PrimaryCapsule`). Disabled, glass or not, it is a quiet capsule with a readable label.
    /// `large`: a screen's single action (Unlock, Choose Folder…).
    func primaryAction(_ theme: Theme, large: Bool = false) -> some View {
        modifier(PrimaryAction(theme: theme, large: large))
    }

    /// A secondary action beside the primary one: an untinted monochrome glass capsule (never
    /// white-tinted by the window's accent), or a quiet `fieldBg` hairline capsule without glass.
    func secondaryAction() -> some View {
        modifier(SecondaryAction())
    }
}

private struct PrimaryAction: ViewModifier {
    @Environment(\.drawsGlass) private var drawsGlass
    @Environment(\.isEnabled) private var isEnabled
    let theme: Theme
    let large: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if drawsGlass && isEnabled {
            content
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(theme.accent.color)
                .foregroundStyle(theme.accentFg.color)
                .font(theme.ui(large ? theme.uiSize : theme.uiSizeSm, .medium))
                .controlSize(large ? .large : .small)
        } else {
            // Disabled, the prominent glass drops its ink tint and AppKit dims the label to a
            // fifth (`accentFg` vanished into the pill, 2026-11-12); without glass `.borderedProminent`
            // took the system accent (blue) and dimmed its label to 1.9:1 (2026-11-14).
            content.buttonStyle(PrimaryCapsule(theme: theme, large: large))
        }
    }
}

/// A primary button drawn by the app, never by AppKit: the glass button's capsule and size, an
/// ink fill with `accentFg` when enabled, a `rowHighlight` fill with a `textMuted` label (4.5:1,
/// light and dark) when disabled. Enabling it never moves the layout.
struct PrimaryCapsule: ButtonStyle {
    let theme: Theme
    let large: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(theme.ui(large ? theme.uiSize : theme.uiSizeSm, .medium))
            .foregroundStyle((isEnabled ? theme.accentFg : theme.textMuted).color)
            .lineLimit(1)
            .padding(.horizontal, large ? theme.primaryCapsulePadXLarge : theme.primaryCapsulePadX)
            .frame(height: large ? theme.largeControlHeight : theme.smallControlHeight)
            .background((isEnabled ? theme.accent : theme.rowHighlight).color, in: Capsule())
            .opacity(configuration.isPressed ? theme.pressedOpacity : 1)
            .contentShape(Capsule())
    }
}

private struct SecondaryAction: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.controlSize) private var controlSize

    func body(content: Content) -> some View {
        let small = controlSize == .small || controlSize == .mini
        content.buttonStyle(SecondaryCapsule(theme: theme, small: small))
    }
}

/// A calm monochrome secondary button drawn with untinted Liquid Glass (`ecGlass(.control)`) or,
/// without glass, a subtle `fieldBg` capsule with a hairline border. Unlike `.buttonStyle(.glass)`,
/// it never inherits the window's `.tint(theme.accent.color)` (which turned secondary pills solid
/// white in dark mode alongside primary actions).
struct SecondaryCapsule: ButtonStyle {
    let theme: Theme
    let small: Bool

    func makeBody(configuration: Configuration) -> some View {
        Body(theme: theme, small: small, pressed: configuration.isPressed, label: configuration.label)
    }

    private struct Body<Label: View>: View {
        @Environment(\.drawsGlass) private var drawsGlass
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        let theme: Theme
        let small: Bool
        let pressed: Bool
        let label: Label
        @State private var hovering = false

        var body: some View {
            #if os(iOS)
            let padX = small ? theme.space4 : theme.space5
            let minHeight: CGFloat = small ? 32 : 40
            #else
            let padX = small ? theme.primaryCapsulePadX : theme.primaryCapsulePadXLarge
            let minHeight = small ? theme.smallControlHeight : theme.largeControlHeight
            #endif
            let styled = label
                .font(theme.ui(small ? theme.uiSizeSm : theme.uiSize, .medium))
                .foregroundStyle((isEnabled ? theme.textPrimary : theme.textMuted).color)
                .lineLimit(1)
                .padding(.horizontal, padX)
                .frame(minHeight: minHeight)
            Group {
                if drawsGlass {
                    styled
                        .background {
                            if hovering && isEnabled { Capsule().fill(theme.rowHover.color) }
                        }
                        .ecGlass(.control, in: Capsule(), interactive: isEnabled)
                } else {
                    styled
                        .background((hovering && isEnabled ? theme.rowHover : theme.fieldBg).color, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(
                                (contrast == .increased ? theme.iconFg : theme.cardBorder).color,
                                lineWidth: contrast == .increased ? theme.glassBorderWidth : theme.artifactBorderWidth
                            )
                        }
                }
            }
            .opacity(pressed ? theme.pressedOpacity : 1)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
        }
    }
}

#if os(macOS)
/// The system sidebar material, blended with what is behind the window (Reduce Transparency and
/// an inactive window are handled by AppKit).
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
#endif
