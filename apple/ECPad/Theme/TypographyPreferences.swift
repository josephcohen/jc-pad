//
// READING & TYPING PREFERENCES: the writer's choices for the editor's text (Settings ›
// Writing › Text, View › Make Text Bigger / Smaller / Actual Size). Pure and Codable; the
// defaults are the design tokens EC Pad always had (Helvetica Neue 17 pt / 1.55 on a 520 pt
// measure). `Theme` derives every editor typography token from one of these, so the
// highlighter, layout manager, caret, typewriter and footer inset read one source.
// Stored app-wide in UserDefaults, never in notes. UI chrome stays Helvetica Neue.
//
import Foundation
import CoreGraphics

struct TypographyPreferences: Codable, Equatable, Sendable {
    /// The editor typeface. Helvetica Neue is the default; system designs and bundled SIL OFL
    /// editorial faces (iA Writer Quattro, Newsreader) are always present; system-named families
    /// appear where installed (`available`).
    enum EditorFont: String, Codable, CaseIterable, Identifiable, Sendable {
        case helveticaNeue, newYork, sfPro, sfMono, iaWriterQuattro, newsreader, georgia, avenirNext, iowanOldStyle, charter, seravek, athelas, baskerville

        var id: String { rawValue }

        var label: String {
            switch self {
            case .helveticaNeue: "Helvetica Neue"
            case .newYork: "New York"
            case .sfPro: "SF Pro"
            case .sfMono: "SF Mono"
            case .iaWriterQuattro: "iA Writer Quattro"
            case .newsreader: "Newsreader"
            case .georgia: "Georgia"
            case .avenirNext: "Avenir Next"
            case .iowanOldStyle: "Iowan Old Style"
            case .charter: "Charter"
            case .seravek: "Seravek"
            case .athelas: "Athelas"
            case .baskerville: "Baskerville"
            }
        }

        /// The installed family it needs (nil: a system design, always present).
        var family: String? {
            switch self {
            case .helveticaNeue: "Helvetica Neue"
            case .iaWriterQuattro: "iA Writer Quattro V"
            case .newsreader: "Newsreader"
            case .georgia: "Georgia"
            case .avenirNext: "Avenir Next"
            case .iowanOldStyle: "Iowan Old Style"
            case .charter: "Charter"
            case .seravek: "Seravek"
            case .athelas: "Athelas"
            case .baskerville: "Baskerville"
            case .newYork, .sfPro, .sfMono: nil
            }
        }

        /// The choices this device can show, in menu order.
        static func available(isInstalled: (String) -> Bool) -> [EditorFont] {
            allCases.filter { $0.family.map(isInstalled) ?? true }
        }
    }

    /// Space after a paragraph, in em of the body size.
    enum ParagraphSpacing: String, Codable, CaseIterable, Identifiable, Sendable {
        case none, small, medium, large
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var em: CGFloat {
            switch self {
            case .none: 0
            case .small: 0.3
            case .medium: 0.6
            case .large: 1.0
            }
        }
    }

    /// Height of blank lines. Full: a blank line keeps a whole line (also under a heading) and
    /// only the second and later blank lines in a row shrink. Half: every blank line is half a line.
    enum BlankLineHeight: String, Codable, CaseIterable, Identifiable, Sendable {
        case full, half
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    /// The text column's measure.
    enum LineWidth: String, Codable, CaseIterable, Identifiable, Sendable {
        case narrow, medium, wide, full
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        /// Points; Full fills the pane minus its padding.
        var measure: CGFloat {
            switch self {
            case .narrow: 480
            case .medium: 520
            case .wide: 640
            case .full: .greatestFiniteMagnitude
            }
        }
    }

    /// Scales the h1–h4 multipliers.
    enum HeadingSize: String, Codable, CaseIterable, Identifiable, Sendable {
        case subtle, standard, large
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var scale: CGFloat {
            switch self {
            case .subtle: 0.85
            case .standard: 1.0
            case .large: 1.15
            }
        }
    }

