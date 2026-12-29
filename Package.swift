// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftClash",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SwiftClashCore", targets: ["SwiftClashCore"]),
        .executable(name: "SwiftClash", targets: ["SwiftClash"])
    ],
    targets: [
        .target(
            name: "SwiftClashCore",
            path: "Sources/SwiftClashCore"
        ),
        .executableTarget(
            name: "SwiftClash",
            dependencies: ["SwiftClashCore"],
            path: "Sources/SwiftClash"
        ),
        .testTarget(
            name: "SwiftClashCoreTests",
            dependencies: ["SwiftClashCore"],
            path: "Tests/SwiftClashCoreTests"
        )
    ]
)
