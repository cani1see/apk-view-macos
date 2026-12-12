import Foundation
import CoreGraphics

enum VectorDrawableRenderer {
    static func render(_ drawable: VectorDrawable, size: CGFloat) -> CGImage? {
        let cs = CGColorSpaceCreateDeviceRGB()
        let w = Int(size), h = Int(size)
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        // Flip to match Android coordinate system (origin top-left)
        ctx.translateBy(x: 0, y: size)
        ctx.scaleBy(x: 1, y: -1)

        // Scale viewport to pixel space
        let sx = size / drawable.viewportWidth
        let sy = size / drawable.viewportHeight
        ctx.scaleBy(x: sx, y: sy)

        renderNodes(drawable.nodes, in: ctx)
        return ctx.makeImage()
    }

    private static func renderNodes(_ nodes: [VDNode], in ctx: CGContext) {
        for node in nodes {
            switch node {
            case .path(let p):
                renderPath(p, in: ctx)
            case .group(let g):
                renderGroup(g, in: ctx)
            }
        }
    }

    private static func renderGroup(_ g: VDGroup, in ctx: CGContext) {
        ctx.saveGState()
        // Android VectorDrawable group matrix (applied to points, first to last):
        //   translate(-pivot) → scale → rotate → translate(pivot + translate)
        // CGContext transforms apply to points in reverse call order, so the
        // translate must come first here — otherwise it gets scaled too.
        ctx.translateBy(x: g.pivotX + g.translateX, y: g.pivotY + g.translateY)
        ctx.rotate(by: g.rotation * .pi / 180)
        ctx.scaleBy(x: g.scaleX, y: g.scaleY)
        ctx.translateBy(x: -g.pivotX, y: -g.pivotY)
        renderNodes(g.children, in: ctx)
        ctx.restoreGState()
    }
    private static func renderPath(_ p: VDPath, in ctx: CGContext) {
        guard !p.pathData.isEmpty else { return }
        guard let cgPath = SVGPathParser.parse(p.pathData) else { return }

        if let fill = p.fillColor {
            ctx.addPath(cgPath)
            ctx.setFillColor(fill)
            let rule: CGPathFillRule = p.fillType == 1 ? .evenOdd : .winding
            ctx.fillPath(using: rule)
        }
        if let stroke = p.strokeColor, p.strokeWidth > 0 {
            ctx.addPath(cgPath)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(p.strokeWidth)
            ctx.strokePath()
        }
    }
}

// MARK: - SVG Path Data Parser

private enum SVGPathParser {
    static func parse(_ data: String) -> CGPath? {
        let path = CGMutablePath()
        var tokens = tokenize(data)
        var idx = 0
        var curX: CGFloat = 0, curY: CGFloat = 0
        var lastCX: CGFloat = 0, lastCY: CGFloat = 0
        var lastCmd: Character = " "

        while idx < tokens.count {
            let token = tokens[idx]
            guard let cmd = token.first, token.count == 1, cmd.isLetter else {
                // Implicit repeat of last command
                if lastCmd != " " {
                    let nums = readNumbers(&tokens, from: &idx)
                    // An unparseable token consumes nothing; skip it so the
                    // loop always makes progress.
                    guard !nums.isEmpty else { idx += 1; continue }
                    execute(cmd: lastCmd, nums: nums, path: path,
                            curX: &curX, curY: &curY,
                            lastCX: &lastCX, lastCY: &lastCY)
                    continue
                }
                idx += 1
                continue
            }
            idx += 1
            let nums = readNumbers(&tokens, from: &idx)
            execute(cmd: cmd, nums: nums, path: path,
                    curX: &curX, curY: &curY,
                    lastCX: &lastCX, lastCY: &lastCY)
            lastCmd = cmd
        }
        return path.isEmpty ? nil : path
    }
    /// Splits path data into command letters and numbers. Handles the compact
    /// forms SVG allows: `0.6.5` → `0.6`, `.5`; `1-2` → `1`, `-2`; `1e-5`.
    private static func tokenize(_ data: String) -> [String] {
        var tokens: [String] = []
        var buf = ""
        var bufHasDot = false, bufHasExp = false
        func flush() {
            if !buf.isEmpty { tokens.append(buf) }
            buf = ""; bufHasDot = false; bufHasExp = false
        }
        for ch in data {
            switch ch {
            case "0"..."9":
                buf.append(ch)
            case ".":
                if bufHasDot || bufHasExp { flush() }
                buf.append(ch); bufHasDot = true
            case "-", "+":
                if let last = buf.last, last != "e", last != "E" { flush() }
                buf.append(ch)
            case _ where (ch == "e" || ch == "E") && !buf.isEmpty && !bufHasExp:
                buf.append(ch); bufHasExp = true
            case _ where ch.isLetter:
                flush()
                tokens.append(String(ch))
            default:  // separators (whitespace, comma) and anything unexpected
                flush()
            }
        }
        flush()
        return tokens
    }

