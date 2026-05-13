import Foundation
import CoreGraphics
import ImageIO

enum AdaptiveIconLayer {
    case color(CGColor)
    case bitmap(Data)
    case vector(VectorDrawable)
    case missing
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

