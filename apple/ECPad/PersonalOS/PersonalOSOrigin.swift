import Foundation

/// The backend address that capture, the capture inbox and Read Later use: HTTPS with a host and
/// an optional path (`https://<ref>.supabase.co/functions/v1/pos`), never a user, password, query
/// or fragment. Trailing slashes are dropped, so `appendingPathComponent("api/reader")` lands
/// under the path (`…/functions/v1/pos/api/reader`).
enum PersonalOSOrigin {
    /// The Info.plist key the build fills from `JCPAD_API_BASE` (`Config/Release.xcconfig`).
    static let infoKey = "JCPadAPIBase"
    /// The xcconfig's placeholder host: a build that still has it has no default origin.
    static let placeholder = "REPLACE_WITH_REF"

    /// The normalized origin, or `PersonalOSCaptureError.origin`.
    static func validated(_ value: String) throws -> URL {
        guard var components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { throw PersonalOSCaptureError.origin }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        // Every segment named: no `//`, `.` or `..` inside the path.
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.isEmpty || path.hasPrefix("/"),
              !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw PersonalOSCaptureError.origin }
        components.percentEncodedPath = path
        guard let url = components.url else { throw PersonalOSCaptureError.origin }
        return url
    }

    /// The build's default origin (Info.plist `JCPadAPIBase`), or "" when the build has none, it
    /// is not a valid origin, or it is still the placeholder.
    static func bundled(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        guard let value = info?[infoKey] as? String else { return "" }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(placeholder), let url = try? validated(trimmed) else { return "" }
        return url.absoluteString
    }
}
