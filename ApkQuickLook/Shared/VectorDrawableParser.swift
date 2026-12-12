import Foundation
import CoreGraphics

struct VectorDrawable {
    let viewportWidth: CGFloat
    let viewportHeight: CGFloat
    let nodes: [VDNode]
}

struct VDGroup {
    var translateX: CGFloat = 0
    var translateY: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var rotation: CGFloat = 0
    var pivotX: CGFloat = 0
    var pivotY: CGFloat = 0
    var children: [VDNode] = []
}

enum VDNode {
    case path(VDPath)
    case group(VDGroup)
}

struct VDPath {
    var pathData: String = ""
    var fillColor: CGColor?
    var strokeColor: CGColor?
    var strokeWidth: CGFloat = 0
    var fillType: Int = 0
}

// MARK: - aapt2 xmltree

/// Generic parser for `aapt2 dump xmltree` output.
///
/// Attribute names are reduced to their local name, so both the normal form
/// `A: http://schemas.android.com/apk/res/android:drawable(0x01010199)=@0x7f…`
/// and the namespace-stripped form produced by some shrinkers
/// `A: drawable(0x01010199)=@0x7f…` yield `drawable`.
enum AaptXml {
    struct Element {
        let tag: String
        let indent: Int
        var attrs: [String: String] = [:]
        var children: [Element] = []
    }

    static func parse(_ lines: [String]) -> [Element] {
        var stack: [(indent: Int, element: Element)] = []
        var roots: [Element] = []

        func popFinished() {
            let finished = stack.removeLast()
            if stack.isEmpty {
                roots.append(finished.element)
            } else {
                stack[stack.count - 1].element.children.append(finished.element)
            }
        }

        for line in lines {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("E: ") {
                let tag = String(trimmed.dropFirst(3).prefix(while: { !$0.isWhitespace }))
                while let top = stack.last, top.indent >= indent { popFinished() }
                stack.append((indent, Element(tag: tag, indent: indent)))
            } else if trimmed.hasPrefix("A: ") {
                guard !stack.isEmpty else { continue }
                if let (key, value) = parseAttribute(trimmed) {
                    stack[stack.count - 1].element.attrs[key] = value
                }
            }
        }
        while !stack.isEmpty { popFinished() }
        return roots
    }

    /// Depth-first search for the first element with `tag`.
    static func first(_ tag: String, in elements: [Element]) -> Element? {
        for el in elements {
            if el.tag == tag { return el }
            if let found = first(tag, in: el.children) { return found }
        }
        return nil
    }

    /// Local attribute name of an `A: …` line (`drawable`, `icon`, …), or nil.
    static func attributeName(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("A: ") else { return nil }
        return parseAttribute(trimmed)?.0
    }

    static func parseAttribute(_ line: String) -> (String, String)? {
        let body = String(line.dropFirst(3))
        guard let eqIdx = body.firstIndex(of: "=") else { return nil }

        let lhs = String(body[..<eqIdx])
        var value = String(body[body.index(after: eqIdx)...])

        // Local name: last component before '(' (drops `http://…android:` prefix)
        let attrName: String
        if let parenIdx = lhs.lastIndex(of: "(") {
            let beforeParen = lhs[..<parenIdx]
            if let colonIdx = beforeParen.lastIndex(of: ":") {
                attrName = String(beforeParen[beforeParen.index(after: colonIdx)...])
            } else {
                attrName = String(beforeParen)
            }
        } else if let colonIdx = lhs.lastIndex(of: ":") {
            attrName = String(lhs[lhs.index(after: colonIdx)...])
        } else {
            attrName = lhs
        }

        // Strip (Raw: "...") suffix if present
        if let rawIdx = value.range(of: " (Raw: ") {
            let rawContent = value[rawIdx.upperBound...]
            if rawContent.hasPrefix("\""), rawContent.hasSuffix("\")") {
                value = String(rawContent.dropFirst().dropLast(2))
            }
        }
        // Strip surrounding quotes
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }

