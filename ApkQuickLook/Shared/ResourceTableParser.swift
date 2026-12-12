import Foundation

/// Tolerant parser for Android resources.arsc binary format.
/// Handles obfuscated APKs where aapt2 fails to resolve file paths
/// (e.g., type names renamed, paths mangled but still valid zip entries).
enum ResourceTableParser {
    struct ResolvedEntry {
        let density: Int
        let sdkVersion: Int
        let path: String
    }

    /// Resolves file paths for a given resource ID from resources.arsc,
    /// following TYPE_REFERENCE chains up to `maxDepth` times.
    static func resolve(resourceID: UInt32, in apk: URL, maxDepth: Int = 4) -> [ResolvedEntry] {
        guard let arscData = ZipReader.readEntry(name: "resources.arsc", at: apk),
              arscData.count > 12 else { return [] }
        let globalPool = findGlobalStringPool(arscData)
        guard !globalPool.isEmpty else { return [] }

        var currentID = resourceID
        for _ in 0..<maxDepth {
            let typeId = Int((currentID >> 16) & 0xFF)
            let entryId = Int(currentID & 0xFFFF)
            guard typeId > 0 else { return [] }

            let raw = resolveRawEntries(data: arscData, typeId: typeId, entryId: entryId,
                                        globalPool: globalPool)
            let strings = raw.compactMap { $0.path }
            if !strings.isEmpty {
                return strings
            }
            // Follow first reference
            if let nextID = raw.first(where: { $0.referenceID != nil })?.referenceID {
                currentID = nextID
                continue
            }
            return []
        }
        return []
    }

    // MARK: - Chunk walking

    private struct RawEntry {
        let density: Int
        let sdkVersion: Int
        let path: ResolvedEntry?
        let referenceID: UInt32?
    }

    private static func resolveRawEntries(data: Data, typeId: Int, entryId: Int,
                                          globalPool: [String]) -> [RawEntry] {
        var results: [RawEntry] = []
        var pos = 12
        while pos + 8 <= data.count {
            let chunkType = read16(data, pos)
            let chunkSize = Int(read32(data, pos + 4))
            guard chunkSize >= 8, pos + chunkSize <= data.count else { break }
            if chunkType == 0x0200 {
                let headerSize = Int(read16(data, pos + 2))
                let pkgEnd = pos + chunkSize
                var sub = pos + headerSize
                while sub + 8 <= pkgEnd {
                    let st = read16(data, sub)
                    let ss = Int(read32(data, sub + 4))
                    guard ss >= 8, sub + ss <= pkgEnd else { break }
                    // ResTable_type header is 20 bytes before the config.
                    if st == 0x0201, ss >= 20 {
                        let tid = Int(read8(data, sub + 8))
                        if tid == typeId, let entry = readRawEntry(data: data, typeChunkPos: sub,
                                                                   chunkEnd: sub + ss,
                                                                   entryId: entryId, globalPool: globalPool) {
                            results.append(entry)
                        }
                    }
                    sub += ss
                }
            }
            pos += chunkSize
        }
        return results
    }

    private static func readRawEntry(data: Data, typeChunkPos pos: Int, chunkEnd: Int,
                                     entryId: Int, globalPool: [String]) -> RawEntry? {
        let headerSize = Int(read16(data, pos + 2))
        let entryCount = Int(read32(data, pos + 12))
        let entriesStart = Int(read32(data, pos + 16))
        guard entryId < entryCount, headerSize >= 24, pos + headerSize <= chunkEnd else { return nil }

        let cfgPos = pos + 20
        let cfgSize = min(Int(read32(data, cfgPos)), headerSize - 20)
        let density = cfgSize >= 16 ? Int(read16(data, cfgPos + 14)) : 0
        let sdk = cfgSize >= 26 ? Int(read16(data, cfgPos + 24)) : 0

        let offsetPos = pos + headerSize + entryId * 4
        guard offsetPos + 4 <= chunkEnd else { return nil }
        let entryOffset = read32(data, offsetPos)
        if entryOffset == 0xFFFFFFFF { return nil }

        let entryPos = pos + entriesStart + Int(entryOffset)
        guard entryPos + 16 <= chunkEnd else { return nil }
        let flags = read16(data, entryPos + 2)
        if flags & 0x0001 != 0 { return nil }

        let valType = Int(read8(data, entryPos + 11))
        let valData = read32(data, entryPos + 12)

        switch valType {
        case 0x03: // TYPE_STRING
            let idx = Int(valData)
            guard idx >= 0, idx < globalPool.count else { return nil }
            let path = globalPool[idx]
            guard !path.isEmpty else { return nil }
            return RawEntry(density: density, sdkVersion: sdk,
                            path: ResolvedEntry(density: density, sdkVersion: sdk, path: path),
                            referenceID: nil)
        case 0x01: // TYPE_REFERENCE
            guard valData != 0 else { return nil }
            return RawEntry(density: density, sdkVersion: sdk, path: nil, referenceID: valData)
        default:
            return nil
        }
    }

