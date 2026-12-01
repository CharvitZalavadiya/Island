// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Island",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "Island", targets: ["Island"]),
        .executable(name: "island-hook", targets: ["IslandHook"]),
    ],
    targets: [
        .target(name: "IslandCore"),
        .target(name: "IslandUI", dependencies: ["IslandCore"]),
        .executableTarget(name: "Island", dependencies: ["IslandUI"]),
        .executableTarget(name: "IslandHook", dependencies: ["IslandCore"]),
        .testTarget(name: "IslandCoreTests", dependencies: ["IslandCore"]),
        .testTarget(name: "IslandUITests", dependencies: ["IslandUI", "IslandCore"]),
    ],
    swiftLanguageModes: [.v5]
)
