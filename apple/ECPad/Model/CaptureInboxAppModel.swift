import Foundation

/// Quick capture inbox (JC Pad): what the owner captures elsewhere (a Shortcut, the Chrome
/// extension, the web) arrives as a new note in the top-level `Captures/` folder
/// (`CaptureInboxSync`). The Mac imports; iCloud carries the notes to the iPhone and iPad. Each new
/// note is asked about as it arrives, like a meeting a sync brings in (`suggestProjects`), so
/// Claude's filing lists it in a project when it is sure; the note itself stays in `Captures/`.
extension AppModel {
    /// One run now, on the Mac, once the library's first scan is in. iPhone and iPad never import.
    func syncCaptureInbox() {
        #if os(macOS)
        guard backgroundWorkAllowed, let store, captureInbox.scannedLibrary == store.root else { return }
        let root = store.root
        let canUseLibrary: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.backgroundWorkAllowed && self.libraryURL?.standardizedFileURL == root
        }
        let didWrite: @MainActor (String, String) -> Void = { [weak self] path, content in
            guard let self else { return }
            self.recordOwnWrite(path)
            self.suggestProjects(path: path, text: content)
        }
        let finished: @MainActor () -> Void = { [weak self] in self?.scheduleRefresh() }
        let controller = captureInbox
        Task {
            await controller.sync(files: store, canUseLibrary: canUseLibrary, didWrite: didWrite, finished: finished)
        }
        #endif
    }

    /// Coming back to the app runs unless a run finished in the last few minutes (as Read Later).
    func syncCaptureInboxUnlessRecent(now: Date = Date()) {
        if let last = captureInbox.lastFinishedSync, now.timeIntervalSince(last) < AppSettings.granolaReturnSyncQuiet { return }
        syncCaptureInbox()
    }
}
