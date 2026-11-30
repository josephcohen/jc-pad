import XCTest

/// `ZipWriter` (Share Project…'s package, the EPUB fixtures): what it writes reads back through the
/// app's own `ZipArchive`, and it refuses what that reader would refuse before writing it.
final class ZipWriterTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("zip-writer-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private let long = Data(String(repeating: "the river ran slow past the mill ", count: 300).utf8)
    private let picture = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    func testStoredAndDeflatedEntriesRoundTripThroughTheReader() throws {
        let data = try ZipWriter.archive([("project.md", Data("# Deal\n".utf8), false),
                                          ("notes/kickoff.md", long, true),
                                          ("notes/chart.png", picture, false),
                                          ("files/Ünïcode name (1).pdf", Data("%PDF-1.4".utf8), false)])
        let archive = try ZipArchive(data: data)
        XCTAssertEqual(archive.entries.map(\.path), ["project.md", "notes/kickoff.md", "notes/chart.png", "files/Ünïcode name (1).pdf"])
        XCTAssertEqual(archive.entry("notes/kickoff.md")?.method, 8)
        XCTAssertLessThan(archive.entry("notes/kickoff.md")!.compressedSize, long.count)
        XCTAssertEqual(archive.entry("notes/chart.png")?.method, 0)
        XCTAssertEqual(try archive.read("project.md"), Data("# Deal\n".utf8))
        XCTAssertEqual(try archive.read("notes/kickoff.md"), long)
        XCTAssertEqual(try archive.read("notes/chart.png"), picture)
        XCTAssertEqual(try archive.read("files/Ünïcode name (1).pdf"), Data("%PDF-1.4".utf8))
        XCTAssertTrue(archive.entries.allSatisfy { $0.flags & 0x0800 != 0 }, "UTF-8 names are flagged")
    }

    func testStreamingToAFileWritesTheSameBytesAsInMemory() throws {
        let date = Date(timeIntervalSince1970: 1_763_400_000)
        let url = folder.appendingPathComponent("a.zip")
        let streamed = try ZipWriter(url: url, date: date)
        try streamed.add("a.md", data: long, deflate: true)
        try streamed.add("b.bin", data: picture)
        try streamed.finish()
        let memory = try ZipWriter.archive([("a.md", long, true), ("b.bin", picture, false)], date: date)
        XCTAssertEqual(try Data(contentsOf: url), memory)
        XCTAssertEqual(try ZipArchive(url: url).read("b.bin"), picture)
        // A file already there is never replaced; a folder that isn't there is an error.
        let memoryCopy = try Data(contentsOf: url)
        XCTAssertThrowsError(try ZipWriter(url: url))
        XCTAssertEqual(try Data(contentsOf: url), memoryCopy)
        XCTAssertThrowsError(try ZipWriter(url: folder.appendingPathComponent("missing/x.zip")))
    }

    func testItRefusesNamesTheReaderWouldRefuseOrMisread() {
        for name in ["../evil.md", "notes/../../evil.md", "/etc/passwd", "C:\\evil.md", "notes\\a.md", "notes/./a.md", "notes/", "", "a\0b"] {
            let writer = ZipWriter()
            XCTAssertThrowsError(try writer.add(name, data: Data("x".utf8)), name) { error in
                XCTAssertEqual(error as? ZipWriter.Failure, .unsafePath(name), name)
            }
        }
        let writer = ZipWriter()
        XCTAssertNoThrow(try writer.add("notes/a.md", data: Data()))
        XCTAssertThrowsError(try writer.add("notes/a.md", data: Data("again".utf8))) {
            XCTAssertEqual($0 as? ZipWriter.Failure, .duplicate("notes/a.md"))
        }
        XCTAssertNoThrow(try writer.finish())
        XCTAssertThrowsError(try writer.add("late.md", data: Data())) { XCTAssertEqual($0 as? ZipWriter.Failure, .finished) }
    }

    func testItsCapsAreTheReadersAndAreCheckedBeforeWriting() throws {
        XCTAssertEqual(ZipWriter.Limits(), ZipWriter.Limits(entries: ZipArchive.maxEntries, entrySize: ZipArchive.maxEntrySize,
                                                            total: ZipArchive.maxTotalSize))
        let limits = ZipWriter.Limits(entries: 3, entrySize: 10, total: 25)
        let writer = ZipWriter(limits: limits)
        XCTAssertThrowsError(try writer.add("big", data: Data(count: 11))) { XCTAssertEqual($0 as? ZipWriter.Failure, .entryTooLarge("big")) }
        try writer.add("a", data: Data(count: 10))
        try writer.add("b", data: Data(count: 10))
        XCTAssertThrowsError(try writer.add("c", data: Data(count: 6))) { XCTAssertEqual($0 as? ZipWriter.Failure, .tooLarge) }
        try writer.add("c", data: Data(count: 5))
        XCTAssertThrowsError(try writer.add("d", data: Data())) { XCTAssertEqual($0 as? ZipWriter.Failure, .tooManyEntries) }
        try writer.finish()
        // What was refused was never written: the archive holds exactly the three that fit.
        XCTAssertEqual(try ZipArchive(data: writer.data).entries.map(\.path), ["a", "b", "c"])
    }

    func testTheDOSDateIsLocalTimeInTwoSecondSteps() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 14, minute: 37, second: 59))!
        let (time, day) = ZipWriter.dosDate(date)
        XCTAssertEqual(time, UInt16(14 << 11 | 37 << 5 | 29))
        XCTAssertEqual(day, UInt16((2026 - 1980) << 9 | 11 << 5 | 17))
    }
}
