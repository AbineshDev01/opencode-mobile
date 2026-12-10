// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RuneKit",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "RuneSVGKit", targets: ["RuneSVGKit"]),
        .library(name: "RuneMermaidKit", targets: ["RuneMermaidKit"]),
    ],
    targets: [
        .binaryTarget(name: "RuneBridge", path: "RuneKit.xcframework"),
        .target(name: "RuneSVGKit", dependencies: ["RuneBridge"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "RuneMermaidKit", dependencies: ["RuneBridge"], swiftSettings: [.swiftLanguageMode(.v6)]),
    ]
)
