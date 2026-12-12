import Foundation

/// Tolerant parser for Android binary XML manifests.
///
/// Some APKs ship a malformed UTF-8 string pool where the UTF-16 length prefix
/// is zero for every string. `aapt2` rejects those manifests with
/// `Bad string block ... decoded length is not correct N vs 0`, while JADX is
/// lenient and still recovers the XML. This parser follows the lenient path:
/// it trusts the UTF-8 byte length and ignores the broken UTF-16 prefix.
enum BinaryManifestParser {
    struct Result {
        var packageName: String?
        var label: String?
        var iconResourceID: String?
        var iconResourceName: String?
        var versionName: String?
        var versionCode: String?
        var minSDK: Int?
        var targetSDK: Int?
        var permissions: [String] = []
    }

    static func parse(apk: URL) -> Result? {
        guard let data = ZipReader.readEntry(name: "AndroidManifest.xml", at: apk),
              data.count >= 8 else { return nil }
        return parseBinaryXML(data)
    }

    private static func parseBinaryXML(_ data: Data) -> Result? {
        // XML chunk header
        guard read16(data, 0) == 0x0003 else { return nil }

        // Walk chunks and grab the string pool first.
        var strings: [String] = []
        var pos = 8
        while pos + 8 <= data.count {
            let type = Int(read16(data, pos))
            let headerSize = Int(read16(data, pos + 2))
            let chunkSize = Int(read32(data, pos + 4))
            guard chunkSize > 0, pos + chunkSize <= data.count else { break }

            if type == 0x0001 { // RES_STRING_POOL_TYPE
                strings = parseStringPool(data, offset: pos)
                break
            }
            pos += chunkSize
            _ = headerSize
        }
        guard !strings.isEmpty else { return nil }

        // Second pass: walk element chunks and recover manifest/application attrs.
        var result = Result()
        pos = 8
        while pos + 8 <= data.count {
            let type = Int(read16(data, pos))
            let headerSize = Int(read16(data, pos + 2))
            let chunkSize = Int(read32(data, pos + 4))
            guard chunkSize > 0, pos + chunkSize <= data.count else { break }

            if type == 0x0102 { // RES_XML_START_ELEMENT_TYPE
                // ResXMLTree_node = 16 bytes total
                // attr ext starts at node+16
                let ext = pos + 16
                guard ext + 20 <= data.count else { break }
                let nameIdx = Int(read32(data, ext + 4))
                let attrStart = Int(read16(data, ext + 8))
                let attrSize = Int(read16(data, ext + 10))
                let attrCount = Int(read16(data, ext + 12))
                let elementName = string(at: nameIdx, from: strings) ?? ""

                let attrsBase = ext + attrStart
                if attrSize >= 20 {
                    for i in 0..<attrCount {
                        let a = attrsBase + i * attrSize
                        guard a + 20 <= pos + chunkSize else { break }
                        let attrNameIdx = Int(read32(data, a + 4))
                        let rawValueRaw = read32(data, a + 8)
                        let rawValueIdx = rawValueRaw == 0xffffffff ? -1 : Int(rawValueRaw)
                        let valueType = Int(read8(data, a + 15))
                        let valueData = read32(data, a + 16)

                        let attrName = string(at: attrNameIdx, from: strings) ?? ""
                        let rawValue = rawValueIdx >= 0 ? string(at: rawValueIdx, from: strings) : nil
                        let stringValue = typedString(rawValue: rawValue,
                                                     valueType: valueType,
                                                     valueData: valueData,
                                                     strings: strings)

                        if elementName == "manifest" {
                            if attrName == "package" {
                                result.packageName = stringValue ?? result.packageName
                            } else if attrName == "versionName" {
                                result.versionName = stringValue ?? result.versionName
                            } else if attrName == "versionCode" {
                                result.versionCode = stringValue ?? String(valueData)
                            }
                        }

                        if elementName == "uses-sdk" {
                            if attrName == "minSdkVersion" {
                                result.minSDK = typedInt(rawValue: rawValue,
                                                         valueType: valueType,
                                                         valueData: valueData) ?? result.minSDK
                            } else if attrName == "targetSdkVersion" {
                                result.targetSDK = typedInt(rawValue: rawValue,
                                                            valueType: valueType,
                                                            valueData: valueData) ?? result.targetSDK
                            }
                        }

                        if elementName == "uses-permission" && attrName == "name" {
                            if let p = stringValue, !p.isEmpty, !result.permissions.contains(p) {
                                result.permissions.append(p)
                            }
                        }

                        if elementName == "application" {
                            if attrName == "label" {
                                result.label = stringValue ?? result.label
                            } else if attrName == "icon" {
                                if let stringValue, stringValue.hasPrefix("@") {
                                    result.iconResourceName = String(stringValue.dropFirst())
                                }
                                if valueType == 0x01 { // TYPE_REFERENCE
                                    result.iconResourceID = String(format: "0x%08x", valueData)
                                }
                            }
                        }
                    }
                }
            }
            pos += chunkSize
            _ = headerSize
        }
        return result
    }