        return (attrName.trimmingCharacters(in: .whitespaces), value)
    }

    static func float(_ el: Element, _ name: String, default def: CGFloat = 0) -> CGFloat {
        guard let raw = el.attrs[name] else { return def }
        let cleaned = raw.replacingOccurrences(of: "dp", with: "")
                         .replacingOccurrences(of: "sp", with: "")
                         .replacingOccurrences(of: "px", with: "")
        return CGFloat(Double(cleaned) ?? Double(def))
    }
}

// MARK: - Resource values

/// Value lookup for `@0x7f…` / `@type/name` references, backed by
/// `aapt2 dump resources` output. Resolves literal colors and strings
/// (following reference chains). Color-state-list files and theme
/// attributes (`?attr`) are not resolved.
struct ResourceValues {
    private var valueByID: [String: String] = [:]   // "7f030005" -> "#ff1e110d" | "@0x7f…" | "\"…\""
    private var idByName: [String: String] = [:]    // "color/ic_launcher_foreground" -> "7f030005"

    init(dumpLines lines: [String]) {
        var currentID: String?
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("resource ") {
                let parts = t.split(separator: " ")
                currentID = parts.count > 1 ? Self.normalizeID(String(parts[1])) : nil
                if let id = currentID, parts.count > 2 {
                    idByName[String(parts[2])] = id
                }
                continue
            }
            guard let id = currentID, t.hasPrefix("(") else {
                if t.hasPrefix("type ") || t.hasPrefix("Package ") { currentID = nil }
                continue
            }
            // "() #ff1e110d" / "() \"text\"" / "(night) @0x7f…"
            // Default config wins; other configs (night, v31…) are fallbacks.
            guard let close = t.firstIndex(of: ")") else { continue }
            let config = t[t.index(after: t.startIndex)..<close]
            let value = t[t.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("#") || value.hasPrefix("@") || value.hasPrefix("\"") else { continue }
            if config.isEmpty || valueByID[id] == nil {
                valueByID[id] = value
            }
        }
    }

    func color(_ ref: String) -> CGColor? {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if r.hasPrefix("#") { return VectorDrawableParser.parseColor(r) }
        if let id = resolveID(r), let c = Self.frameworkColor(id) { return c }
        guard let value = finalValue(r), value.hasPrefix("#") else { return nil }
        return VectorDrawableParser.parseColor(value)
    }

    func string(_ ref: String) -> String? {
        guard let value = finalValue(ref), value.count >= 2,
              value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
        return String(value.dropFirst().dropLast())
    }

    /// Follows `@…` chains until a literal value is reached.
    private func finalValue(_ ref: String) -> String? {
        var current = ref.trimmingCharacters(in: .whitespaces)
        for _ in 0..<8 {
            guard current.hasPrefix("@") else { return current }
            guard let id = resolveID(current), let next = valueByID[id] else { return nil }
            current = next
        }
        return nil
    }

    private func resolveID(_ ref: String) -> String? {
        var r = ref.trimmingCharacters(in: .whitespaces)
        if r.hasPrefix("@") { r.removeFirst() }
        if r.lowercased().hasPrefix("0x") { return Self.normalizeID(r) }
        if r.hasPrefix("android:") { return nil }  // framework name ref; not in this table
        return idByName[r]
    }

    static func normalizeID(_ raw: String) -> String {
        var s = raw.lowercased()
        if s.hasPrefix("0x") { s.removeFirst(2) }
        return s
    }

    /// Common framework colors (0x01xxxxxx), which aren't in the APK's table.
    static func frameworkColor(_ resID: String) -> CGColor? {
        let known: [String: CGColor] = [
            "0106000c": CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),       // @android:color/black
            "0106000d": CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),       // @android:color/white
            "01060000": CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),       // @android:color/transparent
        ]
        return known[normalizeID(resID)]
    }
}

