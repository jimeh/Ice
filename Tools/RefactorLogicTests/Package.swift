// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "RefactorLogicTests",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "ClassifierCore",
            targets: ["ClassifierCore"]
        ),
    ],
    targets: [
        .target(
            name: "ClassifierCore"
        ),
        .testTarget(
            name: "ClassifierCoreTests",
            dependencies: ["ClassifierCore"]
        ),
    ]
)

