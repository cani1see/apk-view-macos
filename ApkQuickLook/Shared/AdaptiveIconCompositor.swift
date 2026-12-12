import Foundation
import CoreGraphics
import ImageIO

enum AdaptiveIconLayer {
    case color(CGColor)
    case bitmap(Data)
    case vector(VectorDrawable)
    case shape(ShapeDrawable)
    case missing
}

/// `<shape>` drawable (optionally wrapped in `<selector><item>`), as commonly
/// used for adaptive icon backgrounds. Only the fill is modelled; the layer
/// always covers the full 108dp canvas, so corners/size/stroke are ignored.
struct ShapeDrawable {
    enum Fill {
        case solid(CGColor)
        case gradient(Gradient)
    }
    struct Gradient {
        enum Kind { case linear, radial, sweep }
        var kind: Kind = .linear
        var colors: [CGColor]
        var angle: CGFloat = 0          // linear: degrees, 0 = left→right, 90 = bottom→top
        var centerX: CGFloat = 0.5      // radial/sweep, fraction of bounds
        var centerY: CGFloat = 0.5
        var radius: CGFloat = 0.5       // radial, fraction of min(width, height)
    }
    let fill: Fill

    /// Parses an xmltree for `<shape>` / `<selector><item><shape>`.
    static func parse(xmlTreeLines lines: [String], resources: ResourceValues?) -> ShapeDrawable? {
        let roots = AaptXml.parse(lines)
        guard let shape = AaptXml.first("shape", in: roots) else { return nil }
        func color(_ raw: String?) -> CGColor? {
            guard let raw = raw, !raw.isEmpty else { return nil }
            return raw.hasPrefix("@") ? resources?.color(raw) : VectorDrawableParser.parseColor(raw)
        }
        if let g = AaptXml.first("gradient", in: shape.children) {
            let stops = [g.attrs["startColor"], g.attrs["centerColor"], g.attrs["endColor"]]
                .compactMap { color($0) }
            if stops.count >= 2 {
                var grad = Gradient(colors: stops)
                switch g.attrs["type"] {
                case "1": grad.kind = .radial
                case "2": grad.kind = .sweep
                default: grad.kind = .linear
                }
                grad.angle = AaptXml.float(g, "angle")
                grad.centerX = AaptXml.float(g, "centerX", default: 0.5)
                grad.centerY = AaptXml.float(g, "centerY", default: 0.5)
                if let r = g.attrs["gradientRadius"] {
                    // "50%" / "0.5" → fraction; "30dp" → dp of the 108dp canvas
                    if r.hasSuffix("%") || r.hasSuffix("%p") {
                        grad.radius = (CGFloat(Double(r.filter { "0123456789.".contains($0) }) ?? 50)) / 100
                    } else if r.hasSuffix("dp") || r.hasSuffix("px") {
                        grad.radius = AaptXml.float(g, "gradientRadius") / 108
                    } else {
                        let v = AaptXml.float(g, "gradientRadius", default: 0.5)
                        grad.radius = v <= 1 ? v : v / 108
                    }
                }
                return ShapeDrawable(fill: .gradient(grad))
            }
            if let only = stops.first { return ShapeDrawable(fill: .solid(only)) }
        }
        if let solid = AaptXml.first("solid", in: shape.children),
           let c = color(solid.attrs["color"]) {
            return ShapeDrawable(fill: .solid(c))
        }
        return nil
    }

