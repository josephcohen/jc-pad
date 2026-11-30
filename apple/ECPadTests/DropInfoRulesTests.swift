import XCTest

/// AppKit's rule, enforced on the source because SwiftUI's `DropInfo` cannot be built in a test:
/// before `performDrop`, a drop delegate may only ask `hasItemsConforming(to:)`. On macOS 27
/// `DropInfo.itemProviders(for:)` starts receiving the drag's file promises, which raises
/// "receivePromisedFilesAtDestination… can only be called during -prepareForDragOperation:,
/// -performDragOperation:, and -concludeDragOperation:" and AppKit cancels the whole drag
/// (2026-10-25: every note drag onto a project died at once).
final class DropInfoRulesTests: XCTestCase {
    func testOnlyPerformDropReadsItemProviders() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let views = tests.deletingLastPathComponent().appendingPathComponent("ECPad/Views")
        let files = try FileManager.default.contentsOfDirectory(at: views, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var checked = 0
        for file in files {
            let raw = try String(contentsOf: file, encoding: .utf8)
            guard raw.contains("DropDelegate") else { continue }
            // Comments may name the forbidden call; code may not.
            let source = raw.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            // Each function body, from its `func` line to the next one.
            let parts = source.components(separatedBy: "\n    func ")
            for part in parts.dropFirst() {
                let name = part.prefix { $0 != "(" }
                guard ["validateDrop", "dropEntered", "dropUpdated", "dropExited"].contains(String(name)) else { continue }
                checked += 1
                XCTAssertFalse(part.contains("itemProviders("), "\(file.lastPathComponent): \(name) must not read item providers before the drop")
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 4, "the project and folder delegates were scanned")
    }
}
