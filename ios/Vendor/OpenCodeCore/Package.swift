// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "OpenCodeCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "OpenCodeCore",
            targets: ["OpenCodeCore"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "OpenCodeCoreFFI",
            path: "opencode_core.xcframework"
        ),
        .target(
            name: "OpenCodeCore",
            dependencies: ["OpenCodeCoreFFI"],
            path: "Sources/OpenCodeCore"
        ),
    ]
)