    /// Fills `rect` in a top-left-origin context.
    func draw(in ctx: CGContext, rect: CGRect) {
        switch fill {
        case .solid(let c):
            ctx.saveGState()
            ctx.setFillColor(c)
            ctx.fill(rect)
            ctx.restoreGState()
        case .gradient(let g):
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let gradient = CGGradient(colorsSpace: cs, colors: g.colors as CFArray,
                                            locations: nil) else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            switch g.kind {
            case .linear, .sweep:  // sweep has no CoreGraphics equivalent; approximate as linear
                let (start, end) = Self.linearEndpoints(angle: g.angle, rect: rect)
                ctx.drawLinearGradient(gradient, start: start, end: end,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            case .radial:
                let center = CGPoint(x: rect.minX + rect.width * g.centerX,
                                     y: rect.minY + rect.height * g.centerY)
                let radius = min(rect.width, rect.height) * g.radius
                ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: radius,
                                       options: [.drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }
    }

    /// Android GradientDrawable orientations (angle snapped to multiples of 45°),
    /// in top-left-origin coordinates.
    private static func linearEndpoints(angle: CGFloat, rect: CGRect) -> (CGPoint, CGPoint) {
        var a = Int((angle / 45).rounded()) * 45 % 360
        if a < 0 { a += 360 }
        let l = rect.minX, r = rect.maxX, t = rect.minY, b = rect.maxY
        switch a {
        case 45:  return (CGPoint(x: l, y: b), CGPoint(x: r, y: t))  // BL → TR
        case 90:  return (CGPoint(x: l, y: b), CGPoint(x: l, y: t))  // bottom → top
        case 135: return (CGPoint(x: r, y: b), CGPoint(x: l, y: t))  // BR → TL
        case 180: return (CGPoint(x: r, y: t), CGPoint(x: l, y: t))  // right → left
        case 225: return (CGPoint(x: r, y: t), CGPoint(x: l, y: b))  // TR → BL
        case 270: return (CGPoint(x: l, y: t), CGPoint(x: l, y: b))  // top → bottom
        case 315: return (CGPoint(x: l, y: t), CGPoint(x: r, y: b))  // TL → BR
        default:  return (CGPoint(x: l, y: t), CGPoint(x: r, y: t))  // left → right
        }
    }
}

struct AdaptiveIconLayers {
    let background: AdaptiveIconLayer
    let foreground: AdaptiveIconLayer
}

enum AdaptiveIconMask {
    case circle
    case roundedRect(cornerRadius: CGFloat)
}

enum AdaptiveIconCompositor {
    /// Composites adaptive icon layers and crops to the visible area.
    ///
    /// Rendering follows the AOSP 108dp spec:
    /// - Both layers are drawn into a `canvasSize × canvasSize` bitmap
    /// - A mask (circle / rounded rect) clips to the center 72dp region
    /// - The final output is cropped to that visible region (72/108 = 2/3 of canvas)
    ///
    /// Cropping removes the 18dp transparent padding on each side so the
    /// resulting PNG's content occupies 100% of the image, matching the
    /// visual density of traditional (pre-baked) launcher icons.
    static func composite(layers: AdaptiveIconLayers,
                          canvasSize: Int = 432,
                          mask: AdaptiveIconMask = .roundedRect(cornerRadius: 0.26)) -> Data? {
        let size = CGFloat(canvasSize)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: canvasSize, height: canvasSize,
                                  bitsPerComponent: 8, bytesPerRow: canvasSize * 4,
                                  space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        // Flip to top-left origin
        ctx.translateBy(x: 0, y: size)
        ctx.scaleBy(x: 1, y: -1)

        // Apply mask clipping (visible area = center 2/3)
        let visibleSize = size * 72.0 / 108.0
        let inset = (size - visibleSize) / 2
        let visibleRect = CGRect(x: inset, y: inset, width: visibleSize, height: visibleSize)
        applyMask(ctx: ctx, mask: mask, rect: visibleRect)

        let fullRect = CGRect(x: 0, y: 0, width: size, height: size)

        // Draw background
        drawLayer(layers.background, in: ctx, rect: fullRect, size: size)
        // Draw foreground
        drawLayer(layers.foreground, in: ctx, rect: fullRect, size: size)

        guard let fullImage = ctx.makeImage() else { return nil }

        // Crop to the visible (masked) region so the output matches the
        // content occupancy of traditional icons. CGImage uses top-left
        // origin for cropping, which is what we want after the flip above.
        let cropRect = CGRect(x: inset, y: inset, width: visibleSize, height: visibleSize)
        guard let cropped = fullImage.cropping(to: cropRect) else {
            return pngData(from: fullImage)
        }
        return pngData(from: cropped)
    }
    private static func applyMask(ctx: CGContext, mask: AdaptiveIconMask, rect: CGRect) {
        switch mask {
        case .circle:
            ctx.addEllipse(in: rect)
        case .roundedRect(let cr):
            let radius = rect.width * cr
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
        }
        ctx.clip()
    }

    private static func drawLayer(_ layer: AdaptiveIconLayer, in ctx: CGContext,
                                  rect: CGRect, size: CGFloat) {
        switch layer {
        case .color(let color):
            ctx.saveGState()
            ctx.setFillColor(color)
            ctx.fill(rect)
            ctx.restoreGState()
        case .bitmap(let data):
            if let provider = CGDataProvider(data: data as CFData),
               let source = CGImageSourceCreateWithDataProvider(provider, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                ctx.saveGState()
                // Flip back for image drawing (CGContext.draw expects bottom-left origin)
                ctx.translateBy(x: 0, y: size)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(image, in: rect)
                ctx.restoreGState()
            }
        case .vector(let drawable):
            if let image = VectorDrawableRenderer.render(drawable, size: size) {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: size)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(image, in: rect)
                ctx.restoreGState()
            }
        case .shape(let shape):
            shape.draw(in: ctx, rect: rect)
        case .missing:
            break
        }
    }

    private static func pngData(from image: CGImage) -> Data? {
        pngDataFromImage(image)
    }

    static func pngDataFromImage(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData,
                                                          "public.png" as CFString,
                                                          1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

