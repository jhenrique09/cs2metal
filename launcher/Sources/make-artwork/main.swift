// Draws the app's icon and the disk image's background into a directory:
//
//     make-artwork <dir> <icon.png>
//         writes <dir>/AppIcon.icns, the game's icon (launcher/artwork/game-icon.png)
//         as a macOS icon, and <dir>/dmg-background.png
//
// tools/package-app.sh runs it.
import AppKit
import CS2MetalKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3,
      let icon = NSImage(contentsOf: URL(fileURLWithPath: arguments[2]))?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write(Data("usage: make-artwork <dir> <icon.png>\n".utf8))
    exit(2)
}
let out = URL(fileURLWithPath: arguments[1], isDirectory: true)
let set = out.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        guard let png = Artwork.png(pixels: size * scale, draw: { Artwork.drawTile(icon, in: $0, size: $1) }) else { exit(1) }
        try png.write(to: set.appendingPathComponent(name))
    }
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
try FileManager.default.removeItem(at: set)

// The disk image's window: 640 by 400 points, the app on the left, the
// Applications folder on the right, an arrow between.
func background(scale: CGFloat) -> Data? {
    let width = Int(640 * scale), height = Int(400 * scale)
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    // A plain light ground, as Finder's own windows have, so that the icons'
    // names read as they do everywhere else.
    context.setFillColor(CGColor(srgbRed: 0.965, green: 0.965, blue: 0.97, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
    // The arrow, between where the two icons sit.
    context.setStrokeColor(CGColor(srgbRed: 0.62, green: 0.62, blue: 0.65, alpha: 1))
    context.setLineWidth(3)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 280, y: 210))
    context.addLine(to: CGPoint(x: 360, y: 210))
    context.move(to: CGPoint(x: 348, y: 222))
    context.addLine(to: CGPoint(x: 361, y: 210))
    context.addLine(to: CGPoint(x: 348, y: 198))
    context.strokePath()
    let ns = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let note: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 0.45, alpha: 1), .paragraphStyle: style,
    ]
    NSAttributedString(string: "Drag CS2 Metal to Applications  ·  Arraste o CS2 Metal para Aplicativos",
                       attributes: note).draw(in: CGRect(x: 0, y: 64, width: 640, height: 20))
    NSGraphicsContext.restoreGraphicsState()
    guard let image = context.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: 640, height: 400)
    return rep.representation(using: .png, properties: [:])
}

guard let one = background(scale: 1), let two = background(scale: 2) else { exit(1) }
try one.write(to: out.appendingPathComponent("dmg-background.png"))
try two.write(to: out.appendingPathComponent("dmg-background@2x.png"))
print("make-artwork: AppIcon.icns and dmg-background.png in \(out.path)")
