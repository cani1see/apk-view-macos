import Foundation
import CoreGraphics

/// Mirrors the resolution flow used by QuickLook.Plugin.ApkViewer:
///
/// 1. Parse `AndroidManifest.xml` xmltree → find the `android:icon` resource id.
/// 2. Dump the resource table → collect every density variant for that id.
/// 3. If the highest-density variant is an XML (adaptive icon), parse the XML
///    tree to find a drawable/bitmap reference and recurse.
/// 4. Pick the largest non-XML variant available (PNG / WebP).
///
/// When `aapt2` refuses to parse a malformed binary manifest (`Bad string block`),
/// we fall back to `BinaryManifestParser`, which is lenient enough to recover
/// `package`, `label`, and `android:icon` from the broken UTF-8 string pool.
enum IconResolver {
    static func resolveIconEntry(apk: URL) -> String? {
        if let iconID = manifestIconID(apk: apk) {
            Log.write("icon resolver: manifest icon id=\(iconID)")
            if let path = resolveBest(apk: apk, resourceID: iconID, depth: 0) {
                return path
            }
        }

        if let fallback = BinaryManifestParser.parse(apk: apk) {
            if let iconID = fallback.iconResourceID {
                Log.write("icon resolver fallback manifest id=\(iconID)")
                if let path = resolveBest(apk: apk, resourceID: iconID, depth: 0) {
                    return path
                }
            }
            if let name = fallback.iconResourceName {
                Log.write("icon resolver fallback manifest name=\(name)")
                if let path = resolveByName(apk: apk, resourceName: name) {
                    return path
                }
            }
        }

        Log.write("icon resolver: no android:icon in manifest")
        return nil
    }

    /// Resolves adaptive icon layers (foreground + background) for compositing.
    static func resolveAdaptiveIconLayers(apk: URL) -> AdaptiveIconLayers? {
        guard let iconID = manifestIconID(apk: apk) ?? BinaryManifestParser.parse(apk: apk)?.iconResourceID else {
            return nil
        }
        guard let xmlPath = findAdaptiveIconXML(apk: apk, resourceID: iconID) else {
            return nil
        }
        guard let lines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: xmlPath) else {
            return nil
        }
        let layerIDs = parseAdaptiveIconLayerIDs(lines)
        guard layerIDs.background != nil || layerIDs.foreground != nil else { return nil }

        let bg = resolveLayer(apk: apk, resourceID: layerIDs.background)
        let fg = resolveLayer(apk: apk, resourceID: layerIDs.foreground)

