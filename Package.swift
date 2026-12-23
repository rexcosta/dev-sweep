// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DevSweep",
    platforms: [.macOS(.v13)],
    products: [
        // The library: rules, engine, reports. Use it from a Mac app or your own tools.
        .library(name: "DevSweepKit", targets: ["DevSweepKit"]),
    ],
    targets: [
        .target(name: "DevSweepKit"),
        .testTarget(name: "DevSweepKitTests", dependencies: ["DevSweepKit"]),
    ]
)
