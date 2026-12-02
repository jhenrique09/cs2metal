import Foundation
import Testing
@testable import CS2MetalKit

struct HostIdentifierTests {
    func hostApp(identifier: String?) throws -> URL {
        let app = try temporaryDirectory().appendingPathComponent("Counter-Strike 2.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleExecutable": "cs2"]
        if let identifier { info["CFBundleIdentifier"] = identifier }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    @Test func anEntitledHostIsKnownByItsProfilesIdentifierFirst() throws {
        let app = try hostApp(identifier: "com.example.cs2metal.host")
        #expect(Host.bundleIdentifiers(hostApp: app) == ["com.example.cs2metal.host", "local.cs2metal.native", "local.cs2metal.host"])
    }

    @Test func theUsualHostIsNotListedTwice() throws {
        let app = try hostApp(identifier: Host.bundleIdentifier)
        #expect(Host.bundleIdentifiers(hostApp: app) == ["local.cs2metal.native", "local.cs2metal.host"])
    }

    @Test func aMissingOrBareBundleFallsBackToTheKnownIdentifiers() throws {
        let bare = try hostApp(identifier: nil)
        #expect(Host.bundleIdentifiers(hostApp: bare) == ["local.cs2metal.native", "local.cs2metal.host"])
        let absent = try temporaryDirectory().appendingPathComponent("Absent.app")
        #expect(Host.bundleIdentifiers(hostApp: absent) == ["local.cs2metal.native", "local.cs2metal.host"])
        #expect(Host.bundleIdentifiers() == ["local.cs2metal.native", "local.cs2metal.host"])
    }
}
