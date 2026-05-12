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

    /// Resolves file paths for a given resource ID from resources.arsc.
    static func resolve(resourceID: UInt32, in apk: URL) -> [ResolvedEntry] {
        guard let arscData = ZipReader.readEntry(name: "resources.arsc", at: apk),
              arscData.count > 12 else { return [] }

        let typeId = Int((resourceID >> 16) & 0xFF)
        let entryId = Int(resourceID & 0xFFFF)
        guard typeId > 0 else { return [] }

        // Find the global string pool (first 0x0001 chunk with substantial size)
        let globalPool = findGlobalStringPool(arscData)
        guard !globalPool.isEmpty else { return [] }

        // Find the package chunk and walk type entries
        return resolveEntries(data: arscData, typeId: typeId, entryId: entryId,
                              globalPool: globalPool)
    }

    // MARK: - Chunk walking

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

    private static func resolveEntries(data: Data, typeId: Int, entryId: Int,
                                       globalPool: [String]) -> [ResolvedEntry] {
        var results: [ResolvedEntry] = []
        // Find package chunk (type 0x0200)
        var pos = 12
        while pos + 8 <= data.count {
            let chunkType = read16(data, pos)
            let chunkSize = Int(read32(data, pos + 4))
            guard chunkSize >= 8, pos + chunkSize <= data.count else { break }
            if chunkType == 0x0200 { // RES_TABLE_PACKAGE_TYPE
                let headerSize = Int(read16(data, pos + 2))
                let pkgEnd = pos + chunkSize
                var sub = pos + headerSize
                while sub + 8 <= pkgEnd {
                    let st = read16(data, sub)
                    let ss = Int(read32(data, sub + 4))
                    guard ss >= 8, sub + ss <= pkgEnd else { break }
                    if st == 0x0201 { // RES_TABLE_TYPE_TYPE
                        let tid = Int(data[data.startIndex + sub + 8])
                        if tid == typeId {
                            if let entry = readEntry(data: data, typeChunkPos: sub,
                                                    entryId: entryId, globalPool: globalPool) {
                                results.append(entry)
                            }
                        }
                    }
                    sub += ss
                }
            }
            pos += chunkSize
        }
        return results
    }

    private static func readEntry(data: Data, typeChunkPos pos: Int,
                                  entryId: Int, globalPool: [String]) -> ResolvedEntry? {
        let headerSize = Int(read16(data, pos + 2))
        let entryCount = Int(read32(data, pos + 12))
        let entriesStart = Int(read32(data, pos + 16))
        guard entryId < entryCount else { return nil }

        // Read config: density at offset 14, sdkVersion at offset 24
        let cfgPos = pos + 20
        let cfgSize = Int(read32(data, cfgPos))
        let density = cfgSize >= 16 ? Int(read16(data, cfgPos + 14)) : 0
        let sdk = cfgSize >= 26 ? Int(read16(data, cfgPos + 24)) : 0

        // Entry offset array starts after header
        let offsetPos = pos + headerSize + entryId * 4
        guard offsetPos + 4 <= data.count else { return nil }
        let entryOffset = read32(data, offsetPos)
        if entryOffset == 0xFFFFFFFF { return nil }

        let entryPos = pos + entriesStart + Int(entryOffset)
        guard entryPos + 16 <= data.count else { return nil }
        let flags = read16(data, entryPos + 2)
        if flags & 0x0001 != 0 { return nil } // FLAG_COMPLEX

        // Res_value: type at +11, data at +12
        let valType = Int(data[data.startIndex + entryPos + 11])
        let valData = Int(read32(data, entryPos + 12))

        guard valType == 0x03 else { return nil } // TYPE_STRING
        guard valData >= 0, valData < globalPool.count else { return nil }
        let path = globalPool[valData]
        guard !path.isEmpty else { return nil }

        return ResolvedEntry(density: density, sdkVersion: sdk, path: path)
    }

    // MARK: - String pool parsing

    private static func parseStringPool(_ data: Data, at pos: Int) -> [String] {
        let chunkSize = Int(read32(data, pos + 4))
        let count = Int(read32(data, pos + 8))
        let flags = Int(read32(data, pos + 16))
        let stringsStart = Int(read32(data, pos + 20))
        let headerSize = Int(read16(data, pos + 2))
        let isUTF8 = (flags & 0x100) != 0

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
        var b = Int(data[data.startIndex + p]); p += 1
        if b & 0x80 != 0 { guard p < limit else { return "" }; p += 1 }
        guard p < limit else { return "" }
        b = Int(data[data.startIndex + p]); p += 1
        var utf8Len = b
        if b & 0x80 != 0 {
            guard p < limit else { return "" }
            utf8Len = ((b & 0x7f) << 8) | Int(data[data.startIndex + p]); p += 1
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

    private static func read16(_ d: Data, _ off: Int) -> UInt16 {
        let b = d.startIndex + off
        return UInt16(d[b]) | (UInt16(d[b + 1]) << 8)
    }

    private static func read32(_ d: Data, _ off: Int) -> UInt32 {
        let b = d.startIndex + off
        return UInt32(d[b]) | (UInt32(d[b+1]) << 8) | (UInt32(d[b+2]) << 16) | (UInt32(d[b+3]) << 24)
    }
}

