import XCTest

/// `StreamPacer`: a streamed reply's pieces reach the pane in batches (the first at once, then at
/// most one per interval), and the end of a stream passes on whatever is left.
@MainActor
final class StreamPacerTests: XCTestCase {
    func testPiecesArriveInBatchesAndTheTailIsNeverLost() async throws {
        var batches: [String] = []
        let pacer = StreamPacer(interval: .milliseconds(70)) { batches.append($0) }
        let pieces = (0..<200).map { "piece \($0) " }
        pacer.add(pieces[0])
        XCTAssertEqual(batches, ["piece 0 "], "the first piece shows at once")
        for piece in pieces.dropFirst() { pacer.add(piece) }
        XCTAssertEqual(batches.count, 1, "199 more within the interval wait for the next batch")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(batches.count, 2, "one batch once the interval passed")
        pacer.add("end")
        pacer.flush()
        XCTAssertEqual(batches.joined(), pieces.joined() + "end", "every piece, in order")
        pacer.flush()
        XCTAssertEqual(batches.last, "end", "nothing left to pass on")
    }

    func testAStreamOfManyPiecesUpdatesAFewTimesASecond() async throws {
        var batches = 0
        var text = ""
        let pacer = StreamPacer { text += $0; batches += 1 }
        for n in 0..<200 {
            pacer.add("\(n) ")
            try await Task.sleep(for: .milliseconds(5))
        }
        pacer.flush()
        XCTAssertEqual(text, (0..<200).map { "\($0) " }.joined())
        XCTAssertLessThan(batches, 60, "200 pieces over a second or more: about 14 updates a second, not 200")
    }
}
