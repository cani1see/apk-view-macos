import Foundation

final class IconExtractor {
    /// Returns the bytes of the best icon entry inside `apk`.
    /// Order: aapt2-resolved entry → badging-derived candidates → largest-square scan.
    static func extractIcon(apk: URL, preferred: String, aaptBadging: [String]) -> Data? {
        if let resolved = IconResolver.resolveIconEntry(apk: apk) {
            Log.write("icon resolver picked=\(resolved)")
            if let data = readBitmap(apk: apk, entryName: resolved) {
                return data
            }
            Log.write("icon resolver entry could not be read; falling back")
        }

        for entry in iconCandidates(preferred: preferred, aaptBadging: aaptBadging) {
            if let data = readBitmap(apk: apk, entryName: entry) {
                Log.write("icon badging hit=\(entry)")
                return data
            }
        }

        if let best = scanArchiveForLargestSquarePNG(apk: apk) {
            Log.write("icon square fallback hit=\(best.path) \(best.width)x\(best.height)")
            return best.data
        }
        return nil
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

    // MARK: square fallback (last resort, R8-obfuscated cases)

    private struct PickedPNG {
        let path: String
        let data: Data
        let width: Int
        let height: Int
    }

    private static func scanArchiveForLargestSquarePNG(apk: URL) -> PickedPNG? {
        guard let entries = ZipReader.pngEntries(at: apk) else { return nil }
        Log.write("icon square scan png entries=\(entries.count)")

        var best: (path: String, width: Int, height: Int)?
        for entry in entries {
            guard let header = ZipReader.readFirst(bytes: 33, from: entry, at: apk),
                  header.count >= 24,
                  header.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { continue }
            let w0 = UInt32(header[16]) << 24
            let w1 = UInt32(header[17]) << 16
            let w2 = UInt32(header[18]) << 8
            let w3 = UInt32(header[19])
            let h0 = UInt32(header[20]) << 24
            let h1 = UInt32(header[21]) << 16
            let h2 = UInt32(header[22]) << 8
            let h3 = UInt32(header[23])
            let w = Int(w0 | w1 | w2 | w3)
            let h = Int(h0 | h1 | h2 | h3)
            guard w >= 48, h >= 48, w < 8192, h < 8192 else { continue }
            let ratio = Double(max(w, h)) / Double(min(w, h))
            guard ratio <= 1.1 else { continue }
            if let cur = best, cur.width >= w { continue }
            best = (entry.name, w, h)
        }
        guard let pick = best,
              let full = ZipReader.readEntry(name: pick.path, at: apk) else { return nil }
        return PickedPNG(path: pick.path, data: full,
                         width: pick.width, height: pick.height)
    }
}
