import Compression
import Foundation

/// A read-only ZIP archive (an EPUB's container), read with Apple's Compression framework (raw
/// DEFLATE) instead of a third-party package. Entries are listed from the central directory; an
/// archive with an unsafe name (absolute, `..`, a drive letter) is refused whole, encrypted
/// entries and ZIP64 are not read, every entry is CRC-checked and sizes are capped against zip
/// bombs. Pure and synchronous: read off the main actor. Tested in `EPUBTests`.
struct ZipArchive: Sendable {
    struct Entry: Equatable, Sendable {
        /// Normalized: `/`-separated, no leading `/`, no `.` components.
        var path: String
        var method: UInt16
        var flags: UInt16
        var crc32: UInt32
        var compressedSize: Int
        var size: Int
        var localHeaderOffset: Int

        var isDirectory: Bool { path.hasSuffix("/") }
        var isEncrypted: Bool { flags & 1 != 0 }
    }

    enum Failure: Error, Equatable {
        /// Not a ZIP (no end of central directory), or its directory points outside the file.
        case notAZip
        /// An entry's data doesn't read back (bad header, failed inflate, wrong CRC).
        case corrupt(String)
        /// An entry's name would leave the folder it is unpacked into.
        case unsafePath(String)
        case encrypted(String)
        case unsupported(String)
        case tooLarge
        case missing(String)
    }

    /// Caps: an EPUB is text and pictures; anything beyond these is refused, not read.
    static let maxEntries = 20_000
    static let maxEntrySize = 256 * 1024 * 1024
    static let maxTotalSize = 1024 * 1024 * 1024

    let data: Data
    let entries: [Entry]
    private let index: [String: Int]

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        // Offsets below are from 0: a slice is copied so its indexes start there.
        let data = data.startIndex == 0 ? data : Data(data)
        self.data = data
        entries = try Self.readDirectory(data)
        var index: [String: Int] = [:]
        for (position, entry) in entries.enumerated() where index[entry.path] == nil { index[entry.path] = position }
        self.index = index
    }

    func entry(_ path: String) -> Entry? { index[path].map { entries[$0] } }

    func contains(_ path: String) -> Bool { index[path] != nil }

    /// The entry's bytes, inflated and CRC-checked.
    func read(_ path: String) throws -> Data {
        guard let entry = entry(path) else { throw Failure.missing(path) }
        return try read(entry)
    }

    func read(_ entry: Entry) throws -> Data {
        guard !entry.isEncrypted else { throw Failure.encrypted(entry.path) }
        guard entry.size <= Self.maxEntrySize, entry.compressedSize <= Self.maxEntrySize else { throw Failure.tooLarge }
        let local = entry.localHeaderOffset
        guard local >= 0, local + 30 <= data.count, Self.uint32(data, local) == 0x0403_4b50 else {
            throw Failure.corrupt(entry.path)
        }
        let start = local + 30 + Int(Self.uint16(data, local + 26)) + Int(Self.uint16(data, local + 28))
        guard start <= data.count, entry.compressedSize <= data.count - start else { throw Failure.corrupt(entry.path) }
        let compressed = data.subdata(in: start..<(start + entry.compressedSize))
        let bytes: Data
        switch entry.method {
        case 0: bytes = compressed
        case 8: bytes = try Self.inflate(compressed, size: entry.size, path: entry.path)
        default: throw Failure.unsupported("compression method \(entry.method)")
        }
        guard bytes.count == entry.size, CRC32.checksum(bytes) == entry.crc32 else { throw Failure.corrupt(entry.path) }
        return bytes
    }

    /// Writes every file under `folder` (created), refusing anything that would land outside it.
    func extract(to folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = folder.standardizedFileURL.path
        var total = 0
        for entry in entries where !entry.isDirectory {
            total += entry.size
            guard total <= Self.maxTotalSize else { throw Failure.tooLarge }
            let target = folder.appendingPathComponent(entry.path).standardizedFileURL
            guard target.path.hasPrefix(root + "/") else { throw Failure.unsafePath(entry.path) }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try read(entry).write(to: target, options: .atomic)
        }
    }

    // MARK: Paths

    /// An entry name as a safe relative path: `\` becomes `/`, `.` components go; nil when it is
    /// absolute, has a drive letter, a NUL or a `..` component. Pure.
    static func safePath(_ name: String) -> String? {
        guard !name.isEmpty, !name.contains("\0") else { return nil }
        let slashed = name.replacingOccurrences(of: "\\", with: "/")
        guard !slashed.hasPrefix("/") else { return nil }
        if slashed.count >= 2, slashed[slashed.index(after: slashed.startIndex)] == ":" { return nil }
        var parts: [Substring] = []
        for part in slashed.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return nil }
            parts.append(part)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "/") + (slashed.hasSuffix("/") ? "/" : "")
    }

    // MARK: Directory

    private static func readDirectory(_ data: Data) throws -> [Entry] {
        guard data.count >= 22 else { throw Failure.notAZip }
        // The end-of-central-directory record: the last signature within its 64 KB comment.
        var end = -1
        var position = data.count - 22
        let floor = max(0, data.count - 22 - 0xFFFF)
        while position >= floor {
            if uint32(data, position) == 0x0605_4b50 { end = position; break }
            position -= 1
        }
        guard end >= 0 else { throw Failure.notAZip }
        let count = Int(uint16(data, end + 10))
        let size = Int(uint32(data, end + 12))
        let offset = Int(uint32(data, end + 16))
        guard count != 0xFFFF, size != 0xFFFF_FFFF, offset != 0xFFFF_FFFF else { throw Failure.unsupported("ZIP64") }
        guard count <= maxEntries else { throw Failure.tooLarge }
        guard offset <= data.count, size <= data.count - offset else { throw Failure.notAZip }
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var cursor = offset
        for _ in 0..<count {
            guard cursor + 46 <= data.count, uint32(data, cursor) == 0x0201_4b50 else { throw Failure.corrupt("central directory") }
            let flags = uint16(data, cursor + 8)
            let nameLength = Int(uint16(data, cursor + 28))
            let extraLength = Int(uint16(data, cursor + 30))
            let commentLength = Int(uint16(data, cursor + 32))
            let nameStart = cursor + 46
            guard nameStart + nameLength <= data.count else { throw Failure.corrupt("central directory") }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            guard let path = safePath(name) else { throw Failure.unsafePath(name) }
            let compressed = Int(uint32(data, cursor + 20)), uncompressed = Int(uint32(data, cursor + 24))
            let local = Int(uint32(data, cursor + 42))
            guard compressed != 0xFFFF_FFFF, uncompressed != 0xFFFF_FFFF, local != 0xFFFF_FFFF else {
                throw Failure.unsupported("ZIP64")
            }
            entries.append(Entry(path: path, method: uint16(data, cursor + 10), flags: flags, crc32: uint32(data, cursor + 16),
                                 compressedSize: compressed, size: uncompressed, localHeaderOffset: local))
            cursor = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    private static func inflate(_ compressed: Data, size: Int, path: String) throws -> Data {
        guard size > 0 else { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            compressed.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, size, from, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.corrupt(path) }
        return output
    }

    static func uint16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt16(data[base]) | UInt16(data[base + 1]) << 8
    }

    static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt32(data[base]) | UInt32(data[base + 1]) << 8 | UInt32(data[base + 2]) << 16 | UInt32(data[base + 3]) << 24
    }
}

/// CRC-32 (ISO 3309, the ZIP checksum). Pure.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
