import Foundation

/// Where the library folder lives, persisted as a security-scoped bookmark in UserDefaults.
///
/// - macOS: the user picks a folder (NSOpenPanel, pre-navigated to ~/Documents/Writing,
///   the web app's default). Sandboxed apps may only touch folders the user picked.
/// - iOS: defaults to the app's own Documents folder (visible in Files); the user can
///   switch to a folder in iCloud Drive, which is how the iPhone reaches the Mac's library.
enum LibraryLocation {
    private static let bookmarkKey = "ecpad.libraryBookmark"
    private static let subpathKey = "ecpad.librarySubpath"

    struct Saved {
        /// The effective library root (the picked folder plus `subpath`).
        let url: URL
        /// The folder the user picked and whose security scope covers the library.
        let accessURL: URL
        let subpath: String?
    }

    #if os(macOS)
    private static let createOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
    private static let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
    #else
    private static let createOptions: URL.BookmarkCreationOptions = []
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #endif

    /// The saved library folder and the picked folder that grants access to it, or nil if the
    /// bookmark no longer resolves. A missing subpath is the format used before nested libraries.
    static func resolveSavedLocation(options: URL.BookmarkResolutionOptions? = nil) -> Saved? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let picked = try? URL(resolvingBookmarkData: data, options: options ?? resolveOptions, relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        let accessURL = picked.standardizedFileURL
        let subpath = validSubpath(UserDefaults.standard.string(forKey: subpathKey))
        if stale {
            // Re-create the bookmark while we still have access.
            let started = accessURL.startAccessingSecurityScopedResource()
            defer { if started { accessURL.stopAccessingSecurityScopedResource() } }
            try? save(accessURL, subpath: subpath)
        }
        let url = subpath.map { accessURL.appendingPathComponent($0, isDirectory: true).standardizedFileURL } ?? accessURL
        return Saved(url: url, accessURL: accessURL, subpath: subpath)
    }

    static func resolveSaved() -> URL? { resolveSavedLocation()?.url }

    /// Persist the picked folder and, when using a nested library, its relative path. Saving a
    /// newly picked folder without a subpath clears any earlier nested root.
    static func save(_ url: URL, subpath: String? = nil, bookmarkOptions: URL.BookmarkCreationOptions? = nil) throws {
        let subpath = validSubpath(subpath)
        let data = try url.bookmarkData(options: bookmarkOptions ?? createOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: bookmarkKey)
        if let subpath { UserDefaults.standard.set(subpath, forKey: subpathKey) }
        else { UserDefaults.standard.removeObject(forKey: subpathKey) }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: subpathKey)
    }

    private static func validSubpath(_ value: String?) -> String? {
        guard let value, !value.isEmpty, !value.hasPrefix("/") else { return nil }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// The key of a library's own state in Application Support (journal, pins, connections,
    /// ledgers, AI index…). A library inside the app's container (iOS "On My iPhone") is keyed
    /// by its path inside the container: iOS moves the container on reinstall and update, so an
    /// absolute path would orphan that state. Any other library keeps its absolute path's key.
    static func storageKey(for library: URL, containerHome: String? = defaultContainerHome) -> String {
        let path = library.standardizedFileURL.path
        if let containerHome {
            let home = URL(fileURLWithPath: containerHome, isDirectory: true).standardizedFileURL.path
            if path == home || path.hasPrefix(home + "/") { return GranolaLedger.hash("~" + path.dropFirst(home.count)) }
        }
        return GranolaLedger.hash(path)
    }

    /// iOS: the app container. macOS: nil (the sandbox container never moves and the library
    /// is outside it, so existing keys stay as they are).
    static var defaultContainerHome: String? {
        #if os(iOS)
        NSHomeDirectory()
        #else
        nil
        #endif
    }

    #if os(macOS)
    /// The real ~/Documents/Writing (not the sandbox container's home).
    static var suggestedFolder: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Documents/Writing", isDirectory: true)
    }
    #else
    /// The app's Documents folder, shown in Files under "On My iPhone".
    static var appDocuments: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    #endif
}
