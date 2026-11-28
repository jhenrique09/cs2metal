// Draws the app's icon and the disk image's background into a directory:
//
//     make-artwork <dir>    writes <dir>/AppIcon.icns and <dir>/dmg-background.png
//
// tools/package-app.sh runs it, so that the repository tracks no image.
import AppKit
import CS2MetalKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-artwork <dir>\n".utf8))
    exit(2)
}
let out = URL(fileURLWithPath: arguments[1], isDirectory: true)
let set = out.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        guard let png = Artwork.png(pixels: size * scale, draw: { Artwork.drawIcon(in: $0, size: $1) }) else { exit(1) }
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
    Artwork.drawMetal(in: context, rect: CGRect(x: 0, y: 0, width: 640, height: 400))
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [CGColor(srgbRed: 1, green: 0.55, blue: 0.16, alpha: 0.22),
                                   CGColor(srgbRed: 1, green: 0.55, blue: 0.16, alpha: 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 160, y: 210), startRadius: 0,
                               endCenter: CGPoint(x: 160, y: 210), endRadius: 260, options: [])
    // The arrow.
    context.setStrokeColor(Artwork.amber)
    context.setLineWidth(5)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 262, y: 210))
    context.addLine(to: CGPoint(x: 378, y: 210))
    context.move(to: CGPoint(x: 360, y: 228))
    context.addLine(to: CGPoint(x: 380, y: 210))
    context.addLine(to: CGPoint(x: 360, y: 192))
    context.strokePath()
    // The words, drawn through AppKit in a flipped-free context.
    let ns = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let title: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 20, weight: .heavy), .foregroundColor: NSColor.white, .paragraphStyle: style,
        .kern: 1.5,
    ]
    let note: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.6),
        .paragraphStyle: style,
    ]
    NSAttributedString(string: "CS2 METAL", attributes: title).draw(in: CGRect(x: 0, y: 330, width: 640, height: 30))
    NSAttributedString(string: "Drag CS2 Metal to Applications  ·  Arraste o CS2 Metal para Aplicativos",
                       attributes: note).draw(in: CGRect(x: 0, y: 62, width: 640, height: 20))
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
