import Foundation

/// Remembers the app's own writes, so the file watcher's echo of them doesn't
/// trigger a full library rescan (the save already updated that one sheet's
/// metadata in the snapshot). Anything it can't explain still rescans.
struct OwnWriteLedger {
    /// Canonical path -> the modification date we left behind (nil: we moved the file away).
    private var expected: [String: Date?] = [:]
    private var order: [String] = []
    private let capacity = 64

    /// Same key for `/var/...` and `/private/var/...`, whether or not the file still exists.
    static func key(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
    }

    static func modificationDate(_ url: URL) -> Date? {
        try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    mutating func recordWrite(_ url: URL, mtime: Date?) { remember(Self.key(url), mtime) }
    mutating func recordRemoval(_ url: URL) { remember(Self.key(url), nil) }

    /// True when `url` was recorded as one of our writes or removals (pasted images, tests).
    func hasRecord(_ url: URL) -> Bool { expected[Self.key(url)] != nil }

    private mutating func remember(_ key: String, _ value: Date?) {
        if expected.updateValue(value, forKey: key) == nil { order.append(key) }
        if order.count > capacity { expected.removeValue(forKey: order.removeFirst()) }
    }

    /// True when every changed URL is our own write as we left it, or the
    /// vanished temp file of one of our atomic saves (`name.md.sb-…`, `.dat.nosync…`).
    /// Folders and anything else are never explained.
    func explains(_ urls: [URL]) -> Bool {
        urls.allSatisfy { url in
            let name = url.lastPathComponent
            if !name.lowercased().hasSuffix(".md") {
                guard !FileManager.default.fileExists(atPath: url.path) else { return false }
                if name.hasPrefix(".dat.nosync") { return true }
                let dir = url.deletingLastPathComponent()
                return expected.keys.contains { key in
                    let own = (key as NSString).lastPathComponent
                    return name.hasPrefix(own + ".") && Self.key(dir.appendingPathComponent(own)) == key
                }
            }
            guard let entry = expected[Self.key(url)] else { return false }
            let exists = FileManager.default.fileExists(atPath: url.path)
            guard let mtime = entry else { return !exists }
            return exists && Self.modificationDate(url) == mtime
        }
    }
}
