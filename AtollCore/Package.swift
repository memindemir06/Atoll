// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AtollCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AtollCore",
            targets: ["AtollCore"]
        )
    ],
    targets: [
        .target(
            name: "AtollCore",
            path: "Sources/AtollCore"
        ),
        .testTarget(
            name: "AtollCoreTests",
            dependencies: ["AtollCore"],
            path: "Tests/AtollCoreTests"
        )
    ]
)
