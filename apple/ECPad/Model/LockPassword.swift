import CommonCrypto
import Foundation

/// EC Pad's own lock password: never stored, only a salted PBKDF2-HMAC-SHA256 digest, encoded
/// as `pbkdf2-sha256$<rounds>$<salt base64>$<digest base64>`. Pure (tested); the Keychain holds
/// the encoded string.
enum LockPassword {
    static let scheme = "pbkdf2-sha256"
    static let rounds = 150_000
    static let saltLength = 16
    static let digestLength = 32
    /// Shortest password accepted.
    static let minimumLength = 4

    /// The encoded digest of `password` (a fresh random salt unless `salt` is given), nil for an
    /// empty password.
    static func encode(_ password: String, salt: Data? = nil, rounds: Int = rounds) -> String? {
        guard !password.isEmpty else { return nil }
        let salt = salt ?? randomSalt()
        guard let digest = derive(password, salt: salt, rounds: rounds) else { return nil }
        return [scheme, String(rounds), salt.base64EncodedString(), digest.base64EncodedString()].joined(separator: "$")
    }

    /// True when `password` matches `encoded` (false for an empty password or a malformed string).
    static func verify(_ password: String, against encoded: String) -> Bool {
        let parts = encoded.split(separator: "$", omittingEmptySubsequences: false).map(String.init)
        guard !password.isEmpty, parts.count == 4, parts[0] == scheme, let rounds = Int(parts[1]), rounds > 0,
              let salt = Data(base64Encoded: parts[2]), let expected = Data(base64Encoded: parts[3]),
              let digest = derive(password, salt: salt, rounds: rounds) else { return false }
        return constantTimeEqual(digest, expected)
    }

    static func derive(_ password: String, salt: Data, rounds: Int) -> Data? {
        let passwordBytes = Array(password.utf8)
        var out = [UInt8](repeating: 0, count: digestLength)
        let status = salt.withUnsafeBytes { saltBytes -> Int32 in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.map { CChar(bitPattern: $0) }, passwordBytes.count,
                                 saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &out, out.count)
        }
        return status == kCCSuccess ? Data(out) : nil
    }

    static func randomSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: saltLength)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Where the encoded password lives: the Keychain in the app, memory in tests.
struct LockPasswordStore {
    var read: () -> String?
    /// Saves, or clears for an empty string. False on a storage error.
    var write: (String) -> Bool

    static let keychain = LockPasswordStore(read: { KeychainItem.lockPassword.read() }, write: { KeychainItem.lockPassword.save($0) })

    /// An in-memory store (tests).
    static func memory(_ initial: String? = nil) -> LockPasswordStore {
        final class Box { var value: String? ; init(_ v: String?) { value = v } }
        let box = Box(initial)
        return LockPasswordStore(read: { box.value }, write: { box.value = $0.isEmpty ? nil : $0; return true })
    }
}
