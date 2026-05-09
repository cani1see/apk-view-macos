import Foundation

/// Mirrors the resolution flow used by QuickLook.Plugin.ApkViewer:
///
/// 1. Parse `AndroidManifest.xml` xmltree → find the `android:icon` resource id
///    (e.g. `0x7f0f0000`).
/// 2. Dump the resource table → collect every density variant for that id
///    (mdpi/hdpi/xhdpi/xxhdpi/xxxhdpi → file path inside the APK).
/// 3. If the highest-density variant is an XML (adaptive icon), parse the XML
///    tree to find a `<bitmap>` reference id, and recurse.
/// 4. Pick the largest non-XML variant available (PNG / WebP).
enum IconResolver {
    static func resolveIconEntry(apk: URL) -> String? {
        guard let iconID = manifestIconID(apk: apk) else {
            Log.write("icon resolver: no android:icon in manifest")
            return nil
        }
        Log.write("icon resolver: manifest icon id=\(iconID)")
        return resolveBest(apk: apk, resourceID: iconID, depth: 0)
    }

    // MARK: Step 1 — manifest

    private static func manifestIconID(apk: URL) -> String? {
        guard let lines = try? AaptRunner.dumpXmlTree(apk: apk,
                                                     assetPath: "AndroidManifest.xml") else {
            return nil
        }

        // Look for the application element, then the immediately following
        // `A: ...:icon(...)=@0xNNNNNNNN` attribute. aapt2 prints attributes
        // inside the element they belong to, indented further than `E:`.
        var inApplication = false
        var applicationIndent = -1
        for raw in lines {
            // `      E: application (line=86)`
            if let r = raw.range(of: #"^\s*E:\s*application\b"#, options: .regularExpression) {
                inApplication = true
                applicationIndent = raw.distance(from: raw.startIndex, to: r.lowerBound)
                continue
            }
            if inApplication {
                let indent = raw.prefix(while: { $0 == " " }).count
                if !raw.trimmingCharacters(in: .whitespaces).isEmpty,
                   indent <= applicationIndent {
                    inApplication = false
                    continue
                }
                if raw.contains(":icon("),
                   let id = lastHexID(in: raw) {
                    return id
                }
            }
        }
        return nil
    }

    // MARK: Step 2/3 — resource table → file path (recurse on references)

    private static func resolveBest(apk: URL, resourceID: String, depth: Int) -> String? {
        guard depth < 4 else { return nil }
        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return nil }

