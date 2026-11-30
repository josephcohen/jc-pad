import Compression
import Foundation

/// Writes a ZIP archive that `ZipArchive` (and any unzip tool) reads back: entries stored or raw
/// DEFLATE, UTF-8 names, CRC-32 (`CRC32`), no ZIP64. It refuses, before writing the entry, anything
/// the reader would refuse: an unsafe or duplicate name, more than `ZipArchive.maxEntries` entries,
/// one entry over `ZipArchive.maxEntrySize`, more than `ZipArchive.maxTotalSize` in all, or an
/// archive past 4 GB. Streams to a file (one entry in memory at a time) or builds in memory.
/// Used by Share Project… (`ProjectShare`) and, in Debug, by `EPUBFixture`. Tested in `ZipWriterTests`.
final class ZipWriter {
    enum Failure: Error, Equatable {
        /// The name is not a plain relative path (`ZipArchive.safePath`), or names a folder.
        case unsafePath(String)
        case duplicate(String)
        case tooManyEntries
        case entryTooLarge(String)
        /// Over the reader's total cap, or past what a ZIP without ZIP64 can address.
        case tooLarge
        case finished
    }

    /// What the writer refuses past: the reader's caps (`ZipArchive`) unless a test asks for less.
    struct Limits: Equatable, Sendable {
        var entries = ZipArchive.maxEntries
        var entrySize = ZipArchive.maxEntrySize
        var total = ZipArchive.maxTotalSize
    }

    let limits: Limits
    private var handle: FileHandle?
    private var buffer = Data()
    private var directory = Data()
    private var offset = 0
    private var count = 0
    private var total = 0
    private var names = Set<String>()
    private var done = false
    private let time: UInt16
    private let day: UInt16
    /// Debug fixtures forge hostile archives (`../evil.txt`) to test the reader; never in Release.
    private let checksNames: Bool

    /// Streams to a new file at `url` (an existing file there is an error, never replaced).
    init(url: URL, date: Date = Date(), limits: Limits = Limits()) throws {
        self.limits = limits
        guard !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil),
              let handle = try? FileHandle(forWritingTo: url) else { throw CocoaError(.fileWriteUnknown) }
        self.handle = handle
        (time, day) = Self.dosDate(date)
        checksNames = true
    }

    /// Builds the archive in memory (`data` once `finish()` returns).
    init(date: Date = Date(), limits: Limits = Limits()) {
        self.limits = limits
        (time, day) = Self.dosDate(date)
        checksNames = true
    }

    #if DEBUG
    /// In memory, writing names exactly as given (tests of the reader's own refusals).
    init(uncheckedNamesAt date: Date) {
        limits = Limits()
        (time, day) = Self.dosDate(date)
        checksNames = false
    }
    #endif

    deinit { try? handle?.close() }

    /// The archive built in memory.
    var data: Data { buffer }

    /// Adds `path` with `data`, raw DEFLATE when `deflate` (stored if compressing fails).
    func add(_ path: String, data: Data, deflate: Bool = false) throws {
        guard !done else { throw Failure.finished }
        if checksNames {
            guard ZipArchive.safePath(path) == path, !path.hasSuffix("/") else { throw Failure.unsafePath(path) }
            guard !names.contains(path) else { throw Failure.duplicate(path) }
        }
        let name = Data(path.utf8)
        guard name.count <= 0xFFFF else { throw Failure.unsafePath(path) }
        guard count + 1 <= limits.entries else { throw Failure.tooManyEntries }
        guard data.count <= limits.entrySize else { throw Failure.entryTooLarge(path) }
        guard total + data.count <= limits.total else { throw Failure.tooLarge }
        let packed = deflate ? Self.deflate(data) : nil
        let body = packed ?? data
        let method: UInt16 = packed == nil ? 0 : 8
        // The local header, the name, the body, then later this entry's directory record: all
        // below 4 GB, or the archive would need ZIP64.
        let end = offset + 30 + name.count + body.count
        guard end + directory.count + 46 + name.count + 22 < 0xFFFF_FFFF else { throw Failure.tooLarge }
        let crc = CRC32.checksum(data)
        names.insert(path)
        var header = Data()
        header.append(Self.le32(0x0403_4b50)); header.append(Self.le16(20)); header.append(Self.le16(0x0800))
        header.append(Self.le16(method)); header.append(Self.le16(time)); header.append(Self.le16(day))
        header.append(Self.le32(crc)); header.append(Self.le32(UInt32(body.count))); header.append(Self.le32(UInt32(data.count)))
        header.append(Self.le16(UInt16(name.count))); header.append(Self.le16(0)); header.append(name)
        try write(header)
        try write(body)
        directory.append(Self.le32(0x0201_4b50)); directory.append(Self.le16(20)); directory.append(Self.le16(20))
        directory.append(Self.le16(0x0800)); directory.append(Self.le16(method)); directory.append(Self.le16(time))
        directory.append(Self.le16(day)); directory.append(Self.le32(crc)); directory.append(Self.le32(UInt32(body.count)))
        directory.append(Self.le32(UInt32(data.count))); directory.append(Self.le16(UInt16(name.count)))
        directory.append(Self.le16(0)); directory.append(Self.le16(0)); directory.append(Self.le16(0)); directory.append(Self.le16(0))
        directory.append(Self.le32(0)); directory.append(Self.le32(UInt32(offset))); directory.append(name)
        offset = end
        count += 1
        total += data.count
    }

    /// Writes the central directory and the end record (and closes the file).
    func finish() throws {
        guard !done else { throw Failure.finished }
        done = true
        let start = offset
        var end = directory
        end.append(Self.le32(0x0605_4b50)); end.append(Self.le16(0)); end.append(Self.le16(0))
        end.append(Self.le16(UInt16(count))); end.append(Self.le16(UInt16(count)))
        end.append(Self.le32(UInt32(directory.count))); end.append(Self.le32(UInt32(start))); end.append(Self.le16(0))
        try write(end)
        try handle?.close()
        handle = nil
    }

    /// `files` as one archive in memory, in order.
    static func archive(_ files: [(path: String, data: Data, deflate: Bool)], date: Date = Date()) throws -> Data {
        let writer = ZipWriter(date: date)
        for file in files { try writer.add(file.path, data: file.data, deflate: file.deflate) }
        try writer.finish()
        return writer.data
    }

    private func write(_ bytes: Data) throws {
        if let handle { try handle.write(contentsOf: bytes) } else { buffer.append(bytes) }
    }

    /// Raw DEFLATE (Compression's ZLIB is RFC 1951 without a header), nil when it fails or is empty.
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + 1024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(to, capacity, from, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }

    /// MS-DOS time and date fields (local time, two-second steps, from 1980).
    static func dosDate(_ date: Date) -> (time: UInt16, day: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max((parts.year ?? 1980) - 1980, 0), 127)
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16(year << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }

    private static func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private static func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)])
    }
}
