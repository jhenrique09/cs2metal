@testable import CS2MetalKit
import AppKit
import Foundation
import Testing

struct DockIconTests {
    /// A plain square bitmap where the game keeps its icon: a stand-in, drawn
    /// here, for the file of the player's installation.
    private func layoutWithIcon() throws -> Layout {
        let layout = Layout(home: try temporaryDirectory())
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                                samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bmp = try #require(rep.representation(using: .bmp, properties: [:]))
        try FileManager.default.createDirectory(at: layout.gameIconBitmap.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try bmp.write(to: layout.gameIconBitmap)
        return layout
    }

    @Test func theGamesIconBecomesADockTileOnce() throws {
        let layout = try layoutWithIcon()
        defer { try? FileManager.default.removeItem(at: layout.home) }
        let made = try #require(DockIcon.prepare(layout: layout, pixels: 128))
        #expect(made == layout.dockIcon)
        let tile = try #require(NSBitmapImageRep(data: try Data(contentsOf: made)))
        #expect(tile.pixelsWide == 128 && tile.pixelsHigh == 128)
        // The corner lies outside the rounded square: transparent.
        #expect(tile.colorAt(x: 0, y: 0)?.alphaComponent == 0)
        let first = try FileManager.default.attributesOfItem(atPath: made.path)[.modificationDate] as? Date
        _ = DockIcon.prepare(layout: layout, pixels: 128)
        let second = try FileManager.default.attributesOfItem(atPath: made.path)[.modificationDate] as? Date
        #expect(first == second)
    }

    @Test func withoutTheGameThereIsNoTile() throws {
        let layout = Layout(home: try temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: layout.home) }
        #expect(DockIcon.prepare(layout: layout) == nil)
    }

    @Test func theHostIsToldOfTheTileWhenThereIsOne() throws {
        let layout = try layoutWithIcon()
        defer { try? FileManager.default.removeItem(at: layout.home) }
        let bundle = BundledFiles(app: URL(fileURLWithPath: "/Applications/CS2 Metal.app"))
        let steam = SteamPaths(root: URL(fileURLWithPath: "/nonexistent/Steam"))
        let before = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(), base: [:])
        #expect(before.environment["CS2METAL_DOCK_ICON"] == nil)
        DockIcon.prepare(layout: layout, pixels: 64)
        let after = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(), base: [:])
        #expect(after.environment["CS2METAL_DOCK_ICON"] == layout.dockIcon.path)
    }
}
