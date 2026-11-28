import AppKit
import CoreGraphics
import Foundation

/// The app's emblem and icon, drawn in code so that the repository holds no
/// image. The emblem is cs2metal's own: a sight ring on brushed metal. Nothing
/// of Valve's artwork is used.
public enum Artwork {
    public static let amberLight = CGColor(srgbRed: 1.00, green: 0.78, blue: 0.42, alpha: 1)
    public static let amber = CGColor(srgbRed: 1.00, green: 0.55, blue: 0.16, alpha: 1)
    public static let amberDeep = CGColor(srgbRed: 0.93, green: 0.36, blue: 0.08, alpha: 1)

    /// The full icon: the emblem on a metal tile, in the macOS icon grid (the
    /// tile is 824 of 1024 points, with a shadow beneath).
    public static func drawIcon(in context: CGContext, size: CGFloat) {
        let inset = size * 100 / 1024
        let tile = CGRect(x: inset, y: inset * 1.08, width: size - 2 * inset, height: size - 2 * inset)
        let radius = tile.width * 0.2237
        let path = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03,
                          color: CGColor(gray: 0, alpha: 0.45))
        context.addPath(path)
        context.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.08, alpha: 1))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        context.clip()
        drawMetal(in: context, rect: tile)
        drawEmblem(in: context, center: CGPoint(x: tile.midX, y: tile.midY), radius: tile.width * 0.33)
        // A sheen across the top.
        let sheen = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [CGColor(gray: 1, alpha: 0.14), CGColor(gray: 1, alpha: 0)] as CFArray,
                               locations: [0, 1])!
        context.drawLinearGradient(sheen, start: CGPoint(x: tile.minX, y: tile.maxY),
                                   end: CGPoint(x: tile.midX, y: tile.midY), options: [])
        context.restoreGState()

        // A fine rim.
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
        context.setLineWidth(max(size / 512, 0.5))
        context.strokePath()
    }

    /// Dark brushed metal: a graphite gradient under faint horizontal strokes.
    public static func drawMetal(in context: CGContext, rect: CGRect) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        let base = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.20, green: 0.22, blue: 0.25, alpha: 1),
            CGColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1),
            CGColor(srgbRed: 0.05, green: 0.055, blue: 0.065, alpha: 1),
        ] as CFArray, locations: [0, 0.55, 1])!
        context.drawLinearGradient(base, start: CGPoint(x: rect.midX, y: rect.maxY),
                                   end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        var seed: UInt32 = 0x9E37_79B9
        let step = max(rect.height / 340, 0.5)
        var y = rect.minY
        context.setLineWidth(step * 0.6)
        while y < rect.maxY {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let alpha = CGFloat(seed >> 24) / 255 * 0.05
            context.setStrokeColor(CGColor(gray: seed & 1 == 0 ? 1 : 0, alpha: alpha))
            context.move(to: CGPoint(x: rect.minX, y: y))
            context.addLine(to: CGPoint(x: rect.maxX, y: y))
            context.strokePath()
            y += step
        }
    }

    /// The sight: a ring broken at the four points, ticks pointing in, a dot.
    public static func drawEmblem(in context: CGContext, center: CGPoint, radius: CGFloat) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        let thickness = radius * 0.17
        let gap = CGFloat.pi / 9
        let shape = CGMutablePath()
        for quarter in 0..<4 {
            // Each quarter is its own stroke, broken where a tick passes.
            let start = CGFloat(quarter) * .pi / 2 + gap / 2
            let end = start + .pi / 2 - gap
            shape.move(to: CGPoint(x: center.x + cos(start) * radius, y: center.y + sin(start) * radius))
            shape.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
        }
        let ring = shape.copy(strokingWithWidth: thickness, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let ticks = CGMutablePath()
        for quarter in 0..<4 {
            let angle = CGFloat(quarter) * .pi / 2
            let outer = radius + thickness * 0.2
            let inner = radius * 0.52
            ticks.move(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
            ticks.addLine(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
        }
        let tickShape = ticks.copy(strokingWithWidth: thickness * 0.62, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let dot = CGPath(ellipseIn: CGRect(x: center.x - thickness * 0.55, y: center.y - thickness * 0.55,
                                          width: thickness * 1.1, height: thickness * 1.1), transform: nil)
        let all = CGMutablePath()
        all.addPath(ring)
        all.addPath(tickShape)
        all.addPath(dot)

        // A glow beneath, then the metal of the sight: amber from light to deep.
        context.saveGState()
        context.setShadow(offset: .zero, blur: radius * 0.35, color: CGColor(srgbRed: 1, green: 0.45, blue: 0.1, alpha: 0.55))
        context.addPath(all)
        context.setFillColor(amber)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(all)
        context.clip()
        let fill = CGGradient(colorsSpace: space, colors: [amberLight, amber, amberDeep] as CFArray, locations: [0, 0.5, 1])!
        context.drawLinearGradient(fill, start: CGPoint(x: center.x - radius, y: center.y + radius),
                                   end: CGPoint(x: center.x + radius, y: center.y - radius), options: [])
        context.restoreGState()

    }

    /// The emblem alone, on a transparent ground, for the app's own windows.
    public static func emblemImage(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            drawEmblem(in: context, center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width * 0.36)
            return true
        }
    }

    public static func iconImage(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            drawIcon(in: context, size: rect.width)
            return true
        }
    }

    /// A PNG of `draw`, `pixels` square.
    public static func png(pixels: Int, draw: (CGContext, CGFloat) -> Void) -> Data? {
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context, CGFloat(pixels))
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
