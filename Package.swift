// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "WindowDimmer",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "WindowDimmerCore",
            targets: ["WindowDimmerCore"]
        ),
        .executable(
            name: "WindowDimmer",
            targets: ["WindowDimmerApp"]
        ),
    ],
    targets: [
        .target(
            name: "WindowDimmerCore"
        ),
        .executableTarget(
            name: "WindowDimmerApp",
            dependencies: ["WindowDimmerCore"]
        ),
        .testTarget(
            name: "WindowDimmerCoreTests",
            dependencies: ["WindowDimmerCore"]
        ),
    ]
)