    /// Up to 200% of the 17 pt default (WCAG 1.4.4 resize text): the Mac has no Dynamic Type, so
    /// Make Text Bigger is how its text grows (2026-11-14; it stopped at 24, 141%).
    static let sizeRange: ClosedRange<CGFloat> = 13...34
    static let lineSpacingRange: ClosedRange<CGFloat> = 1.2...2.0
    static let lineSpacingStep: CGFloat = 0.05
    /// Labeled stops under the line spacing slider.
    static let lineSpacingStops: [(label: String, value: CGFloat)] = [("Tight", 1.2), ("Normal", 1.55), ("Relaxed", 2.0)]

    var font: EditorFont = .helveticaNeue
    /// Body size in points (iOS: the base before Dynamic Type scaling).
    var size: CGFloat = 17
    /// CSS-like line height, a multiple of the size.
    var lineSpacing: CGFloat = 1.55
    var paragraphSpacing: ParagraphSpacing = .none
    var blankLine: BlankLineHeight = .full
    var lineWidth: LineWidth = .medium
    var headingSize: HeadingSize = .standard
    /// Markdown-safe curly quotes, em dashes and ellipses while typing (skipped in code, URLs and rules).
    var smartPunctuation: Bool = true
    /// Wide panes hang bullets, checkboxes, ordered numbers and blockquote rules in the left margin.
    var opticalMargins: Bool = true

    static let `default` = TypographyPreferences()

    init() {}

    /// Sizes to whole points inside `sizeRange`, line spacing to its step inside its range.
    func clamped() -> TypographyPreferences {
        var c = self
        c.size = min(max(size.isFinite ? size.rounded() : Self.default.size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        let spacing = lineSpacing.isFinite ? (lineSpacing / Self.lineSpacingStep).rounded() * Self.lineSpacingStep : Self.default.lineSpacing
        c.lineSpacing = min(max(spacing, Self.lineSpacingRange.lowerBound), Self.lineSpacingRange.upperBound)
        return c
    }

    // MARK: View › Make Text Bigger / Smaller / Actual Size

    var canMakeBigger: Bool { size < Self.sizeRange.upperBound }
    var canMakeSmaller: Bool { size > Self.sizeRange.lowerBound }
    var isActualSize: Bool { size == Self.default.size }

    /// One point bigger (or smaller, `by: -1`), within `sizeRange`; everything else unchanged.
    func resized(by points: CGFloat) -> TypographyPreferences {
        var c = self
        c.size += points
        return c.clamped()
    }

    /// The default size; everything else unchanged.
    func actualSize() -> TypographyPreferences {
        var c = self
        c.size = Self.default.size
        return c
    }

    // MARK: Storage (UserDefaults, app-wide)

    static let storageKey = "ecpad.typography"

    /// Unknown or missing fields (an older or newer build) fall back to their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        let d = Self.default
        font = value(.font, d.font)
        size = value(.size, d.size)
        lineSpacing = value(.lineSpacing, d.lineSpacing)
        paragraphSpacing = value(.paragraphSpacing, d.paragraphSpacing)
        blankLine = value(.blankLine, d.blankLine)
        lineWidth = value(.lineWidth, d.lineWidth)
        headingSize = value(.headingSize, d.headingSize)
        smartPunctuation = value(.smartPunctuation, d.smartPunctuation)
        opticalMargins = value(.opticalMargins, d.opticalMargins)
        self = clamped()
    }

    static func load(from defaults: UserDefaults = .standard) -> TypographyPreferences {
        guard let data = defaults.data(forKey: storageKey),
              let prefs = try? JSONDecoder().decode(TypographyPreferences.self, from: data) else { return .default }
        return prefs
    }

    func save(to defaults: UserDefaults = .standard) {
        if self == .default {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
