import Foundation
#if os(macOS)
import AppKit
import PDFKit
#else
import UIKit
#endif

/// Hands a finished print job to the system's print UI (`SystemNotePrinter`). Tests stand in a
/// recorder: no test may show a print dialog or run a real print operation.
@MainActor
protocol NotePrinting: AnyObject {
    /// Shows the print UI for `pdf`, one job named `jobName`.
    func present(_ pdf: Data, jobName: String)
}

/// Print…'s one job at a time (2026-11-17, `NotePrint`): the PDF is made off the main actor (a
/// 30-page note never holds up typing), then shown in the system's print UI. A second Print…
/// while one is being made does nothing.
@MainActor
final class NotePrintController {
    private(set) var isPreparing = false
    var printer: NotePrinting = SystemNotePrinter()
    /// The paper the print system would use now.
    var paper: () -> NotePrint.Paper = NotePrintController.systemPaper
    /// Makes the PDF (tests wrap it to see where it runs).
    var makePDF: @Sendable (NotePrint.Job) throws -> Data = { try NotePrint.pdf($0) }
    private var task: Task<Void, Never>?

    /// Starts `job`; false when one is already being made.
    @discardableResult
    func start(_ job: NotePrint.Job, failed: @escaping @MainActor (Error) -> Void) -> Bool {
        guard !isPreparing else { return false }
        isPreparing = true
        let make = makePDF
        task = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { Result { try make(job) } }.value
            guard let self else { return }
            isPreparing = false
            switch made {
            case .success(let pdf): printer.present(pdf, jobName: job.title)
            case .failure(let error): failed(error)
            }
        }
        return true
    }

    /// The job being made has been handed over (tests).
    func waitForJob() async { await task?.value }

    /// The default printer's paper and the part of it it reaches (the Mac); the usual paper of
    /// the device's region (iPhone and iPad, whose print UI fits the pages to the paper chosen).
    static func systemPaper() -> NotePrint.Paper {
        #if os(macOS)
        let info = NSPrintInfo.shared
        let size = info.paperSize
        guard size.width > 0, size.height > 0 else { return .usual(region: Locale.current.region?.identifier) }
        let reach = info.imageablePageBounds   // y up from the bottom left
        let printable = reach.isEmpty ? nil : CGRect(x: reach.minX, y: size.height - reach.maxY, width: reach.width, height: reach.height)
        return NotePrint.Paper(size: size, printable: printable)
        #else
        return .usual(region: Locale.current.region?.identifier)
        #endif
    }
}

extension AppModel {
    /// Print… (File › Print… ⌘P, the note's “…” › Share): any note open in the editor (a project's
    /// Claude Code note and a note in the Trash too) with something in it, fully downloaded, while
    /// Mark Up is off.
    var canPrintCurrentNote: Bool {
        isUsable && openSheet != nil && !isOpenSheetDownloading && !isMarkingUp && stats.chars > 0
    }

    func printCurrentNote() {
        guard canPrintCurrentNote, let job = currentNotePrintJob() else { return }
        printing.start(job) { [weak self] error in self?.report(error, title: "Couldn't Print Note") }
    }

    /// The open note as Print… takes it: its text, the writer's typography, its pictures' folder
    /// and the ink shown on it (handwriting, then markup), on the print system's paper.
    func currentNotePrintJob() -> NotePrint.Job? {
        let text = editor.text
        let ink = (editor.handwriting?.sources ?? []) + (editor.markupInk?.sources ?? [])
        guard text.contains(where: { !$0.isWhitespace }) || !ink.isEmpty else { return nil }
        let title = currentNoteTitle()
        return NotePrint.Job(title: title, text: text, typography: typography, imageFolder: editor.imageFolder,
                             ink: ink, paper: printing.paper())
    }

    /// The open note's title: library note, Claude Code research note, or project Highlights page.
    func currentNoteTitle() -> String {
        let meta = openSheetMeta ?? openClaudeCodeNote ?? openSheet.flatMap { projectPageDocument($0.path) }
        return meta.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
    }
}

/// The system's print UI: `NSPrintOperation` on the Mac (a sheet on the window), and
/// `UIPrintInteractionController` on iPhone and iPad (a popover from the top right where the
/// screen is wide, so the iPad and the unfolded Duo have an anchor).
@MainActor
final class SystemNotePrinter: NotePrinting {
    func present(_ pdf: Data, jobName: String) {
        #if os(macOS)
        guard let operation = Self.operation(pdf, jobName: jobName, info: NSPrintInfo.shared) else { return }
        if let window = NSApp.mainWindow ?? NSApp.keyWindow, window.attachedSheet == nil {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
        #else
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = jobName
        info.outputType = .general
        controller.printInfo = info
        controller.printingItem = pdf
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        if let view = window?.rootViewController?.view,
           view.traitCollection.userInterfaceIdiom == .pad || view.traitCollection.horizontalSizeClass == .regular {
            let insets = view.safeAreaInsets
            let anchor = CGRect(x: view.bounds.maxX - insets.right - 44, y: insets.top, width: 44, height: 44)
            controller.present(from: anchor, in: view, animated: true)
        } else {
            controller.present(animated: true)
        }
        #endif
    }

    #if os(macOS)
    /// The print operation for `pdf`: each page at its own size on the paper chosen (smaller only
    /// when it doesn't fit), the panel showing paper size and a preview.
    static func operation(_ pdf: Data, jobName: String, info: NSPrintInfo) -> NSPrintOperation? {
        guard let document = PDFDocument(data: pdf) else { return nil }
        let info = (info.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.topMargin = 0
        info.bottomMargin = 0
        info.leftMargin = 0
        info.rightMargin = 0
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        guard let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return nil }
        operation.jobTitle = jobName
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.printPanel.options.formUnion([.showsPaperSize, .showsPreview, .showsCopies, .showsPageRange])
        return operation
    }
    #endif
}
