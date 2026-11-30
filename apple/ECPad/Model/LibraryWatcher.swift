import Foundation
#if os(macOS)
import CoreServices
#endif

/// Notices changes to the library made by someone else (the web app, iCloud, Finder).
///
/// - `NSFilePresenter` on the library folder: coordinated writers (iCloud Drive sync,
///   other Apple apps) notify us here, on both platforms.
/// - macOS also runs an FSEvents stream, because the web app writes with plain
///   `fs.writeFile` (no coordination), which presenters do not see.
/// - Callbacks carry the changed file URLs when known (nil = "something changed"),
///   so the app can ignore echoes of its own saves (see `OwnWriteLedger`).
/// - The app additionally rescans on activation.
final class LibraryWatcher: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private let onChange: @Sendable ([URL]?) -> Void
    #if os(macOS)
    private var stream: FSEventStreamRef?
    #endif

    init(url: URL, onChange: @escaping @Sendable ([URL]?) -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
    }

    func start() {
        NSFileCoordinator.addFilePresenter(self)
        #if os(macOS)
        startFSEvents()
        #endif
    }

    func stop() {
        NSFileCoordinator.removeFilePresenter(self)
        #if os(macOS)
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        #endif
    }

    /// Events that can't change the library's notes or folders: attachments in
    /// `assets/` (photos, videos), dotfiles, iCloud metadata and EC Pad's own note history
    /// (`.ecpad/history/`, written at every autosave). A path without an extension or with a
    /// dot in a folder name still counts (it may be a folder).
    static func ignores(_ url: URL) -> Bool {
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: ".ecpad"), i + 1 < parts.count, parts[i + 1] == "history" { return true }
        let name = url.lastPathComponent
        if name.hasPrefix(".") { return !name.hasSuffix(".md.icloud") }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, ext != "md" else { return false }
        var dir: ObjCBool = false
        return !(FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue)
    }

    // MARK: NSFilePresenter

    func presentedItemDidChange() { onChange(nil) }
    func presentedSubitemDidChange(at url: URL) { onChange([url]) }
    func presentedSubitemDidAppear(at url: URL) { onChange([url]) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange([oldURL, newURL]) }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        onChange([url])
        completionHandler(nil)
    }

    // MARK: FSEvents (macOS)

    #if os(macOS)
    private func startFSEvents() {
        guard let path = presentedItemURL?.path else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<LibraryWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // Folder events and dropped-event warnings mean "rescan"; file events name their file.
            let rescan = kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            var urls: [URL] = []
            for i in 0..<min(count, list.count) {
                if Int(flags[i]) & rescan != 0 { return watcher.onChange(nil) }
                urls.append(URL(fileURLWithPath: list[i]))
            }
            watcher.onChange(urls)
        }
        let flags = kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        guard let s = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(flags)
        ) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }
    #endif
}
