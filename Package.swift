// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Standard builds work offline. The speech owner stages the verified local framework.
let withWhisper = ProcessInfo.processInfo.environment["FREEGLIDE_WITH_WHISPER"] == "1"
let core: [Target.Dependency] = ["FreeglideCore"]
let services: [Target.Dependency] = core + [
    "FreeglideLanguage", "FreeglideAccessibility", "FreeglideInput", "FreeglideSpeech", "FreeglideThink", "FreeglideAgent", "FreeglideSkills"
]
let package = Package(
    name: "Freeglide",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "FreeglideApp", targets: ["FreeglideApp"]),
        .executable(name: "FreeglideFixture", targets: ["FreeglideFixture"]),
        .executable(name: "FreeglideChecks", targets: ["FreeglideChecks"])
    ],
    targets: [
        .target(name: "FreeglideCore"),
        .target(name: "FreeglideSkills", dependencies: core),
        .target(name: "FreeglideLanguage", dependencies: core + ["FreeglideSkills"]),
        .target(name: "FreeglideAccessibility", dependencies: core),
        .target(name: "FreeglideInput", dependencies: core),
        .target(name: "FreeglideSpeech", dependencies: core + (withWhisper ? ["whisper"] : []),
                swiftSettings: withWhisper ? [.define("FREEGLIDE_WITH_WHISPER")] : []),
        .target(name: "FreeglideThink", dependencies: core + ["FreeglideSkills"]),
        .target(name: "FreeglideAgent", dependencies: core + ["FreeglideSkills"]),
        // Keep executable entry points separate so checks can import both view layers.
        .target(name: "FreeglideUI", dependencies: services),
        .executableTarget(name: "FreeglideApp", dependencies: core + ["FreeglideUI"]),
        .target(name: "FreeglideFixtureKit", dependencies: core),
        .executableTarget(name: "FreeglideFixture", dependencies: core + ["FreeglideFixtureKit"]),
        .executableTarget(name: "FreeglideChecks", dependencies: services + ["FreeglideUI", "FreeglideFixtureKit"])
    ] + (withWhisper ? [
        .binaryTarget(name: "whisper", path: ".build-vendor/whisper.xcframework")
    ] : []),
    swiftLanguageModes: [.v6]
)
