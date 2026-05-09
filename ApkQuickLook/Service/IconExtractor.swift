import Foundation

final class IconExtractor {
    private struct PickedPNG {
        let path: String
        let data: Data
        let width: Int
        let height: Int
    }

    /// Extracts PNG bytes for the best available icon inside the APK.
    static func extractIcon(apk: URL, preferred: String, aaptBadging: [String]) -> Data? {
        var candidates = iconCandidates(preferred: preferred, aaptBadging: aaptBadging)

        for entry in candidates {
            if let data = readPNG(apk: apk, entryName: entry) {
                return data
            }
        }

        // Fallback 1: path hints (ic_launcher / mipmap / drawable).
        candidates = scanArchiveForLauncherPNGs(apk: apk)
        Log.write("icon fallback name-scan found=\(candidates.count)")
        for entry in candidates {
            if let data = readPNG(apk: apk, entryName: entry) {
                Log.write("icon fallback name hit=\(entry)")
                return data
            }
        }

        // Fallback 2: scan all PNGs, pick the largest square one.
        // Works for R8-obfuscated resource names like res/-B.png.
        if let best = scanArchiveForLargestSquarePNG(apk: apk) {
            Log.write("icon fallback square hit=\(best.path) \(best.width)x\(best.height)")
            return best.data
        }
        return nil
    }

    private static func readPNG(apk: URL, entryName: String) -> Data? {
        guard let data = readZipEntry(apk: apk, entryName: entryName),
              data.count > 64,
              data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return data
    }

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
                let density = String(line[line.index(line.startIndex, offsetBy: "application-icon-".count)..<colon])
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

    private static func scanArchiveForLauncherPNGs(apk: URL) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", apk.path]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return []
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { return [] }

        let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)

        let nameHints = ["ic_launcher", "launcher", "app_icon", "ic_app"]
        let candidates = lines.filter { path in
            guard path.lowercased().hasSuffix(".png") else { return false }
            let lower = path.lowercased()
            return nameHints.contains(where: lower.contains)
                || lower.contains("mipmap")
                || lower.contains("drawable")
        }

        func score(_ p: String) -> Int {
            let lower = p.lowercased()
            var s = 0
            if lower.contains("xxxhdpi") { s += 500 }
            else if lower.contains("xxhdpi") { s += 400 }
            else if lower.contains("xhdpi") { s += 300 }
            else if lower.contains("hdpi") { s += 200 }
            else if lower.contains("mdpi") { s += 100 }
            if lower.contains("mipmap") { s += 50 }
            if lower.contains("ic_launcher") { s += 40 }
            if lower.contains("round") { s -= 10 }
            if lower.contains("foreground") { s -= 20 }
            if lower.contains("background") { s -= 30 }
            return s
        }
        return candidates.sorted { score($0) > score($1) }
    }

    /// Streams every PNG entry, reads its IHDR (size), and picks the largest
    /// reasonably-sized square. Handles R8-obfuscated APKs.
    private static func scanArchiveForLargestSquarePNG(apk: URL) -> PickedPNG? {
        guard let entries = ZipReader.pngEntries(at: apk) else { return nil }
        Log.write("icon square-scan png entries=\(entries.count)")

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
        return PickedPNG(path: pick.path, data: full, width: pick.width, height: pick.height)
    }

    static func readZipEntry(apk: URL, entryName: String) -> Data? {
        guard !entryName.isEmpty else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", apk.path, entryName]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 { return nil }
        return data.isEmpty ? nil : data
    }
}
