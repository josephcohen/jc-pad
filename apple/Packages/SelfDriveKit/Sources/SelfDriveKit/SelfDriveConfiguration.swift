// Where feedback goes and the key that opens it, read the way the host app stores them:
// - the backend: the Personal OS origin saved in Settings (UserDefaults `ecpad.personalOS.origin`),
//   else the build's default (Info.plist `JCPadAPIBase`);
// - the app key: the iCloud Keychain item the host's Personal OS settings save (generic password,
//   service `com.jmc.jcpad.personal-os`, account `capture-token`, synchronizable).
// Nothing here is cached and nothing is written. The key is never logged.
import Foundation
import LocalAuthentication
import Security

/// Why feedback can't be sent from this device yet.
public enum SelfDriveSetupProblem: Error, Equatable, Sendable {
    /// No app key in the Keychain.
    case missingKey
    /// Neither a saved origin nor a bundled default.
    case missingBase
    /// The saved origin (or the bundled one) is not an HTTPS URL.
    case invalidBase

    public var message: String {
        switch self {
        case .missingKey: return "Add your app key in Settings \u{203A} Personal OS to send feedback."
        case .missingBase: return "Add the Personal OS address in Settings \u{203A} Personal OS to send feedback."
        case .invalidBase: return "The Personal OS address in Settings isn't an HTTPS address."
        }
    }

    /// The Settings status line.
    public var statusLine: String {
        switch self {
        case .missingKey: return "Add your app key in Personal OS settings."
        case .missingBase, .invalidBase: return "Add the Personal OS address in Personal OS settings."
        }
    }
}

public enum SelfDriveConfiguration {
    public static let originDefaultsKey = "ecpad.personalOS.origin"
    public static let infoPlistBaseKey = "JCPadAPIBase"

    /// The endpoint from the saved origin, the bundled default and the app key, or what is
    /// missing. A saved origin that is non-empty wins over the bundled one.
    public static func resolve(savedOrigin: String?, bundledBase: String?, appKey: String?) -> Result<SelfDriveEndpoint, SelfDriveSetupProblem> {
        let saved = savedOrigin?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bundled = bundledBase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // An unexpanded build setting ("$(JCPAD_API_BASE)") counts as no value.
        let fallback = bundled.hasPrefix("$(") ? "" : bundled
        let chosen = saved.isEmpty ? fallback : saved
        guard !chosen.isEmpty else { return .failure(.missingBase) }
        guard let base = SelfDriveEndpoint.validatedBase(chosen) else { return .failure(.invalidBase) }
        let key = appKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { return .failure(.missingKey) }
        return .success(SelfDriveEndpoint(base: base, appKey: key))
    }

    /// The same from this device: `defaults`, `bundle`'s Info.plist and the Keychain.
    public static func resolve(defaults: UserDefaults = .standard, bundle: Bundle = .main,
                               readKey: () -> String? = { SelfDriveKeychain.readAppKey() }) -> Result<SelfDriveEndpoint, SelfDriveSetupProblem> {
        resolve(savedOrigin: defaults.string(forKey: originDefaultsKey),
                bundledBase: bundle.object(forInfoDictionaryKey: infoPlistBaseKey) as? String,
                appKey: readKey())
    }
}

public enum SelfDriveKeychain {
    public static let service = "com.jmc.jcpad.personal-os"
    public static let account = "capture-token"

    /// Unit tests run inside the app beside the owner's real key. There the key always reads as
    /// missing, so no test can reach the backend with it (the host app does the same).
    public static let isTestHost = NSClassFromString("XCTestCase") != nil

    /// The app key, or nil when there is none or it can't be read without asking. Synced or
    /// device-only (`kSecAttrSynchronizableAny`); never shows a prompt.
    public static func readAppKey() -> String? {
        guard !isTestHost else { return nil }
        #if os(macOS)
        // iCloud Keychain items live in the data protection keychain on the Mac; an older local
        // item may still be in the login keychain.
        return read(dataProtection: true) ?? read(dataProtection: false)
        #else
        return read(dataProtection: true)
        #endif
    }

    private static func read(dataProtection: Bool) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        #if os(macOS)
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        #endif
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The platform and version a new item is tagged with.
public enum SelfDriveEnvironment {
    public static var platform: String {
        #if os(iOS)
        return "ios"
        #else
        return "macos"
        #endif
    }

    /// "1.0 (195)".
    public static func appVersion(bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
