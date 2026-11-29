import AppKit
import Foundation

/// The game's icon as a Dock tile: the app's Dock icon once the game is
/// installed, and the game's while it runs (the host shows the file that
/// `CS2METAL_DOCK_ICON` names). It is made on this Mac from the player's own
/// installation; Valve's artwork is never carried in the app.
public enum DockIcon {
    /// Writes `layout.dockIcon` from the game's icon unless it is already newer,
    /// and returns it; nil while the game has no icon to read.
    @discardableResult
    public static func prepare(layout: Layout, pixels: Int = 1024) -> URL? {
        let source = layout.gameIconBitmap
        let fm = FileManager.default
        guard let sourceDate = (try? fm.attributesOfItem(atPath: source.path))?[.modificationDate] as? Date else {
            return nil
        }
        if let made = (try? fm.attributesOfItem(atPath: layout.dockIcon.path))?[.modificationDate] as? Date,
           made >= sourceDate {
            return layout.dockIcon
        }
        guard let bitmap = NSImage(contentsOf: source)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = Artwork.png(pixels: pixels, draw: { Artwork.drawTile(bitmap, in: $0, size: $1) }) else {
            return nil
        }
        do {
            try fm.createDirectory(at: layout.launcherFiles, withIntermediateDirectories: true)
            try png.write(to: layout.dockIcon, options: .atomic)
        } catch {
            return nil
        }
        return layout.dockIcon
    }
}