        // Find: "    resource 0x7f0f0000 mipmap/ic_launcher"
        // Then read following indented variant lines until the next "resource " or
        // "type "/"Package" boundary:
        //   "      (mdpi) (file) res/9w.png type=PNG"
        //   "      (xhdpi) (file) res/FS.png type=PNG"
        //   "      (anydpi-v26) (file) res/BW.xml type=XML"
        var variants: [(density: String, path: String, isXML: Bool)] = []
        var inEntry = false
        let needle = resourceID.lowercased()

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resource ") {
                let lower = trimmed.lowercased()
                inEntry = lower.contains(needle)
                continue
            }
            if !inEntry { continue }
            if trimmed.hasPrefix("type ") || trimmed.hasPrefix("Package ") {
                inEntry = false
                continue
            }

            // Variant line. Examples:
            //   "(xhdpi) (file) res/FS.png type=PNG"
            //   "(anydpi-v26) (file) res/BW.xml type=XML"
            //   "() (file) res/foo.xml type=XML"
            //   "() (reference) 0x7f080001"
            if let v = parseVariantLine(trimmed) {
                variants.append(v)
            } else if let ref = parseReferenceLine(trimmed) {
                Log.write("icon resolver: resource ref → \(ref)")
                if let resolved = resolveBest(apk: apk, resourceID: ref, depth: depth + 1) {
                    return resolved
                }
            }
        }

        if variants.isEmpty {
            Log.write("icon resolver: no variants for \(resourceID)")
            return nil
        }
        Log.write("icon resolver: variants=\(variants.map { "\($0.density)→\($0.path)" })")

        // Sort by density (xxxhdpi > xxhdpi > … > mdpi > default > anydpi).
        let nonXML = variants.filter { !$0.isXML }
            .sorted { densityRank($0.density) > densityRank($1.density) }
        if let best = nonXML.first { return best.path }

        // Step 3: every variant is XML. Pick the largest-density XML and try to
        // resolve a bitmap inside it.
        let sortedXML = variants.sorted { densityRank($0.density) > densityRank($1.density) }
        for xml in sortedXML {
            if let bitmapID = bitmapReference(in: apk, xmlAsset: xml.path),
               let resolved = resolveBest(apk: apk, resourceID: bitmapID, depth: depth + 1) {
                return resolved
            }
        }
        return nil
    }

    /// `(xhdpi) (file) res/FS.png type=PNG` → ("xhdpi", "res/FS.png", false)
    private static func parseVariantLine(_ line: String) -> (density: String, path: String, isXML: Bool)? {
        // Must start with `(...)` then `(file) <path>`.
        guard line.hasPrefix("(") else { return nil }
        guard let firstClose = line.firstIndex(of: ")") else { return nil }
        let densityRaw = String(line[line.index(after: line.startIndex)..<firstClose])
        let rest = line[line.index(after: firstClose)...].trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("(file)") else { return nil }
        let afterFile = rest.dropFirst("(file)".count).trimmingCharacters(in: .whitespaces)
        // afterFile = "res/FS.png type=PNG"
        let parts = afterFile.split(separator: " ", maxSplits: 1)
        guard let path = parts.first else { return nil }
        let isXML = path.lowercased().hasSuffix(".xml")
        return (densityRaw, String(path), isXML)
    }

    /// `() (reference) 0x7f080001` → "0x7f080001"
    private static func parseReferenceLine(_ line: String) -> String? {
        guard line.contains("(reference)") else { return nil }
        return lastHexID(in: line)
    }

    // MARK: Step 3 helper — adaptive-icon XML

    private static func bitmapReference(in apk: URL, xmlAsset: String) -> String? {
        guard let lines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: xmlAsset) else {
            return nil
        }
        // Look for any attribute pointing to another resource id. In adaptive
        // icons the foreground/background can be drawables, vectors, or
        // (foreground=)bitmap. We simply pick the first @0xNNNNNNNN we find.
        for raw in lines {
            if raw.contains(":drawable(") || raw.contains(":src(")
                || raw.contains(":foreground(") || raw.contains(":background(")
                || raw.lowercased().contains("e: bitmap") {
                if let id = lastHexID(in: raw) {
                    return id
                }
            }
        }
        // Last-resort: any hex id in the tree.
        for raw in lines {
            if let id = lastHexID(in: raw) { return id }
        }
        return nil
    }

    // MARK: Helpers

    private static func densityRank(_ density: String) -> Int {
        let d = density.lowercased()
        if d.contains("xxxhdpi") { return 600 }
        if d.contains("xxhdpi") { return 500 }
        if d.contains("xhdpi") { return 400 }
        if d.contains("hdpi") { return 300 }
        if d.contains("tvdpi") { return 280 }
        if d.contains("mdpi") { return 200 }
        if d.contains("ldpi") { return 100 }
        if d.contains("anydpi") { return 50 }
        if d.isEmpty { return 250 }   // default
        return 0
    }

    /// Returns the last `0x...` hex id in the line, or nil.
    private static func lastHexID(in line: String) -> String? {
        var matches: [String] = []
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "0",
               line.index(after: i) < line.endIndex,
               line[line.index(after: i)] == "x" {
                var j = line.index(i, offsetBy: 2)
                let hexStart = j
                while j < line.endIndex, line[j].isHexDigit {
                    j = line.index(after: j)
                }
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
}

private extension Character {
    var isHexDigit: Bool {
        ("0"..."9").contains(self) || ("a"..."f").contains(self) || ("A"..."F").contains(self)
    }
}
