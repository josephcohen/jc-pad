import Foundation
import os

/// A project's item order in the app (2026-11-12): the sort the page offers, and the Date Added
/// record (`ProjectOrderRecord`, `.ecpad/project-order.json`) read after each scan, filled in for
/// items the project lists for the first time and kept with notes that move.
extension AppModel {
    private static let orderLog = Logger(subsystem: "com.eddie.ecpad", category: "project-order")

    /// The project's sort: its choice, else Date Added.
    func projectSort(_ folder: String) -> ProjectItemSort { projectOrder.sort(folder) }

    /// The Items header's sort menu: every list of the project follows (the page, the rail, new
    /// headings on its Highlights page).
    func setProjectSort(_ folder: String, _ sort: ProjectItemSort) {
        guard isUsable, project(folder) != nil, projectSort(folder) != sort else { return }
        updateProjectOrder(title: "Couldn't Change the Sort") { $0.setSort(sort, folder: folder) }
    }

    /// Reads the record (after a scan). While it is downloading or unreadable the lists use the
    /// last one read, and nothing is recorded.
    func loadProjectOrder() {
        guard let libraryURL else { return }
        do {
            let record = try ProjectOrderStore.load(in: libraryURL)
            if record != projectOrder { projectOrder = record }
            projectOrderLoaded = true
        } catch {
            projectOrderLoaded = false
            Self.orderLog.notice("Project order not read: \(GranolaController.errorKind(error), privacy: .public).")
        }
    }

    /// Dates every item a project lists for the first time: now, or on the project's first sight
    /// its first order (`ProjectItems.seeds`). Skips a project whose `project.md` has not arrived
    /// (it would read as listing nothing).
    func recordProjectAdditions(only folder: String? = nil) {
        guard projectOrderLoaded, hasLibrary, !isOpeningLibrary else { return }
        let projects = snapshot.projects.filter { (folder == nil || $0.folder == folder) && !$0.text.isEmpty }
        guard !projects.isEmpty else { return }
        projectOrderNow = Date()
        let dates = projects.map { project in
            (project.folder, projectItems(project.folder).compactMap { item in item.added.map { (item.target, $0) } })
        }
        var pending = projectOrder
        guard dates.contains(where: { pending.record(folder: $0.0, dates: $0.1) }) else { return }
        updateProjectOrder(title: nil) { record in
            for (folder, dates) in dates { record.record(folder: folder, dates: dates) }
        }
    }

    /// A note, a folder or a project moved or renamed: its Date Added and the project's sort follow.
    func remapProjectOrder(from: String, to: String, descendants: Bool) {
        var moved = projectOrder
        moved.remap(from: from, to: to, descendants: descendants)
        guard moved != projectOrder else { return }
        updateProjectOrder(title: nil) { $0.remap(from: from, to: to, descendants: descendants) }
    }

    /// One read-modify-write of the record (read again first: another device may have added to it).
    /// `title`: the alert for a failure the writer asked for; background passes only log.
    private func updateProjectOrder(title: String?, _ change: (inout ProjectOrderRecord) -> Void) {
        guard let libraryURL else { return }
        do {
            var record = try ProjectOrderStore.load(in: libraryURL)
            let before = record
            change(&record)
            if record != before { try ProjectOrderStore.write(record, in: libraryURL) }
            if record != projectOrder { projectOrder = record }
            projectOrderLoaded = true
        } catch {
            Self.orderLog.error("Project order not written: \(GranolaController.errorKind(error), privacy: .public).")
            if let title { report(error, title: title) }
        }
    }
}
