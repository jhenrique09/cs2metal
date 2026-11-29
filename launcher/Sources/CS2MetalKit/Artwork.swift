import AppKit
import CoreGraphics
import Foundation

/// The app's icon, drawn in code so that the repository holds no image: a
/// crosshair on a graphite tile, cs2metal's own. Nothing of Valve's artwork is
/// used; the game's own icon is shown only from the player's installation.
public enum Artwork {
    public static let accent = CGColor(srgbRed: 0.96, green: 0.58, blue: 0.20, alpha: 1)
    static let mark = CGColor(srgbRed: 0.95, green: 0.95, blue: 0.94, alpha: 1)

    /// The icon, in the macOS icon grid: a tile of 824 of 1024 points, with a
    /// shadow beneath.
    public static func drawIcon(in context: CGContext, size: CGFloat) {
        let inset = size * 100 / 1024
        let tile = CGRect(x: inset, y: inset * 1.08, width: size - 2 * inset, height: size - 2 * inset)
        let radius = tile.width * 0.2237
        let path = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let space = CGColorSpace(name: CGColorSpace.sRGB)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.01), blur: size * 0.025,
                          color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(path)
        context.setFillColor(CGColor(srgbRed: 0.13, green: 0.135, blue: 0.15, alpha: 1))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        context.clip()
        let ground = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.22, green: 0.225, blue: 0.24, alpha: 1),
            CGColor(srgbRed: 0.11, green: 0.115, blue: 0.125, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(ground, start: CGPoint(x: tile.midX, y: tile.maxY),
                                   end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        drawCrosshair(in: context, center: CGPoint(x: tile.midX, y: tile.midY), span: tile.width)
        context.restoreGState()

        // A hairline inside the edge, lighter at the top.
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.addPath(CGPath(roundedRect: tile.insetBy(dx: size / 1024, dy: size / 1024),
                               cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.10))
        context.setLineWidth(max(size / 512, 0.5))
        context.strokePath()
        context.restoreGState()
    }

    /// Four bars around a gap, and a dot in the accent: a player's crosshair.
    public static func drawCrosshair(in context: CGContext, center: CGPoint, span: CGFloat) {
        let thickness = span * 0.056
        let gap = span * 0.085
        let length = span * 0.19
        let corner = thickness * 0.22
        context.setFillColor(mark)
        for quarter in 0..<4 {
            let bar: CGRect
            switch quarter {
            case 0: bar = CGRect(x: center.x + gap, y: center.y - thickness / 2, width: length, height: thickness)
            case 1: bar = CGRect(x: center.x - thickness / 2, y: center.y + gap, width: thickness, height: length)
            case 2: bar = CGRect(x: center.x - gap - length, y: center.y - thickness / 2, width: length, height: thickness)
            default: bar = CGRect(x: center.x - thickness / 2, y: center.y - gap - length, width: thickness, height: length)
            }
            context.addPath(CGPath(roundedRect: bar, cornerWidth: corner, cornerHeight: corner, transform: nil))
        }
        context.fillPath()
        let dot = thickness * 1.2
        context.setFillColor(accent)
        context.addPath(CGPath(roundedRect: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot),
                               cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()
    }

    /// `image` as a macOS icon: filling the rounded square of the icon grid
    /// (824 of 1024 points), with the same shadow as the app's own icon.
    public static func drawTile(_ image: CGImage, in context: CGContext, size: CGFloat) {
        let inset = size * 100 / 1024
        let tile = CGRect(x: inset, y: inset * 1.08, width: size - 2 * inset, height: size - 2 * inset)
        let radius = tile.width * 0.2237
        let path = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.01), blur: size * 0.025,
                          color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(path)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: tile)
        context.restoreGState()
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
