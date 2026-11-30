import Foundation
import os

/// Send to Notion's work, apart from its sheet (`NotionSendSheet` shows the status): a draft
/// becomes a new page under `destination`, or replaces the page sent before from the same path,
/// and the ledger remembers it.
/// - Markdown (a note, the AI Doc): its blocks, each local image uploaded (one still in iCloud
///   becomes a “[image: name]” line).
/// - A file (a project's PDF, deck, document…): the workspace's size limit is checked first (a
///   larger file is never uploaded), then the file is uploaded and the page holds that one block.
@MainActor
enum NotionSender {
    static func send(draft: AppModel.NotionDraft, destination: String, title: String, update: Bool,
                     client: NotionClient, ledger: NotionSentLedger,
                     progress: (@Sendable (Int64, Int64) async -> Void)? = nil) async throws -> NotionPage {
        let start = Date()
        var kind = "note", blockCount = 0, bytes: Int64 = 0
        do {
            let blocks: [NotionBlock]
            switch draft.body {
            case .markdown(let markdown, let folder):
                blocks = try await markdownBlocks(markdown, folder: folder, client: client)
            case .file(let url, let name):
                kind = "file"
                bytes = (try? NotionClient.fileSize(url)) ?? 0
                blocks = [try await fileBlock(url, name: name, client: client, progress: progress)]
            }
            blockCount = blocks.count
            let page: NotionPage
            if update, let prior = ledger.record(for: draft.path) {
                page = try await client.update(pageID: prior.pageID, title: title, blocks: blocks)
            } else {
                page = try await client.create(parentID: destination, title: title, blocks: blocks)
            }
            try ledger.set(.init(pageID: page.id, url: page.url), for: draft.path)
            log.info("Notion send finished: \(kind, privacy: .public), \(blockCount) blocks, \(bytes) bytes, update \(update), \(milliseconds(since: start)) ms")
            return page
        } catch {
            log.error("Notion send failed: \(kind, privacy: .public), \(blockCount) blocks, \(bytes) bytes, \(code(error), privacy: .public), \(milliseconds(since: start)) ms")
            throw error
        }
    }

    /// The pages the integration can send to (the sheet's list), logged by count and time.
    static func pages(client: NotionClient) async throws -> [NotionPage] {
        let start = Date()
        do {
            let pages = try await client.search()
            log.info("Notion pages loaded: \(pages.count) pages, \(milliseconds(since: start)) ms")
            return pages
        } catch {
            log.error("Notion pages failed: \(code(error), privacy: .public), \(milliseconds(since: start)) ms")
            throw error
        }
    }

    // MARK: The sheet's state

    nonisolated static let noToken = "Add a Notion integration token in Settings."
    nonisolated static let noPages = "No Notion pages are shared with your integration yet. In Notion, open a page, then ••• › Connections, and add your integration."

    /// Why Send is off, said under the form (nil: it can send). `pages`: how many the integration
    /// sees, nil until they have loaded (`loadError`: why they couldn't). No token comes first; a
    /// new integration sees no pages until a page is connected to it. Updating the page sent
    /// before needs no destination.
    nonisolated static func blocker(hasToken: Bool, pages: Int?, loadError: String? = nil, destination: String,
                                    title: String, update: Bool) -> String? {
        if !hasToken { return noToken }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Add a title for the page." }
        if update { return nil }
        if pages == 0 { return noPages }
        if pages == nil { return loadError ?? "Loading your Notion pages…" }
        if destination.isEmpty { return "Choose a page to send to." }
        return nil
    }

    // MARK: Logging (counts, timing and error codes only: never titles, names, tokens or content)

    private nonisolated static let log = Logger(subsystem: "com.eddie.ecpad", category: "notion")

    private nonisolated static func milliseconds(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1_000) }

    /// A failure as a code for the log: the Notion case or HTTP status, a URL error's number.
    nonisolated static func code(_ error: Error) -> String {
        if let error = error as? NotionError {
            switch error {
            case .token: return "token"
            case .access: return "access"
            case .http(let status): return "http-\(status)"
            case .invalid: return "invalid"
            case .file: return "file-refused"
            case .tooLarge: return "too-large"
            case .downloading: return "downloading"
            }
        }
        if let error = error as? URLError { return "url-\(error.code.rawValue)" }
        return "other"
    }

    private static func markdownBlocks(_ markdown: String, folder: URL?, client: NotionClient) async throws -> [NotionBlock] {
        var blocks = NotionBlocks.convert(markdown)
        for i in blocks.indices {
            guard let name = blocks[i].localImageName, let folder else { continue }
            if let data = try? MaterializedFile.read(folder.appendingPathComponent(name)) {
                blocks[i].fileUploadID = try await client.upload(data: data, name: name, mime: NotionClient.mimeType(name))
                blocks[i].localImageName = nil
            } else {
                blocks[i] = .paragraph("[image: \(name)]")
            }
        }
        return blocks
    }

    private static func fileBlock(_ url: URL, name: String, client: NotionClient,
                                  progress: (@Sendable (Int64, Int64) async -> Void)?) async throws -> NotionBlock {
        if MaterializedFile.isPending(url) { throw NotionError.downloading }
        let size = try NotionClient.fileSize(url)
        // The limit unread (an older API, offline for a moment): Notion answers the upload itself.
        if let limit = try? await client.maxUploadSize(), size > limit {
            throw NotionError.tooLarge(size: size, limit: limit)
        }
        let id = try await client.upload(file: url, name: name, mime: NotionClient.mimeType(name), progress: progress)
        return NotionBlocks.uploadedFile(id: id, name: name)
    }

    /// The sheet's line while a large file goes up: “Uploading 30 of 84 MB” (binary megabytes,
    /// as the size limit's sentence, `NotionError.size`).
    nonisolated static func progressText(sent: Int64, total: Int64) -> String {
        let mb = { (bytes: Int64) in Int((Double(bytes) / 1_048_576).rounded()) }
        return "Uploading \(mb(sent)) of \(mb(total)) MB"
    }
}