    private static func findGlobalStringPool(_ data: Data) -> [String] {
        var pos = 12 // skip ResTable_header
        while pos + 8 <= data.count {
            let chunkType = read16(data, pos)
            let chunkSize = Int(read32(data, pos + 4))
            guard chunkSize >= 8, pos + chunkSize <= data.count else { break }
            if chunkType == 0x0001 {
                // First top-level string pool is the global one (per AOSP spec).
                return parseStringPool(data, at: pos)
            }
            if chunkType == 0x0200 { break } // hit package without finding a pool
            pos += chunkSize
        }
        return []
    }

    // MARK: - String pool parsing

    private static func parseStringPool(_ data: Data, at pos: Int) -> [String] {
        // ResStringPool_header is 28 bytes; reject truncated pools.
        guard pos + 28 <= data.count else { return [] }
        let chunkSize = Int(read32(data, pos + 4))
        let count = Int(read32(data, pos + 8))
        let flags = Int(read32(data, pos + 16))
        let stringsStart = Int(read32(data, pos + 20))
        let headerSize = Int(read16(data, pos + 2))
        let isUTF8 = (flags & 0x100) != 0
        guard headerSize >= 28, chunkSize >= headerSize,
              pos + chunkSize <= data.count else { return [] }

        let maxCount = (chunkSize - stringsStart) / 2
        let safeCount = min(count, max(0, maxCount))
        guard safeCount > 0 else { return [] }

        let offsetsEnd = pos + headerSize + safeCount * 4
        guard offsetsEnd <= data.count else { return [] }

        var strings: [String] = []
        strings.reserveCapacity(safeCount)
        let stringsBase = pos + stringsStart

        for i in 0..<safeCount {
            let off = Int(read32(data, pos + headerSize + i * 4))
            let sPos = stringsBase + off
            guard sPos < pos + chunkSize else { strings.append(""); continue }
            if isUTF8 {
                strings.append(readUTF8String(data, at: sPos, limit: pos + chunkSize))
            } else {
                strings.append(readUTF16String(data, at: sPos, limit: pos + chunkSize))
            }
        }
        return strings
    }

    private static func readUTF8String(_ data: Data, at start: Int, limit: Int) -> String {
        var p = start
        guard p < limit else { return "" }
        var b = Int(read8(data, p)); p += 1
        if b & 0x80 != 0 { guard p < limit else { return "" }; p += 1 }
        guard p < limit else { return "" }
        b = Int(read8(data, p)); p += 1
        var utf8Len = b
        if b & 0x80 != 0 {
            guard p < limit else { return "" }
            utf8Len = ((b & 0x7f) << 8) | Int(read8(data, p)); p += 1
        }
        let end = min(p + utf8Len, limit)
        guard end > p else { return "" }
        return String(data: data[p..<end], encoding: .utf8) ?? ""
    }

    private static func readUTF16String(_ data: Data, at start: Int, limit: Int) -> String {
        var p = start
        guard p + 2 <= limit else { return "" }
        var length = Int(read16(data, p)); p += 2
        if length & 0x8000 != 0 {
            guard p + 2 <= limit else { return "" }
            let hi = Int(read16(data, p)); p += 2
            length = ((length & 0x7fff) << 16) | hi
        }
        let byteLen = length * 2
        let end = min(p + byteLen, limit)
        guard end > p else { return "" }
        return String(data: data[p..<end], encoding: .utf16LittleEndian) ?? ""
    }

    // MARK: - Binary helpers

    // Bounds-checked little-endian readers: out-of-range reads return 0 so a
    // truncated/corrupt chunk fails validation instead of trapping.
    private static func read8(_ d: Data, _ off: Int) -> UInt8 {
        guard off >= 0, off < d.count else { return 0 }
        return d[d.startIndex + off]
    }

    private static func read16(_ d: Data, _ off: Int) -> UInt16 {
        guard off >= 0, off + 2 <= d.count else { return 0 }
        let b = d.startIndex + off
        return UInt16(d[b]) | (UInt16(d[b + 1]) << 8)
    }

    private static func read32(_ d: Data, _ off: Int) -> UInt32 {
        guard off >= 0, off + 4 <= d.count else { return 0 }
        let b = d.startIndex + off
        return UInt32(d[b])
             | (UInt32(d[b + 1]) << 8)
             | (UInt32(d[b + 2]) << 16)
             | (UInt32(d[b + 3]) << 24)
    }
}

