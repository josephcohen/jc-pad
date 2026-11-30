import CoreGraphics
import CoreText
import Darwin
import Foundation

/// Long PDFs for Mark Up's lazy pages (2026-11-24): Letter pages of text, as a book or a report
/// would be, generated in memory; and the process's memory footprint (`phys_footprint`, what
/// Xcode's memory gauge and jetsam use), sampled while something runs. Shared by the Mac and iOS
/// hosted tests.
enum MarkupLongDocumentFixture {
    /// `pages` Letter pages, each with a heading naming its number and a column of text lines.
    static func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        let heading = CTFontCreateWithName("Helvetica-Bold" as CFString, 22, nil)
        let body = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        func line(_ text: String, _ font: CTFont, y: CGFloat) {
            context.textPosition = CGPoint(x: 72, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])), context)
        }
        for index in 0..<pages {
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            line("Page \(index + 1)", heading, y: 700)
            for row in 0..<34 {
                line("Line \(row + 1) of page \(index + 1): the quick brown fox jumps over the lazy dog.", body, y: 660 - CGFloat(row) * 17)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}

/// The process's physical footprint, now and at its highest while sampling.
final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var highest: UInt64 = 0
    private var running = false

    static func now() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func megabytes(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }

    /// Samples every 5 ms on its own thread until `stop()`.
    func start() {
        lock.lock(); running = true; highest = Self.now(); lock.unlock()
        Thread.detachNewThread { [self] in
            while true {
                let value = Self.now()
                lock.lock()
                if value > highest { highest = value }
                let keepGoing = running
                lock.unlock()
                if !keepGoing { return }
                usleep(5_000)
            }
        }
    }

    /// The highest footprint seen (bytes).
    @discardableResult
    func stop() -> UInt64 {
        lock.lock(); running = false; let value = max(highest, Self.now()); lock.unlock()
        return value
    }

    var peak: UInt64 { lock.lock(); defer { lock.unlock() }; return max(highest, Self.now()) }
}
