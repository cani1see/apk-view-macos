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

/// Parses `aapt2 dump xmltree` output for a vector drawable into a render model.
enum VectorDrawableParser {
    /// Resolves a resource reference such as `@0x7f030005` or `@color/foo` to a color.
    typealias ColorResolver = (String) -> CGColor?

    static func parse(xmlTreeLines lines: [String],
                      colorResolver: ColorResolver? = nil) -> VectorDrawable? {
        let elements = parseElements(lines)
        guard let vectorEl = elements.first(where: { $0.tag == "vector" }) else {
            return nil
        }
        let vpW = floatAttr(vectorEl, "viewportWidth")
        let vpH = floatAttr(vectorEl, "viewportHeight")
        guard vpW > 0, vpH > 0 else { return nil }

        let nodes = buildNodes(from: vectorEl.children, colorResolver: colorResolver)
        return VectorDrawable(viewportWidth: vpW, viewportHeight: vpH, nodes: nodes)
    }

    // MARK: - XML tree element parsing

    private struct Element {
        let tag: String
        let indent: Int
        var attrs: [String: String] = [:]
        var children: [Element] = []
    }

    private static func parseElements(_ lines: [String]) -> [Element] {
        var stack: [(indent: Int, element: Element)] = []
        var roots: [Element] = []

        for line in lines {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("E: ") {
                let tag = String(trimmed.dropFirst(3).prefix(while: { !$0.isWhitespace }))
                let el = Element(tag: tag, indent: indent)

                while let top = stack.last, top.indent >= indent {
                    let finished = stack.removeLast()
                    if stack.isEmpty {
                        roots.append(finished.element)
                    } else {
                        stack[stack.count - 1].element.children.append(finished.element)
                    }
                }
                stack.append((indent, el))
            } else if trimmed.hasPrefix("A: ") {
                guard !stack.isEmpty else { continue }
                if let (key, value) = parseAttrLine(trimmed) {
                    stack[stack.count - 1].element.attrs[key] = value
                }
            }
        }
        while let top = stack.popLast() {
            if stack.isEmpty {
                roots.append(top.element)
            } else {
                stack[stack.count - 1].element.children.append(top.element)
            }
        }
        return roots
    }

    private static func parseAttrLine(_ line: String) -> (String, String)? {
        // Format: A: http://...android:attrName(0x...)=value
        // or:     A: android:attrName(0x...)=value
        let body = String(line.dropFirst(3))
        guard let eqIdx = body.firstIndex(of: "=") else { return nil }

        let lhs = String(body[..<eqIdx])
        var value = String(body[body.index(after: eqIdx)...])

        // Extract short attr name: last component before '('
        let attrName: String
        if let parenIdx = lhs.lastIndex(of: "(") {
            let beforeParen = lhs[..<parenIdx]
            if let colonIdx = beforeParen.lastIndex(of: ":") {
                attrName = String(beforeParen[beforeParen.index(after: colonIdx)...])
            } else {
                attrName = String(beforeParen)
            }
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
        if value.hasPrefix("\"") && value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }

        return (attrName.trimmingCharacters(in: .whitespaces), value)
    }
    // MARK: - Node building

    private static func buildNodes(from elements: [Element],
                                   colorResolver: ColorResolver?) -> [VDNode] {
        var nodes: [VDNode] = []
        for el in elements {
            switch el.tag {
            case "group":
                var g = VDGroup()
                g.translateX = floatAttr(el, "translateX")
                g.translateY = floatAttr(el, "translateY")
                g.scaleX = floatAttr(el, "scaleX", default: 1)
                g.scaleY = floatAttr(el, "scaleY", default: 1)
                g.rotation = floatAttr(el, "rotation")
                g.pivotX = floatAttr(el, "pivotX")
                g.pivotY = floatAttr(el, "pivotY")
                g.children = buildNodes(from: el.children, colorResolver: colorResolver)
                nodes.append(.group(g))
            case "path":
                var p = VDPath()
                p.pathData = el.attrs["pathData"] ?? ""
                p.fillColor = color(el.attrs["fillColor"], colorResolver)
                p.strokeColor = color(el.attrs["strokeColor"], colorResolver)
                p.strokeWidth = floatAttr(el, "strokeWidth")
                p.fillType = Int(el.attrs["fillType"] ?? "0") ?? 0
                nodes.append(.path(p))
            default:
                let childNodes = buildNodes(from: el.children, colorResolver: colorResolver)
                nodes.append(contentsOf: childNodes)
            }
        }
        return nodes
    }

    // MARK: - Helpers

    /// Literal `#AARRGGBB` colors are parsed directly; `@…` references go through the resolver.
    private static func color(_ raw: String?, _ resolver: ColorResolver?) -> CGColor? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw.hasPrefix("@") { return resolver?(raw) }
        return parseColor(raw)
    }

    private static func floatAttr(_ el: Element, _ name: String, default def: CGFloat = 0) -> CGFloat {
        guard let raw = el.attrs[name] else { return def }
        let cleaned = raw.replacingOccurrences(of: "dp", with: "")
                         .replacingOccurrences(of: "sp", with: "")
        return CGFloat(Double(cleaned) ?? Double(def))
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


