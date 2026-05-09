import Foundation
import Compression

/// Minimal zip reader: parses the central directory, locates local file headers,
/// and returns either raw stored data or deflated + decompressed entry data.
/// Scoped to what the icon extractor needs — no zip64, no encryption.
enum ZipReader {
    struct Entry {
        let name: String
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let method: UInt16
        let localHeaderOffset: UInt32
    }

    static func pngEntries(at url: URL) -> [Entry]? {
        guard let all = centralDirectory(at: url) else { return nil }
        return all.filter { $0.name.lowercased().hasSuffix(".png") }
    }

    static func readFirst(bytes n: Int, from entry: Entry, at url: URL) -> Data? {
        readEntry(entry, at: url, limit: n)
    }

    static func readEntry(name: String, at url: URL) -> Data? {
        guard let entries = centralDirectory(at: url),
              let entry = entries.first(where: { $0.name == name }) else { return nil }
        return readEntry(entry, at: url, limit: nil)
    }

    private static func readEntry(_ entry: Entry, at url: URL, limit: Int?) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        try? fh.seek(toOffset: UInt64(entry.localHeaderOffset))
        guard let header = try? fh.read(upToCount: 30), header.count == 30 else { return nil }
        guard read32(header, 0) == 0x04034b50 else { return nil }
        let nameLen = Int(read16(header, 26))
        let extraLen = Int(read16(header, 28))
        try? fh.seek(toOffset: UInt64(entry.localHeaderOffset) + 30 + UInt64(nameLen) + UInt64(extraLen))

        let toRead = Int(entry.compressedSize)
        guard let compressed = try? fh.read(upToCount: toRead),
              compressed.count == toRead else { return nil }

        switch entry.method {
        case 0:
            return limit.map { Data(compressed.prefix($0)) } ?? compressed
        case 8:
            return inflate(compressed,
                           uncompressedSize: Int(entry.uncompressedSize),
                           limit: limit)
        default:
            return nil
        }
    }

    private static func centralDirectory(at url: URL) -> [Entry]? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize > 22,
              let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        let tailLen = min(Int64(65 * 1024) + 22, fileSize)
        let tailStart = UInt64(fileSize - tailLen)
        try? fh.seek(toOffset: tailStart)
        guard let tail = try? fh.read(upToCount: Int(tailLen)),
              !tail.isEmpty else { return nil }

        var eocdOffset = -1
        if tail.count >= 22 {
            var i = tail.count - 22
            while i >= 0 {
                if read32(tail, i) == 0x06054b50 {
                    eocdOffset = i
                    break
                }
                i -= 1
            }
        }
        guard eocdOffset >= 0 else { return nil }

        let cdrCount = Int(read16(tail, eocdOffset + 10))
        let cdrSize = Int(read32(tail, eocdOffset + 12))
        let cdrOffset = UInt64(read32(tail, eocdOffset + 16))

        try? fh.seek(toOffset: cdrOffset)
        guard let cdr = try? fh.read(upToCount: cdrSize),
              cdr.count == cdrSize else { return nil }

        var entries: [Entry] = []
        entries.reserveCapacity(cdrCount)
        var p = 0
        while p + 46 <= cdr.count, read32(cdr, p) == 0x02014b50 {
            let method = read16(cdr, p + 10)
            let compressed = read32(cdr, p + 20)
            let uncompressed = read32(cdr, p + 24)
            let nameLen = Int(read16(cdr, p + 28))
            let extraLen = Int(read16(cdr, p + 30))
            let commentLen = Int(read16(cdr, p + 32))
            let localOff = read32(cdr, p + 42)
            let nameStart = p + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cdr.count else { break }
            let name = String(data: cdr.subdata(in: nameStart..<nameEnd), encoding: .utf8) ?? ""
            entries.append(Entry(name: name,
                                 compressedSize: compressed,
                                 uncompressedSize: uncompressed,
                                 method: method,
                                 localHeaderOffset: localOff))
            p = nameEnd + extraLen + commentLen
        }
        return entries
    }

    private static func inflate(_ data: Data, uncompressedSize: Int, limit: Int?) -> Data? {
        let target = limit.map { min($0, uncompressedSize) } ?? uncompressedSize
        guard target > 0 else { return Data() }
        var out = Data(count: target)
        let wrote = out.withUnsafeMutableBytes { (outBuf: UnsafeMutableRawBufferPointer) -> Int in
            guard let outBase = outBuf.baseAddress else { return 0 }
            return data.withUnsafeBytes { (inBuf: UnsafeRawBufferPointer) -> Int in
                guard let inBase = inBuf.baseAddress else { return 0 }
                return compression_decode_buffer(
                    outBase.assumingMemoryBound(to: UInt8.self), target,
                    inBase.assumingMemoryBound(to: UInt8.self), data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard wrote > 0 else { return nil }
        out.removeSubrange(wrote..<out.count)
        return out
    }

    private static func read16(_ d: Data, _ off: Int) -> UInt16 {
        UInt16(d[d.startIndex + off]) | (UInt16(d[d.startIndex + off + 1]) << 8)
    }

    private static func read32(_ d: Data, _ off: Int) -> UInt32 {
        let b = d.startIndex + off
        return UInt32(d[b])
             | (UInt32(d[b + 1]) << 8)
             | (UInt32(d[b + 2]) << 16)
             | (UInt32(d[b + 3]) << 24)
    }
}
