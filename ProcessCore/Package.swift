// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProcessCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ProcessCore", targets: ["ProcessCore"])],
    targets: [
        .target(name: "CProcBridge"),
        .target(name: "ProcessCore", dependencies: ["CProcBridge"]),
        .testTarget(name: "ProcessCoreTests", dependencies: ["ProcessCore", "CProcBridge"]),
    ]
)