    private static func parseStringPool(_ data: Data, offset: Int) -> [String] {
        // ResStringPool_header is 28 bytes; require it to fit inside the chunk.
        guard offset + 28 <= data.count else { return [] }
        let headerSize = Int(read16(data, offset + 2))
        let chunkSize = Int(read32(data, offset + 4))
        guard headerSize >= 28, chunkSize >= headerSize,
              offset + chunkSize <= data.count else { return [] }

        let stringCount = Int(read32(data, offset + 8))
        let flags = Int(read32(data, offset + 16))
        let stringsStart = Int(read32(data, offset + 20))
        let isUTF8 = (flags & 0x100) != 0
        // The offset table must fit in the chunk before we trust the count.
        guard stringCount > 0,
              headerSize + stringCount * 4 <= chunkSize else { return [] }

        var offsets: [Int] = []
        offsets.reserveCapacity(stringCount)
        let table = offset + headerSize
        for i in 0..<stringCount {
            let p = table + i * 4
            guard p + 4 <= data.count else { return [] }
            offsets.append(Int(read32(data, p)))
        }

        let stringsBase = offset + stringsStart
        var out: [String] = []
        out.reserveCapacity(stringCount)
        for off in offsets {
            let p = stringsBase + off
            guard p < data.count else { out.append(""); continue }
            if isUTF8 {
                out.append(parseUTF8String(data, at: p))
            } else {
                out.append(parseUTF16String(data, at: p))
            }
        }
        return out
    }

    /// Lenient UTF-8 parser: ignore the UTF-16 length prefix because some APKs
    /// zero it out even though the UTF-8 payload is valid.
    private static func parseUTF8String(_ data: Data, at start: Int) -> String {
        var p = start
        let (_, p1) = readVarLen8(data, at: p)  // broken UTF-16 len, ignored
        p = p1
        let (utf8Len, p2) = readVarLen8(data, at: p)
        p = p2
        guard p + utf8Len <= data.count else { return "" }
        let bytes = data[p..<(p + utf8Len)]
        return String(data: bytes, encoding: .utf8) ?? ""
    }

    private static func parseUTF16String(_ data: Data, at start: Int) -> String {
        var p = start
        let (utf16Len, p1) = readVarLen16(data, at: p)
        p = p1
        let byteLen = utf16Len * 2
        guard p + byteLen <= data.count else { return "" }
        let bytes = data[p..<(p + byteLen)]
        return String(data: bytes, encoding: .utf16LittleEndian) ?? ""
    }

    private static func readVarLen8(_ data: Data, at p: Int) -> (Int, Int) {
        guard p < data.count else { return (0, p) }
        let b0 = Int(read8(data, p))
        if (b0 & 0x80) != 0 {
            guard p + 1 < data.count else { return (b0 & 0x7f, p + 1) }
            let b1 = Int(read8(data, p + 1))
            return (((b0 & 0x7f) << 8) | b1, p + 2)
        }
        return (b0, p + 1)
    }

    private static func readVarLen16(_ data: Data, at p: Int) -> (Int, Int) {
        guard p + 2 <= data.count else { return (0, p) }
        let lo = Int(read16(data, p))
        if (lo & 0x8000) != 0 {
            guard p + 4 <= data.count else { return (lo & 0x7fff, p + 2) }
            let hi = Int(read16(data, p + 2))
            return (((lo & 0x7fff) << 16) | hi, p + 4)
        }
        return (lo, p + 2)
    }

    private static func string(at idx: Int, from strings: [String]) -> String? {
        guard idx >= 0, idx < strings.count else { return nil }
        return strings[idx]
    }

    private static func typedString(rawValue: String?,
                                    valueType: Int,
                                    valueData: UInt32,
                                    strings: [String]) -> String? {
        if let rawValue, !rawValue.isEmpty {
            return rawValue
        }
        if valueType == 0x03 { // TYPE_STRING
            return string(at: Int(valueData), from: strings)
        }
        if valueType == 0x10 || valueType == 0x11 { // TYPE_INT_DEC / HEX
            return String(valueData)
        }
        return nil
    }

    private static func typedInt(rawValue: String?,
                                 valueType: Int,
                                 valueData: UInt32) -> Int? {
        if let rawValue, let n = Int(rawValue) {
            return n
        }
        if valueType == 0x10 || valueType == 0x11 || valueType == 0x01 {
            return Int(valueData)
        }
        return nil
    }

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
