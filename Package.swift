// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DevSweep",
    platforms: [.macOS(.v13)],
    products: [
        // The library: rules, engine, reports. Use it from a Mac app or your own tools.
        .library(name: "DevSweepKit", targets: ["DevSweepKit"]),
        // The command-line tool built on it.
        .executable(name: "devsweep", targets: ["devsweep"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
    ],
    targets: [
        .target(name: "DevSweepKit"),
        .executableTarget(
            name: "devsweep",
            dependencies: [
                "DevSweepKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "DevSweepKitTests", dependencies: ["DevSweepKit"]),
        .testTarget(name: "devsweepTests", dependencies: ["devsweep", "DevSweepKit"]),
    ]
)
