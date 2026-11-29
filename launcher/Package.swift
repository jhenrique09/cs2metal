// swift-tools-version: 6.0
// The CS2 Metal app: sets the game up, keeps it and itself up to date, and
// starts it. tools/package-app.sh builds it into CS2 Metal.app with the hosts,
// the guest's C library, and the graphics libraries; see launcher/README.md.
import PackageDescription

let settings: [SwiftSetting] = [.enableUpcomingFeature("BareSlashRegexLiterals")]

let package = Package(
    name: "CS2MetalLauncher",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "CS2Metal", targets: ["CS2Metal"]),
        .executable(name: "make-artwork", targets: ["make-artwork"]),
    ],
    targets: [
        // Everything that is not drawing a window: testable on its own.
        .target(name: "CS2MetalKit", path: "Sources/CS2MetalKit", swiftSettings: settings),
        .executableTarget(name: "CS2Metal", dependencies: ["CS2MetalKit"], path: "Sources/CS2Metal", swiftSettings: settings),
        // Draws the app's icon, from launcher/artwork/game-icon.png, and the
        // disk image's background at build time.
        .executableTarget(name: "make-artwork", dependencies: ["CS2MetalKit"], path: "Sources/make-artwork"),
        .testTarget(name: "CS2MetalKitTests", dependencies: ["CS2MetalKit"], path: "Tests/CS2MetalKitTests", swiftSettings: settings),
    ],
    swiftLanguageModes: [.v5]
)
