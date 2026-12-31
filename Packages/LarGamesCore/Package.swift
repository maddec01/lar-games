// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LarGamesCore",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "LarGamesCore",
            targets: ["LarGamesCore"]
        ),
    ],
    targets: [
        .target(
            name: "LarGamesCore",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "LarGamesCoreTests",
            dependencies: ["LarGamesCore"]
        ),
    ]
)
