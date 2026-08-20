// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProcessManagerApp",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../ProcessCore")
    ],
    targets: [
        .executableTarget(
            name: "ProcessManager",
            dependencies: [
                .product(name: "ProcessCore", package: "ProcessCore")
            ]
        ),
        .testTarget(
            name: "ProcessManagerTests",
            dependencies: [
                "ProcessManager",
                .product(name: "ProcessCore", package: "ProcessCore")
            ]
        )
    ]
)