    private static func readNumbers(_ tokens: inout [String], from idx: inout Int) -> [CGFloat] {
        var nums: [CGFloat] = []
        while idx < tokens.count {
            let t = tokens[idx]
            if t.count == 1, t.first!.isLetter { break }
            if let n = Double(t) {
                nums.append(CGFloat(n))
                idx += 1
            } else {
                break
            }
        }
        return nums
    }

    private static func execute(cmd: Character, nums: [CGFloat], path: CGMutablePath,
                                curX: inout CGFloat, curY: inout CGFloat,
                                lastCX: inout CGFloat, lastCY: inout CGFloat) {
        let rel = cmd.isLowercase
        let c = cmd.uppercased().first!
        var i = 0

        func x(_ v: CGFloat) -> CGFloat { rel ? curX + v : v }
        func y(_ v: CGFloat) -> CGFloat { rel ? curY + v : v }

        switch c {
        case "M":
            guard nums.count >= 2 else { return }
            curX = x(nums[0]); curY = y(nums[1])
            path.move(to: CGPoint(x: curX, y: curY))
            lastCX = curX; lastCY = curY
            i = 2
            while i + 1 < nums.count {
                curX = x(nums[i]); curY = y(nums[i+1])
                path.addLine(to: CGPoint(x: curX, y: curY))
                i += 2
            }
        case "L":
            while i + 1 < nums.count {
                curX = x(nums[i]); curY = y(nums[i+1])
                path.addLine(to: CGPoint(x: curX, y: curY))
                i += 2
            }
            lastCX = curX; lastCY = curY
        case "H":
            for n in nums {
                curX = rel ? curX + n : n
                path.addLine(to: CGPoint(x: curX, y: curY))
            }
            lastCX = curX; lastCY = curY
        case "V":
            for n in nums {
                curY = rel ? curY + n : n
                path.addLine(to: CGPoint(x: curX, y: curY))
            }
            lastCX = curX; lastCY = curY
        case "C":
            while i + 5 < nums.count {
                let x1 = x(nums[i]), y1 = y(nums[i+1])
                let x2 = x(nums[i+2]), y2 = y(nums[i+3])
                let ex = x(nums[i+4]), ey = y(nums[i+5])
                path.addCurve(to: CGPoint(x: ex, y: ey),
                              control1: CGPoint(x: x1, y: y1),
                              control2: CGPoint(x: x2, y: y2))
                lastCX = x2; lastCY = y2
                curX = ex; curY = ey
                i += 6
            }
        case "S":
            while i + 3 < nums.count {
                let cx1 = 2 * curX - lastCX
                let cy1 = 2 * curY - lastCY
                let x2 = x(nums[i]), y2 = y(nums[i+1])
                let ex = x(nums[i+2]), ey = y(nums[i+3])
                path.addCurve(to: CGPoint(x: ex, y: ey),
                              control1: CGPoint(x: cx1, y: cy1),
                              control2: CGPoint(x: x2, y: y2))
                lastCX = x2; lastCY = y2
                curX = ex; curY = ey
                i += 4
            }
        case "Q":
            while i + 3 < nums.count {
                let cx = x(nums[i]), cy = y(nums[i+1])
                let ex = x(nums[i+2]), ey = y(nums[i+3])
                path.addQuadCurve(to: CGPoint(x: ex, y: ey),
                                  control: CGPoint(x: cx, y: cy))
                lastCX = cx; lastCY = cy
                curX = ex; curY = ey
                i += 4
            }
        case "T":
            while i + 1 < nums.count {
                let cx = 2 * curX - lastCX
                let cy = 2 * curY - lastCY
                let ex = x(nums[i]), ey = y(nums[i+1])
                path.addQuadCurve(to: CGPoint(x: ex, y: ey),
                                  control: CGPoint(x: cx, y: cy))
                lastCX = cx; lastCY = cy
                curX = ex; curY = ey
                i += 2
            }
        case "A":
            while i + 6 < nums.count {
                let rx = nums[i], ry = nums[i+1]
                let rotation = nums[i+2]
                let largeArc = nums[i+3] != 0
                let sweep = nums[i+4] != 0
                let ex = x(nums[i+5]), ey = y(nums[i+6])
                addArc(to: path, rx: rx, ry: ry, rotation: rotation,
                       largeArc: largeArc, sweep: sweep,
                       from: CGPoint(x: curX, y: curY),
                       to: CGPoint(x: ex, y: ey))
                curX = ex; curY = ey
                i += 7
            }
            lastCX = curX; lastCY = curY
        case "Z":
            path.closeSubpath()
            lastCX = curX; lastCY = curY
        default:
            break
        }
    }
    private static func addArc(to path: CGMutablePath,
                               rx: CGFloat, ry: CGFloat, rotation: CGFloat,
                               largeArc: Bool, sweep: Bool,
                               from p1: CGPoint, to p2: CGPoint) {
        guard rx > 0, ry > 0 else {
            path.addLine(to: p2)
            return
        }
        let dx = (p1.x - p2.x) / 2
        let dy = (p1.y - p2.y) / 2
        let angle = rotation * .pi / 180
        let cosA = cos(angle), sinA = sin(angle)
        let x1p = cosA * dx + sinA * dy
        let y1p = -sinA * dx + cosA * dy

        var rxS = rx * rx, ryS = ry * ry
        let x1pS = x1p * x1p, y1pS = y1p * y1p
        let lambda = x1pS / rxS + y1pS / ryS
        var rxF = rx, ryF = ry
        if lambda > 1 {
            let sq = sqrt(lambda)
            rxF *= sq; ryF *= sq
            rxS = rxF * rxF; ryS = ryF * ryF
        }

        let num = max(0, rxS * ryS - rxS * y1pS - ryS * x1pS)
        let den = rxS * y1pS + ryS * x1pS
        var sq = sqrt(num / max(den, 1e-10))
        if largeArc == sweep { sq = -sq }
        let cxp = sq * rxF * y1p / ryF
        let cyp = -sq * ryF * x1p / rxF

        let cx = cosA * cxp - sinA * cyp + (p1.x + p2.x) / 2
        let cy = sinA * cxp + cosA * cyp + (p1.y + p2.y) / 2

        let theta1 = atan2((y1p - cyp) / ryF, (x1p - cxp) / rxF)
        var dTheta = atan2((-y1p - cyp) / ryF, (-x1p - cxp) / rxF) - theta1
        if sweep && dTheta < 0 { dTheta += 2 * .pi }
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }

        let segments = max(1, Int(ceil(abs(dTheta) / (.pi / 2))))
        let delta = dTheta / CGFloat(segments)
        let t = 4.0 / 3.0 * tan(delta / 4)

        var a = theta1
        for _ in 0..<segments {
            let cosA1 = cos(a), sinA1 = sin(a)
            let a2 = a + delta
            let cosA2 = cos(a2), sinA2 = sin(a2)

            let ep1 = CGPoint(x: cosA1 - t * sinA1, y: sinA1 + t * cosA1)
            let ep2 = CGPoint(x: cosA2 + t * sinA2, y: sinA2 - t * cosA2)
            let ep = CGPoint(x: cosA2, y: sinA2)

            func transform(_ pt: CGPoint) -> CGPoint {
                let px = pt.x * rxF, py = pt.y * ryF
                return CGPoint(x: cosA * px - sinA * py + cx,
                               y: sinA * px + cosA * py + cy)
            }
            path.addCurve(to: transform(ep),
                          control1: transform(ep1),
                          control2: transform(ep2))
            a = a2
        }
    }
}




