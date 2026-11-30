import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The user-facing version comes from the running bundle; project.yml remains the only place
/// that sets the marketing/build numbers.
enum AppVersion {
    static var current: String { display(info: Bundle(for: AppVersionBundleToken.self).infoDictionary ?? [:]) }

    static func display(info: [String: Any]) -> String {
        let marketing = value(info["CFBundleShortVersionString"])
        let build = value(info["CFBundleVersion"])
        return "EC Pad \(marketing) (\(build))"
    }

    private static func value(_ raw: Any?) -> String {
        if let text = raw as? String, !text.isEmpty { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        return "—"
    }

    @MainActor static func copy(_ text: String = current) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// A class in the product bundle, also used by the version regression to read that bundle's
/// generated Info.plist rather than the XCTest runner's.
final class AppVersionBundleToken: NSObject {}

/// A deliberately quiet, clickable version label shared by the sidebar, phone drawer and Settings.
struct AppVersionLabel: View {
    @Environment(\.theme) private var theme
    var text = AppVersion.current

    var body: some View {
        Button { AppVersion.copy(text) } label: {
            Text(verbatim: text)
                .font(theme.ui(theme.uiSizeXs))
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy Version")
        .accessibilityHint("Copies the version")
    }
}
