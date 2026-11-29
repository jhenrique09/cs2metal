import AppKit
import CoreGraphics
import Foundation

/// The app's icon: Counter-Strike 2's own (launcher/artwork/game-icon.png,
/// carried as the owner decided on 29 November 2026,
/// docs/GAME_ICON_DECISION.md) on the rounded square of a macOS icon.
public enum Artwork {
    /// `image` as a macOS icon: filling the rounded square of the icon grid
    /// (824 of 1024 points), with a shadow beneath.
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
