// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacGlass",
    platforms: [.macOS("26.0")],
    targets: [
        // Declarations for the undocumented display functions (virtual display, display on/off).
        .target(name: "CPrivate", linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]),
        // Pure logic: no system side effects, fully unit tested.
        .target(name: "MacGlassCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "MacGlass", dependencies: ["MacGlassCore", "CPrivate"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MacGlassCoreTests", dependencies: ["MacGlassCore"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