        if case .missing = bg, case .missing = fg { return nil }
        Log.write("icon resolver: adaptive layers bg=\(describeLayer(bg)) fg=\(describeLayer(fg))")
        return AdaptiveIconLayers(background: bg, foreground: fg)
    }

    private static func findAdaptiveIconXML(apk: URL, resourceID: String) -> String? {
        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return nil }
        var inEntry = false
        let needle = resourceID.lowercased()
        var xmlCandidates: [String] = []
        var symbolicRef: String?
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resource ") {
                inEntry = trimmed.lowercased().contains(needle)
                continue
            }
            if !inEntry { continue }
            if trimmed.hasPrefix("type ") || trimmed.hasPrefix("Package ") {
                inEntry = false; continue
            }
            if let v = parseVariantLine(trimmed), v.isXML {
                xmlCandidates.append(v.path)
            } else if let sym = parseSymbolicReference(trimmed) {
                symbolicRef = sym
            }
        }
        // Direct XML variants — verify each is an adaptive-icon
        for path in xmlCandidates {
            if let xmlLines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: path) {
                let hasAdaptive = xmlLines.contains { $0.contains("E: adaptive-icon") }
                if hasAdaptive { return path }
            }
        }
        // Follow symbolic reference (e.g. @drawable/adaptive_home)
        if let symRef = symbolicRef, let targetID = resolveSymbolicToID(apk: apk, name: symRef) {
            return findAdaptiveIconXML(apk: apk, resourceID: targetID)
        }
        return nil
    }

    /// Looks up a resource name like "drawable/adaptive_home" and returns its hex resource ID.
    private static func resolveSymbolicToID(apk: URL, name: String) -> String? {
        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return nil }
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resource "),
               trimmed.hasSuffix(" " + name) || trimmed.contains(" " + name + " ") {
                if let id = lastHexID(in: trimmed) { return id }
            }
        }
        return nil
    }

    private static func parseAdaptiveIconLayerIDs(_ lines: [String])
        -> (background: String?, foreground: String?) {
        // Use indent tracking: find direct children of the outermost adaptive-icon.
        // Inside each layer subtree, prefer `src` (bitmap), then `drawable`, then `color`.
        // For nested <inset><adaptive-icon>..., the deepest bitmap wins as foreground.
        var rootIndent: Int?
        var currentLayer: String?
        var layerRootIndent: Int?
        var bgSrc: String?, bgDrawable: String?, bgColor: String?
        var fgSrc: String?, fgDrawable: String?, fgColor: String?

        for raw in lines {
            let indent = raw.prefix(while: { $0 == " " }).count
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("E: ") {
                let tag = String(trimmed.dropFirst(3).prefix(while: { !$0.isWhitespace }))

                if let lri = layerRootIndent, indent <= lri, currentLayer != nil {
                    currentLayer = nil
                    layerRootIndent = nil
                }

                if tag == "adaptive-icon", rootIndent == nil {
                    rootIndent = indent
                    continue
                }

                if let ri = rootIndent, indent == ri + 4 {
                    if tag == "background" || tag == "foreground" {
                        currentLayer = tag
                        layerRootIndent = indent
                        continue
                    }
                }
            } else if trimmed.hasPrefix("A: "), let layer = currentLayer {
                guard let id = lastHexID(in: trimmed) else { continue }
                if trimmed.contains(":src(") {
                    if layer == "background" { bgSrc = id } else { fgSrc = id }
                } else if trimmed.contains(":drawable(") {
                    if layer == "background" { bgDrawable = id } else { fgDrawable = id }
                } else if trimmed.contains(":color(") {
                    if layer == "background" { bgColor = id } else { fgColor = id }
                }
            }
        }
        let bg = bgSrc ?? bgDrawable ?? bgColor
        let fg = fgSrc ?? fgDrawable ?? fgColor
        return (bg, fg)
    }

    private static func resolveLayer(apk: URL, resourceID: String?) -> AdaptiveIconLayer {
        guard let resID = resourceID else { return .missing }

        // Framework resources (0x01xxxxxx) aren't in the APK's resource table.
        // Map common android: colors used as icon backgrounds.
        if let color = frameworkColor(resID) {
            return .color(color)
        }

        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return .missing }

        var inEntry = false
        let needle = resID.lowercased()
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resource ") {
                inEntry = trimmed.lowercased().contains(needle)
                continue
            }
            if !inEntry { continue }
            if trimmed.hasPrefix("type ") || trimmed.hasPrefix("Package ") {
                inEntry = false; continue
            }
            // Color resource: () #ffRRGGBB
            if trimmed.hasPrefix("(") && trimmed.contains("#") {
                if let hashIdx = trimmed.firstIndex(of: "#") {
                    let colorStr = String(trimmed[hashIdx...])
                    if let color = VectorDrawableParser.parseColor(colorStr) {
                        return .color(color)
                    }
                }
            }
            // File resource
            if let v = parseVariantLine(trimmed) {
                if v.isXML {
                    if let xmlLines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: v.path),
                       let drawable = VectorDrawableParser.parse(
                           xmlTreeLines: xmlLines,
                           colorResolver: colorResolver(resourceLines: lines)) {
                        return .vector(drawable)
                    }
                } else {
                    if let data = ZipReader.readEntry(name: v.path, at: apk) {
                        return .bitmap(data)
                    }
                }
            }
        }
        return .missing
    }

    /// Builds a resolver for `@0x7f…` / `@color/name` references used inside vector
    /// drawables, backed by `aapt2 dump resources` output. Only literal color values
    /// (and chains of references to them) are resolved; color-state-list files and
    /// theme attributes (`?attr`) are not.
    static func colorResolver(resourceLines lines: [String]) -> VectorDrawableParser.ColorResolver {
        var valueByID: [String: String] = [:]   // "7f030005" -> "#ff1e110d" or "@0x7f…"
        var idByName: [String: String] = [:]    // "color/ic_launcher_foreground" -> "7f030005"
        var currentID: String?
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("resource ") {
                let parts = t.split(separator: " ")
                currentID = parts.count > 1 ? normalizeResID(String(parts[1])) : nil
                if let id = currentID, parts.count > 2 {
                    idByName[String(parts[2])] = id
                }
                continue
            }
            guard let id = currentID, t.hasPrefix("(") else {
                if t.hasPrefix("type ") || t.hasPrefix("Package ") { currentID = nil }
                continue
            }
            // "() #ff1e110d" — default config wins; other configs (night, v31…) are fallbacks.
            guard let close = t.firstIndex(of: ")") else { continue }
            let config = t[t.index(after: t.startIndex)..<close]
            let value = t[t.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("#") || value.hasPrefix("@") else { continue }
            if config.isEmpty || valueByID[id] == nil {
                valueByID[id] = value
            }
        }

        func resolve(_ ref: String, depth: Int) -> CGColor? {
            guard depth < 8 else { return nil }
            var r = ref.trimmingCharacters(in: .whitespaces)
            if r.hasPrefix("@") { r.removeFirst() }
            if r.hasPrefix("android:") { return nil }  // framework name ref; not in this table
            let id: String
            if r.lowercased().hasPrefix("0x") {
                id = normalizeResID(r)
            } else if let byName = idByName[r] {
                id = byName
            } else {
                return nil
            }
            if let c = frameworkColor(id) { return c }
            guard let value = valueByID[id] else { return nil }
            if value.hasPrefix("@") { return resolve(value, depth: depth + 1) }
            return VectorDrawableParser.parseColor(value)
        }
        return { resolve($0, depth: 0) }
    }

    private static func normalizeResID(_ raw: String) -> String {
        var s = raw.lowercased()
        if s.hasPrefix("0x") { s.removeFirst(2) }
        return s
    }

    private static func frameworkColor(_ resID: String) -> CGColor? {
        let id = resID.lowercased().hasPrefix("0x")
            ? String(resID.lowercased().dropFirst(2))
            : resID.lowercased()
        guard id.hasPrefix("01") else { return nil }
        // Common android framework colors
        let known: [String: CGColor] = [
            "0106000c": CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),       // @android:color/black
            "0106000d": CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),       // @android:color/white
            "01060000": CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),       // @android:color/transparent
        ]
        return known[id]
    }

    private static func describeLayer(_ layer: AdaptiveIconLayer) -> String {
        switch layer {
        case .color: return "color"
        case .bitmap: return "bitmap"
        case .vector: return "vector"
        case .missing: return "missing"
        }
    }

    /// Renders a standalone vector drawable icon (not wrapped in adaptive-icon).
    static func resolveStandaloneVector(apk: URL) -> Data? {
        guard let iconID = manifestIconID(apk: apk) ?? BinaryManifestParser.parse(apk: apk)?.iconResourceID else {
            return nil
        }
        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return nil }
        var inEntry = false
        let needle = iconID.lowercased()
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resource ") {
                inEntry = trimmed.lowercased().contains(needle)
                continue
            }
            if !inEntry { continue }
            if trimmed.hasPrefix("type ") || trimmed.hasPrefix("Package ") {
                inEntry = false; continue
            }
            if let v = parseVariantLine(trimmed), v.isXML {
                if let xmlLines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: v.path),
                   xmlLines.contains(where: { $0.contains("E: vector") }),
                   let drawable = VectorDrawableParser.parse(
                       xmlTreeLines: xmlLines,
                       colorResolver: colorResolver(resourceLines: lines)) {
                    let size: CGFloat = 432
                    if let image = VectorDrawableRenderer.render(drawable, size: size) {
                        return AdaptiveIconCompositor.pngDataFromImage(image)
                    }
                }
            }
        }
        return nil
    }

    // MARK: Step 1 — manifest

    private static func manifestIconID(apk: URL) -> String? {
        guard let lines = try? AaptRunner.dumpXmlTree(apk: apk,
                                                     assetPath: "AndroidManifest.xml") else {
            return nil
        }

        var inApplication = false
        var applicationIndent = -1
        for raw in lines {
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

        // Fallback even within aapt2 success: scan globally for any icon attr.
        for raw in lines where raw.contains(":icon(") {
            if let id = lastHexID(in: raw) { return id }
        }
        return nil
    }

    // MARK: Step 2/3 — resource table → file path (recurse on references)

    private static func resolveBest(apk: URL, resourceID: String, depth: Int) -> String? {
        guard depth < 4 else { return nil }
        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return nil }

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
            if let v = parseVariantLine(trimmed) {
                variants.append(v)
            } else if let ref = parseReferenceLine(trimmed) {
                Log.write("icon resolver: resource ref → \(ref)")
                if let resolved = resolveBest(apk: apk, resourceID: ref, depth: depth + 1) {
                    return resolved
                }
            } else if let symRef = parseSymbolicReference(trimmed) {
                Log.write("icon resolver: symbolic ref → \(symRef)")
                if let resolved = resolveByName(apk: apk, resourceName: symRef) {
                    return resolved
                }
            }
        }

        return pickBest(apk: apk, variants: variants, depth: depth)
    }

    /// Resolve from a resource *name* like `drawable/love` or `mipmap/ic_launcher`.
    private static func resolveByName(apk: URL, resourceName: String) -> String? {
        guard let lines = try? AaptRunner.dumpResources(apk: apk) else { return nil }
        let normalized = resourceName.hasPrefix("@")
            ? String(resourceName.dropFirst())
            : resourceName

        var variants: [(density: String, path: String, isXML: Bool)] = []
        var inEntry = false
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resource ") {
                // Example: `resource 0x7f070057 drawable/love`
                inEntry = trimmed.hasSuffix(" " + normalized) || trimmed.contains(" " + normalized + " ")
                continue
            }
            if !inEntry { continue }
            if trimmed.hasPrefix("type ") || trimmed.hasPrefix("Package ") {
                inEntry = false
                continue
            }
            if let v = parseVariantLine(trimmed) {
                variants.append(v)
            }
        }
        return pickBest(apk: apk, variants: variants, depth: 0)
    }

    private static func pickBest(apk: URL,
                                 variants: [(density: String, path: String, isXML: Bool)],
                                 depth: Int) -> String? {
        if variants.isEmpty {
            return nil
        }
        Log.write("icon resolver: variants=\(variants.map { "\($0.density)→\($0.path)" })")

        let nonXML = variants.filter { !$0.isXML }
            .sorted { densityRank($0.density) > densityRank($1.density) }
        if let best = nonXML.first { return best.path }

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
        guard line.hasPrefix("(") else { return nil }
        guard let firstClose = line.firstIndex(of: ")") else { return nil }
        let densityRaw = String(line[line.index(after: line.startIndex)..<firstClose])
        let rest = line[line.index(after: firstClose)...].trimmingCharacters(in: .whitespaces)

        // Standard: `(file) res/path.png type=PNG`
        if rest.hasPrefix("(file)") {
            let afterFile = rest.dropFirst("(file)".count).trimmingCharacters(in: .whitespaces)
            let parts = afterFile.split(separator: " ", maxSplits: 1)
            guard let path = parts.first else { return nil }
            let isXML = path.lowercased().hasSuffix(".xml")
            return (densityRaw, String(path), isXML)
        }
        // Obfuscated: `"r/819.png"` (quoted path, no `(file)` or `type=`)
        if rest.hasPrefix("\"") {
            let inner = rest.dropFirst()
            guard let closeQuote = inner.firstIndex(of: "\"") else { return nil }
            let path = String(inner[..<closeQuote])
            guard path.contains("/") || path.contains(".") else { return nil }
            let isXML = path.lowercased().hasSuffix(".xml")
            return (densityRaw, path, isXML)
        }
        return nil
    }

    private static func parseReferenceLine(_ line: String) -> String? {
        guard line.contains("(reference)") else { return nil }
        return lastHexID(in: line)
    }

    /// Parses lines like `() @mipmap/ic_launcher_home` or `(v26) @drawable/adaptive_home`
    private static func parseSymbolicReference(_ line: String) -> String? {
        guard line.hasPrefix("(") else { return nil }
        guard let closeIdx = line.firstIndex(of: ")") else { return nil }
        let rest = line[line.index(after: closeIdx)...].trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("@") else { return nil }
        let name = String(rest.dropFirst())
        guard name.contains("/"), !name.isEmpty else { return nil }
        return name
    }

    // MARK: Step 3 helper — adaptive-icon XML

    private static func bitmapReference(in apk: URL, xmlAsset: String) -> String? {
        guard let lines = try? AaptRunner.dumpXmlTree(apk: apk, assetPath: xmlAsset) else {
            return nil
        }
        for raw in lines {
            if raw.contains(":drawable(") || raw.contains(":src(")
                || raw.contains(":foreground(") || raw.contains(":background(")
                || raw.lowercased().contains("e: bitmap") {
                if let id = lastHexID(in: raw) {
                    return id
                }
            }
        }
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
        if d.isEmpty { return 250 }
        return 0
    }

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
