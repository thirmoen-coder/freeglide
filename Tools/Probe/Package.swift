// swift-tools-version: 6.2
import PackageDescription

// A separate package, so that the probe is never part of the app or its checks.
// The two source folders are links to the app's own code.
let package = Package(
    name: "FreeglideProbe",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "FreeglideCore"),
        .target(name: "FreeglideAccessibility", dependencies: ["FreeglideCore"]),
        .executableTarget(name: "Probe", dependencies: ["FreeglideCore", "FreeglideAccessibility"])
    ],
    swiftLanguageModes: [.v6]
)
