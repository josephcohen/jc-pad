import Foundation

/// Keeps the whole iCloud library stored on this device: notes, project files, PDFs and
/// `.ecpad/` markup, history and handwriting (`.ecpad/handwriting`, 2026-11-13). Legacy
/// `.ecpad/ink` files (an earlier, removed ink feature) are left untouched. At open, and whenever
/// the `NSMetadataQuery` over the container's Documents updates, the library is walked OFF the main
/// thread and every not-current item is asked to download once (`startDownloadingUbiquitousItem`),
/// in one batch. An item already downloading, or already asked, is not asked again until it has
/// been current (iCloud may evict it later). Names and statuses only; no file is opened.
@MainActor
final class CloudLibraryDownloads {
    struct Item: Hashable, Sendable {
        let url: URL
        let isCurrent: Bool
        let isDownloading: Bool
    }

    typealias Scan = @Sendable (URL) -> [Item]
    typealias Request = @Sendable ([URL]) -> Void

    /// What one `NSMetadataQueryDidUpdate` lists: the items changed, added and removed.
    struct MetadataUpdate: Equatable, Sendable {
        var changed: [URL] = []
        var added: [URL] = []
        var removed: [URL] = []
        var all: [URL] { changed + added + removed }

        init(changed: [URL] = [], added: [URL] = [], removed: [URL] = []) {
            self.changed = changed
            self.added = added
            self.removed = removed
        }

        /// From the notification's user info: `NSMetadataItem`s (tests hand URLs).
        init(userInfo: [AnyHashable: Any]?) {
            func urls(_ key: String) -> [URL] {
                (userInfo?[key] as? [Any] ?? []).compactMap { item in
                    (item as? NSMetadataItem)?.value(forAttribute: NSMetadataItemURLKey) as? URL ?? item as? URL
                }
            }
            self.init(changed: urls(NSMetadataQueryUpdateChangedItemsKey), added: urls(NSMetadataQueryUpdateAddedItemsKey),
                      removed: urls(NSMetadataQueryUpdateRemovedItemsKey))
        }
    }

    private let root: URL
    private let scan: Scan
    private let request: Request
    private let onPendingChange: (Int) -> Void
    private let onRemoteChange: () -> Void
    private let onMetadataUpdate: ((MetadataUpdate) -> Void)?
    private var requested: Set<URL> = []
    private var waitingForCurrent: Set<URL> = []
    private var generation = 0
    private var refreshing = false
    private var refreshAgain = false
    private var scheduled: Task<Void, Never>?
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    /// Items not current on this device (what the sidebar's "Downloading N from iCloud…" counts).
    private(set) var pending = 0

    init(root: URL,
         scan: @escaping Scan = { CloudLibraryDownloads.scanLibrary($0) },
         request: @escaping Request = { CloudLibraryDownloads.startDownloading($0) },
         onPendingChange: @escaping (Int) -> Void = { _ in },
         onRemoteChange: @escaping () -> Void = {},
         onMetadataUpdate: ((MetadataUpdate) -> Void)? = nil) {
        self.root = root
        self.scan = scan
        self.request = request
        self.onPendingChange = onPendingChange
        self.onRemoteChange = onRemoteChange
        self.onMetadataUpdate = onMetadataUpdate
    }

    /// `observeMetadata`: also follow the container through `NSMetadataQuery` (off in tests).
    func start(observeMetadata: Bool) {
        if observeMetadata { startQuery() }
        refreshSoon(delay: .zero)
    }

    func stop() {
        generation += 1
        scheduled?.cancel()
        scheduled = nil
        query?.disableUpdates()
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    /// Coalesces bursts (a save, a download finishing) into one walk.
    func refreshSoon(delay: Duration = .milliseconds(500)) {
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            self.scheduled = nil
            await self.refresh()
        }
    }

