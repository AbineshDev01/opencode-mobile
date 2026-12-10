// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RuneMermaidKit",
    platforms: [
        .iOS(.v26),
    ],
    products: [
        .library(
            name: "RuneMermaidKit",
            targets: ["RuneMermaidKit"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "RuneMermaid",
            path: "RuneMermaid.xcframework"
        ),
        .target(
            name: "RuneMermaidKit",
            dependencies: ["RuneMermaid"],
            path: "Sources/RuneMermaidKit",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)