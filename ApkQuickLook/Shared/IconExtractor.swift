import Foundation

final class IconExtractor {
    /// Returns the bytes of the best icon entry inside `apk`.
    /// Order: aapt2-resolved entry → badging-derived candidates.
    static func extractIcon(apk: URL, preferred: String, aaptBadging: [String]) -> Data? {
        // Fast path: read manifest + resources.arsc directly from zip,
        // skip aapt2 entirely. Handles the common case of a bitmap icon.
        if let data = fastPathFromZip(apk: apk) {
            Log.write("icon fast path: zip direct read succeeded")
            return data
        }

        if let resolved = IconResolver.resolveIconEntry(apk: apk) {
            Log.write("icon resolver picked=\(resolved)")
            if let data = readBitmap(apk: apk, entryName: resolved) {
                return data
            }
            Log.write("icon resolver entry could not be read; falling back")
        }

        // Adaptive icon compositing (vector/color layers)
        if let layers = IconResolver.resolveAdaptiveIconLayers(apk: apk) {
            Log.write("icon resolver: attempting adaptive icon compositing")
            if let png = AdaptiveIconCompositor.composite(layers: layers) {
                return png
            }
            Log.write("icon resolver: adaptive compositing failed")
        }

        // Standalone vector drawable (non-adaptive fallback)
        if let png = IconResolver.resolveStandaloneVector(apk: apk) {
            Log.write("icon resolver: standalone vector rendered")
            return png
        }

        for entry in iconCandidates(preferred: preferred, aaptBadging: aaptBadging) {
            if let data = readBitmap(apk: apk, entryName: entry) {
                Log.write("icon badging hit=\(entry)")
                return data
            }
        }

        // Last resort: tolerant resources.arsc parser for obfuscated APKs
        if let data = resolveViaResourceTable(apk: apk) {
            Log.write("icon resolver: resources.arsc fallback succeeded")
            return data
        }

        return nil
    }

    // MARK: - Fast path (no aapt2)

    private static func fastPathFromZip(apk: URL) -> Data? {
        guard let manifest = BinaryManifestParser.parse(apk: apk),
              let resID = manifest.iconResourceID else {
            return nil
        }
        let hex = resID.hasPrefix("0x") ? String(resID.dropFirst(2)) : resID
        guard let resInt = UInt32(hex, radix: 16) else { return nil }

        let entries = ResourceTableParser.resolve(resourceID: resInt, in: apk)
        guard !entries.isEmpty else { return nil }

        // Prefer non-XML (bitmap) variants, highest density first.
        let bitmapEntries = entries
            .filter { !$0.path.lowercased().hasSuffix(".xml") }
            .sorted { $0.density > $1.density }

        for entry in bitmapEntries {
            if let data = readBitmap(apk: apk, entryName: entry.path) {
                Log.write("icon fast path: \(entry.path) density=\(entry.density)")
                return data
            }
        }
        return nil
    }

    // MARK: - resources.arsc fallback

    private static func resolveViaResourceTable(apk: URL) -> Data? {
        guard let lines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: "AndroidManifest.xml") else {
            return nil
        }
        // Find icon resource ID from xmltree
        var iconID: UInt32?
        var inApplication = false
        for raw in lines {
            if raw.contains("E: application") { inApplication = true; continue }
            if inApplication, AaptXml.attributeName(raw) == "icon" {
                if let hex = lastHexID(in: raw) {
                    iconID = UInt32(hex.dropFirst(2), radix: 16)
                    break
                }
            }
        }
        guard let resID = iconID else { return nil }

        let entries = ResourceTableParser.resolve(resourceID: resID, in: apk)
        guard !entries.isEmpty else { return nil }
        Log.write("icon resolver: arsc fallback entries=\(entries.map { "d\($0.density)→\($0.path)" })")

        // Pick highest density PNG/WebP
        let bitmapEntries = entries
            .filter { !$0.path.lowercased().hasSuffix(".xml") }
            .sorted { $0.density > $1.density }

        for entry in bitmapEntries {
            if let data = readBitmap(apk: apk, entryName: entry.path) {
                return data
            }
        }
        return nil
    }

    private static func lastHexID(in line: String) -> String? {
        var matches: [String] = []
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "0", line.index(after: i) < line.endIndex, line[line.index(after: i)] == "x" {
                var j = line.index(i, offsetBy: 2)
                let hexStart = j
                while j < line.endIndex, line[j].isHexDigit { j = line.index(after: j) }
                if line.distance(from: hexStart, to: j) >= 4 {
                    matches.append(String(line[i..<j]))
                }
                i = j
            } else {
                i = line.index(after: i)
            }
        }
        return matches.last
    }

    // MARK: read

    /// Reads an entry and accepts PNG or WebP (both are renderable by NSImage).
    private static func readBitmap(apk: URL, entryName: String) -> Data? {
        guard !entryName.lowercased().hasSuffix(".xml") else { return nil }
        guard let data = ZipReader.readEntry(name: entryName, at: apk),
              data.count > 64 else { return nil }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }              // PNG
        if data.count > 12,
           data[0..<4] == Data([0x52, 0x49, 0x46, 0x46]),                            // RIFF
           data[8..<12] == Data([0x57, 0x45, 0x42, 0x50]) { return data }            // WEBP
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return data }                     // JPEG
        if data.starts(with: [0x47, 0x49, 0x46, 0x38]) { return data }               // GIF
        if data.starts(with: [0x42, 0x4D]) { return data }                           // BMP
        return nil
    }

    // MARK: badging-derived candidates (kept as a second-best signal)

    private static func iconCandidates(preferred: String, aaptBadging: [String]) -> [String] {
        var list: [String] = []
        func push(_ s: String) {
            guard !s.isEmpty, !list.contains(s) else { return }
            list.append(s)
        }

        let densityOrder = ["640", "480", "320", "240", "160", "120"]
        var byDensity: [String: String] = [:]
        for line in aaptBadging where line.hasPrefix("application-icon-") {
            if let colon = line.firstIndex(of: ":") {
                let density = String(line[line.index(line.startIndex,
                                                     offsetBy: "application-icon-".count)..<colon])
                if let q1 = line[colon...].firstIndex(of: "'") {
                    let after = line.index(after: q1)
                    if let q2 = line[after...].firstIndex(of: "'") {
                        byDensity[density] = String(line[after..<q2])
                    }
                }
            }
        }
        for d in densityOrder {
            if let path = byDensity[d] { push(path) }
        }
        push(preferred)
        return list
    }
}