    /// Walks the library and requests every not-current item that is not already on its way.
    func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        let generation = generation
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            let root = root, scan = scan
            let items = await Task.detached(priority: .utility) { scan(root) }.value
            guard generation == self.generation else { return }
            let batch = apply(items)
            if !batch.isEmpty {
                let request = request
                await Task.detached(priority: .utility) { request(batch) }.value
            }
        } while refreshAgain
    }

    /// The URLs to request now; updates `pending`.
    private func apply(_ items: [Item]) -> [URL] {
        let waiting = items.filter { !$0.isCurrent && !Self.isLegacyInk($0.url, under: root) }
        let becameCurrent = items.contains { $0.isCurrent && waitingForCurrent.contains($0.url) }
        waitingForCurrent = Set(waiting.map(\.url))
        // A current or vanished item may be evicted (or recreated) later and is asked again then.
        requested.formIntersection(waiting.map(\.url))
        var batch: [URL] = []
        for item in waiting where !requested.contains(item.url) {
            requested.insert(item.url)
            if !item.isDownloading { batch.append(item.url) }
        }
        if pending != waiting.count {
            pending = waiting.count
            onPendingChange(pending)
        }
        // Counts alone miss a download finishing while a different file becomes pending.
        if becameCurrent { onRemoteChange() }
        return batch
    }

    nonisolated private static func isLegacyInk(_ url: URL, under root: URL) -> Bool {
        let relative = url.path.replacingOccurrences(of: root.path + "/", with: "")
        return relative == ".ecpad/ink" || relative.hasPrefix(".ecpad/ink/")
    }

    // MARK: Defaults

    /// Every file under `root`, hidden ones included. Directories, symbolic links and items that
    /// are not in iCloud are skipped. Old-style `.Name.icloud` placeholders stand for `Name`.
    nonisolated static func scanLibrary(_ root: URL) -> [Item] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey,
                                      .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                              errorHandler: { _, _ in true }) else { return [] }
        var items: [Item] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true, values.isDirectory != true else { continue }
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > ".icloud".count + 1 {
                let real = String(name.dropFirst().dropLast(".icloud".count))
                items.append(Item(url: url.deletingLastPathComponent().appendingPathComponent(real),
                                  isCurrent: false, isDownloading: values.ubiquitousItemIsDownloading == true))
                continue
            }
            guard values.isUbiquitousItem == true else { continue }
            items.append(Item(url: url, isCurrent: values.ubiquitousItemDownloadingStatus == .current,
                              isDownloading: values.ubiquitousItemIsDownloading == true))
        }
        return items
    }

    nonisolated static func startDownloading(_ urls: [URL]) {
        for url in urls { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
    }

    // MARK: Metadata query

    private func startQuery() {
        guard query == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [root]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 1
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.queryDidChange(note.name, userInfo: note.userInfo) }
            })
        }
        self.query = query
        query.start()
    }

    /// A query notification: walk for downloads, then report it. With `onMetadataUpdate` the
    /// update's items go to it (the library judges which are worth a rescan) and gathering is not
    /// reported, since opening the library already scanned; without it, any notification is a
    /// remote change (the offer monitor).
    func queryDidChange(_ name: Notification.Name, userInfo: [AnyHashable: Any]?) {
        refreshSoon()
        guard let onMetadataUpdate else { return onRemoteChange() }
        guard name == .NSMetadataQueryDidUpdate else { return }
        onMetadataUpdate(MetadataUpdate(userInfo: userInfo))
    }

    /// Items that never change what the library lists: note history (`.ecpad/history/`, written
    /// at every autosave) and dotfiles (iCloud's own), an old-style note placeholder aside. Unlike
    /// the file watcher's rule, other files count: `.ecpad/` records, PDFs and project files that
    /// another device wrote are only picked up by a rescan.
    nonisolated static func isNoise(_ url: URL) -> Bool {
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: ".ecpad"), i + 1 < parts.count,
           parts[i + 1] == "history" || parts[i + 1] == "debates" { return true }
        let name = url.lastPathComponent
        return name.hasPrefix(".") && !name.hasSuffix(".md.icloud")
    }
}

/// Watches for a library that arrives in the iCloud container after launch.
protocol CloudLibraryOfferMonitoring: AnyObject {
    @MainActor
    func start()
    @MainActor
    func stop()
}

extension CloudLibraryDownloads: CloudLibraryOfferMonitoring {
    func start() { start(observeMetadata: true) }
}
