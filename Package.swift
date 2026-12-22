// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "SwiftAmbientPro-iPad",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "SwiftAmbientCore",
            targets: ["SwiftAmbientCore"]
        )
    ],
    targets: [
        .target(
            name: "SwiftAmbientCore",
            dependencies: [],
            path: "Sources/SwiftAmbientCore"
        ),
        .testTarget(
            name: "SwiftAmbientCoreTests",
            dependencies: ["SwiftAmbientCore"],
            path: "Tests/SwiftAmbientCoreTests"
        )
    ]
)
