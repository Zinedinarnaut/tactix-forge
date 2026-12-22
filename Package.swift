// swift-tools-version: 6.0
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let core = root.appendingPathComponent("Core/target/aarch64-apple-darwin/release/libide_core.a")

let package = Package(
    name: "TACTIX Forge",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.21.0")
    ],
    targets: [
        .systemLibrary(name: "IdeCore", path: "Core/include"),
        .target(name: "TACTIXForgeEngine", dependencies: ["IdeCore"],
                swiftSettings: [.swiftLanguageMode(.v6)],
                linkerSettings: [.unsafeFlags([core.path])]),
        .executableTarget(name: "TACTIXForge", dependencies: ["TACTIXForgeEngine", "SwiftTerm"]),
        .testTarget(name: "TACTIXForgeEngineTests", dependencies: ["TACTIXForgeEngine", "IdeCore"]),
        .testTarget(name: "TACTIXForgeTests", dependencies: ["TACTIXForge", "TACTIXForgeEngine"])
    ],
    swiftLanguageModes: [.v5]
)