// MARK: - Vector drawable

/// Parses `aapt2 dump xmltree` output for a vector drawable into a render model.
enum VectorDrawableParser {
    static func parse(xmlTreeLines lines: [String],
                      resources: ResourceValues? = nil) -> VectorDrawable? {
        let elements = AaptXml.parse(lines)
        guard let vectorEl = elements.first(where: { $0.tag == "vector" }) else {
            return nil
        }
        let vpW = AaptXml.float(vectorEl, "viewportWidth")
        let vpH = AaptXml.float(vectorEl, "viewportHeight")
        guard vpW > 0, vpH > 0 else { return nil }

        let nodes = buildNodes(from: vectorEl.children, resources: resources)
        return VectorDrawable(viewportWidth: vpW, viewportHeight: vpH, nodes: nodes)
    }

    private static func buildNodes(from elements: [AaptXml.Element],
                                   resources: ResourceValues?) -> [VDNode] {
        var nodes: [VDNode] = []
        for el in elements {
            switch el.tag {
            case "group":
                var g = VDGroup()
                g.translateX = AaptXml.float(el, "translateX")
                g.translateY = AaptXml.float(el, "translateY")
                g.scaleX = AaptXml.float(el, "scaleX", default: 1)
                g.scaleY = AaptXml.float(el, "scaleY", default: 1)
                g.rotation = AaptXml.float(el, "rotation")
                g.pivotX = AaptXml.float(el, "pivotX")
                g.pivotY = AaptXml.float(el, "pivotY")
                g.children = buildNodes(from: el.children, resources: resources)
                nodes.append(.group(g))
            case "path":
                var p = VDPath()
                p.pathData = pathData(el.attrs["pathData"], resources)
                p.fillColor = color(el.attrs["fillColor"], resources)
                p.strokeColor = color(el.attrs["strokeColor"], resources)
                p.strokeWidth = AaptXml.float(el, "strokeWidth")
                p.fillType = Int(el.attrs["fillType"] ?? "0") ?? 0
                nodes.append(.path(p))
            default:
                nodes.append(contentsOf: buildNodes(from: el.children, resources: resources))
            }
        }
        return nodes
    }

    // MARK: - Helpers

    /// Literal `#AARRGGBB` colors are parsed directly; `@…` references go through resources.
    private static func color(_ raw: String?, _ resources: ResourceValues?) -> CGColor? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw.hasPrefix("@") { return resources?.color(raw) }
        return parseColor(raw)
    }

    /// `pathData` may be a `@string/…` reference to share path data between drawables.
    private static func pathData(_ raw: String?, _ resources: ResourceValues?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return "" }
        if raw.hasPrefix("@") { return resources?.string(raw) ?? "" }
        return raw
    }

    static func parseColor(_ raw: String?) -> CGColor? {
        guard var hex = raw, !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex = String(hex.dropFirst()) }
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex = String(hex.dropFirst(2)) }

        var a: CGFloat = 1, r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        switch hex.count {
        case 8: // AARRGGBB
            a = CGFloat(UInt8(hex.prefix(2), radix: 16) ?? 255) / 255
            hex = String(hex.dropFirst(2))
            fallthrough
        case 6: // RRGGBB
            r = CGFloat(UInt8(hex.prefix(2), radix: 16) ?? 0) / 255
            g = CGFloat(UInt8(hex.dropFirst(2).prefix(2), radix: 16) ?? 0) / 255
            b = CGFloat(UInt8(hex.dropFirst(4).prefix(2), radix: 16) ?? 0) / 255
        default:
            if let intVal = UInt32(hex) {
                a = CGFloat((intVal >> 24) & 0xFF) / 255
                r = CGFloat((intVal >> 16) & 0xFF) / 255
                g = CGFloat((intVal >> 8) & 0xFF) / 255
                b = CGFloat(intVal & 0xFF) / 255
            } else {
                return nil
            }
        }
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
